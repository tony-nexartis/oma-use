---
name: oma-use
description: >
  Fast, zero-dependency Computer Use CLI for Omarchy Linux (Hyprland + Wayland) with an isolated
  hidden background display (own cursor, own keyboard, own clipboard), instant screen/window/workspace
  seeing (`oma-use shot`), and 1-frame atomic tiling.
  Use whenever the user asks to look at their screen, monitor, workspace, or a specific window
  ("look at my screen", "look at workspace 3", "look at my X window", "what's on my other monitor"),
  inspect or rearrange desktop windows, run/test GUI apps without interrupting them, take screenshots,
  record the screen across turns, or discover Omarchy commands.
---

# Omarchy Computer Use (`oma-use`)

Use `oma-use` instead of guessing raw `hyprctl dispatch` syntax or touching the user's live seat when running background GUI work.

## Golden Rule: Background Work Stays Hidden (`oma-use bg`)

When launching/testing GUI apps, clicking, typing, or browsing in the background, use **`oma-use bg`** — it runs an isolated headless Wayland display with its **own Wayland socket, own cursor, own keyboard, own clipboard, own private D-Bus, and isolated Chromium profile**. The user's physical cursor, keyboard focus, and clipboard are NEVER touched.

```bash
oma-use bg [--session NAME] start [--size 1920x1080]   # parallel agents use distinct --session names!
oma-use bg sessions [--json]                           # list all active hidden desktop sessions
oma-use bg run --wait -- foot -e btop                  # Chromium/Brave get an isolated profile + AT-SPI2 automatically
oma-use bg windows [--json]
oma-use bg batch "swap 5 6" "resize 200 0 5" "layout splitv 6"   # 1-frame atomic tiling inside bg
oma-use bg split|move|swap|resize|float|fullscreen|layout ...

# Semantic in-window targeting, reading & waiting (zero pixel guessing, zero flaky sleeps):
oma-use bg tree [--window QUERY] [--all] [--json]
oma-use bg read [--window QUERY] [--ocr] [--json]                # dump visible text via AT-SPI2 (~40ms) or --ocr fallback
oma-use bg wait (--name Q | --title Q | --idle) [--timeout 10]   # wait deterministically for UI/title/frame settle
oma-use bg shot --som [--window QUERY] [--out FILE] [--json]     # numbered [1..N] boxes + ref table
oma-use bg shot --grid [200] [--out FILE]                        # pixel coordinate ruler overlay (PIL or magick)
oma-use bg click --ref 4 [--double]                              # click element [4] from tree/--som
oma-use bg click --name "Install" [--role button]                # find & click by accessible name
oma-use bg type --name "Search" --clear --enter "hyprland"       # focus field by name, clear, type, submit

# Direct coordinates, keyboard, clipboard & live PiP peek:
oma-use bg click 640 400 [--button right] [--double]
oma-use bg move 640 400                        # cursor move (or `move left <id>` for window move)
oma-use bg scroll 3 [640 400]                  # +down / -up
oma-use bg drag 200 300 700 300 [--steps 12]
oma-use bg type "hello"
oma-use bg key ctrl+l Return
oma-use bg clip set "text" && oma-use bg clip get
oma-use bg peek [start|stop|status] [--size 480x360]   # live floating corner PiP preview of bg
oma-use bg record start [--out FILE] && oma-use bg record stop --json
oma-use bg clean                               # close all bg windows
oma-use bg stop
```

## Seeing the User's Screen, Workspace, or Window (Read-Only, Zero Disruption)

When the user says **"look at my screen"**, **"look at workspace 3"**, **"look at my X window"**, or **"what's on my other monitor"**, use `oma-use shot` and then read the returned PNG file — it never steals focus, never touches the clipboard, and never switches workspaces:

```bash
oma-use shot --scale 1920                      # focused monitor ("look at my screen")
oma-use shot --monitor HDMI-A-2 --scale 1920   # specific monitor ("what's on my other monitor")
oma-use shot --workspace 3 --scale 1920        # workspace 3 (captures its monitor if visible; offscreen grim -T composite if hidden)
oma-use shot --window "X" --scale 1920         # match by title, class, initialTitle, command, or 0x... address
oma-use shot --window "Brave" --json           # returns {path, target, mode, workspace, width, height, bytes}
oma-use shot --window "Discord" --peek         # opt-in fallback ONLY if hidden & offscreen capture fails (switches, captures, restores)
```

- Hidden windows/workspaces use non-intrusive Hyprland 0.57 `grim -T <stableId>` offscreen capture first so the user's view never moves.
- If a hidden window/workspace cannot be captured offscreen, `oma-use shot` refuses safely instead of capturing the wrong visible pixels — pass `--peek` only when the user explicitly wants you to briefly peek and restore.

## Live Desktop Control (Fast 2-Turn Workflow)

When the user asks to inspect or rearrange their **live** Hyprland workspace:

1. **Observe in 1 call (<120ms, no screenshot needed unless reading visual content inside panes):**
   ```bash
   oma-use state                               # monitors, active workspace, windows + --proc, layout, recording, cursor
   ```
2. **Rearrange atomically in 1 compositor frame (~20ms, restores user focus automatically):**
   ```bash
   oma-use batch "split 0x..." "move l 0x..." "swap d 0x..." && oma-use windows --workspace active
   ```

## Full Live Command Reference

```bash
oma-use windows [--workspace ID|active] [--proc] [--json]
oma-use window focus|split|move|swap|resize|float|fullscreen|close ...
oma-use workspace list|focus|layout|move-monitor ...
oma-use layout save|restore|list|show|auto [on|off|status]   # save/restore exact dwindle layouts & toggle once-per-boot auto-restore
oma-use shot [--monitor NAME|--workspace ID|NAME|--window ADDR|QUERY|--match Q|--region X,Y,W,H] [--peek] [--grid [200]] [--scale 1920] [--out FILE] [--json]
oma-use record start [--monitor NAME] [--out FILE] [--audio] [--mic] [--json]
oma-use record status [--json] && oma-use record stop [--json]
oma-use launch [--url|--tui|--app] [--wait] [--timeout 10] [--json] <target>
oma-use click <x> <y> [--button right] [--double]  # zero-root Wayland virtual pointer (only when user asks)
oma-use scroll <notches> [x y]
oma-use drag <x1> <y1> <x2> <y2> [--steps 12]
oma-use key <combo> [--window ADDR]            # send_key_state down/up (no stuck keys)
oma-use type [--window ADDR] <text>
oma-use find <query> [--json]                  # searches live `omarchy commands --json` + Hyprland Lua bindings
oma-use doctor [--json]
```

## Privacy Shield (Fail-Closed Gate, Exit 126)

`oma-use` and `oma-use bg` enforce a kernel-backed Privacy Shield gate before desktop state/window/layout, capture, launch, and input commands:
- Checks live `flock` locks in `/run/user/<uid>/omarchy/privacy-shield.d/*.lock` (kernel UID) and JSON-RPC `privacy.status` on `/run/user/<uid>/omarchy/mesh.sock` and `$OMARCHY_MESH_SOCK`.
- **Fail-closed (`exit 126`):** Exits `126` (`"code":"privacy_shield_active"` with `--json`) when the shield is active or if the lock dir, socket, or privacy helper errors/times out. Cannot be bypassed via env vars or `PATH`.
- `oma-use doctor [--json]` remains unblocked and reports `privacyShield`. If a command exits `126`, stop and tell the user Privacy Shield is active.

## Rules
- **Never use the user's live desktop or live browsers unless explicitly requested** — always run GUI apps, browser QA, and visual checks inside `oma-use bg` (which enforces an isolated hidden display and isolated browser profile so Chromium/Brave never leaks tabs via `SingletonSocket`), or mock openers in tests. Set `OMA_USE_NO_LIVE_LAUNCH=1` in agent environments to hard-block `oma-use launch` against the live desktop.
- **Never pop any visual preview, image viewer, or QA window over the user's live desktop** — including `omarchy agent look plugin/app/theme` (which flashes a floating window on live Hyprland even with `no_initial_focus`), `imv`, `mpv`, `omaview`, or browser previews. Do all visual inspection, app/UI review, and screenshot QA inside `oma-use bg` (or by reading PNG files directly without opening a window on the user's workspace).
- Never run `ydotool` or send clicks/typing to the user's live desktop unless explicitly asked — use `oma-use bg` for background GUI work.
- Never run raw `omarchy screenrecord` across multiple tool calls — use `oma-use record start` / `stop` (or `oma-use bg record`).
- Never read the user's live clipboard (`oma-use clip get`) unless explicitly asked.
- For any stock Omarchy command not listed here, run `oma-use find <keyword>` first.
