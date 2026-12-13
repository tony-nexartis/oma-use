#!/bin/bash
# Shared structured JSON error, machine-readable exit code, and opt-in session audit helpers for oma-use.
# Zero overhead when audit logging is disabled (OMA_USE_AUDIT / OMA_USE_AUDIT_LOG unset).

OMA_EXIT_OK=0
OMA_EXIT_ERR=1
OMA_EXIT_USAGE=2
OMA_EXIT_TIMEOUT=124
OMA_EXIT_BLOCKED=126
OMA_EXIT_MISSING_DEP=127

_OMA_AUDIT_ACTIVE=false
_OMA_AUDIT_LOG=""
_OMA_AUDIT_TOOL=""
_OMA_AUDIT_CMD=""
_OMA_AUDIT_SESSION=""
_OMA_AUDIT_START_MS=0

oma_now_ms() {
  local ms
  ms=$(date +%s%3N 2>/dev/null || true)
  if [[ $ms =~ ^[0-9]+$ ]]; then
    printf '%s' "$ms"
  else
    printf '%s000' "$(date +%s)"
  fi
}

oma_detect_agent() {
  if [[ -n ${OMA_USE_AGENT:-} ]]; then
    printf '%s' "$OMA_USE_AGENT"
  elif [[ -n ${CLAUDECODE:-} || -n ${CLAUDE_CODE_ENTRYPOINT:-} ]]; then
    printf 'claude'
  elif [[ -n ${AGY_SESSION_ID:-} || -n ${ANTIGRAVITY_CLI:-} ]]; then
    printf 'agy'
  elif [[ -n ${CODEX_CI:-} || -n ${CODEX_SANDBOX:-} || -n ${CODEX_THREAD_ID:-} ]]; then
    printf 'codex'
  elif [[ -n ${PI_SESSION:-} || -n ${PI_CODING_AGENT:-} ]]; then
    printf 'pi'
  elif [[ -n ${HERDR_SESSION:-} || -n ${HERDR_AGENT:-} ]]; then
    printf 'herdr'
  fi
}

oma_audit_log_path() {
  if [[ -n ${OMA_USE_AUDIT_LOG:-} ]]; then
    printf '%s' "$OMA_USE_AUDIT_LOG"
  else
    printf '%s/oma-use/audit.jsonl' "${XDG_STATE_HOME:-$HOME/.local/state}"
  fi
}

oma_emit_error() {
  local json="${1:-false}" code="${2:-error}" rc="${3:-1}" msg="${4:-error}"
  if [[ $json == true ]] && command -v jq >/dev/null 2>&1; then
    jq -cn --arg code "$code" --argjson exitCode "$rc" --arg error "$msg" \
      '{ok: false, code: $code, exitCode: $exitCode, error: $error}' >&2
  else
    printf '%s\n' "$msg" >&2
  fi
  exit "$rc"
}

oma_audit_finish() {
  local rc=$?
  [[ $_OMA_AUDIT_ACTIVE == true ]] || return "$rc"
  _OMA_AUDIT_ACTIVE=false

  local end_ms dur_ms ts agent run_id dir line
  end_ms=$(oma_now_ms)
  dur_ms=$(( end_ms - _OMA_AUDIT_START_MS ))
  (( dur_ms < 0 )) && dur_ms=0
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "")
  agent=$(oma_detect_agent)
  run_id="${OMA_USE_RUN_ID:-}"

  dir=$(dirname -- "$_OMA_AUDIT_LOG")
  mkdir -p "$dir" 2>/dev/null || return "$rc"
  if [[ ! -e $_OMA_AUDIT_LOG ]]; then
    (umask 077 && : >"$_OMA_AUDIT_LOG") 2>/dev/null || return "$rc"
  fi

  if command -v jq >/dev/null 2>&1; then
    line=$(jq -cn \
      --arg ts "$ts" \
      --arg tool "$_OMA_AUDIT_TOOL" \
      --arg command "$_OMA_AUDIT_CMD" \
      --arg session "$_OMA_AUDIT_SESSION" \
      --argjson exitCode "$rc" \
      --argjson durationMs "$dur_ms" \
      --argjson pid "$$" \
      --arg agent "$agent" \
      --arg runId "$run_id" \
      '{ts: $ts, tool: $tool, command: $command, session: $session, exitCode: $exitCode, durationMs: $durationMs, pid: $pid}
       + (if $agent != "" then {agent: $agent} else {} end)
       + (if $runId != "" then {runId: $runId} else {} end)' 2>/dev/null || true)
    [[ -n $line ]] && printf '%s\n' "$line" >>"$_OMA_AUDIT_LOG" 2>/dev/null || true
  fi
  return "$rc"
}

oma_audit_init() {
  # Fast-path: zero disk I/O or subshell work when audit logging is not opted in.
  if [[ -z ${OMA_USE_AUDIT_LOG:-} && ${OMA_USE_AUDIT:-0} != "1" ]]; then
    return 0
  fi
  _OMA_AUDIT_TOOL="${1:-oma-use}"
  _OMA_AUDIT_CMD="${2:-unknown}"
  _OMA_AUDIT_SESSION="${3:-live}"
  _OMA_AUDIT_LOG=$(oma_audit_log_path)
  _OMA_AUDIT_START_MS=$(oma_now_ms)
  _OMA_AUDIT_ACTIVE=true
  trap oma_audit_finish EXIT
}
