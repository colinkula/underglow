# Underglow

A small Mac menu bar app for the Razer Reclusa Mini 65% keyboard and DeathAdder V3 HyperSpeed mouse: battery levels, keyboard lights, how far keys press, mouse speed, side buttons and better wheel scrolling. Early version; see [PLAN.md](PLAN.md) for what's next.

Unofficial. Not affiliated with Razer. No accounts, no telemetry, no network use.

## For other programs
Other projects can use the lights with the `underglow` command or a private local socket: see [docs/API.md](docs/API.md). It also shows what Claude Code is doing.

## Build
Needs macOS 14 or later and the Command Line Tools (no Xcode).

```sh
scripts/setup-signing.sh        # once: a local signing certificate, locked in its own keychain
scripts/build-app.sh --install  # build, install to ~/Applications, open
scripts/test.sh                 # tests, no hardware needed
```

With the keyboard connected, `~/Applications/Underglow.app/Contents/MacOS/Underglow --check` tests it for real and puts its lighting back. For the mouse, see `runMouse` in `HardwareCheck.swift`. `--snapshots <folder>` draws the windows with made-up values.

## Good to know
- Each build asks for your Mac password to unlock the signing key. Click **Allow**, not Always Allow: anything that can use that key could pass itself off as Underglow and get its permissions.
- The mouse needs **Input Monitoring** (System Settings › Privacy & Security). macOS requires it to talk to a mouse. Underglow doesn't read typing. While the Razer keyboard's lights are out it listens for the one key that brings them back, to start the light ring there, then stops. That isn't kept.
- The scrolling and side button options need **System & App Protection Override** (called Accessibility before macOS 27.3), and only if you turn them on. That permission is broad: macOS has no narrower one for changing scroll events. Underglow receives scroll events, plus the side buttons if you give them an action. Never keys or ordinary clicks.
- Lighting goes to the keyboard's temporary memory. Its saved lighting is never changed. How far keys press is temporary too, and Underglow sets it again when needed. Mouse speed and sleep time are saved on the mouse.
- Every command it can send is listed in `Sources/UnderglowCore/Report.swift`. Nothing can write firmware or saved profiles.

## License and credits
GPL-3.0-or-later. The device protocol comes from [OpenRazer](https://github.com/openrazer/openrazer), with help from [MacRazer](https://github.com/SorcRR/MacRazer) and [huntsman-for-mac](https://github.com/samir777-eng/huntsman-for-mac).
