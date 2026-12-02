# agent-lume

A glow around the edge of your screen when an AI coding agent finishes, needs approval, or fails.

Native Swift. No dependencies, no network, no telemetry.

![Seven presets: Antigravity / Gemini CLI, Claude Code, Codex, Grok Build, Hermes, Approval needed, Error state](assets/presets.png)

[Seven effects, 16 seconds](assets/demo.mp4)

## Install

macOS 13 or later, Apple Silicon.

**Homebrew** (recommended):

```bash
brew install matthewbmerino/tap/agent-lume
```

**One-line installer** (verifies the SHA-256 checksum):

```bash
curl -fsSL https://raw.githubusercontent.com/matthewbmerino/agent-lume/main/scripts/install.sh | bash -s -- --yes
```

**Or just ask your agent:**

> Install agent-lume from https://github.com/matthewbmerino/agent-lume and run `agent-lume setup --yes`

Build from source instead: `git clone https://github.com/matthewbmerino/agent-lume.git && cd agent-lume && ./scripts/install.sh --from-source`

## Setup

```bash
agent-lume setup           # auto-detects Claude Code, Antigravity, Codex & Hermes
agent-lume setup --remove  # cleanly remove hooks anytime
```

`setup` merges into each agent's own config, leaves existing hooks alone, and backs the file up to `.bak-agent-lume` before touching it. Add `--dry-run` to see the plan without writing, or name agents explicitly: `agent-lume setup claude codex`.

Prefer to wire the hooks yourself? Each file in [`hooks/`](hooks) is safe to merge by hand:

**Antigravity**: merge [`hooks/antigravity-hooks.json`](hooks/antigravity-hooks.json) into `.agents/hooks.json`.

**Claude Code**: merge [`hooks/claude-code-hooks.json`](hooks/claude-code-hooks.json) into `~/.claude/settings.json`.

**Codex**: merge [`hooks/codex-hooks.toml`](hooks/codex-hooks.toml) into `~/.codex/config.toml`.

**Hermes**: merge [`hooks/hermes-hooks.yaml`](hooks/hermes-hooks.yaml) into `~/.hermes/config.yaml`.

Each hook calls `--detach`, prints `{}` to stdout and exits 0, so it never holds up the agent.

## Use

```bash
agent-lume notify --agent claude
agent-lume notify --agent error
agent-lume showcase
```

`notify` draws once and exits. Add `--detach` to return immediately, or `--dry-run` to print the resolved plan without drawing.

## Presets

| Agent | Aliases | Colors |
| :--- | :--- | :--- |
| `antigravity` | `agy` | Google spectrum |
| `gemini` | `gemini-cli`, `google` | Same as Antigravity |
| `claude` | `claude-code`, `anthropic` | Anthropic terracotta |
| `codex` | `chatgpt`, `openai` | OpenAI indigo |
| `grok` | `grok-build`, `xai`, `cursor` | Eclipse monochrome |
| `hermes` | | White and electric blue |
| `approval` | `attention`, `waiting`, `input` | Bright yellow, 2400 ms |
| `error` | | Deep crimson alert, 2400 ms |
| `custom` | | Your own palette |

Custom palette and duration:

```bash
agent-lume notify --agent custom --colors '#FF9F0A,#FFD60A' --duration 2600
```

## How it works

A borderless, click-through window on each display holds a full-screen `CAMetalLayer`. A fragment shader finds the rounded screen edge, samples the palette around the perimeter and paints a moving ribbon with a rim light. It runs at the display's refresh rate, up to 120 Hz on ProMotion. If Metal is unavailable, the same palette is drawn with CoreAnimation instead. The window never takes focus and closes itself.

## Development

```bash
./scripts/build.sh             # dist/agent-lume
./scripts/test.sh              # 40 cases, 513 assertions
python3 Tools/make_assets.py   # rebuild README assets
```

The build script uses SwiftPM when it works and falls back to `swiftc` on Command Line Tools installs with a broken PackageDescription library. CI runs `swift test` on macOS.

## License

MIT
