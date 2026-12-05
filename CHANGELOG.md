# Changelog

All notable changes to agent-lume are documented here. This project follows
[Semantic Versioning](https://semver.org).

## [Unreleased]

### Added

- **True real-path liquid-silk pointer trail (`PointerPathHistory`, `PointerTrailBuffer`, `MetalAura.swift`).**
  The pointer halo now records your actual 24-point mouse path, so S-curves, arcs and sweeps
  leave a real flowing caustic ribbon instead of a synthetic 3-point Bezier. A pure, hermetically
  tested `PointerPathHistory` (`DisplayGeometry.swift`) de-jitters the incoming cursor with an
  8 ms exponential (fast 120 Hz sweeps stay within one frame of the hand), pins node 0 to the
  live tip, samples behind the head every 4 pt (subdividing >24 pt flicks into even samples),
  melts hand tremor with a gentle Laplacian relaxation (`alpha = min(dt × 4.5, 0.12)`), ages
  nodes out at 0.44 s and damps `restAmount` (`tau = 0.14 s`) so stopping and starting are
  butter-smooth. The fixed 416-byte `PointerTrailBuffer` rides at `[[buffer(1)]]` beside the
  untouched 192-byte `CausticUniforms` (zero heap allocation per frame), and `pointerFragment`
  walks the nodes as an exactly C¹ quadratic midpoint spline — razor filament, feathered
  chromatic halo, caustic shimmer flowing down the real arc length in points (never `k / count`),
  four-comparison AABB early-out, zero
  `atan2`. At rest the tail dissolves into a borderless, radially symmetric ember centred on
  the cursor — no ring, no donut, no hard cap (zero orbit, zero jitter). The synthetic
  `organicDrift` / `moveWeight` cross-fade — the source of the reported sideways twitch on
  turns and stops — is gone.
- **`AgentLumeEngine`: a sandbox-pure rendering library (`Sources/AgentLumeEngine/`).**
  `Config`, `DisplayGeometry`, `EdgeAura`, `Haptics`, `MetalAura` and `WindowLocator` now build as their own SwiftPM product — public Apple frameworks only, no `sqlite3`, no `Process`, no `launchctl` — so the rendering engine links cleanly into a sandboxed Mac App Store SwiftUI app. `AgentLumeCore` depends on it and re-exports it from `Exports.swift`, so `import AgentLumeCore` and every existing CLI and test call site is unchanged.
- **Composable surfaces (`AuraSurface`, `PulseConfig.surfaces` / `eventSurfaces`, `ScreenEdgeGlowActuator.Options.surfaces`).**
  One cue can paint several surfaces at once (`["notch", "pointer"]`, `["bezel", "pointer"]`, `["window", "pointer"]`). `.notch` still degrades to the perimeter bezel on a display without a camera housing, but never stacks a second bezel on a screen that already asked for one. Configs that predate the keys decode and paint byte-for-byte as before.
- **`LumePlaybackController` (`LumeSession.swift`).** A `@MainActor` non-blocking playback driver for SwiftUI hosts: the same Metal environment, surface set and shader, advanced by a main-run-loop `Timer`, with a smooth 140 ms dissolve when a cue is stopped or superseded. `DisplayProfile.hasNotchedDisplay` and `DisplayProfile.primaryDisplayAspectRatio` give host schematics the real panel shape.

### Fixed

- **Cursor-stop glitch in the silk trail (`MetalAura.swift`, `PointerKinematicsTests.swift`).**
  Holding the pointer still no longer flickers a ring around the cursor. Three discrete
  quantities were driving continuous light: an 11 pt `backOcclusion` donut punched a dark
  hole in the bloom at the tip, `bestS = (k + s) / count` re-parameterised the whole ribbon
  every time a node aged out (flashing the caustic, the palette and the tail fade together),
  and the degenerate 1-node path rendered a full-brightness halo with `fade = 1.0`. Every
  optical term is now a function of continuous node age and continuous arc length in points
  accumulated from the very nodes being splined, so a pruned node — which already renders
  0.000000 — cannot move one pixel; the ribbon is gated on the still-visible arc
  (`silkArcFade`), and the resting ember is borderless and radially symmetric. Proven
  offscreen on the real GPU: 65 frames of a 120 Hz sweep → dead stop, zero peak-alpha rise,
  ≤ 9.7 % energy step across every frame, ≤ 1 LSB across 23 real prune instants, and a
  strictly monotone radial profile at rest.

## [1.5.0]

### Added

- **Three native light shapes (`--shape bezel|notch|pointer`) (`DisplayGeometry.swift`, `MetalAura.swift`, `EdgeAura.swift`, `Config.swift`).**
  - **`bezel` (default):** Full-perimeter liquid caustic wash around the display glass, curving cleanly around the MacBook camera housing.
  - **`notch`:** Tight local `.statusBar` Metal surface (`305×92 pt` on 14" MacBook Pro — 53× less GPU fill) hugging only the physical camera cutout with concave bezel ears, absolute-pt liquid optics, menu-bar shoulder protection, chin-weighted pooling, and graceful bezel fallback on non-notched displays (clamshell / external monitors).
  - **`pointer`:** Quiet opt-in light that moves with your hand — one singular C∞ quadratic Bézier light-ribbon with continuous head-to-tail palette flow, shared liquid caustic DNA, subtle 3D depth passing behind the cursor, and zero `setFrameOrigin` shear at 120 Hz. Away-wake `revisit` replays automatically upgrade `pointer` glows to `bezel`.
- **Semantic motion choreographies & Light/Dark optics (`MetalAura.swift`, `DisplayGeometry.swift`, `EdgeAura.swift`).**
  - Distinct motion grammar across cues: sleek perimeter wash (bezel) / twin-tendril ear pour (notch) / brushstroke swoop (pointer) on completions; polite double-heartbeat `lub-dub` & breathing geometry on `approval` / `--hold`; lower-weighted crimson recoil on `error`; and Touch ID top-right / head-to-tail emerald `greenlight` sweep on `SIGUSR1`.
  - Live macOS Appearance awareness (`AGENT_LUME_APPEARANCE=light|dark` override) dials back additive white blowout and deepens chromatic contrast over light windows.
- **Window-locked halo (`--display window`) & cinema/presentation etiquette (`WindowLocator.swift`, `DisplayGeometry.swift`, `Runner.swift`, `Presence.swift`).**
  - `--display window` walks the caller's process ancestry via `sysctl` + `CGWindowListCopyWindowInfo` and frames the active agent window with a 12 pt rounded floating halo (falling back to `.cursor` if off-screen).
  - Automatically defers routine completions during full-screen Keynote, PowerPoint, QuickTime, VLC, IINA, and TV presentations (and waits until the presentation exits before `revisit` replays); `approval`, `error`, and `--hold` still break through.
- **Universal harness setup & `agent-lume run` (`Setup/`, `hooks/`, `Runner.swift`, `Commands.swift`).**
  - Added auto-detection, safe merge, and clean `--remove` for **Cursor / Grok Build** (`cursor`, `grok`, `grok-build` → `~/.cursor/hooks.json`), **Gemini CLI** (`gemini`, `gemini-cli` → `~/.gemini/settings.json`, Antigravity Google palette), and **OpenCode** (`opencode`, `open-code` → `~/.config/opencode/plugins/agent-lume.js`).
  - Added `agent-lume run [--min-duration <sec>] [--awake] [--agent <preset>] [--display <target>] [--shape <shape>] -- <command...>` to wrap builds, tests, or deploys while preserving exact exit codes and stdio.
- **Force Touch trackpad haptics (`Haptics.swift`, `Config.swift`).**
  - Subtle native `NSHapticFeedbackManager` ticks: double `.generic` tap on `approval`, `.levelChange` on `error`, `.alignment` on `SIGUSR1` greenlight, silent on routine completions (`"haptics": true|false` in config, `AGENT_LUME_HAPTICS=0|1` override).
- **One-command diagnostics (`StatusReport.swift`, `Commands.swift`).**
  - Added strictly read-only `agent-lume status` / `agent-lume doctor` reporting binary path, dual-install warnings, mode, shape, haptics, login LaunchAgent, live display craft, per-harness hook health (`✓`/`!`/`—`), revisit queue, and awake leases/power.

## [1.4.0]

### Added

- **Mid-flow "user needed" alerts across every harness (`Setup.swift`, `HookPayload.swift`, `main.swift`).**
  - **Antigravity:** `agent-lume setup` (and `boot` self-heal) now wires `PreToolUse` (`ask_question|notify_user|request_user_input`) alongside `Stop`, firing the bright yellow `approval` aura mid-flow and answering `{"decision":"allow"}` on stdout per Antigravity's `PreToolUse` contract.
  - **Claude Code:** wires `PreToolUse` (`AskUserQuestion`) alongside `Stop` and `Notification` (`permission_prompt|elicitation_dialog`) without grafting onto pure-foreign `PreToolUse` groups.
  - **Hermes:** wires the unified observer-only `on_human_input_request` hook alongside `on_session_end` across `~/.hermes/config.yaml`, every `~/.hermes/profiles/*/config.yaml`, and `shell-hooks-allowlist.json`—covering CLI & Gateway approvals, `clarify` questions, sudo prompts, and MCP elicitations.
  - All mid-flow approval alerts break through `calm` mode and queue for `revisit` when you are away.

### Fixed

- **Left-bezel `atan2` shader seam (`MetalAura.swift`).** Replaced the three half-integer angular harmonics (`2.5`, `5.5`, `8.5`) with integer harmonics (`3.0`, `5.0`, `8.0`) so the `±π` wrap along the middle of the left edge is $C^\infty$ seamless, extended the inner early-out fade threshold from `0.16` to `0.22`, and added an integer-harmonic regression test.
- **Exact `argv[0]` hook ownership (`Setup.swift`).** Replaced substring `contains("agent-lume")` matching across JSON, Hermes YAML (including quoted lines with trailing `# comments`), and Hermes allowlists with shell-aware `argv[0]` basename matching so user wrappers mentioning `agent-lume` are never rewritten or removed. Also normalized CRLF configs and scoped Hermes empty-header cleanup strictly to `hooks:`.
- **Hook pipe, signal, and stdin hardening (`Runner.swift`).** `Detacher.spawnProcess` now unconditionally routes stdin/stdout/stderr to `FileHandle.nullDevice` so a detached glow can never hold a harness pipe open; `StdInReader` retries `EINTR` and enforces a 1 MiB payload cap; `SignalTrap` ignores `SIGPIPE` and pre-warms `CancelFlag` before installing handlers; `CLIParser` stops interpreting `-h`/`--help` after `--` (`awake -- make -h`).
- **Overnight sleep `revisit` expiry & locking (`Presence.swift`, `Awake.swift`, `LoginAgent.swift`, `AuraCoordinator.swift`).** `PendingQueue` expiry now uses `min(wallAge, uptimeAge)` so sleeping overnight no longer silently expires queued glows; queue/lease locks fail closed; fixed a `BootRunner` stale-lease self-deadlock (`clearUnlocked()`); battery-floor release clears leases under lock; holder PID checks match binary basename case-insensitively; `cleanStale` reports sweeps truthfully.
- **Short-duration Metal & CoreAnimation fallback parity (`MetalAura.swift`, `EdgeAura.swift`, `Config.swift`).** Fixed `--duration 300` clamping to 1 s in Metal; windows start at alpha `0` to prevent early-cancel flashes; display-link watchdog stays active during fades; `EdgeAura` now supports 140 ms preemption fade, Low Power Mode degradation, repeating `--hold` ribbons, and clean `NSWindow` teardown; `ConfigLoader` decodes `version` leniently so a single typo never discards presets or mode.

## [1.3.3]

### Fixed

- **Antigravity intermediate background yields in `calm` mode (`HookPayload.swift`).**
  Suppresses `Stop` hook payloads carrying an explicit boolean `"fullyIdle": false`
  (or `"fully_idle": false`) so Antigravity no longer glows prematurely while
  background commands or subagents are still running. Real completions
  (`"fullyIdle": true`), `ERROR`, `approval`, and `lively` mode continue to glow.
- **Hermes multi-profile `state.db` fallback & active delegation awareness
  (`HookPayload.swift`).**
  - `HermesSessionLookup.candidateStateDBURLs` now falls back to scanning
    `<hermesRoot>/profiles/*/state.db` (staying hermetic for custom `HERMES_HOME`
    roots), catching profile-scoped subagents and crons even when `profile` is
    omitted from the hook payload.
  - `HermesSessionLookup.lookup` now checks on the same read-only SQLite
    connection for unfinished child rows in `sessions` (`ended_at IS NULL`) and
    in-flight rows in `async_delegations` (`completed_at IS NULL`, non-terminal
    `state`, 1-hour staleness bound), suppressing intermediate parent turns in
    `calm` mode until delegated work finishes.
  - Direct payload inspection now also checks `platform` and `turn_origin` /
    `origin` (such as `background_review`).

## [1.3.2]

### Added

- **Cross-process overlap handoff (`AuraCoordinator.swift`).** Coordinates
  overlapping detached glows via a short-locked `~/.cache/agent-lume/active.json`
  lease with priority rules (`--hold` > `approval` > `error` > completion),
  sleep-safe `systemUptime` staleness checks, and `sysctl` `p_comm` recycled-PID
  protection. Routine completions yield to live holds/approvals; equal-or-higher
  priority glows smoothly preempt the outgoing aura with a 140 ms fast-fade
  instead of stacking full-screen windows.
- **Mid-`--hold` display hot-plug rebuild (`MetalAura.swift`).** Observes
  `NSApplication.didChangeScreenParametersNotification` during `--hold` and
  seamlessly rebuilds overlay windows, `CAMetalLayer`s, and `CADisplayLink`s
  when monitors are attached, detached, or rescaled—preserving hold timing and
  `SIGUSR1`/`SIGTERM` handling.
- **Automatic macOS Low Power Mode citizenship (`DisplayGeometry.swift`,
  `MetalAura.swift`).** When macOS Low Power Mode is active (or
  `AGENT_LUME_LOW_POWER=1`), drops float16 XDR boost back to SDR and caps
  `CADisplayLink` to 30–60 Hz automatically.
- **Dual-install notice (`Setup.swift`).** `agent-lume setup` now notes when a
  second distinct `agent-lume` binary exists in another standard location
  (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`) without modifying it.

### Fixed

- **`--hold` revisit bypass (`Runner.swift`).** Live `--hold` auras now bypass
  `revisit` deferral (matching `calm` mode) so hands-free biometric/confirmation
  sheets never get deferred after 180 s of HID idle.
- **Hermes-as-orchestrator delegation symmetry (`HookPayload.swift`).** Added
  `HERMES_SESSION_ID` to `DelegationFilter.outerOrchestrator` (after
  Antigravity/Claude/Codex/Cursor) and `HERMES_DELEGATED_CHILD_CONTEXT` to
  `isNestedSubagent`.
- **Stale `active.json` login sweep (`LoginAgent.swift`).** `agent-lume boot`
  sweeps dead or recycled-PID aura leases alongside stale `awake` state.

## [1.3.1]

### Added

- **Always-ready macOS login self-heal (`LoginAgent.swift`, `agent-lume boot`).**
  `agent-lume setup` now automatically installs a lightweight one-shot
  `~/Library/LaunchAgents/com.agent-lume.login.plist` (`RunAtLoad = true`, `Aqua`,
  no `KeepAlive`, opt out via `--no-login`; cleanly unloaded and deleted by
  `agent-lume setup --remove`). On every macOS login or reboot it runs
  `agent-lume boot` (~30 ms, exits immediately) to heal drifted or wiped hooks,
  pick up newly added Hermes profiles, clear stale pre-reboot `awake` state
  safely under locks, and resume any unexpired `revisit` glow.

### Fixed

- **Homebrew Cellar path stabilization (`Setup.swift`).** When `agent-lume` runs
  from a Homebrew Cellar path (`/opt/homebrew/Cellar/agent-lume/<ver>/bin/agent-lume`),
  `setup` and `boot` now write the stable `/opt/homebrew/bin/agent-lume` symlink
  so `brew upgrade` never leaves hooks or LaunchAgents pointing at a deleted
  version directory.

## [1.3.0]

### Added

- **Notch-aware & per-display bezel geometry (`DisplayGeometry.swift`).** Reads
  `NSScreen.safeAreaInsets` and `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` so the
  Metal aura curves smoothly around the MacBook camera notch with concave shoulder
  fillets and a refined top-center spill, while external monitors get tight,
  physically appropriate square-bezel corners.
- **Liquid Retina XDR / Display P3 optics.** Activates `.rgba16Float`,
  `wantsExtendedDynamicRangeContent`, and `extendedLinearDisplayP3` on EDR-capable
  panels with perceptual `srgbToLinear` conversion and a restrained highlight-only
  lift (capped at `1.75×`) so rich brand palettes never wash out and SDR monitors
  stay untouched.
- **Per-surface hardware vsync (`CADisplayLink`).** Uses `NSWindow.displayLink` on
  macOS 14+ (matching 120 Hz ProMotion and 60 Hz external displays independently,
  paired with a stall watchdog and a clean macOS 13 fallback) instead of a fixed
  8 ms polling loop.
- **Automatic macOS etiquette.** Overlay windows now default to
  `window.sharingType = .none` so personal glows never leak into Zoom/Meet screen
  shares or recordings (opt in via `AGENT_LUME_SHARE_VISIBLE=1`), and automatically
  honor macOS **Reduce Motion** (`accessibilityDisplayShouldReduceMotion`) with a
  calm, motionless perimeter fade in both Metal and CoreAnimation fallback paths.

### Fixed

- **Hermes gateway `calm`-mode suppression.** When Hermes executes delegated
  `--oneshot`, `subagent`, or `cron` runs inside its long-lived background gateway
  daemon (which does not inherit caller env vars like `ANTIGRAVITY_AGENT`),
  `hook-hermes` now performs a read-only `SQLite3` lookup against
  `$HERMES_HOME/state.db` by `session_id` (plus payload `kanban_task_id` /
  `parent_session_id` checks) to silence automated/delegated runs in `calm` mode
  while keeping interactive Hermes sessions (`desktop`, `gui`, `cli`, `local`,
  `telegram`) glowing normally.

## [1.2.1]

### Added

- **Persistent `--hold` glow (`agent-lume notify --hold`).** Keeps the 120 Hz Metal
  edge aura gently breathing until signalled: `SIGTERM`/`SIGINT` smoothly dissolves
  the current color over 280 ms, while `SIGUSR1` fluidly morphs the running shader
  into a bright greenlight approval sweep before dissolving out—designed for
  live biometric confirmation pairings such as `agent-enclave`.
- `--hold` notifications always break through `calm` mode so interactive confirmation
  sheets are never silenced.

## [1.2.0]

### Added

- **Calm vs. lively mode (`agent-lume mode calm|lively`).** `calm` (default) mutes
  delegated child agents and nested subagents (detected automatically via inherited
  orchestrator environment and hook payloads) so only the top-level agent glows when
  the full job finishes; `approval` prompts always break through. `lively` glows on
  every agent completion. Interactive `agent-lume setup` lets you choose with a brief
  explainer (or pass `--mode calm|lively`).
- **Sleep / away revisit.** When you are locked, asleep, off-console or idle past
  a threshold, `notify` no longer paints into an empty room. The glow is queued in
  `~/.cache/agent-lume/pending.json` and replayed by a single background waiter the
  moment the screen wakes or unlocks. Approvals outrank errors, which outrank
  completions; the queue is deduplicated per agent, capped at 8 entries and expires
  after 8 hours.
- **`agent-lume revisit status | replay | clear | watch`.**
- **Display targeting.** `--display all|cursor|main` on `notify` and `showcase`, plus
  a `display` key in `config.json`. `cursor` follows the pointer's display.
- **`agent-lume awake`** — safe, battery-aware keep-awake assertions:
  `start | stop | status | clear | hold`, and
  `agent-lume awake [--ttl <sec>] [--min-battery <pct>] -- <command...>` to hold
  `PreventUserIdleSystemSleep` only while a command runs. Leases are refcounted per
  session and expire on their own; the floor releases the assertion (never kills the
  child) when the battery drops below it.
- New `config.json` blocks: `display`, `revisit { enabled, idleSeconds, maxWaitSeconds }`
  and `awake { ttlSeconds, minBatteryPercent }`.
- New notify flags: `--display`, `--revisit`, `--no-revisit`, `--revisit-idle`.

### Changed

- `notify --dry-run` now reports `display=` and `revisit=` alongside the palette plan.
- `agent-lume version` reports `1.2.0`.

### Notes

- v1.1.0 `config.json` files decode unchanged; the new keys are optional and default
  to `display: all`, revisit on after 180s idle, 1 hour TTL and a 20% battery floor.
- Public Apple frameworks only: AppKit, CoreGraphics, CoreImage, QuartzCore, Metal and
  IOKit. No third-party packages, no network, no telemetry.

## [1.1.0]

- One-command `agent-lume setup` for Claude Code, Antigravity, Codex and Hermes
  (backup-first, idempotent, `--remove` to undo), plus the Homebrew tap and the
  checksum-verified curl installer.
- `approval` preset and a Claude Code permission-prompt hook.

## [1.0.0]

- Metal edge aura with a CoreAnimation fallback, nine presets, `notify`, `showcase`,
  `hook-agy` and `hook-hermes`.
