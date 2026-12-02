# agent-lume

Build: `./scripts/build.sh`
Test: `./scripts/test.sh`
Run: `./dist/agent-lume notify --agent claude --dry-run`

Rules:
- Public Apple frameworks only. No third-party packages, no private frameworks, no network.
- The overlay stays click-through and never takes focus.
- Tests must not draw or touch the display.
