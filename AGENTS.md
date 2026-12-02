# agent-lume

Install (macOS 13+, Apple Silicon):
- Homebrew: `brew install matthewbmerino/tap/agent-lume`
- One-liner: `curl -fsSL https://raw.githubusercontent.com/matthewbmerino/agent-lume/main/scripts/install.sh | bash -s -- --yes`
- Wire hooks automatically (backup-first, idempotent): `agent-lume setup --yes` (preview first with `agent-lume setup --dry-run`; undo with `agent-lume setup --remove --yes`).

Development:
- Build: `./scripts/build.sh`
- Test: `./scripts/test.sh`
- Run: `./dist/agent-lume notify --agent claude --dry-run`

Rules:
- Public Apple frameworks only. No third-party packages, no private frameworks, no network.
- The overlay stays click-through and never takes focus.
- Tests must not draw, touch the display, or write outside temp directories.
