# oma-use

**Fast, zero-dependency Computer Use CLI + Agent Skill for [Omarchy](https://omarchy.org) Linux (Hyprland + Wayland).**

![oma-use — 20ms atomic Hyprland tiling & isolated hidden Wayland display](assets/preview.png)

Two flagship capabilities in one tiny Bash + `jq` toolkit (zero Python venvs, zero Rust builds, zero root, **zero MCP context-window tax**):

1. **Zero-Interruption Hidden Background Display (`oma-use bg`) + Native Omarchy Top-Bar Hover-Peek Widget:** Give background agents their **own Wayland display, own virtual mouse cursor, own keyboard, own clipboard, own private D-Bus + isolated AT-SPI2 accessibility bus, and isolated Chromium/Firefox profiles**. A native Omarchy Quickshell bar plugin (`0xkaitou.oma-use`) stays invisible when idle (0% CPU, zero polling) and lights up (`󱄄 2`) whenever a background agent is active — hover to open a **live-refreshing preview card** with quick **Pop Out / Clean / Stop** controls.
2. **20ms 1-Frame Atomic Tiling & Zero-Root Live Desktop Control (`oma-use`):** Inspect your live desktop in 1 call (`state`), execute complex multi-window rearranges in a single ~20ms `hyprctl --batch` compositor frame without stealing focus (`batch`), click/scroll/drag via native `zwlr_virtual_pointer_v1` with zero `ydotool`/sudo, overlay pixel grids (`shot --grid`), record persistent multi-turn 60fps videos (`record`), and search live Omarchy commands & Hyprland Lua bindings (`find`).

## Benchmark: Complex 8-Op Rearrange + Restore (16 Hyprland Ops)

| Method | Wall time | Compositor frames | Focus theft |
|---|---:|---:|---|
| Individual `hyprctl dispatch` agent turns | **2m 17s** (16 turns) | 16+ animated steps | Focus jumps every step |
| **`oma-use batch`** | **~20ms** (`23ms` forward, `18ms` back) | **1 atomic frame** | **Zero** (restores focus automatically) |

## Quick Install (Zero Sudo)

```bash
curl -fsSL https://raw.githubusercontent.com/0xkaitou/oma-use/main/install.sh | bash
```

Or from a local clone:

```bash
git clone https://github.com/0xkaitou/oma-use.git
cd oma-use
./install.sh
```

> **Note for `oma-use bg` & recording:** Core live desktop control runs on stock Omarchy packages (`hyprctl`, `jq`, `grim`, `wtype`, `wl-clipboard`, `systemd-run`). For the isolated hidden display (`oma-use bg`), install `sway` once (`omarchy pkg add sway`); for screen recording and the bar widget's live **Pop Out** peek window, install `wf-recorder` (`omarchy pkg add wf-recorder`) — or run `./install.sh --with-deps`.

Installs into `~/.local/bin/`, `~/.local/lib/oma-use/`, and `~/.agents/skills/oma-use/` (auto-symlinking into Claude Code, Codex, Gemini/Antigravity, and OpenCode skill directories). Never modifies `/usr/share/omarchy`. Uninstall anytime with `./uninstall.sh`.

## 1. Isolated Hidden Background Display (`oma-use bg`)

Your agent gets its own seat — **your physical cursor never moves, your keyboard focus never shifts, your clipboard stays untouched, and browsers never hijack your open tabs**:

```bash
# Start a hidden 1920x1080 Wayland display (use --session <name> for parallel agents!)
oma-use bg start --size 1920x1080
oma-use bg --session agent2 start --size 1280x720
oma-use bg sessions

# Launch any GUI app, TUI, or browser (Chromium/Firefox auto-get isolated profiles + AT-SPI2)
oma-use bg run --wait -- foot -e btop
oma-use bg run --wait -- chromium https://omarchy.org

# 1-frame atomic tiling inside the hidden display (zero touch to your live workspaces)
oma-use bg batch "swap 5 6" "resize 240 0 5" "layout splitv 6"
oma-use bg float toggle 5
oma-use bg fullscreen toggle 5

# Semantic in-window targeting, reading & deterministic waits (zero pixel guessing, zero sleeps)
oma-use bg tree                                # list clickable/editable elements [1..N] with global screen coords
oma-use bg read                                # dump visible text via AT-SPI2 (~40ms; --ocr fallback via tesseract)
oma-use bg wait --name "Manual" --timeout 10   # wait until UI element appears (or --title Q / --idle)
oma-use bg shot --som --out /tmp/som.png       # screenshot with numbered emerald [1..N] boxes + ref table
oma-use bg shot --grid 200 --out /tmp/grid.png # crisp pixel coordinate ruler overlay (PIL or stock magick)
oma-use bg click --ref 4                       # click element [4] directly from tree / --som
oma-use bg click --name "Get Omarchy"          # resolve & click by accessible name (optional --role button)
oma-use bg type --name "Search" --clear --enter "hyprland"

# Live floating PiP preview of the hidden display (watch a background agent live!)
oma-use bg peek start --size 480x360
oma-use bg peek stop

# Agent's OWN cursor (zwlr_virtual_pointer_v1 — never touches your physical pointer)
oma-use bg move 640 400
oma-use bg click 640 400                      # --button right|middle, --double
oma-use bg scroll 3 640 400                   # +down / -up
oma-use bg drag 200 300 700 300 --steps 12

# Agent's OWN keyboard & clipboard (never touches your live seat or clipboard)
oma-use bg type "hello from hidden display"
oma-use bg key ctrl+l Return
oma-use bg clip set "isolated clip" && oma-use bg clip get

# Live 60fps screenshots & video recording of the hidden display while you work
oma-use bg shot --out /tmp/bg.png
oma-use bg record start --out ~/Videos/bg-demo.mp4
oma-use bg record stop --json

# Clean up windows or tear down the hidden display
oma-use bg clean
oma-use bg stop
```

## 2. Live Omarchy Desktop Control (`oma-use`)

### Observe & See (`state`, `windows`, `shot`)
Ask your agent *"look at my screen"*, *"look at workspace 3"*, or *"look at my X window"* — `oma-use shot` captures cleanly via `grim` without stealing focus, touching the clipboard, or switching workspaces (using Hyprland 0.57 `grim -T` offscreen capture for hidden windows/workspaces, and refusing safely unless `--peek` is passed):

```bash
oma-use state                                  # 1-call desktop snapshot (monitors, ws, windows+proc, layout, recording, cursor)
oma-use state --json
oma-use windows --workspace active --proc      # resolves terminal foreground commands (foot/kitty/ghostty)
oma-use shot --scale 1920                      # focused monitor ("look at my screen")
oma-use shot --workspace 3 --scale 1920        # workspace by ID/name (direct monitor capture if visible; offscreen if hidden)
oma-use shot --window "X" --scale 1920         # match by title, class, initialTitle, command, or raw 0x... address
oma-use shot --window 0x55a1... --scale 1280   # raw hex address still works identically
oma-use shot --window "Notes" --peek           # opt-in brief switch -> capture -> restore if hidden & offscreen unavailable
```

### 1-Frame Atomic Tiling & Layouts (`batch`, `window`, `workspace`, `layout`)
Dual-compatible with **Hyprland 0.57+ Lua (`hl.dsp.*`)** and **legacy `hyprctl dispatch`** syntax:

```bash
# Execute multiple swaps, splits, moves, and resizes in ONE compositor frame
oma-use batch \
  "swap l 0x55a1..." \
  "split 0x55a2..." \
  "move l 0x55a3..." \
  "resize 120 0 0x55a1..."

# Single-window, workspace & layout control
oma-use window focus|split|move|swap|resize|float|fullscreen|close ...
oma-use workspace list|focus|layout|move-monitor ...
oma-use layout save|restore|list|show|auto [on|off|status]
```

### Persistent Recording, Launch, Input & Live Discovery (`record`, `launch`, `key`, `type`, `cursor`, `clip`, `find`, `doctor`, `audit`, `version`)
```bash
# Persistent screen recording via systemd-run --user (survives across agent tool turns)
oma-use record start && oma-use record stop --json

# Launch app/URL/TUI and block until its Hyprland window maps, returning its address
oma-use launch --url https://omarchy.org --wait --json

# Native Wayland input & clipboard (zero root / zero ydotool — virtual pointer + send_key_state)
oma-use click 640 400                         # --button right|middle, --double
oma-use scroll 3 640 400                      # +down / -up
oma-use drag 200 300 700 300 --steps 12
oma-use key ctrl+r --window 0x55a1...
oma-use type --window 0x55a1... "hello"
oma-use cursor [pos|move X Y]                 # read or move cursor coordinates
oma-use clip <get|set> [text]                 # Wayland clipboard helper (wl-paste / wl-copy)
oma-use shot --grid 200 --out /tmp/live-grid.png

# Live discovery over installed `omarchy commands --json` + Hyprland Lua bindings, diagnostics & audit
oma-use find screenrecord
oma-use doctor [--json]
oma-use audit [--tail N] [--json]
oma-use version [--json]
```

## Privacy Shield (Fail-Closed Gate, Exit `126`)

`oma-use` and `oma-use bg` enforce a kernel-backed, non-bypassable Privacy Shield check (`lib/oma-use-privacy.py`) before desktop inspection, window/layout control, capture, launch, or input commands (including `oma-use bg` session, capture, and input commands).

- **Lock-file check:** Probes `/run/user/<uid>/omarchy/privacy-shield.d/*.lock` via `flock(LOCK_EX | LOCK_NB)` using the kernel UID (stale lock files whose holder died do not wedge `oma-use`).
- **Mesh socket check:** Queries JSON-RPC `privacy.status` (`shield_active`) on `/run/user/<uid>/omarchy/mesh.sock` and optional `$OMARCHY_MESH_SOCK` (UID-owned, mode `0600`).
- **Fail-closed (`exit 126`):** Fails open only when no lock or socket is active; if the shield is active—or if the lock directory, socket, or privacy helper is unreadable, errored, refused, or timed out—commands exit `126` (emitting `{"ok":false,"code":"privacy_shield_active","exitCode":126,...}` to stderr with `--json`). Environment variables and `PATH` spoofing cannot bypass the gate.
- **Diagnostics:** `oma-use doctor [--json]`, `version`, `find`, `audit`, and `oma-use bg stop|clean` remain available; `oma-use doctor --json` reports `privacyShield`.

## Upstream Compatibility

All `bin/omarchy-hyprland-window-*` helpers follow Omarchy's native `# omarchy:summary=` / `# omarchy:args=` / `# omarchy:examples=` metadata convention and pass `omarchy commands --check`.

## Testing

```bash
./test/run.sh
```

## License

[MIT](LICENSE)
