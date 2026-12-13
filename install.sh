#!/usr/bin/env bash
# Zero-sudo user-space installer for oma-use (Omarchy Linux / Hyprland)
# Usage:
#   ./install.sh [--with-deps] [--no-plugin]
#   curl -fsSL https://raw.githubusercontent.com/0xkaitou/oma-use/main/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/0xkaitou/oma-use/main/install.sh | bash -s -- --with-deps

set -euo pipefail

WITH_DEPS=false
WITH_PLUGIN=true
while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-deps) WITH_DEPS=true; shift ;;
    --no-plugin) WITH_PLUGIN=false; shift ;;
    -h|--help)
      echo "Usage: install.sh [--with-deps] [--no-plugin]" >&2
      echo "  --with-deps  Also install missing optional Omarchy packages (sway, wf-recorder)" >&2
      echo "  --no-plugin  Skip installing the Omarchy top-bar hover-peek plugin" >&2
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

REPO_URL="${OMA_USE_REPO_URL:-https://github.com/0xkaitou/oma-use.git}"
BIN_DIR="${OMA_USE_BIN_DIR:-$HOME/.local/bin}"
LIB_DIR="${OMA_USE_LIB_DIR:-$HOME/.local/lib/oma-use}"
SKILL_DIR="${OMA_USE_SKILL_DIR:-$HOME/.agents/skills/oma-use}"

SRC_DIR=""
TMP_CLONE=""
cleanup() {
  if [[ -n $TMP_CLONE && -d $TMP_CLONE ]]; then
    rm -rf "$TMP_CLONE"
  fi
}
trap cleanup EXIT

if [[ -n ${BASH_SOURCE[0]:-} && -f "$(dirname -- "${BASH_SOURCE[0]}")/bin/oma-use" ]]; then
  SRC_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
else
  command -v git >/dev/null 2>&1 || { echo "oma-use install: git is required" >&2; exit 1; }
  TMP_CLONE=$(mktemp -d)
  git clone --depth 1 "$REPO_URL" "$TMP_CLONE"
  SRC_DIR="$TMP_CLONE"
fi

mkdir -p "$BIN_DIR" "$LIB_DIR" "$SKILL_DIR"

install -m 0755 "$SRC_DIR/bin/oma-use" "$BIN_DIR/oma-use"
install -m 0755 "$SRC_DIR/bin/oma-use-bg" "$BIN_DIR/oma-use-bg"
for f in "$SRC_DIR"/bin/omarchy-hyprland-window-*; do
  install -m 0755 "$f" "$BIN_DIR/$(basename "$f")"
done
install -m 0644 "$SRC_DIR/lib/oma-use-hypr.sh" "$LIB_DIR/oma-use-hypr.sh"
install -m 0644 "$SRC_DIR/lib/oma-use-audit.sh" "$LIB_DIR/oma-use-audit.sh"
install -m 0755 "$SRC_DIR/lib/oma-use-bg-pointer.py" "$LIB_DIR/oma-use-bg-pointer.py"
install -m 0755 "$SRC_DIR/lib/oma-use-a11y.py" "$LIB_DIR/oma-use-a11y.py"
install -m 0755 "$SRC_DIR/lib/oma-use-layout.py" "$LIB_DIR/oma-use-layout.py"
install -m 0755 "$SRC_DIR/lib/oma-use-privacy.py" "$LIB_DIR/oma-use-privacy.py"
install -m 0644 "$SRC_DIR/skill/SKILL.md" "$SKILL_DIR/SKILL.md"

# Wire the agent skill into any installed coding-agent harness skill directories
linked=()
real_skill=$(realpath -m -- "$SKILL_DIR" 2>/dev/null || printf '%s' "$SKILL_DIR")
for harness_skills in \
  "$HOME/.claude/skills" \
  "$HOME/.codex/skills" \
  "$HOME/.gemini/config/skills" \
  "$HOME/.config/opencode/skills"; do
  if [[ -d $harness_skills ]]; then
    target_link="$harness_skills/oma-use"
    real_target=$(realpath -m -- "$target_link" 2>/dev/null || printf '%s' "$target_link")
    [[ $real_target == "$real_skill" ]] && continue
    ln -sfn "$SKILL_DIR" "$target_link"
    linked+=("$target_link")
  fi
done

# Seed status.json so the bar plugin's FileView watches it cleanly from boot (zero polling)
BG_STATE_DIR="${OMA_USE_BG_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/oma-use/bg}"
mkdir -p "$BG_STATE_DIR"
if [[ ! -f "$BG_STATE_DIR/status.json" ]]; then
  printf '{"active":false,"totalWindows":0,"sessions":[],"updatedAt":0}\n' >"$BG_STATE_DIR/status.json"
fi

# Install native Omarchy shell bar plugin (copied, never symlinked — per omarchy plugin validate)
PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/0xkaitou.oma-use"
if [[ $WITH_PLUGIN == true && -d "$SRC_DIR/plugin/0xkaitou.oma-use" ]]; then
  rm -rf "$PLUGIN_DIR"
  mkdir -p "$(dirname "$PLUGIN_DIR")"
  cp -r "$SRC_DIR/plugin/0xkaitou.oma-use" "$PLUGIN_DIR"
  echo "Installed Omarchy bar plugin into $PLUGIN_DIR"
  if command -v omarchy >/dev/null 2>&1 && [[ -n ${WAYLAND_DISPLAY:-} ]]; then
    # A freshly copied plugin is unknown to the running shell until it rescans,
    # and it lands disabled, so `bar put` alone would be a silent no-op.
    if command -v omarchy-shell >/dev/null 2>&1; then
      omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
    fi
    if ! omarchy plugin enable 0xkaitou.oma-use --section right >/dev/null 2>&1; then
      echo "Note: could not enable the bar widget automatically. Enable it with:"
      echo "  omarchy plugin enable 0xkaitou.oma-use --section right"
    fi
  fi
fi

echo "Installed oma-use into $BIN_DIR"
echo "Installed agent skill into $SKILL_DIR"
if (( ${#linked[@]} > 0 )); then
  printf 'Linked skill into: %s\n' "${linked[*]}"
fi

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo ""
    echo "Note: $BIN_DIR is not on your PATH. Add this to ~/.bashrc or ~/.zshrc:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

if [[ $WITH_DEPS == true ]] && command -v omarchy >/dev/null 2>&1; then
  if ! command -v sway >/dev/null 2>&1; then
    echo ""
    echo "Installing sway for oma-use bg..."
    omarchy pkg add sway || true
  fi
  if ! command -v wf-recorder >/dev/null 2>&1; then
    echo ""
    echo "Installing wf-recorder for recording and live peek..."
    omarchy pkg add wf-recorder || true
  fi
fi

if [[ -x "$BIN_DIR/oma-use" ]]; then
  echo ""
  "$BIN_DIR/oma-use" doctor || true
  if ! command -v sway >/dev/null 2>&1; then
    echo ""
    echo "Tip: For the isolated hidden display (oma-use bg), install sway once:"
    echo "  omarchy pkg add sway"
  fi
  if ! command -v wf-recorder >/dev/null 2>&1; then
    echo ""
    echo "Tip: For recording and the live peek window (oma-use record / bg peek / bar Pop Out), install wf-recorder once:"
    echo "  omarchy pkg add wf-recorder"
  fi
fi
