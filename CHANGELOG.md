# Changelog

All notable changes to agent-lume are documented here. This project follows
[Semantic Versioning](https://semver.org).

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
