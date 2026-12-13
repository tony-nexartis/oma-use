#!/usr/bin/env bash
# Automated test suite for oma-use (runs cleanly offline & in CI with mocked Wayland/Hyprland tools)

set -euo pipefail

# Isolate mocked CLI tests from caller-level agent live-display guard variables and live display sockets
unset OMA_USE_NO_LIVE_LAUNCH OMA_ALLOW_LIVE_DISPLAY WAYLAND_DISPLAY DISPLAY HYPRLAND_INSTANCE_SIGNATURE OMARCHY_MESH_SOCK
unset OMA_USE_AUDIT OMA_USE_AUDIT_LOG OMA_USE_AGENT OMA_USE_RUN_ID CLAUDECODE CLAUDE_CODE_ENTRYPOINT \
  AGY_SESSION_ID ANTIGRAVITY_CLI CODEX_CI CODEX_SANDBOX CODEX_THREAD_ID PI_SESSION PI_CODING_AGENT HERDR_SESSION HERDR_AGENT

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0
assert_eq() {
  local label="$1" actual="$2" expected="$3"
  if [[ $actual != "$expected" ]]; then
    echo "FAIL [$label]: expected '$expected', got '$actual'" >&2
    exit 1
  fi
  (( ++PASS ))
}
assert_contains() {
  local label="$1" hay="$2" needle="$3"
  if [[ $hay != *"$needle"* ]]; then
    echo "FAIL [$label]: expected output to contain '$needle'" >&2
    echo "Output was: $hay" >&2
    exit 1
  fi
  (( ++PASS ))
}

echo "=== 1. Syntax check (bash -n & py_compile) ==="
bash -n "$REPO_DIR"/bin/oma-use "$REPO_DIR"/bin/oma-use-bg "$REPO_DIR"/bin/omarchy-hyprland-window-* \
  "$REPO_DIR"/lib/oma-use-hypr.sh "$REPO_DIR"/lib/oma-use-audit.sh "$REPO_DIR"/install.sh "$REPO_DIR"/uninstall.sh "$REPO_DIR"/test/run.sh
python3 -c 'import ast, sys; [ast.parse(open(p).read()) for p in sys.argv[1:]]' \
  "$REPO_DIR"/lib/oma-use-bg-pointer.py "$REPO_DIR"/lib/oma-use-privacy.py "$REPO_DIR"/lib/oma-use-a11y.py "$REPO_DIR"/lib/oma-use-layout.py "$REPO_DIR"/test/test_*.py
jq empty "$REPO_DIR"/plugin/0xkaitou.oma-use/*.json "$REPO_DIR"/plugin/0xkaitou.oma-use/i18n/*.json
(( ++PASS ))

echo "=== 2. Build mock Wayland/Hyprland/Omarchy toolchain ==="
MOCK="$TMP/mockbin"
mkdir -p "$MOCK" "$TMP/omarchy/default/hypr/bindings"

cat >"$TMP/omarchy/default/hypr/bindings/tiling.lua" <<'LUA'
o.bind("SUPER + J", "Toggle window split", hl.dsp.layout("togglesplit"))
o.bind("SUPER + SHIFT + LEFT", "Swap window left", hl.dsp.window.swap({ direction = "l" }))
LUA

cat >"$MOCK/hyprctl" <<'MOCK'
#!/bin/bash
LOG="${MOCK_LOG:?}"
MODE="${MOCK_MODE:-lua}"
case "$1" in
  version)
    echo "Hyprland 0.57.2"
    exit 0 ;;
  eval)
    [[ $MODE == "lua" ]] && { echo "ok"; exit 0; } || exit 1 ;;
  monitors)
    echo '[{"name":"HDMI-A-1","width":3440,"height":1440,"scale":1.0,"focused":true,"activeWorkspace":{"id":3}}]'
    exit 0 ;;
  activeworkspace)
    echo '{"id":3,"name":"3","monitor":"HDMI-A-1","windows":3}'
    exit 0 ;;
  workspaces)
    echo '[{"id":1,"name":"1","monitor":"HDMI-A-1","windows":1},{"id":3,"name":"3","monitor":"HDMI-A-1","windows":3}]'
    exit 0 ;;
  activewindow)
    echo '{"address":"0x3333"}'
    exit 0 ;;
  cursorpos)
    echo '{"x":1200,"y":640}'
    exit 0 ;;
  getoption)
    echo '{"str":"dwindle","set":true}'
    exit 0 ;;
  clients)
    if [[ -f ${MOCK_EXTRA_CLIENT:-/nonexistent} ]]; then
      cat <<'JSON'
[
  {"address":"0x1111","workspace":{"id":3,"name":"3"},"monitor":0,"at":[0,0],"size":[800,1400],"class":"brave","title":"Browser","floating":false,"pinned":false,"fullscreen":0,"pid":10},
  {"address":"0x2222","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,0],"size":[800,700],"class":"foot","title":"Term 1","floating":false,"pinned":false,"fullscreen":0,"pid":11},
  {"address":"0x3333","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,700],"size":[800,700],"class":"foot","title":"Term 2","floating":false,"pinned":false,"fullscreen":0,"pid":12},
  {"address":"0x4444","workspace":{"id":3,"name":"3"},"monitor":0,"at":[1600,0],"size":[800,1400],"class":"btop","title":"btop","floating":false,"pinned":false,"fullscreen":0,"pid":13}
]
JSON
    else
      cat <<'JSON'
[
  {"address":"0x1111","workspace":{"id":3,"name":"3"},"monitor":0,"at":[0,0],"size":[800,1400],"class":"brave","title":"Browser","floating":false,"pinned":false,"fullscreen":0,"pid":10},
  {"address":"0x2222","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,0],"size":[800,700],"class":"foot","title":"Term 1","floating":false,"pinned":false,"fullscreen":0,"pid":11},
  {"address":"0x3333","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,700],"size":[800,700],"class":"foot","title":"Term 2","floating":false,"pinned":false,"fullscreen":0,"pid":12}
]
JSON
    fi
    exit 0 ;;
  dispatch)
    shift
    if [[ $MODE == "legacy" && $1 == hl.dsp.* ]]; then
      exit 1
    fi
    printf 'dispatch %s\n' "$*" >>"$LOG"
    if [[ $* == *exec* && -n ${MOCK_EXTRA_CLIENT:-} ]]; then
      touch "$MOCK_EXTRA_CLIENT"
    fi
    echo "ok"
    exit 0 ;;
  --batch)
    payload="$2"
    if [[ $MODE == "legacy" && $payload == *hl.dsp.* ]]; then
      echo "lua not supported"
      exit 0
    fi
    printf 'batch %s\n' "$payload" >>"$LOG"
    n=$(awk -F' ; ' '{print NF}' <<<"$payload")
    for (( i=0; i<n; i++ )); do echo "ok"; done
    exit 0 ;;
esac
exit 1
MOCK

cat >"$MOCK/grim" <<'MOCK'
#!/bin/bash
printf 'grim %s\n' "$*" >>"${MOCK_LOG:?}"
out="${@: -1}"
printf '\x89PNG\r\n\x1a\nMOCKPNG' >"$out"
MOCK

cat >"$MOCK/wtype" <<'MOCK'
#!/bin/bash
printf 'wtype %s\n' "$*" >>"${MOCK_LOG:?}"
MOCK

cat >"$MOCK/wl-copy" <<'MOCK'
#!/bin/bash
cat >"${MOCK_CLIP:?}"
MOCK

cat >"$MOCK/wl-paste" <<'MOCK'
#!/bin/bash
cat "${MOCK_CLIP:?}"
MOCK

cat >"$MOCK/omarchy" <<'MOCK'
#!/bin/bash
if [[ $1 == "commands" && $2 == "--json" ]]; then
  echo '{"commands":[{"route":"omarchy capture screenrecording","summary":"Start or stop screen recording","args":"[--fullscreen]","aliases":["omarchy screenrecord"]},{"route":"omarchy theme set","summary":"Apply a theme","args":"<name>","aliases":[]}]}'
  exit 0
elif [[ $1 == "capture" && $2 == "screenrecording" && $3 == "--status" ]]; then
  exit 1
fi
exit 0
MOCK

chmod +x "$MOCK"/*

export PATH="$MOCK:$REPO_DIR/bin:/usr/bin:/bin"
export OMARCHY_PATH="$TMP/omarchy"
export MOCK_CLIP="$TMP/clip.txt"
export MOCK_EXTRA_CLIENT="$TMP/extra-client.flag"

echo "=== 3. Test Lua mode across all commands ==="
export MOCK_LOG="$TMP/lua.log"
export MOCK_MODE="lua"
: >"$MOCK_LOG"

state_json=$(oma-use state --json)
assert_eq "state.layout" "$(jq -r '.layout' <<<"$state_json")" "dwindle"
assert_eq "state.windows.len" "$(jq '.windows | length' <<<"$state_json")" "3"
assert_eq "state.cursor.x" "$(jq '.cursor.x' <<<"$state_json")" "1200"

ws_json=$(oma-use workspace list --json)
assert_eq "ws.len" "$(jq 'length' <<<"$ws_json")" "2"

oma-use workspace focus next
oma-use window float on 0x2222
oma-use window fullscreen maximize 0x2222
oma-use window close 0x2222
oma-use window split 0x2222
oma-use window move left 0x2222
oma-use window swap down 0x2222
oma-use window resize -100 +50 0x2222
oma-use batch "split 0x1111" "split 0x2222" "swap r 0x2222" "resize 120 0 0x1111"

# Error guard: bad address in batch must emit zero dispatches
before=$(wc -l <"$MOCK_LOG")
if oma-use batch "split 0x1111" "move l 0x9999" 2>/dev/null; then echo "FAIL: bad batch succeeded" >&2; exit 1; fi
if oma-use window split 0x9999 2>/dev/null; then echo "FAIL: bad split succeeded" >&2; exit 1; fi
if oma-use window resize bad 10 2>/dev/null; then echo "FAIL: bad resize succeeded" >&2; exit 1; fi
after=$(wc -l <"$MOCK_LOG")
assert_eq "error-guard-no-dispatch" "$after" "$before"

# Shot (monitor, window, region)
shot_path=$(oma-use shot --window 0x2222 --out "$TMP/win.png")
assert_eq "shot.path" "$shot_path" "$TMP/win.png"
[[ -s "$TMP/win.png" ]] || { echo "FAIL: shot file missing" >&2; exit 1; }
assert_contains "shot.geom" "$(cat "$MOCK_LOG")" "grim -g 800,0 800x700 $TMP/win.png"

# Launch + --wait
rm -f "$MOCK_EXTRA_CLIENT"
launched=$(oma-use launch --wait --timeout 2 --json "btop")
assert_eq "launch.addr" "$(jq -r '.address' <<<"$launched")" "0x4444"
rm -f "$MOCK_EXTRA_CLIENT"

# Key + Type + Cursor + Clip
oma-use key ctrl+r --window 0x1111
oma-use type --window 0x2222 "hello omarchy"
assert_eq "cursor.pos" "$(oma-use cursor pos)" "1200,640"
oma-use cursor move 500 400
oma-use clip set "oma-use-clip"
assert_eq "clip.roundtrip" "$(oma-use clip get)" "oma-use-clip"

# Find (live commands + bindings)
find_json=$(oma-use find screenrecord --json)
assert_eq "find.commands" "$(jq '.commands | length' <<<"$find_json")" "1"
find_bind=$(oma-use find togglesplit --json)
assert_eq "find.bindings" "$(jq '.bindings | length' <<<"$find_bind")" "1"

# Doctor
doc_json=$(oma-use doctor --json)
assert_eq "doctor.lua" "$(jq -r '.hyprlandLua' <<<"$doc_json")" "true"

lua_log=$(cat "$MOCK_LOG")
assert_contains "lua.batch" "$lua_log" 'hl.dsp.layout("togglesplit")'
assert_contains "lua.key.down" "$lua_log" 'hl.dsp.send_key_state({ mods = "CTRL", key = "r", state = "down", window = "address:0x1111" })'
assert_contains "lua.key.up" "$lua_log" 'hl.dsp.send_key_state({ mods = "CTRL", key = "r", state = "up", window = "address:0x1111" })'
assert_contains "lua.wtype" "$lua_log" 'wtype -- hello omarchy'

echo "=== 4. Test Legacy Hyprland fallback mode ==="
export MOCK_LOG="$TMP/legacy.log"
export MOCK_MODE="legacy"
: >"$MOCK_LOG"

oma-use workspace focus 3
oma-use window split 0x2222
oma-use batch "split 0x1111" "move l 0x2222" "resize -50 25 0x1111"
oma-use window float off 0x2222
oma-use cursor move 100 200

leg_log=$(cat "$MOCK_LOG")
assert_contains "legacy.ws" "$leg_log" "dispatch workspace 3"
assert_contains "legacy.batch" "$leg_log" "batch dispatch focuswindow address:0x1111 ; dispatch layoutmsg togglesplit ; dispatch focuswindow address:0x2222 ; dispatch movewindow l ; dispatch focuswindow address:0x1111 ; dispatch resizeactive -50 25 ; dispatch focuswindow address:0x3333"
assert_contains "legacy.float" "$leg_log" "dispatch settiled address:0x2222"
assert_contains "legacy.cursor" "$leg_log" "dispatch movecursor 100 200"

echo "=== 5. Test install.sh & uninstall.sh in isolated HOME ==="
FAKE_HOME="$TMP/home"
FAKE_OMA_BIN="$TMP/fake-omarchy-bin"
FAKE_OMA_LOG="$TMP/fake-omarchy.log"
mkdir -p "$FAKE_HOME/.claude/skills" "$FAKE_HOME/.codex/skills" "$FAKE_OMA_BIN"
cat >"$FAKE_OMA_BIN/omarchy-shell" <<EOF
#!/usr/bin/env bash
printf 'omarchy-shell %s\n' "\$*" >>"$FAKE_OMA_LOG"
EOF
cat >"$FAKE_OMA_BIN/omarchy" <<EOF
#!/usr/bin/env bash
printf 'omarchy %s\n' "\$*" >>"$FAKE_OMA_LOG"
EOF
chmod +x "$FAKE_OMA_BIN/omarchy-shell" "$FAKE_OMA_BIN/omarchy"
HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" XDG_STATE_HOME="$FAKE_HOME/.local/state" \
  WAYLAND_DISPLAY="wayland-mock" PATH="$FAKE_OMA_BIN:$PATH" "$REPO_DIR/install.sh" >/dev/null
[[ -x "$FAKE_HOME/.local/bin/oma-use" ]] || { echo "FAIL: oma-use not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/bin/oma-use-bg" ]] || { echo "FAIL: oma-use-bg not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/bin/omarchy-hyprland-window-batch" ]] || { echo "FAIL: window-batch not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.local/lib/oma-use/oma-use-hypr.sh" ]] || { echo "FAIL: lib not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.local/lib/oma-use/oma-use-audit.sh" ]] || { echo "FAIL: audit lib not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-bg-pointer.py" ]] || { echo "FAIL: bg pointer helper not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-a11y.py" ]] || { echo "FAIL: a11y helper not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-layout.py" ]] || { echo "FAIL: layout helper not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-privacy.py" ]] || { echo "FAIL: privacy helper not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.agents/skills/oma-use/SKILL.md" ]] || { echo "FAIL: skill not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.config/omarchy/plugins/0xkaitou.oma-use/manifest.json" ]] || { echo "FAIL: bar plugin not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.config/omarchy/plugins/0xkaitou.oma-use/BarWidget.qml" ]] || { echo "FAIL: bar plugin QML missing" >&2; exit 1; }
[[ -r "$FAKE_HOME/.local/state/oma-use/bg/status.json" ]] || { echo "FAIL: status.json seed missing" >&2; exit 1; }
[[ -L "$FAKE_HOME/.claude/skills/oma-use" ]] || { echo "FAIL: claude skill link missing" >&2; exit 1; }
[[ -L "$FAKE_HOME/.codex/skills/oma-use" ]] || { echo "FAIL: codex skill link missing" >&2; exit 1; }
oma_inst_log=$(cat "$FAKE_OMA_LOG")
assert_contains "install.plugin.rescan" "$oma_inst_log" "omarchy-shell shell rescanPlugins"
assert_contains "install.plugin.enable" "$oma_inst_log" "omarchy plugin enable 0xkaitou.oma-use --section right"
HOME="$FAKE_HOME" "$FAKE_HOME/.local/bin/oma-use" version | grep -q '^oma-use '
(( ++PASS ))

# Test self-symlink guard when OMA_USE_SKILL_DIR already points into a harness skills dir
SELF_HOME="$TMP/self-home"
mkdir -p "$SELF_HOME/.claude/skills"
HOME="$SELF_HOME" XDG_CONFIG_HOME="$SELF_HOME/.config" XDG_STATE_HOME="$SELF_HOME/.local/state" \
  OMA_USE_SKILL_DIR="$SELF_HOME/.claude/skills/oma-use" "$REPO_DIR/install.sh" --no-plugin >/dev/null
[[ -d "$SELF_HOME/.claude/skills/oma-use" && ! -L "$SELF_HOME/.claude/skills/oma-use" && -r "$SELF_HOME/.claude/skills/oma-use/SKILL.md" ]] || {
  echo "FAIL: self-symlink guard failed" >&2; exit 1;
}
(( ++PASS ))

: >"$FAKE_OMA_LOG"
HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" XDG_STATE_HOME="$FAKE_HOME/.local/state" \
  WAYLAND_DISPLAY="wayland-mock" PATH="$FAKE_OMA_BIN:$PATH" "$REPO_DIR/uninstall.sh" >/dev/null
[[ ! -e "$FAKE_HOME/.local/bin/oma-use" ]] || { echo "FAIL: oma-use not removed" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.claude/skills/oma-use" ]] || { echo "FAIL: claude skill link not removed" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.config/omarchy/plugins/0xkaitou.oma-use" ]] || { echo "FAIL: bar plugin not removed" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.local/state/oma-use" ]] || { echo "FAIL: state dir not removed" >&2; exit 1; }
oma_uninst_log=$(cat "$FAKE_OMA_LOG")
assert_contains "uninstall.plugin.disable" "$oma_uninst_log" "omarchy plugin disable 0xkaitou.oma-use"
assert_contains "uninstall.plugin.remove" "$oma_uninst_log" "omarchy bar remove 0xkaitou.oma-use"
assert_contains "uninstall.plugin.rescan" "$oma_uninst_log" "omarchy-shell shell rescanPlugins"
(( ++PASS ))

echo "=== 6. Test v0.2 a11y ref resolution & annotation helpers ==="
python3 -m py_compile "$REPO_DIR/lib/oma-use-a11y.py"
REFS_SAMPLE="$TMP/refs.json"
cat >"$REFS_SAMPLE" <<'JSON'
[
  {"ref": 1, "role": "link", "raw_role": "link", "name": "Manual", "cx": 200, "cy": 40, "box": [160, 24, 80, 32], "app": "Chromium"},
  {"ref": 2, "role": "button", "raw_role": "push button", "name": "Get Omarchy", "cx": 640, "cy": 500, "box": [540, 480, 200, 40], "app": "Chromium"}
]
JSON
res_ref=$(python3 "$REPO_DIR/lib/oma-use-a11y.py" resolve --refs-file "$REFS_SAMPLE" --ref 2)
assert_eq "a11y.resolve.ref" "$(jq -r '.name' <<<"$res_ref")" "Get Omarchy"
assert_eq "a11y.resolve.cx" "$(jq -r '.cx' <<<"$res_ref")" "640"
if python3 -c "import PIL" 2>/dev/null; then
  python3 -c "from PIL import Image; Image.new('RGB', (800, 600), (15, 20, 30)).save('$TMP/base.png')"
  python3 "$REPO_DIR/lib/oma-use-a11y.py" annotate --in "$TMP/base.png" --out "$TMP/ann.png" --grid 200 --refs-file "$REFS_SAMPLE" --backend pil
  [[ -s "$TMP/ann.png" ]] || { echo "FAIL: annotated png (pil) missing" >&2; exit 1; }
  (( ++PASS ))
  if command -v magick >/dev/null 2>&1; then
    python3 "$REPO_DIR/lib/oma-use-a11y.py" annotate --in "$TMP/base.png" --out "$TMP/ann-magick.png" --grid 200 --refs-file "$REFS_SAMPLE" --backend magick
    [[ -s "$TMP/ann-magick.png" ]] || { echo "FAIL: annotated png (magick) missing" >&2; exit 1; }
    (( ++PASS ))
  fi
fi

echo "=== 7. Test oma-use layout save/restore/auto & shutdown-storm guard ==="
python3 -m py_compile "$REPO_DIR/lib/oma-use-layout.py"
python3 -m unittest discover -s "$REPO_DIR/test" -p "test_*.py" -v
(( ++PASS ))

echo "=== 8. Test live-launch guard & bg browser SingletonSocket wrapper ==="
set +e
guard_err=$(OMA_USE_NO_LIVE_LAUNCH=1 "$REPO_DIR/bin/oma-use" launch --url https://example.com 2>&1)
guard_rc=$?
peek_err=$(OMA_USE_NO_LIVE_LAUNCH=1 "$REPO_DIR/bin/oma-use-bg" peek start 2>&1)
peek_rc=$?
set -e
assert_eq "launch.blocked.rc" "$guard_rc" "126"
grep -q "oma-use bg" <<<"$guard_err" || { echo "FAIL: expected oma-use bg hint in guard_err: $guard_err" >&2; exit 1; }
(( ++PASS ))
assert_eq "peek.blocked.rc" "$peek_rc" "126"
grep -q "OMA_USE_NO_LIVE_LAUNCH=1" <<<"$peek_err" || { echo "FAIL: expected guard hint in peek_err: $peek_err" >&2; exit 1; }
(( ++PASS ))

BG_WRAP_DIR="$TMP/bg-wrap"
mkdir -p "$BG_WRAP_DIR/real" "$BG_WRAP_DIR/state/bin"
cat >"$BG_WRAP_DIR/real/chromium" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@"
EOF
cat >"$BG_WRAP_DIR/real/brave" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@"
EOF
cat >"$BG_WRAP_DIR/real/firefox" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@"
EOF
chmod +x "$BG_WRAP_DIR/real/chromium" "$BG_WRAP_DIR/real/brave" "$BG_WRAP_DIR/real/firefox"
(
  export BG_STATE_DIR="$BG_WRAP_DIR/state"
  # shellcheck disable=SC1090
  source <(awk '/^bg_ensure_browser_shims\(\)/{f=1} f && /^cmd_run\(\)/{exit} f{print}' "$REPO_DIR/bin/oma-use-bg")
  bg_ensure_browser_shims
)
wrap_out1=$(HOME="$TMP/fakehome" OMA_USE_BG_STATE_DIR="$BG_WRAP_DIR/state" OMA_USE_BG_CHROME_PROFILE="$BG_WRAP_DIR/state/chromium-profile" \
  PATH="$BG_WRAP_DIR/state/bin:$BG_WRAP_DIR/real:$PATH" brave https://example.com)
grep -q -- "--user-data-dir=$BG_WRAP_DIR/state/chromium-profile" <<<"$wrap_out1" || { echo "FAIL: wrapper did not inject isolated profile: $wrap_out1" >&2; exit 1; }
grep -q -- "--force-renderer-accessibility" <<<"$wrap_out1" || { echo "FAIL: wrapper did not inject a11y flag: $wrap_out1" >&2; exit 1; }
wrap_out2=$(HOME="$TMP/fakehome" OMA_USE_BG_STATE_DIR="$BG_WRAP_DIR/state" OMA_USE_BG_CHROME_PROFILE="$BG_WRAP_DIR/state/chromium-profile" \
  PATH="$BG_WRAP_DIR/state/bin:$BG_WRAP_DIR/real:$PATH" brave "--user-data-dir=$TMP/fakehome/.config/BraveSoftware/Brave-Browser" https://example.com)
grep -q -- "--user-data-dir=$BG_WRAP_DIR/state/chromium-profile" <<<"$wrap_out2" || { echo "FAIL: wrapper did not rewrite live profile: $wrap_out2" >&2; exit 1; }
if grep -q "BraveSoftware" <<<"$wrap_out2"; then echo "FAIL: live profile leaked: $wrap_out2" >&2; exit 1; fi
wrap_ff=$(HOME="$TMP/fakehome" OMA_USE_BG_STATE_DIR="$BG_WRAP_DIR/state" \
  PATH="$BG_WRAP_DIR/state/bin:$BG_WRAP_DIR/real:$PATH" firefox --profile "$TMP/fakehome/.mozilla/firefox/default" https://example.com)
grep -q -- "--no-remote" <<<"$wrap_ff" || { echo "FAIL: firefox wrapper missing --no-remote: $wrap_ff" >&2; exit 1; }
grep -q -- "$BG_WRAP_DIR/state/firefox-profile" <<<"$wrap_ff" || { echo "FAIL: firefox wrapper did not rewrite live profile: $wrap_ff" >&2; exit 1; }
if grep -q ".mozilla/firefox" <<<"$wrap_ff"; then echo "FAIL: live firefox profile leaked: $wrap_ff" >&2; exit 1; fi
wrap_olb=$(HOME="$TMP/fakehome" OMA_USE_BG_STATE_DIR="$BG_WRAP_DIR/state" OMA_USE_BG_CHROME_PROFILE="$BG_WRAP_DIR/state/chromium-profile" \
  PATH="$BG_WRAP_DIR/state/bin:$BG_WRAP_DIR/real:/usr/bin:/bin" omarchy-launch-browser https://example.com)
grep -q -- "--user-data-dir=$BG_WRAP_DIR/state/chromium-profile" <<<"$wrap_olb" || { echo "FAIL: omarchy-launch-browser shim did not route to isolated bg browser: $wrap_olb" >&2; exit 1; }
set +e
PATH="$BG_WRAP_DIR/state/bin:$BG_WRAP_DIR/real:/usr/bin:/bin" omarchy-cmd-browser-handoff brave https://example.com
handoff_rc=$?
set -e
assert_eq "bg.handoff.disabled" "$handoff_rc" "1"
(( ++PASS ))

echo "=== 9. Test natural screen/window/workspace seeing (oma-use shot) ==="
SHOT_MOCK="$TMP/shot-mock"
SHOT_LOG="$TMP/shot-mock.log"
mkdir -p "$SHOT_MOCK"
cat >"$SHOT_MOCK/hyprctl" <<'MOCK'
#!/bin/bash
LOG="${SHOT_LOG:?}"
case "$1" in
  eval) echo "ok"; exit 0 ;;
  monitors)
    cat <<'JSON'
[
  {"name":"HDMI-A-1","x":3440,"y":0,"width":3440,"height":1440,"scale":1.0,"focused":true,"activeWorkspace":{"id":3,"name":"3"}},
  {"name":"HDMI-A-2","x":0,"y":0,"width":3440,"height":1440,"scale":1.0,"focused":false,"activeWorkspace":{"id":11,"name":"11"}}
]
JSON
    exit 0 ;;
  activeworkspace)
    echo '{"id":3,"name":"3","monitor":"HDMI-A-1","windows":3}'
    exit 0 ;;
  workspaces)
    cat <<'JSON'
[
  {"id":3,"name":"3","monitor":"HDMI-A-1","windows":3},
  {"id":11,"name":"11","monitor":"HDMI-A-2","windows":1},
  {"id":12,"name":"12","monitor":"HDMI-A-2","windows":2}
]
JSON
    exit 0 ;;
  activewindow)
    echo '{"address":"0x3333"}'
    exit 0 ;;
  clients)
    cat <<'JSON'
[
  {"address":"0x1111","workspace":{"id":3,"name":"3"},"monitor":0,"at":[3440,0],"size":[900,1400],"class":"brave-browser","initialClass":"brave-browser","title":"Home / X - Brave","initialTitle":"Brave","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":2,"stableId":"stab-1111","pid":10},
  {"address":"0x2222","workspace":{"id":3,"name":"3"},"monitor":0,"at":[4340,0],"size":[800,700],"class":"firefox","initialClass":"firefox","title":"Firefox Docs","initialTitle":"Firefox","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":1,"stableId":"stab-2222","pid":11},
  {"address":"0x3333","workspace":{"id":3,"name":"3"},"monitor":0,"at":[4340,700],"size":[800,700],"class":"foot","initialClass":"foot","title":"term-main","initialTitle":"foot","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":0,"stableId":"stab-3333","pid":12},
  {"address":"0x4444","workspace":{"id":11,"name":"11"},"monitor":1,"at":[0,0],"size":[1720,1440],"class":"foot","initialClass":"foot","title":"term-side","initialTitle":"foot","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":3,"stableId":"stab-4444","pid":13},
  {"address":"0x5555","workspace":{"id":12,"name":"12"},"monitor":1,"at":[0,0],"size":[1720,1440],"class":"discord","initialClass":"discord","title":"Discord Chat","initialTitle":"Discord","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":4,"stableId":"stab-5555","pid":14},
  {"address":"0x6666","workspace":{"id":12,"name":"12"},"monitor":1,"at":[1720,0],"size":[1720,1440],"class":"obsidian","initialClass":"obsidian","title":"Notes Vault","initialTitle":"Obsidian","floating":false,"pinned":false,"fullscreen":0,"mapped":true,"hidden":false,"focusHistoryID":5,"stableId":"stab-6666","pid":15}
]
JSON
    exit 0 ;;
  dispatch)
    shift
    printf 'dispatch %s\n' "$*" >>"$LOG"
    echo "ok"
    exit 0 ;;
esac
exit 1
MOCK

cat >"$SHOT_MOCK/grim" <<'MOCK'
#!/bin/bash
if [[ ${1:-} == "-h" ]]; then
  if [[ ${MOCK_GRIM_TOPLEVEL:-1} == "1" ]]; then
    echo "  -T <identifier> Set the identifier of a foreign toplevel handle to capture."
  else
    echo "  -g <geometry> Set the region to capture."
  fi
  exit 0
fi
printf 'grim %s\n' "$*" >>"${SHOT_LOG:?}"
out="${@: -1}"
if [[ ${1:-} == "-T" && ${MOCK_GRIM_TOPLEVEL_FAIL:-0} == "1" ]]; then
  exit 1
fi
python3 - "$out" <<'PY'
import struct, sys, zlib
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
ihdr = struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)
raw = b"".join(b"\x00" + b"\x14\x78\x5a" * 2 for _ in range(2))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
with open(sys.argv[1], "wb") as f:
    f.write(png)
PY
MOCK
chmod +x "$SHOT_MOCK/hyprctl" "$SHOT_MOCK/grim"

# 9a. --window raw hex (visible) -> grim -g directly, zero workspace switch
: >"$SHOT_LOG"
s_hex=$(SHOT_LOG="$SHOT_LOG" PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window 0x1111 --out "$TMP/s-hex.png" --json)
assert_eq "shot.hex.target" "$(jq -r '.target' <<<"$s_hex")" "window:0x1111"
assert_eq "shot.hex.mode" "$(jq -r '.mode' <<<"$s_hex")" "window-visible"
assert_contains "shot.hex.grim" "$(cat "$SHOT_LOG")" "grim -g 3440,0 900x1400"

# 9b. --window "X" word-boundary beats "Firefox" substring!
: >"$SHOT_LOG"
s_x=$(SHOT_LOG="$SHOT_LOG" PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window X --out "$TMP/s-x.png" --json)
assert_eq "shot.query.x" "$(jq -r '.target' <<<"$s_x")" "window:0x1111"
assert_eq "shot.query.x.mode" "$(jq -r '.mode' <<<"$s_x")" "window-visible"

# 9c. --match ambiguous "foot" prefers most recently focused visible window (0x3333) & lists other matches on stderr
: >"$SHOT_LOG"
s_amb_err="$TMP/s-amb.err"
s_amb=$(SHOT_LOG="$SHOT_LOG" PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --match foot --out "$TMP/s-foot.png" --json 2>"$s_amb_err")
assert_eq "shot.amb.target" "$(jq -r '.target' <<<"$s_amb")" "window:0x3333"
assert_eq "shot.amb.matches" "$(jq -r '.matches' <<<"$s_amb")" "2"
assert_contains "shot.amb.stderr" "$(cat "$s_amb_err")" "0x4444"

# 9d. Missing window match exits 1 and lists available windows
set +e
s_miss=$(SHOT_LOG="$SHOT_LOG" PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window "NonExistentApp99" --out "$TMP/s-miss.png" 2>&1)
s_miss_rc=$?
set -e
assert_eq "shot.miss.rc" "$s_miss_rc" "1"
assert_contains "shot.miss.msg" "$s_miss" "no window matching 'NonExistentApp99'"

# 9e. Hidden window with grim -T -> captures offscreen via grim -T with ZERO workspace switch
: >"$SHOT_LOG"
s_off=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=1 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window Discord --out "$TMP/s-off.png" --json)
assert_eq "shot.hidden.offscreen.target" "$(jq -r '.target' <<<"$s_off")" "window:0x5555"
assert_eq "shot.hidden.offscreen.mode" "$(jq -r '.mode' <<<"$s_off")" "window-offscreen"
assert_contains "shot.hidden.offscreen.grim" "$(cat "$SHOT_LOG")" "grim -T stab-5555"
if grep -q "dispatch " "$SHOT_LOG"; then echo "FAIL: offscreen shot switched workspace!" >&2; exit 1; fi
(( ++PASS ))

# 9f. Hidden window WITHOUT offscreen frame & WITHOUT --peek -> refuses safely (NEVER grims wrong pixels!)
: >"$SHOT_LOG"
set +e
s_refuse=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=0 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window Discord --out "$TMP/s-refuse.png" 2>&1)
s_refuse_rc=$?
set -e
assert_eq "shot.hidden.refuse.rc" "$s_refuse_rc" "1"
assert_contains "shot.hidden.refuse.msg" "$s_refuse" "hidden workspace 12"
assert_contains "shot.hidden.refuse.hint" "$s_refuse" "--peek"
if grep -q "grim -g" "$SHOT_LOG"; then echo "FAIL: shot grim'd wrong coordinates for hidden window!" >&2; exit 1; fi
(( ++PASS ))

# 9g. Hidden window with --peek blocked under OMA_USE_NO_LIVE_LAUNCH=1 (rc=126)
set +e
s_peek_blk=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=0 OMA_USE_NO_LIVE_LAUNCH=1 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window Discord --peek --out "$TMP/s-pblk.png" 2>&1)
s_peek_blk_rc=$?
set -e
assert_eq "shot.peek.guard.rc" "$s_peek_blk_rc" "126"
assert_contains "shot.peek.guard.msg" "$s_peek_blk" "OMA_USE_NO_LIVE_LAUNCH=1"

# 9h. Hidden window with --peek switches to ws 12, captures, and restores ws 3 + focus 0x3333
: >"$SHOT_LOG"
s_peek=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=0 OMA_USE_PEEK_DELAY=0 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --window Discord --peek --out "$TMP/s-peek.png" --json)
assert_eq "shot.peek.mode" "$(jq -r '.mode' <<<"$s_peek")" "window-peek"
peek_log=$(cat "$SHOT_LOG")
assert_contains "shot.peek.goto" "$peek_log" "dispatch hl.dsp.workspace.goto(12)"
assert_contains "shot.peek.grim" "$peek_log" "grim -g 0,0 1720x1440"
assert_contains "shot.peek.restore.ws" "$peek_log" "dispatch hl.dsp.workspace.goto(3)"
assert_contains "shot.peek.restore.focus" "$peek_log" "dispatch hl.dsp.focus({ window = \"address:0x3333\" })"

# 9i. --workspace 11 (visible on secondary monitor HDMI-A-2) -> grim -o HDMI-A-2 with ZERO workspace switch
: >"$SHOT_LOG"
s_ws_vis=$(SHOT_LOG="$SHOT_LOG" PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --workspace 11 --out "$TMP/s-ws11.png" --json)
assert_eq "shot.ws.vis.mode" "$(jq -r '.mode' <<<"$s_ws_vis")" "workspace-visible"
assert_eq "shot.ws.vis.mon" "$(jq -r '.monitor' <<<"$s_ws_vis")" "HDMI-A-2"
assert_contains "shot.ws.vis.grim" "$(cat "$SHOT_LOG")" "grim -o HDMI-A-2"
if grep -q "dispatch " "$SHOT_LOG"; then echo "FAIL: visible workspace shot switched workspace!" >&2; exit 1; fi
(( ++PASS ))

# 9j. --workspace 12 (hidden on HDMI-A-2) with grim -T -> offscreen composite with ZERO workspace switch
if python3 -c "import PIL" 2>/dev/null || command -v magick >/dev/null 2>&1; then
  : >"$SHOT_LOG"
  s_ws_off=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=1 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --workspace 12 --out "$TMP/s-ws12-off.png" --json)
  assert_eq "shot.ws.off.mode" "$(jq -r '.mode' <<<"$s_ws_off")" "workspace-offscreen"
  assert_contains "shot.ws.off.grim1" "$(cat "$SHOT_LOG")" "grim -T stab-5555"
  assert_contains "shot.ws.off.grim2" "$(cat "$SHOT_LOG")" "grim -T stab-6666"
  if grep -q "dispatch " "$SHOT_LOG"; then echo "FAIL: offscreen workspace shot switched workspace!" >&2; exit 1; fi
  (( ++PASS ))
fi

# 9k. --workspace 12 (hidden) without grim -T -> refuses safely; with --peek -> switches, captures HDMI-A-2, restores ws 11 + focus 0x3333
: >"$SHOT_LOG"
set +e
s_ws_ref=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=0 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --workspace 12 --out "$TMP/s-ws12-ref.png" 2>&1)
s_ws_ref_rc=$?
set -e
assert_eq "shot.ws.refuse.rc" "$s_ws_ref_rc" "1"
assert_contains "shot.ws.refuse.msg" "$s_ws_ref" "workspace 12 is hidden"

: >"$SHOT_LOG"
s_ws_pk=$(SHOT_LOG="$SHOT_LOG" MOCK_GRIM_TOPLEVEL=0 OMA_USE_PEEK_DELAY=0 PATH="$SHOT_MOCK:$REPO_DIR/bin:$PATH" oma-use shot --workspace 12 --peek --out "$TMP/s-ws12-pk.png" --json)
assert_eq "shot.ws.peek.mode" "$(jq -r '.mode' <<<"$s_ws_pk")" "workspace-peek"
ws_pk_log=$(cat "$SHOT_LOG")
assert_contains "shot.ws.peek.goto" "$ws_pk_log" "dispatch hl.dsp.workspace.goto(12)"
assert_contains "shot.ws.peek.grim" "$ws_pk_log" "grim -o HDMI-A-2"
assert_contains "shot.ws.peek.restore.ws" "$ws_pk_log" "dispatch hl.dsp.workspace.goto(11)"
assert_contains "shot.ws.peek.restore.focus" "$ws_pk_log" "dispatch hl.dsp.focus({ window = \"address:0x3333\" })"

echo "=== 10. Test oma-use bg eval env without XDG_RUNTIME_DIR double-nesting ==="
BG_ENV_TEST="$TMP/bg-env-test"
BG_ENV_MOCK="$BG_ENV_TEST/mock"
BG_ENV_LOG="$BG_ENV_TEST/calls.log"
BG_HOST_RT="$BG_ENV_TEST/run-user"
BG_STATE_BASE="$BG_ENV_TEST/state"
BG_SESS_RT="$BG_HOST_RT/oma-use-bg-tear"
BG_SESS_STATE="$BG_STATE_BASE/sessions/tear"
mkdir -p "$BG_ENV_MOCK" "$BG_SESS_RT" "$BG_SESS_STATE"

# Create a real UNIX socket so [[ -S $BG_SWAYSOCK ]] passes
python3 - "$BG_SESS_RT/sway-ipc.sock" <<'PY'
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(sys.argv[1])
s.close()
PY

cat >"$BG_SESS_STATE/env" <<EOF
BG_RT_DIR='$BG_SESS_RT'
BG_WAYLAND_DISPLAY='wayland-bg-1'
BG_SWAYSOCK='$BG_SESS_RT/sway-ipc.sock'
BG_DISPLAY=':99'
BG_DBUS_ADDRESS='unix:path=$BG_SESS_RT/dbus.sock'
BG_ATSPI_ADDRESS='unix:path=$BG_SESS_RT/atspi.sock'
BG_RENDERER='gles2'
EOF

cat >"$BG_ENV_MOCK/swaymsg" <<'MOCK'
#!/bin/bash
if [[ $* == *get_outputs* ]]; then
  echo '[{"name":"HEADLESS-1","current_mode":{"width":1280,"height":720}}]'
  exit 0
fi
if [[ $* == *get_tree* ]]; then
  echo '{"type":"root","nodes":[]}'
  exit 0
fi
echo '[{"success":true}]'
MOCK
cat >"$BG_ENV_MOCK/systemctl" <<'MOCK'
#!/bin/bash
printf 'systemctl xdg=%s dbus=%s args=%s\n' "${XDG_RUNTIME_DIR:-}" "${DBUS_SESSION_BUS_ADDRESS:-}" "$*" >>"${BG_ENV_LOG:?}"
exit 1
MOCK
cat >"$BG_ENV_MOCK/grim" <<'MOCK'
#!/bin/bash
printf 'grim xdg=%s args=%s\n' "${XDG_RUNTIME_DIR:-}" "$*" >>"${BG_ENV_LOG:?}"
out="${@: -1}"
printf '\x89PNG\r\n\x1a\nMOCKPNG' >"$out"
MOCK
cat >"$BG_ENV_MOCK/wtype" <<'MOCK'
#!/bin/bash
printf 'wtype xdg=%s args=%s\n' "${XDG_RUNTIME_DIR:-}" "$*" >>"${BG_ENV_LOG:?}"
MOCK
chmod +x "$BG_ENV_MOCK/swaymsg" "$BG_ENV_MOCK/systemctl" "$BG_ENV_MOCK/grim" "$BG_ENV_MOCK/wtype"

# Run inside an isolated fresh shell: eval env, then run status, shot, key, stop in the SAME shell!
env \
  -u OMA_USE_BG_BASE_RUNTIME_DIR \
  -u OMA_USE_BG_HOST_DBUS \
  -u OMA_USE_BG_SESSION \
  -u OMA_USE_BG_RT_DIR \
  PATH="$BG_ENV_MOCK:$REPO_DIR/bin:$PATH" \
  BG_ENV_LOG="$BG_ENV_LOG" \
  XDG_RUNTIME_DIR="$BG_HOST_RT" \
  XDG_STATE_HOME="$BG_ENV_TEST/xdg-state" \
  OMA_USE_BG_STATE_DIR="$BG_STATE_BASE" \
  DBUS_SESSION_BUS_ADDRESS="unix:path=$BG_HOST_RT/host-bus" \
  bash -s "$BG_SESS_RT" "$BG_HOST_RT" "$BG_ENV_TEST" "$BG_SESS_STATE" <<'SUBTEST'
set -euo pipefail
bg_sess_rt=$1
bg_host_rt=$2
bg_env_test=$3
bg_sess_state=$4

env_out=$(oma-use bg --session tear env)
eval "$env_out"

[[ "$XDG_RUNTIME_DIR" == "$bg_sess_rt" ]] || { echo "FAIL: XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR" >&2; exit 1; }
[[ "$OMA_USE_BG_BASE_RUNTIME_DIR" == "$bg_host_rt" ]] || { echo "FAIL: OMA_USE_BG_BASE_RUNTIME_DIR=$OMA_USE_BG_BASE_RUNTIME_DIR" >&2; exit 1; }

# Subsequent commands in the SAME shell after eval env must work without double-nesting
st_out=$(oma-use bg --session tear status)
grep -q "^UP  1280x720" <<<"$st_out" || { echo "FAIL: post-eval status failed: $st_out" >&2; exit 1; }
oma-use bg --session tear shot --out "$bg_env_test/shot.png" >/dev/null
oma-use bg --session tear key Return >/dev/null

# Also test without OMA_USE_BG_BASE_RUNTIME_DIR AND with nested OMA_USE_BG_STATE_DIR (regex strip fallback!)
st_fallback=$(env -u OMA_USE_BG_BASE_RUNTIME_DIR OMA_USE_BG_STATE_DIR="$bg_sess_state" oma-use bg --session tear status)
grep -q "^UP  1280x720" <<<"$st_fallback" || { echo "FAIL: fallback strip status failed: $st_fallback" >&2; exit 1; }

oma-use bg --session tear stop >/dev/null
SUBTEST
bg_env_log_txt=$(cat "$BG_ENV_LOG")
assert_contains "bg.eval.grim" "$bg_env_log_txt" "grim xdg=$BG_SESS_RT"
assert_contains "bg.eval.wtype" "$bg_env_log_txt" "wtype xdg=$BG_SESS_RT"
assert_contains "bg.eval.systemctl.host" "$bg_env_log_txt" "systemctl xdg=$BG_HOST_RT dbus=unix:path=$BG_HOST_RT/host-bus"
if grep -q "oma-use-bg-tear/oma-use-bg" "$BG_ENV_LOG"; then
  echo "FAIL: double-nested XDG_RUNTIME_DIR appeared in log!" >&2
  exit 1
fi
(( ++PASS ))

# 20. Xwayland force + fail-closed DISPLAY isolation in oma-use-bg + OMA_HOST_WAYLAND_DISPLAY for read-only shot
echo "--- Test: oma-use bg xwayland force + fail-closed DISPLAY + shot host fallback ---"
if ! grep -q '^xwayland force$' "$REPO_DIR/bin/oma-use-bg"; then
  echo "FAIL: bin/oma-use-bg must configure 'xwayland force' (not lazy 'xwayland enable')" >&2
  exit 1
fi
(( ++PASS ))

BG_X11_TEST="$TMP/bg-x11-test"
BG_X11_MOCK="$BG_X11_TEST/mock"
BG_X11_HOST_RT="$BG_X11_TEST/run"
BG_X11_STATE_BASE="$BG_X11_TEST/state"
BG_X11_EMPTY_RT="$BG_X11_HOST_RT/oma-use-bg-nox11"
BG_X11_EMPTY_STATE="$BG_X11_STATE_BASE/sessions/nox11"
BG_X11_OK_RT="$BG_X11_HOST_RT/oma-use-bg-withx11"
BG_X11_OK_STATE="$BG_X11_STATE_BASE/sessions/withx11"
BG_X11_LOG="$BG_X11_TEST/calls.log"
mkdir -p "$BG_X11_MOCK" "$BG_X11_EMPTY_RT" "$BG_X11_EMPTY_STATE" "$BG_X11_OK_RT" "$BG_X11_OK_STATE"

python3 - "$BG_X11_EMPTY_RT/sway-ipc.sock" "$BG_X11_OK_RT/sway-ipc.sock" <<'PY'
import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind(p)
    s.close()
PY

cat >"$BG_X11_EMPTY_STATE/env" <<EOF
BG_RT_DIR='$BG_X11_EMPTY_RT'
BG_WAYLAND_DISPLAY='wayland-bg-empty'
BG_SWAYSOCK='$BG_X11_EMPTY_RT/sway-ipc.sock'
BG_DISPLAY=''
BG_DBUS_ADDRESS='unix:path=$BG_X11_EMPTY_RT/dbus.sock'
BG_ATSPI_ADDRESS=''
BG_RENDERER='gles2'
EOF

cat >"$BG_X11_OK_STATE/env" <<EOF
BG_RT_DIR='$BG_X11_OK_RT'
BG_WAYLAND_DISPLAY='wayland-bg-ok'
BG_SWAYSOCK='$BG_X11_OK_RT/sway-ipc.sock'
BG_DISPLAY=':42'
BG_DBUS_ADDRESS='unix:path=$BG_X11_OK_RT/dbus.sock'
BG_ATSPI_ADDRESS=''
BG_RENDERER='gles2'
EOF

cat >"$BG_X11_MOCK/swaymsg" <<'MOCK'
#!/bin/bash
if [[ $* == *get_outputs* ]]; then echo '[{"name":"HEADLESS-1","current_mode":{"width":1280,"height":720}}]'; exit 0; fi
if [[ $* == *get_tree* ]]; then echo '{"type":"root","nodes":[]}'; exit 0; fi
echo '[{"success":true}]'
MOCK
cat >"$BG_X11_MOCK/systemd-run" <<'MOCK'
#!/bin/bash
printf 'systemd-run %s\n' "$*" >>"${BG_X11_LOG:?}"
exit 0
MOCK
cat >"$BG_X11_MOCK/systemctl" <<'MOCK'
#!/bin/bash
if [[ $* == *MainPID* ]]; then echo 99999; exit 0; fi
exit 1
MOCK
cat >"$BG_X11_MOCK/grim" <<'MOCK'
#!/bin/bash
printf 'grim WAYLAND_DISPLAY=%s args=%s\n' "${WAYLAND_DISPLAY:-UNSET}" "$*" >>"${BG_X11_LOG:?}"
out="${@: -1}"
printf '\x89PNG\r\n\x1a\nMOCKPNG' >"$out"
MOCK
cat >"$BG_X11_MOCK/hyprctl" <<'MOCK'
#!/bin/bash
if [[ $* == *monitors* ]]; then
  echo '[{"name":"DP-1","x":0,"y":0,"width":1920,"height":1080,"focused":true,"activeWorkspace":{"id":1,"name":"1"}}]'
  exit 0
fi
echo '[]'
MOCK
chmod +x "$BG_X11_MOCK/swaymsg" "$BG_X11_MOCK/systemd-run" "$BG_X11_MOCK/systemctl" "$BG_X11_MOCK/grim" "$BG_X11_MOCK/hyprctl"

# (a) Fail-closed when BG_DISPLAY is empty: cmd_env unsets DISPLAY, cmd_run passes UnsetEnvironment=DISPLAY
x11_empty_env=$(PATH="$BG_X11_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_X11_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_X11_STATE_BASE" \
  DISPLAY=":1" oma-use bg --session nox11 env)
assert_contains "bg.x11.empty.env.unset" "$x11_empty_env" "unset DISPLAY"
if grep -q "export DISPLAY=" <<<"$x11_empty_env"; then
  echo "FAIL: cmd_env must not export DISPLAY when BG_DISPLAY is empty" >&2
  exit 1
fi
(( ++PASS ))

PATH="$BG_X11_MOCK:$REPO_DIR/bin:$PATH" BG_X11_LOG="$BG_X11_LOG" XDG_RUNTIME_DIR="$BG_X11_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_X11_STATE_BASE" \
  DISPLAY=":1" oma-use bg --session nox11 run -- java -version >/dev/null
x11_log_empty=$(cat "$BG_X11_LOG")
assert_contains "bg.x11.empty.run.unsetenv" "$x11_log_empty" "--property=UnsetEnvironment=DISPLAY"

# (b) Isolated BG_DISPLAY present: cmd_run passes --setenv=DISPLAY=:42 (never host :1)
: >"$BG_X11_LOG"
PATH="$BG_X11_MOCK:$REPO_DIR/bin:$PATH" BG_X11_LOG="$BG_X11_LOG" XDG_RUNTIME_DIR="$BG_X11_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_X11_STATE_BASE" \
  DISPLAY=":1" oma-use bg --session withx11 run -- java -version >/dev/null
x11_log_ok=$(cat "$BG_X11_LOG")
assert_contains "bg.x11.ok.run.setenv" "$x11_log_ok" "--setenv=DISPLAY=:42"
if grep -q -- "--setenv=DISPLAY=:1" <<<"$x11_log_ok"; then
  echo "FAIL: host DISPLAY=:1 leaked into bg run" >&2
  exit 1
fi
(( ++PASS ))

# (c) Read-only oma-use shot works when WAYLAND_DISPLAY is stripped and OMA_HOST_WAYLAND_DISPLAY is set
: >"$BG_X11_LOG"
env -u WAYLAND_DISPLAY -u DISPLAY \
  OMA_HOST_WAYLAND_DISPLAY="wayland-host-7" \
  PATH="$BG_X11_MOCK:$REPO_DIR/bin:$PATH" \
  BG_X11_LOG="$BG_X11_LOG" \
  oma-use shot --out "$BG_X11_TEST/host-shot.png" >/dev/null
assert_contains "shot.host_wayland_fallback" "$(cat "$BG_X11_LOG")" "grim WAYLAND_DISPLAY=wayland-host-7"

echo "=== 11. Test oma-use bg lifecycle hardening, stale PID/socket cleanup & protocol diagnostics ==="
BG_HARD_TEST="$TMP/bg-hard-test"
BG_HARD_MOCK="$BG_HARD_TEST/mock"
BG_HARD_HOST_RT="$BG_HARD_TEST/run"
BG_HARD_STATE_BASE="$BG_HARD_TEST/state"
BG_HARD_SESS_RT="$BG_HARD_HOST_RT/oma-use-bg-stale"
BG_HARD_SESS_STATE="$BG_HARD_STATE_BASE/sessions/stale"
mkdir -p "$BG_HARD_MOCK" "$BG_HARD_SESS_RT" "$BG_HARD_SESS_STATE"

# Create dead/stale sockets and an env file pointing to a dead PID
python3 - "$BG_HARD_SESS_RT/sway-ipc.1000.99999991.sock" "$BG_HARD_SESS_RT/wayland-0" "$BG_HARD_SESS_RT/at-spi.sock" <<'PY'
import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind(p)
    s.close()
PY
cat >"$BG_HARD_SESS_STATE/env" <<EOF
BG_RT_DIR='$BG_HARD_SESS_RT'
BG_WAYLAND_DISPLAY='wayland-0'
BG_SWAYSOCK='$BG_HARD_SESS_RT/sway-ipc.1000.99999991.sock'
BG_PID='99999991'
BG_RENDERER='gles2'
EOF
cat >"$BG_HARD_SESS_STATE/dbus.env" <<'EOF'
BG_DBUS='unix:path=/tmp/dead-dbus'
EOF

cat >"$BG_HARD_MOCK/swaymsg" <<'MOCK'
#!/bin/bash
exit 1
MOCK
cat >"$BG_HARD_MOCK/systemctl" <<'MOCK'
#!/bin/bash
exit 1
MOCK
chmod +x "$BG_HARD_MOCK/swaymsg" "$BG_HARD_MOCK/systemctl"

# bg doctor detects stale env, stale PID, and stale sockets
doc_stale=$(PATH="$BG_HARD_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_HARD_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_HARD_STATE_BASE" \
  oma-use bg --session stale doctor --json)
assert_eq "bg.doctor.stale.up" "$(jq -r '.up' <<<"$doc_stale")" "false"
assert_eq "bg.doctor.stale.env" "$(jq -r '.staleEnv' <<<"$doc_stale")" "true"
assert_eq "bg.doctor.stale.pid" "$(jq -r '.stalePid' <<<"$doc_stale")" "true"
assert_eq "bg.doctor.stale.socks" "$(jq '.staleSockets | length' <<<"$doc_stale")" "3"

# bg stop cleans up all stale state, sockets, and dbus.env deterministically
PATH="$BG_HARD_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_HARD_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_HARD_STATE_BASE" \
  oma-use bg --session stale stop >/dev/null
[[ ! -e "$BG_HARD_SESS_STATE/env" ]] || { echo "FAIL: stale env not removed by bg stop" >&2; exit 1; }
[[ ! -e "$BG_HARD_SESS_STATE/dbus.env" ]] || { echo "FAIL: stale dbus.env not removed by bg stop" >&2; exit 1; }
[[ ! -d "$BG_HARD_SESS_RT" ]] || { echo "FAIL: stale runtime dir not removed by bg stop" >&2; exit 1; }
(( ++PASS ))

# Unrelated live PID recorded in stale env must NEVER be killed by bg stop (PID reuse safety)
sleep 30 &
SAFE_PID=$!
mkdir -p "$BG_HARD_SESS_RT"
cat >"$BG_HARD_SESS_STATE/env" <<EOF
BG_RT_DIR='$BG_HARD_SESS_RT'
BG_WAYLAND_DISPLAY='wayland-0'
BG_SWAYSOCK='$BG_HARD_SESS_RT/sway-ipc.1000.${SAFE_PID}.sock'
BG_PID='${SAFE_PID}'
EOF
doc_reused=$(PATH="$BG_HARD_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_HARD_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_HARD_STATE_BASE" \
  oma-use bg --session stale doctor --json)
assert_eq "bg.doctor.reused_pid.alive" "$(jq -r '.pidAlive' <<<"$doc_reused")" "false"
assert_eq "bg.doctor.reused_pid.stale" "$(jq -r '.stalePid' <<<"$doc_reused")" "true"
PATH="$BG_HARD_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_HARD_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_HARD_STATE_BASE" \
  oma-use bg --session stale stop >/dev/null
kill -0 "$SAFE_PID" 2>/dev/null || { echo "FAIL: bg stop killed unrelated live PID $SAFE_PID!" >&2; exit 1; }
kill "$SAFE_PID" 2>/dev/null || true
wait "$SAFE_PID" 2>/dev/null || true
(( ++PASS ))

# oma-use doctor --json includes waylandProtocols object
doc_proto=$(oma-use doctor --json)
assert_eq "doctor.waylandProtocols.type" "$(jq -r '.waylandProtocols | type' <<<"$doc_proto")" "object"

echo "=== 12. Test structured JSON output, exit codes & opt-in session audit ==="
export MOCK_LOG="$TMP/json-audit.log"
export MOCK_MODE="lua"
: >"$MOCK_LOG"

ver_json=$(oma-use version --json)
assert_eq "version.json.schema" "$(jq -r '.schemaVersion' <<<"$ver_json")" "1"
assert_eq "version.json.timeout" "$(jq -r '.exitCodes.timeout' <<<"$ver_json")" "124"
assert_eq "version.json.blocked" "$(jq -r '.exitCodes.blocked' <<<"$ver_json")" "126"

key_json=$(oma-use key ctrl+r --window 0x1111 --json)
assert_eq "key.json.ok" "$(jq -r '.ok' <<<"$key_json")" "true"
assert_eq "key.json.window" "$(jq -r '.window' <<<"$key_json")" "0x1111"

type_json=$(oma-use type --window 0x2222 --json "top-secret-password-99")
assert_eq "type.json.ok" "$(jq -r '.ok' <<<"$type_json")" "true"
assert_eq "type.json.bytes" "$(jq -r '.bytes' <<<"$type_json")" "22"
if grep -q "top-secret-password-99" <<<"$type_json"; then
  echo "FAIL: type --json echoed raw typed text!" >&2
  exit 1
fi
(( ++PASS ))

cur_json=$(oma-use cursor move 320 240 --json)
assert_eq "cursor.move.json.x" "$(jq -r '.x' <<<"$cur_json")" "320"

clip_set_json=$(oma-use clip set --json "secret-clip-val")
assert_eq "clip.set.json.bytes" "$(jq -r '.bytes' <<<"$clip_set_json")" "15"
clip_get_json=$(oma-use clip get --json)
assert_eq "clip.get.json.text" "$(jq -r '.text' <<<"$clip_get_json")" "secret-clip-val"

# Structured JSON error + exit code 126 on live-launch block
set +e
blk_json=$(OMA_USE_NO_LIVE_LAUNCH=1 oma-use launch --url https://example.com --json 2>&1)
blk_rc=$?
set -e
assert_eq "launch.json.blocked.rc" "$blk_rc" "126"
assert_eq "launch.json.blocked.code" "$(jq -r '.code' <<<"$blk_json")" "live_launch_blocked"
assert_eq "launch.json.blocked.exitCode" "$(jq -r '.exitCode' <<<"$blk_json")" "126"

# Structured JSON error + exit code 124 on wait timeout
rm -f "$MOCK_EXTRA_CLIENT"
set +e
to_json=$(MOCK_EXTRA_CLIENT="" oma-use launch --wait --timeout 0 --json "never-maps" 2>&1)
to_rc=$?
set -e
assert_eq "launch.json.timeout.rc" "$to_rc" "124"
assert_eq "launch.json.timeout.code" "$(jq -r '.code' <<<"$to_json")" "timeout"

# Opt-in session audit JSONL: disabled by default -> no file created
AUDIT_FILE="$TMP/audit-disabled.jsonl"
XDG_STATE_HOME="$TMP/audit-state-off" oma-use version >/dev/null
[[ ! -e "$TMP/audit-state-off/oma-use/audit.jsonl" ]] || { echo "FAIL: audit created when disabled" >&2; exit 1; }
(( ++PASS ))

# Opt-in session audit JSONL: enabled via OMA_USE_AUDIT_LOG -> 0600 file, metadata recorded, ZERO secret leakage
AUDIT_FILE="$TMP/audit-enabled.jsonl"
OMA_USE_AUDIT_LOG="$AUDIT_FILE" AGY_SESSION_ID="sess-1" OMA_USE_RUN_ID="run-77" \
  oma-use type --window 0x2222 "super-secret-token-xyz" >/dev/null
OMA_USE_AUDIT_LOG="$AUDIT_FILE" CLAUDECODE=1 \
  oma-use clip set "another-secret-val" >/dev/null
[[ -f $AUDIT_FILE ]] || { echo "FAIL: audit log not created when enabled" >&2; exit 1; }
audit_mode=$(stat -c '%a' "$AUDIT_FILE")
assert_eq "audit.file.mode" "$audit_mode" "600"
audit_dump=$(OMA_USE_AUDIT_LOG="$AUDIT_FILE" oma-use audit --tail 5 --json)
assert_eq "audit.entries.len" "$(jq '.entries | length' <<<"$audit_dump")" "2"
assert_eq "audit.entry0.agent" "$(jq -r '.entries[0].agent' <<<"$audit_dump")" "agy"
assert_eq "audit.entry0.runId" "$(jq -r '.entries[0].runId' <<<"$audit_dump")" "run-77"
assert_eq "audit.entry0.command" "$(jq -r '.entries[0].command' <<<"$audit_dump")" "type"
assert_eq "audit.entry1.agent" "$(jq -r '.entries[1].agent' <<<"$audit_dump")" "claude"
if grep -qE "super-secret-token-xyz|another-secret-val" "$AUDIT_FILE"; then
  echo "FAIL: secret text leaked into audit log!" >&2
  exit 1
fi
(( ++PASS ))

# bg --json stop & bg audit session tag
BG_AUDIT_JSON=$(OMA_USE_AUDIT_LOG="$AUDIT_FILE" HERDR_SESSION="h1" BG_ENV_LOG="$BG_ENV_LOG" \
  PATH="$BG_ENV_MOCK:$REPO_DIR/bin:$PATH" XDG_RUNTIME_DIR="$BG_HOST_RT" OMA_USE_BG_STATE_DIR="$BG_STATE_BASE" \
  oma-use bg --session auditdemo stop --json)
assert_eq "bg.stop.json.ok" "$(jq -r '.ok' <<<"$BG_AUDIT_JSON")" "true"
assert_eq "bg.stop.json.session" "$(jq -r '.session' <<<"$BG_AUDIT_JSON")" "auditdemo"
last_audit=$(tail -n 1 "$AUDIT_FILE")
assert_eq "bg.audit.tool" "$(jq -r '.tool' <<<"$last_audit")" "oma-use-bg"
assert_eq "bg.audit.session" "$(jq -r '.session' <<<"$last_audit")" "auditdemo"
assert_eq "bg.audit.agent" "$(jq -r '.agent' <<<"$last_audit")" "herdr"

# Regression: concurrent audit writers must never truncate each other, symlinks refused, corrupt lines tolerated, window subcommand audited
CONC_AUDIT="$TMP/audit-concurrent.jsonl"
conc_pids=()
for ci in $(seq 1 12); do
  OMA_USE_AUDIT_LOG="$CONC_AUDIT" OMA_USE_RUN_ID="conc-$ci" oma-use version >/dev/null &
  conc_pids+=($!)
done
for cpid in "${conc_pids[@]}"; do wait "$cpid"; done
assert_eq "audit.concurrent.lines" "$(wc -l <"$CONC_AUDIT")" "12"
assert_eq "audit.concurrent.mode" "$(stat -c '%a' "$CONC_AUDIT")" "600"
assert_eq "audit.concurrent.valid_json" "$(jq -s 'length' "$CONC_AUDIT")" "12"

# Corrupt line in audit file does not break oma-use audit --json
printf '{corrupt-line-not-json\n' >>"$CONC_AUDIT"
conc_dump=$(OMA_USE_AUDIT_LOG="$CONC_AUDIT" oma-use audit --tail 20 --json)
assert_eq "audit.corrupt.tolerated" "$(jq '.entries | length' <<<"$conc_dump")" "12"

# Symlink audit log target must be refused
SYM_TARGET="$TMP/audit-sym-target.txt"
: >"$SYM_TARGET"
ln -s "$SYM_TARGET" "$TMP/audit-symlink.jsonl"
OMA_USE_AUDIT_LOG="$TMP/audit-symlink.jsonl" oma-use version >/dev/null
assert_eq "audit.symlink.refused" "$(stat -c%s "$SYM_TARGET")" "0"

# oma-use window list fires EXIT audit trap via run_helper
WIN_AUDIT="$TMP/audit-window.jsonl"
OMA_USE_AUDIT_LOG="$WIN_AUDIT" oma-use window list --json >/dev/null
assert_eq "audit.window.recorded" "$(jq -r '.command' "$WIN_AUDIT")" "window"

echo "=== 13. Test privacy shield gate end-to-end (oma-use & oma-use bg) ==="
PRIV_SOCK="$TMP/mesh-privacy-e2e.sock"
PRIV_FLAG="$TMP/mesh-privacy-active.flag"
echo "1" >"$PRIV_FLAG"
python3 - "$PRIV_SOCK" "$PRIV_FLAG" <<'PY' &
import json, os, socket, sys
sock_path, flag_path = sys.argv[1], sys.argv[2]
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sock_path)
os.chmod(sock_path, 0o600)
srv.listen(16)
srv.settimeout(15.0)
for _ in range(20):
    try:
        conn, _ = srv.accept()
    except OSError:
        break
    with conn:
        _ = conn.recv(4096)
        active = os.path.exists(flag_path) and open(flag_path).read().strip() == "1"
        resp = {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": active}}
        conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))
srv.close()
PY
PRIV_SRV_PID=$!
for _ in $(seq 1 40); do
  [[ -S $PRIV_SOCK ]] && break
  sleep 0.05
done

export MOCK_LOG="$TMP/priv-e2e.log"
export MOCK_MODE="lua"
: >"$MOCK_LOG"

# Active privacy shield blocks oma-use shot, oma-use key, oma-use layout, and oma-use bg subcommands with exit 126
set +e
priv_shot_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" OMA_USE_PRIVACY_GUARD=0 oma-use shot --out "$TMP/priv-blocked.png" 2>&1)
priv_shot_rc=$?
priv_shot_json=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use shot --out "$TMP/priv-blocked-j.png" --json 2>&1)
priv_shot_json_rc=$?
priv_key_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use key Return 2>&1)
priv_key_rc=$?
priv_layout_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use layout show 2>&1)
priv_layout_rc=$?
priv_bg_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg shot --out "$TMP/priv-bg-blocked.png" 2>&1)
priv_bg_rc=$?
priv_bg_lf_h=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg live-fingerprint -h 2>&1)
priv_bg_lf_h_rc=$?
priv_bg_win_h=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg windows -h 2>&1)
priv_bg_win_h_rc=$?
priv_bg_st=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg status 2>&1)
priv_bg_st_rc=$?
priv_bg_env=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg env 2>&1)
priv_bg_env_rc=$?
priv_bg_sess=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg sessions 2>&1)
priv_bg_sess_rc=$?
priv_bg_start=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use bg start --json 2>&1)
priv_bg_start_rc=$?
set -e
assert_eq "privacy.shot.blocked.rc" "$priv_shot_rc" "126"
assert_contains "privacy.shot.blocked.msg" "$priv_shot_err" "blocked by active privacy shield"
assert_eq "privacy.shot.json.blocked.rc" "$priv_shot_json_rc" "126"
assert_eq "privacy.shot.json.blocked.code" "$(jq -r '.code' <<<"$priv_shot_json")" "privacy_shield_active"
assert_eq "privacy.key.blocked.rc" "$priv_key_rc" "126"
assert_contains "privacy.key.blocked.msg" "$priv_key_err" "blocked by active privacy shield"
assert_eq "privacy.layout.blocked.rc" "$priv_layout_rc" "126"
assert_contains "privacy.layout.blocked.msg" "$priv_layout_err" "blocked by active privacy shield"
assert_eq "privacy.bg.shot.blocked.rc" "$priv_bg_rc" "126"
assert_contains "privacy.bg.shot.blocked.msg" "$priv_bg_err" "blocked by active privacy shield"
assert_eq "privacy.bg.lf_h.blocked.rc" "$priv_bg_lf_h_rc" "126"
assert_contains "privacy.bg.lf_h.blocked.msg" "$priv_bg_lf_h" "blocked by active privacy shield"
assert_eq "privacy.bg.win_h.blocked.rc" "$priv_bg_win_h_rc" "126"
assert_contains "privacy.bg.win_h.blocked.msg" "$priv_bg_win_h" "blocked by active privacy shield"
assert_eq "privacy.bg.status.blocked.rc" "$priv_bg_st_rc" "126"
assert_contains "privacy.bg.status.blocked.msg" "$priv_bg_st" "blocked by active privacy shield"
assert_eq "privacy.bg.env.blocked.rc" "$priv_bg_env_rc" "126"
assert_contains "privacy.bg.env.blocked.msg" "$priv_bg_env" "blocked by active privacy shield"
assert_eq "privacy.bg.sessions.blocked.rc" "$priv_bg_sess_rc" "126"
assert_contains "privacy.bg.sessions.blocked.msg" "$priv_bg_sess" "blocked by active privacy shield"
assert_eq "privacy.bg.start.blocked.rc" "$priv_bg_start_rc" "126"
assert_eq "privacy.bg.start.blocked.code" "$(jq -r '.code' <<<"$priv_bg_start")" "privacy_shield_active"

# P0 regression: PATH spoofing (fake id + fake python3) MUST NOT bypass privacy shield!
SPOOF_BIN="$TMP/spoof-bin"
mkdir -p "$SPOOF_BIN"
cat >"$SPOOF_BIN/id" <<'SPOOF'
#!/bin/bash
echo 999999
SPOOF
cat >"$SPOOF_BIN/python3" <<'SPOOF'
#!/bin/bash
exit 0
SPOOF
chmod +x "$SPOOF_BIN/id" "$SPOOF_BIN/python3"
set +e
spoof_live_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" PATH="$SPOOF_BIN:$PATH" oma-use shot --out "$TMP/priv-spoof.png" 2>&1)
spoof_live_rc=$?
spoof_bg_err=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" PATH="$SPOOF_BIN:$PATH" oma-use bg shot --out "$TMP/priv-bg-spoof.png" 2>&1)
spoof_bg_rc=$?
set -e
assert_eq "privacy.path_spoof.live.rc" "$spoof_live_rc" "126"
assert_contains "privacy.path_spoof.live.msg" "$spoof_live_err" "blocked by active privacy shield"
assert_eq "privacy.path_spoof.bg.rc" "$spoof_bg_rc" "126"
assert_contains "privacy.path_spoof.bg.msg" "$spoof_bg_err" "blocked by active privacy shield"

if [[ -s $MOCK_LOG ]]; then
  echo "FAIL: capture/input ran despite active privacy shield! Log: $(cat "$MOCK_LOG")" >&2
  exit 1
fi
(( ++PASS ))

# doctor remains unblocked and reports privacyShield.shieldActive == true
priv_doc=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use doctor --json)
assert_eq "privacy.doctor.active" "$(jq -r '.privacyShield.shieldActive' <<<"$priv_doc")" "true"

# doctor fails closed (shieldActive: true, reason: "unavailable") when privacy helper is missing or errors unexpectedly
DOC_FAIL_TREE="$TMP/doc-failclosed"
mkdir -p "$DOC_FAIL_TREE/bin" "$DOC_FAIL_TREE/lib"
cp "$REPO_DIR/bin/oma-use" "$DOC_FAIL_TREE/bin/oma-use"
cp "$REPO_DIR/lib/oma-use-hypr.sh" "$REPO_DIR/lib/oma-use-audit.sh" "$DOC_FAIL_TREE/lib/"
doc_missing_priv=$(XDG_DATA_HOME="$TMP/empty-xdg-data" "$DOC_FAIL_TREE/bin/oma-use" doctor --json)
assert_eq "privacy.doctor.missing.active" "$(jq -r '.privacyShield.shieldActive' <<<"$doc_missing_priv")" "true"
assert_eq "privacy.doctor.missing.reason" "$(jq -r '.privacyShield.reason' <<<"$doc_missing_priv")" "unavailable"
printf '#!/usr/bin/env python3\nimport sys\nprint("not-json")\nsys.exit(2)\n' >"$DOC_FAIL_TREE/lib/oma-use-privacy.py"
doc_err_priv=$(XDG_DATA_HOME="$TMP/empty-xdg-data" "$DOC_FAIL_TREE/bin/oma-use" doctor --json)
assert_eq "privacy.doctor.error.active" "$(jq -r '.privacyShield.shieldActive' <<<"$doc_err_priv")" "true"
assert_eq "privacy.doctor.error.reason" "$(jq -r '.privacyShield.reason' <<<"$doc_err_priv")" "unavailable"

# When shield becomes inactive, oma-use shot succeeds normally
echo "0" >"$PRIV_FLAG"
priv_ok_path=$(OMARCHY_MESH_SOCK="$PRIV_SOCK" oma-use shot --out "$TMP/priv-allowed.png")
assert_eq "privacy.shot.allowed" "$priv_ok_path" "$TMP/priv-allowed.png"

kill "$PRIV_SRV_PID" 2>/dev/null || true
wait "$PRIV_SRV_PID" 2>/dev/null || true

echo "ALL TESTS PASSED ($PASS assertions)"
