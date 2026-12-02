# Changelog

All notable changes to agent-lume are documented here. This project follows
[Semantic Versioning](https://semver.org).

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
