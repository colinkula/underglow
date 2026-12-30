# Underglow: plan

A small, Mac-style menu bar app for a Razer Reclusa Mini 65% keyboard and DeathAdder V3 HyperSpeed mouse. It also lets Colin's other projects use the keyboard lights through a simple local API.

**Status:** everything Colin wants so far is built and in use, 2026-12-27. Next: use it for a while, then Disc Music lights if wanted.

## What matters most
1. **Smooth:** reacts right away, never stutters, recovers by itself after sleep or a replug.
2. **Simple:** the panel has only what's used weekly. Everything else is in Settings with good defaults.
3. **Safe:** no accounts, no telemetry, never sees typing, never touches firmware.

## Decisions
- For Colin first; open source on GitHub, GPL-3.0-or-later (lets us reuse MacRazer and huntsman-for-mac code, with credit).
- Native Swift/SwiftUI, plain Mac look, light and dark. Built with the Command Line Tools and the macOS 26 SDK.
- One app process owns the devices. The panel, the command and other projects all ask it.

## Features
| Area | Included | Later, if wanted |
| --- | --- | --- |
| Batteries | both levels in the menu bar, low alerts | time remaining, "charge tonight" |
| Scrolling | mouse-only direction, **steady scrolling** (same distance per wheel click) | per-app speed |
| Lights | color, brightness, effects, one speed slider for Wave, Breathe and Spectrum, per-key, off when the display sleeps | album colors from Disc Music |
| Claude Code | working / needs you / done | click to jump to that session |
| API | lights, progress bar, status; `underglow run -- <command>` shows progress, then green or red | |
| Mouse | DPI, DPI presets, sleep timer, side buttons | per-app DPI |
| Modes | Everyday, Night, your own; automatic or manual | |
| Keyboard | press depth, key remapping | Rapid Trigger, Snap Tap, the dial, onboard profiles |

Cut: typing stats (would need to watch keystrokes). Focus is no longer a default mode: with Terminal and editors as the trigger it would nearly always be on.

## What the screen looks like
1. **Menu bar:** both battery levels.
2. **Panel:** batteries, mode (Auto or a choice), brightness, color, DPI.
3. **Settings:** Mouse, Keyboard (a picture; click a key), Modes, Connected apps.

Permissions are asked for only when a feature needs them, with one plain sentence about why.

## Smoothness
Measured 2026-12-27 on the dongle, in temporary memory: one color 7 ms (median), one full per-key frame 12 ms (median, 26 ms worst), about 80 frames a second, no failures in 2,405 row writes. Colin saw the colors change.

Through the app itself: slider drag, 240 writes, 6.6 ms median, 9.0 ms for 95%, no failures.

- One worker per device, never on the main thread. Newest value wins; old queued ones are dropped.
- The screen updates at once, confirms in the background, and goes back with a quiet message if it failed.
- User actions go before battery checks.
- Wake and replug: react to the device arriving, reopen, then apply the current look once.
- Animate at 30 frames a second at most, and only while something is moving. Prefer the keyboard's own effects to save battery.

| Measure (95% of the time) | Target |
| --- | --- |
| Panel opens | 100 ms |
| Command returns | 50 ms |
| Request to light change | 50 ms |
| Lights back after wake or replug, once the keyboard answers | 2 s |
| Delay added to scrolling | 1 ms |
| CPU when idle | under 0.1% |

## Modes
A mode is a named set of lights and when it turns on: at set times, with certain apps, or only when picked. It starts with Everyday (your usual lights) and Night (dim amber, 10 PM to 7 AM).

- **Auto** picks a mode for the app in front, then for the time, then Everyday.
- Picking a mode by hand keeps it until Auto is chosen again.
- Changing the lights in the panel changes the mode that's on, so there's no separate editor.
- Modes don't change mouse speed yet.

## Who gets the lights
1. "Needs you" alerts
2. Other app requests, newest first
3. The current mode

- Low battery flashes briefly, then stays in the menu bar only.
- Changing your own lights while an app is using them shows yours for 3 seconds.
- Requests belong to an app **and session**, and expire. A crashed app can't keep the lights.
- Several Claude sessions: "needs you" wins, then "working", then "done".

## Security
| Risk | Defence |
| --- | --- |
| Websites calling the API | No network port. A Unix socket in a folder only this user can open; browsers can't reach it |
| Another program on this Mac misusing it | The API only does lights, status and modes. No raw commands, press depth, remapping or profiles |
| Another program posing as Underglow to get its permissions | The signing key is locked; its password is in the login keychain and macOS asks Colin each time it's used. The hardened runtime blocks code injection |
| Floods or bad input | Limits on size, rate, number of requests and how long they last; strict checks |
| The scroll feature seeing too much | It receives scroll events and chosen mouse buttons only, never the keyboard; nothing is logged; on any fault, scrolling goes back to normal |
| The log giving something away | Events only: never keys pressed, text, prompts, or which app is in front. Only this user can open it, it stays on this Mac, and the API can't read it |
| Damaging the keyboard | Allowlist of commands; temporary memory first; saved profiles need Colin's OK; no firmware |

### Can a program using the API get Underglow's permissions?
Checked 2026-12-27: no way found. The API only accepts lights and status requests, and macOS ties permissions to Underglow's signature.

| Tried | Result |
| --- | --- |
| Loading code into Underglow | blocked by macOS |
| A copy with the same name, signed differently | doesn't match the permission's identity |
| Attaching a debugger | refused |
| Reading the signing key's password silently | refused |
| 20,000 broken requests (now a test) | no crash; nothing outside the limits accepted |
| The `underglow` command | a separate program without the permissions |

Keep it that way: side buttons choose from a fixed list, with no "run a command" or "type text" option, and the API must never set them.

## Steps
Each one ends with something usable, tested on the real devices.

- [x] **0a. Light test:** colors and per-key frames accepted in temporary memory; the saved effect was unchanged.
- [ ] **0b. Rest of the hardware check:** find the row/column of each key; unplug/sleep behaviour; battery cost of animation.
- [x] **1. Core app:** stable signing so permissions survive rebuilds, device workers, batteries, brightness, color, panel, open at login. Detects MacRazer and offers to quit it (two apps can read each other's replies). *Still to check: panel opening time, sleep/wake and replug, login item, low battery alert.*
- [x] **2. Scrolling:** direction and steady scrolling, mouse only. It changes any ordinary mouse wheel, not just this mouse.
- [x] **3. API, command, Claude Code lights,** and a finished `docs/API.md`. Per-key lights through the API wait for the key map in 0b.
- [x] **4. Mouse:** DPI, the DPI button's steps, sleep timer, side buttons. Checked on the mouse except the side buttons, which Colin still has to try. MacRazer is deleted.
- [x] **5. Modes:** Everyday, Night, your own, by time or app; lights off with the display. Still to check: a real display sleep and wake.
- [x] **6a. Key positions:** all 67 keys mapped with Colin and built in as the default; `underglow keys` works.
- [x] **6b. Press depth:** a light-to-firm slider for the whole keyboard or chosen keys, with a picture and a reset. Temporary memory only; Underglow sends it again after the keyboard restarts. Checked on the keyboard.
- [x] **6d. Sleep and wake:** Underglow asks the keyboard about 3 times a second from just before its sleep timer runs out until someone types, so any key plays the wake animation: a ring from the key being held, or from the middle; a ring of light on waking, a fade before sleeping, and a sleep timer up to 1 hour. Still to check: a real sleep and wake with the animations, and that it really stays awake past 15 minutes.
  - Measured: battery reads and light changes don't keep the keyboard awake; it remembers lights and press depth while asleep; asking doesn't reset macOS's idle time; watching uses about 0.25% of a core while it sleeps; the key that wakes it never reaches the Mac.
  - So for short breaks the lights rest instead: they go out after 5 minutes without typing while the keyboard stays awake, and the ring starts from the exact key. Real sleep comes much later. Other apps can still use the lights while resting.
- [x] **6e. Light speed:** at the middle of the slider the keyboard runs its own Breathe and Spectrum. Anywhere else Underglow draws them, up to 40 steps a second and never faster than one pulse a second. It draws pictures, because the keyboard accepts a fast stream of solid effects but doesn't show them. Still to measure: keyboard battery (each reading is logged with whether it was drawing). The ring has its own speed in Settings; Claude's pulses stay fixed.
- [x] **6f. Charging:** a bolt in the menu bar and "Charging" in the panel. While someone is at the Mac, Underglow asks about the cable every 5 s (keyboard) or 15 s (mouse). The keyboard sometimes claims a false "100%, not charging", so rises faster than about 2% a minute aren't believed.
- [x] **6g. Log:** what happened, in `~/Library/Logs/Underglow` for 14 days, with `underglow log` to look up a moment and a button in Settings to mark one. See docs/API.md.
- [x] **6h. Replugging:** a dongle is there before its mouse has linked up, so Underglow asks every second for up to 30 s after a plug or wake, and shows "Connecting…" with the last level. After that it asks every 5 s, only while the pointer moves.
- [x] **6f. Smooth changes:** steady colors blend; moving effects dip to dark and come back; modes take a second. Only rows that changed are sent, which cut a drawn step from 59 to 12 ms (40 a second).
- **6c. On hold:** key remapping (Colin decided against it for now), Rapid Trigger, Snap Tap, the dial, saved profiles.

Every step finishes with: tests pass, targets above measured, a security look at anything new, and a UI check in light and dark.

## Known and unknown
- **Known:** battery, charging, brightness, effect, sleep timer, polling rate, active profile and per-key press depth can be read; colors and per-key frames can be written.
- **Press depth:** can be changed per key in temporary memory (tested on W, then restored; the saved profile didn't change).
- **Unknown:** the press depth scale (raw 76 is 1.2 mm on a Huntsman V3 Pro, but Razer quotes a 2.0 mm default here); behaviour over cable or Bluetooth; how well steady scrolling works in every app.
- **Mouse:** speed, button steps and sleep time are saved on the mouse, as Razer's software does; no lights; 1,000 Hz maximum on its included dongle.

## Scroll direction
The usual mouse behaviour, and the default for step 2: roll the wheel toward you and you move down the page. One switch flips it.

## Open question
Which of Colin's projects uses the lights first? Suggested: Disc Music, with album colors.
