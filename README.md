# agent-lume

**A quiet signal for deep work.** Ambient macOS light that glows when your AI coding agent finishes, waits on you, or hits an error — then fades away.

Native Swift & Metal. Zero dependencies, zero telemetry, zero scary permissions. Curves around the MacBook notch (or hugs the notch itself), taps Liquid Retina XDR / Display P3 at up to 120 Hz ProMotion, adapts to Light and Dark Mode, pairs with subtle Force Touch trackpad haptics, defers during full-screen presentations, stays invisible on screen shares, and respects Reduce Motion.

> **Prefer the native Mac app?** Download the free, Apple-notarized macOS app at **[matthewmerino.com/agent-lume](https://matthewmerino.com/agent-lume/)** or run `brew install --cask matthewbmerino/tap/agent-lume`. This repository is the open-source CLI and core Metal engine (`AgentLumeEngine`).

![Four views of agent-lume: Screen edge (Antigravity), Camera notch, Active window (Hermes), and Light Mode](assets/hero.png)

<details>
<summary>Watch 15-second demo</summary>

![agent-lume seamless 7-beat demo: screen edge, camera notch, active window, pointer ribbon, waiting on you, error, and native Mac app](assets/demo.gif)

[Download full-resolution 60 fps MP4](assets/demo.mp4)

</details>

## Install

### Mac App (Free, Apple-notarized)

macOS 14 or later, Apple Silicon — menu bar app, Studio UI, 1-click agent setup, automatic updates, safe for work laptops (zero Screen Recording, Accessibility, Local Network, or iCloud permissions).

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

**Or just ask your agent:**

> Install agent-lume from https://github.com/matthewbmerino/agent-lume and run `agent-lume setup --yes`

Build from source instead: `git clone https://github.com/matthewbmerino/agent-lume.git && cd agent-lume && ./scripts/install.sh --from-source`

## Setup

```bash
agent-lume setup           # auto-detects Claude Code, Antigravity, Codex, Hermes, Cursor, Gemini CLI & OpenCode
agent-lume setup --remove  # cleanly remove hooks anytime
agent-lume status          # one-screen, read-only health check (alias: doctor)
```

`setup` merges into each agent's own config, leaves existing hooks alone, backs each file up to `.bak-agent-lume`, installs a lightweight one-shot login LaunchAgent (`com.agent-lume.login`) so hooks self-heal automatically after every reboot without keeping a resident daemon running, and lets you pick **`calm`** (default) or **`lively`** mode. Add `--dry-run` to preview without writing, `--no-login` to skip the LaunchAgent, `--mode lively --yes` for non-interactive setup, or name agents explicitly: `agent-lume setup claude codex cursor gemini opencode`.

## Calm vs. lively mode

If one agent delegates to others (for example, Antigravity spawning Hermes workers), choose how active you want your screen to be:

```bash
agent-lume mode calm       # default: only the top-level agent glows when the full job finishes
agent-lume mode lively     # every agent and delegated subagent glows as it finishes
agent-lume mode            # show the active mode
```

Approvals (`approval` yellow) always break through in both modes so a prompt never stalls silently.

Prefer to wire the hooks yourself? Each file in [`hooks/`](hooks) is safe to merge by hand:

**Antigravity**: merge [`hooks/antigravity-hooks.json`](hooks/antigravity-hooks.json) into `~/.gemini/config/hooks.json`. It wires `PreToolUse` (`ask_question|notify_user|request_user_input`) and `Stop`.

**Claude Code**: merge [`hooks/claude-code-hooks.json`](hooks/claude-code-hooks.json) into `~/.claude/settings.json`. It wires `Stop`, `Notification`, and `PreToolUse` (`AskUserQuestion`).

**Codex**: merge [`hooks/codex-hooks.toml`](hooks/codex-hooks.toml) into `~/.codex/config.toml`.

**Hermes**: merge [`hooks/hermes-hooks.yaml`](hooks/hermes-hooks.yaml) into `~/.hermes/config.yaml`. It wires `on_session_end` and the observer-only `on_human_input_request` (approvals, `clarify`, sudo prompts, MCP elicitations).

**Cursor / Grok Build**: merge [`hooks/cursor-hooks.json`](hooks/cursor-hooks.json) into `~/.cursor/hooks.json`.

**Gemini CLI**: merge [`hooks/gemini-cli-hooks.json`](hooks/gemini-cli-hooks.json) into `~/.gemini/settings.json`.

**OpenCode**: drop [`hooks/opencode-plugin.js`](hooks/opencode-plugin.js) into `~/.config/opencode/plugins/agent-lume.js`.

Each hook answers on stdout and exits 0 immediately; Antigravity's `PreToolUse` gets `{"decision":"allow"}`, every other event gets `{}`, and any glow is drawn by a detached child, so the agent is never held up. Mid-flow questions in every harness fire the `approval` glow, which breaks through `calm` mode.

## Use

```bash
agent-lume notify --agent claude
agent-lume notify --agent claude --shape notch      # hug only the MacBook camera notch
agent-lume notify --agent claude --shape pointer    # quiet ribbon gliding around your cursor
agent-lume notify --agent claude --display window   # halo around the calling app's window
agent-lume run --min-duration 20 --awake -- make    # wrap any command & glow on exit
agent-lume status                                   # read-only diagnostics (alias: doctor)
agent-lume showcase [--shape bezel|notch|pointer]
```

`notify` draws once and exits. Add `--detach` to return immediately, or `--dry-run` to print the resolved plan without drawing.

- `--display all|cursor|main|window` picks the target: every screen (default), the display under the pointer, the main display, or a floating halo around the calling agent's own window.
- `--shape bezel|notch|pointer` picks the light footprint: full screen edge (default), a tight camera-notch halo (gracefully falling back to `bezel` on external/clamshell displays), or a single quiet C∞ Bézier ribbon that moves with your cursor (replaying as `bezel` after sleep/away).
- `agent-lume run` preserves your command's exact exit code and stdio, glowing your chosen preset on success and `error` on failure.
- Approvals (`approval`), errors (`error`), and Touch ID approvals (`--hold` + `SIGUSR1`) pair with subtle Force Touch trackpad haptics (disable with `"haptics": false` or `AGENT_LUME_HAPTICS=0`). Routine completions automatically defer while Keynote, PowerPoint, QuickTime, VLC, IINA, or Apple TV is full-screen.

## Away and sleep

If you are locked, asleep or idle when a run finishes, agent-lume holds the glow
instead of flashing an empty room, then replays it when you come back.

```bash
agent-lume revisit status   # queued glows, waiter state
agent-lume revisit replay   # paint it now
agent-lume revisit clear    # drop the queue
agent-lume notify --agent claude --no-revisit          # always glow immediately
agent-lume notify --agent claude --revisit-idle 60     # away after 60s idle (0 = only when locked)
```

One waiter replays the highest-priority glow (approval, then error, then completions)
and drops the backlog. Glows older than 8 hours expire.

## Stay awake

Keep the Mac awake while a long agent run finishes, with a battery floor.

```bash
agent-lume awake -- ./run-long-task.sh        # hold only while the command runs
agent-lume awake start --ttl 1800             # hold for 30 minutes
agent-lume awake start --session ci --ttl 7200 --min-battery 30
agent-lume awake status
agent-lume awake stop --session ci
```

The assertion is `PreventUserIdleSystemSleep`, refcounted per session and released
as soon as the TTL expires, the battery drops below the floor, or the last lease is
removed. `awake -- <command>` holds until the command exits; pass `--ttl` to cap it.
Commands are never killed when the floor trips — only the sleep assertion is.
Desktop Macs and AC power ignore the floor, `--min-battery 0` opts a session out of
the floor entirely, and leases are keyed by `--session` (default `default`), so
concurrent agents should pass their own id.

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

A borderless, click-through window on each display holds a full-screen `CAMetalLayer`. A fragment shader traces the display's rounded bezel—flowing smoothly around the MacBook camera notch on notched panels—samples the palette around the perimeter, and paints a moving caustic ribbon with a rim light. On Liquid Retina XDR and other EDR displays it renders in `extendedLinearDisplayP3` float16 with a restrained specular lift; on SDR monitors (or in macOS Low Power Mode) it stays in standard sRGB. Each display is paced to its own native refresh rate via `CADisplayLink` (up to 120 Hz on ProMotion, capped to 60 Hz in Low Power Mode), coordinates overlapping glows smoothly without stacking windows, respects macOS Reduce Motion, stays hidden from screen shares (`sharingType = .none`), never takes focus, and closes itself. If Metal is unavailable, the same palette is drawn with CoreAnimation instead.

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
