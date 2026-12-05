# agent-lume

**A quiet signal for deep work.**

## Ethos — The Lume on a Dial

Just as the lume of a dive watch lets a diver track time and air in the dark without breaking the dive, `agent-lume` is a silent, peripheral status instrument built into the glass of a Mac. Every design, code, and copy decision is judged against five principles:

1. **Inform, never interrupt.** Banners demand dismissal; chimes assume the room is yours; tab-checking breaks focus. `agent-lume` speaks in quiet light, then vanishes — no banners, no sounds, no badges, no popups, no resident daemon.
2. **Calm alertness.** Peaceful enough never to startle, legible enough that a finished run, a waiting approval, or a failure never stalls unnoticed.
3. **Beauty born from purpose.** Light is treated as a physical material at home on Apple hardware — never decoration or RGB spectacle. One optical language across every surface (`bezel` is the room, `notch` is the hardware, `window` is the task, `pointer` is the hand), attuned to XDR / Display P3, ProMotion, Light and Dark Mode, Reduce Motion, Low Power Mode, full-screen presentations, and screen shares.
4. **Less, but better.** Every flag, cue, pixel, and word of copy must earn its place. Refuse widgets, click targets, text overlays, always-on HUDs, sound effects, and anything that turns ambient light into an app.
5. **Respect the user and the machine.** Zero network, zero telemetry, zero third-party dependencies, zero Accessibility or Input Monitoring permissions. Click-through, never takes focus, one calm signal at a time.

## Install (macOS 13+, Apple Silicon)

- Homebrew: `brew install matthewbmerino/tap/agent-lume`
- One-liner: `curl -fsSL https://raw.githubusercontent.com/matthewbmerino/agent-lume/main/scripts/install.sh | bash -s -- --yes`
- Wire hooks automatically (backup-first, idempotent): `agent-lume setup --yes` (preview with `agent-lume setup --dry-run`; undo with `agent-lume setup --remove --yes`; inspect health with `agent-lume status`).

## Development & Verification Gates

- Build (0 warnings): `./scripts/build.sh --clean`
- Test (hermetic): `./scripts/test.sh`
- macOS 13 parity: `swiftc -target arm64-apple-macosx13.0 -swift-version 5 -typecheck Sources/AgentLumeEngine/*.swift Sources/AgentLumeCore/*.swift Sources/AgentLumeCore/Setup/*.swift`
- Offscreen renderer parity: `swiftc -typecheck Tools/DemoFrames/main.swift Sources/AgentLumeEngine/*.swift Sources/AgentLumeCore/*.swift Sources/AgentLumeCore/Setup/*.swift`
- Smoke check: `./dist/agent-lume notify --agent claude --dry-run`

## Engineering Rules

- Public Apple frameworks only. No third-party packages, no private frameworks, no network, no `CGEventTap` / global input monitors.
- Overlays stay click-through (`ignoresMouseEvents = true`), invisible in screen shares (`sharingType = .none`), and never take focus.
- Keep functions small and readable (`< 90` lines), with zero compiler warnings and no `fatalError`, `try!`, or `as!`.
- Keep `CausticUniforms` (192 bytes, buffer 0) and `PointerTrailBuffer` (416 bytes, buffer 1) in lockstep across `MetalAura.swift` (Swift + MSL) and `Tools/DemoFrames/main.swift`.
- Tests must stay strictly hermetic: never draw to the screen, touch live user configs, or write outside temporary directories.
