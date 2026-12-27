# Underglow (working name): plan

A small, Mac-style menu bar app that controls a Razer Reclusa Mini 65% keyboard and a DeathAdder V3 HyperSpeed mouse, and lets Colin's other projects use the keyboard lights through a simple local API.

**Status:** draft, waiting for Colin's OK. No app code yet.

## Decisions
- For Colin first; open source on GitHub.
- Native Swift/SwiftUI, plain Mac look, light and dark. No gamer styling.
- Automatic modes, with manual control always available.
- License: GPL-3.0-or-later. This lets us reuse code from MacRazer (GPL-2.0-or-later) and huntsman-for-mac (GPL-3.0-or-later), with credit.
- Builds with the Command Line Tools and the macOS 26 SDK (no Xcode on this Mac).
- No accounts, no telemetry.

## The app
1. **Menu bar:** both battery levels.
2. **Panel (click):** batteries, current mode, DPI, brightness, color.
3. **Settings window:** Modes, Keyboard (a picture; click a key), Mouse, Connected apps.

Rule for staying minimal: a control goes in the panel only if it's used weekly. Everything else goes in Settings, with good defaults.

## Modes
A mode is a named set of lighting, DPI and (later) key press depth. Starting set, all editable:

| Mode | Turns on | Lighting | DPI |
| --- | --- | --- | --- |
| Everyday | default | soft white, medium | unchanged |
| Focus | chosen apps (Terminal, editors) | dim warm white | unchanged |
| Night | after a set time | very dim amber | unchanged |

Picking a mode by hand pauses automatic switching until "Auto" is chosen again.

## API for other projects
One local service, two ways in: a command (`underglow`) and HTTP on this Mac only (127.0.0.1).

```sh
underglow light --color orange --effect breathe --for 30s
underglow keys W A S D --color blue
underglow progress 60
underglow clear
underglow status --json
```

| HTTP | Does |
| --- | --- |
| `GET /v1/status` | batteries, connection, current mode |
| `PUT /v1/lights/{app}` | set lights for one app: whole board, chosen keys, or progress bar |
| `DELETE /v1/lights/{app}` | give the lights back |
| `POST /v1/mode` | switch mode |

- **Borrowed, not owned:** each request has a priority and an expiry. When it ends, or the app crashes, the lights return to the current mode.
- **Who wins:** needs-attention alerts, then low battery, then app requests, then the mode.
- **Safe by default:** each app gets its own token, so a random website can't use the API. The API can't see typing or change key mappings, press depth or onboard profiles.

### First two users of the API
- **Claude Code lights** (through its hooks): slow blue while working, amber when it needs you, brief green when done. Several sessions: "needs you" wins.
- **One of Colin's own projects** (to choose), to prove it's easy.

## Build order
Each step ends with something usable, tested on the real devices.

0. **Hardware check:** set one color, one key's color and brightness over the dongle, then restore them. Measure how fast lights can update and the battery cost. This decides whether animations are practical.
1. **Core app:** batteries, low-battery alerts, panel, brightness, color, open at login.
2. **API and command**, then Claude Code lights.
3. **Mouse:** DPI, DPI presets, sleep timer, side button shortcuts.
4. **Modes:** by app and by time.
5. **Switches:** press depth, Rapid Trigger, Snap Tap.
6. **Digging:** key remapping, the dial, onboard profiles.
7. **Extras:** typing stats (counts only, opt-in, kept on this Mac).

Replace MacRazer once step 3 works; until then only one of the two apps should run at a time.

## Hardware safety
- Only commands on an allowlist, each proven by a read before any write.
- Save the current value before the first write; read back after.
- Switch settings go to temporary memory (profile 0) first. Onboard profiles 1-5 are off limits until step 6 and need Colin's OK.
- Never touch firmware.

## Known and unknown
- **Known (read from the keyboard, 2026-12-27):** battery, charging, brightness, effect, sleep timer, polling rate, active profile, per-key press depth.
- **Unknown:** every keyboard write; the press depth scale (raw 76 is 1.2 mm on a Huntsman V3 Pro, but Razer quotes a 2.0 mm default here); whether the keyboard answers the same way over cable or Bluetooth.
- **Mouse:** no lights; 1,000 Hz maximum on its included dongle; needs macOS Input Monitoring permission.

## Open questions
1. Name.
2. Which project should be the first to use the API?
