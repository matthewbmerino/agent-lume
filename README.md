# agent-lume

A quiet signal for deep work. Lights the edge of your Mac screen when a coding agent finishes, needs input, or fails, then fades.

Native Swift and Metal, no dependencies. It traces the bezel and MacBook notch at up to 120 Hz on ProMotion, and stays hidden from screen shares.

> **Want the Mac app?** It is free and Apple-notarized: [matthewmerino.com/agent-lume](https://matthewmerino.com/agent-lume/) or `brew install --cask matthewbmerino/tap/agent-lume`. This repo holds the open-source CLI and the Metal engine (`AgentLumeEngine`).

![Four views of agent-lume: Screen edge (Antigravity), Camera notch, Active window (Hermes), and Light Mode](assets/hero.png)

<details>
<summary>Watch 15-second demo</summary>

![agent-lume demo: screen edge, camera notch, active window, pointer ribbon, waiting on you, error, and native Mac app](assets/demo.gif)

[Download full-resolution 60 fps MP4](assets/demo.mp4)

</details>

## Install

### Mac App (Free, Apple-notarized)

macOS 14 or later, Apple Silicon. Menu bar app with one-click agent setup and automatic updates. It asks for no Screen Recording, Accessibility, Local Network, or iCloud permissions, so it runs on a work laptop.

- **Direct download:** [matthewmerino.com/agent-lume](https://matthewmerino.com/agent-lume/)
- **Homebrew Cask:**
  ```bash
  brew install --cask matthewbmerino/tap/agent-lume
  ```

### Open-source CLI

macOS 13 or later, Apple Silicon.

**Homebrew:**

```bash
brew install matthewbmerino/tap/agent-lume
```

**One-line installer** (verifies the SHA-256 checksum):

```bash
curl -fsSL https://raw.githubusercontent.com/matthewbmerino/agent-lume/main/scripts/install.sh | bash -s -- --yes
```

**Or ask your agent:**

> Install agent-lume from https://github.com/matthewbmerino/agent-lume and run `agent-lume setup --yes`

**From source:** `git clone https://github.com/matthewbmerino/agent-lume.git && cd agent-lume && ./scripts/install.sh --from-source`

## Setup

```bash
agent-lume setup           # auto-detects Claude Code, Antigravity, Codex, Grok Build, Hermes, Gemini CLI & OpenCode
agent-lume setup --remove  # remove hooks anytime
agent-lume status          # one-screen, read-only health check (alias: doctor)
```

`setup` merges into each agent's own config and leaves existing hooks alone. Every file it edits is backed up to `.bak-agent-lume`. It also installs a one-shot login LaunchAgent (`com.agent-lume.login`) so hooks rebuild after a reboot without a resident daemon. Pick `calm` (default) or `lively`. Add `--dry-run` to preview, `--no-login` to skip the LaunchAgent, or `--mode lively --yes` for a non-interactive run. To name agents explicitly: `agent-lume setup antigravity claude codex grok hermes`.

## Calm vs. lively mode

If one agent delegates to others, for example Antigravity spawning Hermes workers, pick how much the screen should do:

```bash
agent-lume mode calm       # default: only the top-level agent glows when the full job finishes
agent-lume mode lively     # every agent and delegated subagent glows as it finishes
agent-lume mode            # show the active mode
```

Approvals (`approval` yellow) always break through in both modes, so a prompt never stalls silently.

To wire the hooks yourself, each file in [`hooks/`](hooks) is safe to merge by hand:

**Antigravity**: merge [`hooks/antigravity-hooks.json`](hooks/antigravity-hooks.json) into `~/.gemini/config/hooks.json`. It wires `PreToolUse` (`ask_question|notify_user|request_user_input`) and `Stop`.

**Claude Code**: merge [`hooks/claude-code-hooks.json`](hooks/claude-code-hooks.json) into `~/.claude/settings.json`. It wires `Stop`, `Notification`, and `PreToolUse` (`AskUserQuestion`).

**Codex**: merge [`hooks/codex-hooks.toml`](hooks/codex-hooks.toml) into `~/.codex/config.toml`.

**Hermes**: merge [`hooks/hermes-hooks.yaml`](hooks/hermes-hooks.yaml) into `~/.hermes/config.yaml`. It wires `on_session_end` and the observer-only `on_human_input_request` (approvals, `clarify`, sudo prompts, MCP elicitations).

**Cursor / Grok Build**: merge [`hooks/cursor-hooks.json`](hooks/cursor-hooks.json) into `~/.cursor/hooks.json`.

**Gemini CLI**: merge [`hooks/gemini-cli-hooks.json`](hooks/gemini-cli-hooks.json) into `~/.gemini/settings.json`.

**OpenCode**: drop [`hooks/opencode-plugin.js`](hooks/opencode-plugin.js) into `~/.config/opencode/plugins/agent-lume.js`.

Each hook answers on stdout and exits 0 at once: Antigravity's `PreToolUse` returns `{"decision":"allow"}`, every other event returns `{}`. The glow is drawn by a detached child, so the agent is never held up. Mid-flow questions in any harness fire the `approval` glow, which breaks through `calm` mode.

## Use

```bash
agent-lume notify --agent agy
agent-lume notify --agent claude --shape notch      # hug only the MacBook camera notch
agent-lume notify --agent claude --shape pointer    # ribbon that follows the cursor
agent-lume notify --agent claude --display window   # halo around the calling app's window
agent-lume run --min-duration 20 --awake -- make    # wrap any command & glow on exit
agent-lume status                                   # read-only diagnostics (alias: doctor)
agent-lume showcase [--shape bezel|notch|pointer]
```

`notify` draws once and exits. Add `--detach` to return immediately, or `--dry-run` to print the resolved plan without drawing.

- `--display all|cursor|main|window` picks the target: every screen (default), the display under the pointer, the main display, or a floating halo around the calling agent's own window.
- `--shape bezel|notch|pointer` picks the light footprint: the full screen edge (default), a tight halo around the camera notch (falls back to `bezel` on external and clamshell displays), or a single C∞ Bézier ribbon that moves with the cursor (replays as `bezel` after sleep).
- `agent-lume run` keeps your command's exact exit code and stdio, and glows your preset on success or `error` on failure.
- Approvals, errors, and Touch ID prompts (`--hold` + `SIGUSR1`) add Force Touch trackpad haptics. Turn them off with `"haptics": false` or `AGENT_LUME_HAPTICS=0`. Completions hold while Keynote, PowerPoint, QuickTime, VLC, IINA, or Apple TV is full-screen.

## Away and sleep

If your Mac is locked, asleep, or idle when a run finishes, agent-lume holds the glow and replays it when you come back.

```bash
agent-lume revisit status   # queued glows, waiter state
agent-lume revisit replay   # paint it now
agent-lume revisit clear    # drop the queue
agent-lume notify --agent claude --no-revisit          # always glow immediately
agent-lume notify --agent claude --revisit-idle 60     # away after 60s idle (0 = only when locked)
```

One waiter replays the highest-priority glow (approval, then error, then completions) and drops the backlog. Glows older than 8 hours expire.

## Stay awake

Keep the Mac awake while a long agent run finishes, down to a battery floor.

```bash
agent-lume awake -- ./run-long-task.sh        # hold only while the command runs
agent-lume awake start --ttl 1800             # hold for 30 minutes
agent-lume awake start --session ci --ttl 7200 --min-battery 30
agent-lume awake status
agent-lume awake stop --session ci
```

The assertion is `PreventUserIdleSystemSleep`, refcounted per session and released as soon as the TTL expires, the battery drops below the floor, or the last lease is removed. `awake -- <command>` holds until the command exits; pass `--ttl` to cap it. When the floor trips, the sleep assertion drops but your command keeps running. Desktop Macs and AC power ignore the floor, `--min-battery 0` opts a session out entirely, and leases are keyed by `--session` (default `default`), so concurrent agents should pass their own id.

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

Each display gets a borderless, click-through window holding a full-screen `CAMetalLayer`. A fragment shader traces the rounded bezel, around the camera notch on notched panels, samples the palette along the perimeter, and paints a moving caustic ribbon with a rim light. EDR displays render in `extendedLinearDisplayP3` float16 with a specular lift; SDR displays and Low Power Mode stay in sRGB. `CADisplayLink` paces each display at its native rate, up to 120 Hz on ProMotion and 60 Hz in Low Power Mode. Overlapping glows share one window. The window never takes focus, is hidden from screen shares (`sharingType = .none`), follows Reduce Motion, and closes itself. If Metal is unavailable, the same palette is drawn with CoreAnimation.

## Configuration

`agent-lume config init` writes `~/.config/agent-lume/config.json`. Every block is optional; missing keys fall back to the defaults below.

```json
{
  "mode": "calm",
  "shape": "bezel",
  "display": "all",
  "haptics": true,
  "revisit": { "enabled": true, "idleSeconds": 180, "maxWaitSeconds": 28800 },
  "awake": { "ttlSeconds": 3600, "minBatteryPercent": 20 },
  "presets": { "claude": { "color": "#D97757", "durationMs": 2200 } }
}
```

Configs written by v1.1.0 keep working untouched.

## Development

```bash
./scripts/build.sh             # dist/agent-lume
./scripts/test.sh              # 133 cases, 1784 assertions
python3 Tools/make_assets.py   # rebuild README assets
```

The build script uses SwiftPM when it works and falls back to `swiftc` on Command Line Tools installs with a broken PackageDescription library. CI runs `swift test` on macOS.

## License

MIT
