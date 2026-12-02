# agent-lume

A glow around the edge of your screen when an AI coding agent finishes, needs approval, or fails.

Native Swift. No dependencies, no network, no telemetry.

![Seven presets: Antigravity / Gemini CLI, Claude Code, Codex, Grok Build, Hermes, Approval needed, Error state](assets/presets.png)

[Seven effects, 16 seconds](assets/demo.mp4)

## Install

macOS 13 or later, Apple Silicon.

```bash
curl -fsSL https://github.com/matthewbmerino/agent-lume/releases/latest/download/agent-lume-macos-arm64.tar.gz | tar xz -C /tmp
install -m 755 /tmp/agent-lume ~/.local/bin/agent-lume
```

Or build from source:

```bash
git clone https://github.com/matthewbmerino/agent-lume.git
cd agent-lume
./scripts/install.sh --from-source
```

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

## Hooks

Each hook calls `--detach`, prints `{}` to stdout and exits 0, so it never holds up the agent.

**Antigravity**: merge [`hooks/antigravity-hooks.json`](hooks/antigravity-hooks.json) into `.agents/hooks.json`.

**Claude Code**: merge [`hooks/claude-code-hooks.json`](hooks/claude-code-hooks.json) into `~/.claude/settings.json`.

**Codex**: merge [`hooks/codex-hooks.toml`](hooks/codex-hooks.toml) into `~/.codex/config.toml`.

**Hermes**: merge [`hooks/hermes-hooks.yaml`](hooks/hermes-hooks.yaml) into `~/.hermes/config.yaml`.

## How it works

A borderless, click-through window on each display holds a full-screen `CAMetalLayer`. A fragment shader finds the rounded screen edge, samples the palette around the perimeter and paints a moving ribbon with a rim light. It runs at the display's refresh rate, up to 120 Hz on ProMotion. If Metal is unavailable, the same palette is drawn with CoreAnimation instead. The window never takes focus and closes itself.

## Development

```bash
./scripts/build.sh             # dist/agent-lume
./scripts/test.sh              # 26 cases, 301 assertions
python3 Tools/make_assets.py   # rebuild README assets
```

The build script uses SwiftPM when it works and falls back to `swiftc` on Command Line Tools installs with a broken PackageDescription library. CI runs `swift test` on macOS.

## License

MIT
