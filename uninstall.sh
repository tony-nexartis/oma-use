#!/usr/bin/env bash
# Clean uninstaller for oma-use

set -euo pipefail

BIN_DIR="${OMA_USE_BIN_DIR:-$HOME/.local/bin}"
LIB_DIR="${OMA_USE_LIB_DIR:-$HOME/.local/lib/oma-use}"
SKILL_DIR="${OMA_USE_SKILL_DIR:-$HOME/.agents/skills/oma-use}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/oma-use"

rm -f \
  "$BIN_DIR/oma-use" \
  "$BIN_DIR/oma-use-bg" \
  "$BIN_DIR/omarchy-hyprland-window-list" \
  "$BIN_DIR/omarchy-hyprland-window-focus" \
  "$BIN_DIR/omarchy-hyprland-window-split" \
  "$BIN_DIR/omarchy-hyprland-window-move" \
  "$BIN_DIR/omarchy-hyprland-window-swap" \
  "$BIN_DIR/omarchy-hyprland-window-resize" \
  "$BIN_DIR/omarchy-hyprland-window-batch"

rm -rf "$LIB_DIR" "$SKILL_DIR" "$STATE_DIR"

PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/0xkaitou.oma-use"
if [[ -e $PLUGIN_DIR ]]; then
  if command -v omarchy >/dev/null 2>&1 && [[ -n ${WAYLAND_DISPLAY:-} ]]; then
    omarchy plugin disable 0xkaitou.oma-use >/dev/null 2>&1 || true
    omarchy bar remove 0xkaitou.oma-use >/dev/null 2>&1 || true
  fi
  rm -rf "$PLUGIN_DIR"
  if command -v omarchy-shell >/dev/null 2>&1 && [[ -n ${WAYLAND_DISPLAY:-} ]]; then
    omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  fi
fi

for link in \
  "$HOME/.claude/skills/oma-use" \
  "$HOME/.codex/skills/oma-use" \
  "$HOME/.gemini/config/skills/oma-use" \
  "$HOME/.config/opencode/skills/oma-use"; do
  [[ -L $link ]] && rm -f "$link"
done

echo "Uninstalled oma-use."
