/// Agent detection, per-harness settings editors, login agent and boot healing.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static let setupAndBootCases: [TestCase] = [

        // MARK: - setup: detection

        TestCase("setupAgentDetection") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)

            t.equal(manager.detectedAgents(), [], "empty home detects nothing")
            t.equal(manager.hermesHomes().count, 0, "no Hermes homes without ~/.hermes")

            makeDirectory(".claude", in: home)
            makeDirectory(".gemini/config", in: home)
            makeDirectory(".codex", in: home)
            makeDirectory(".cursor", in: home)
            makeDirectory(".config/opencode", in: home)
            writeHome(".gemini/settings.json", "{\"theme\": \"GitHub\"}\n", in: home)
            writeHome(".hermes/config.yaml", "model: hermes\n", in: home)
            writeHome(".hermes/profiles/alpha/config.yaml", "model: alpha\n", in: home)
            writeHome(".hermes/profiles/beta/config.yaml", "model: beta\n", in: home)
            makeDirectory(".hermes/profiles/scratch", in: home)
            writeHome(".hermes/profiles/.hidden/config.yaml", "model: hidden\n", in: home)

            t.equal(
                manager.detectedAgents(),
                [.claude, .antigravity, .codex, .hermes, .cursor, .gemini, .opencode],
                "all seven agents detected in declaration order"
            )
            t.equal(manager.hermesHomes().map { $0.label }, ["default", "alpha", "beta"], "profiles with config.yaml only")

            t.equal(SetupAgent.resolve("agy"), .antigravity, "agy alias")
            t.equal(SetupAgent.resolve(" AGY "), .antigravity, "alias trimmed and lowercased")
            t.equal(SetupAgent.resolve("chatgpt"), .codex, "chatgpt alias")
            t.equal(SetupAgent.resolve("openai"), .codex, "openai alias")
            t.equal(SetupAgent.resolve("claude-code"), .claude, "claude-code alias")
            t.equal(SetupAgent.resolve("anthropic"), .claude, "anthropic alias")
            t.equal(SetupAgent.resolve("Hermes"), .hermes, "canonical name resolves")
            t.equal(SetupAgent.resolve("grok"), .cursor, "grok is Cursor")
            t.equal(SetupAgent.resolve("GROK-BUILD"), .cursor, "grok-build is Cursor, case-insensitively")
            t.equal(SetupAgent.resolve("gemini-cli"), .gemini, "gemini-cli alias")
            t.equal(SetupAgent.resolve("open-code"), .opencode, "open-code alias")
            t.isNil(SetupAgent.resolve("frobnicate"), "unknown agent is nil")
            t.equal(SetupAgent.allCases.count, 7, "seven supported agents")
            t.equal(
                SetupAgent.names,
                "claude, antigravity, codex, hermes, cursor, gemini, opencode",
                "names list"
            )
        },

        TestCase("setupGeminiNeedsItsOwnSettingsFile") { t in
            // Antigravity owns ~/.gemini too. Only the settings.json *file* marks a
            // real Gemini CLI install, so an Antigravity-only user is never wired.
            let home = makeHome()
            defer { cleanup(home) }
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)

            makeDirectory(".gemini/config", in: home)
            t.equal(manager.detectedAgents(), [.antigravity], "antigravity only, not gemini")
            t.equal(manager.isDetected(.gemini), false, "gemini is not detected without settings.json")

            writeHome(".gemini/settings.json", "{}\n", in: home)
            t.equal(manager.detectedAgents(), [.antigravity, .gemini], "settings.json adds gemini")

            // A directory named settings.json is not the file Gemini CLI uses.
            let second = makeHome()
            defer { cleanup(second) }
            makeDirectory(".gemini/settings.json", in: second)
            let secondManager = SetupManager(homeDir: second, binaryPath: "/opt/agent-lume", dryRun: true)
            t.equal(secondManager.isDetected(.gemini), false, "a directory at settings.json does not count")
        },

        TestCase("setupBinaryPathResolution") { t in
            let home = makeHome()
            defer { cleanup(home) }

            t.expect(
                SetupManager.resolveBinaryPath(override: "/opt/bin/agent-lume", homeDir: home, executablePath: "/usr/x").hasSuffix("/opt/bin/agent-lume"),
                "override wins"
            )
            t.expect(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: "/usr/local/bin/agent-lume").hasSuffix("/usr/local/bin/agent-lume"),
                "running executable is used"
            )
            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home).hasSuffix("/.local/bin/agent-lume"),
                true,
                "falls back to ~/.local/bin"
            )
            t.equal(SetupFormat.shorten(home.appendingPathComponent(".claude/settings.json").path, homeDir: home), "~/.claude/settings.json", "home shortened")
            t.equal(SetupFormat.shorten("/var/log/other", homeDir: home), "/var/log/other", "outside home untouched")
        },

        TestCase("setupCommandOwnershipPredicate") { t in
            // The program, never the arguments, decides ownership.
            for command in [
                "/opt/agent-lume hook-hermes",
                "~/.local/bin/agent-lume hook-agy",
                "'/opt/My Tools/agent-lume' notify --agent approval --detach",
                "exec \"/opt/agent-lume\" notify --agent claude --detach",
                "/usr/bin/env AGENT_LUME_DEBUG=1 /opt/agent-lume hook-hermes",
                "/usr/bin/env -u FOO /opt/agent-lume hook-hermes",
                "AGENT_LUME_DEBUG=1 '/opt/agent-lume' hook-hermes",
                "/opt/agent-lume hook-hermes # hand-edited comment",
            ] {
                t.expect(SetupCommand.isOurCommandString(command), "owned: \(command)")
            }

            for command in [
                "echo \"check agent-lume status\"",
                "echo agent-lume",
                "/usr/bin/env -u agent-lume /usr/bin/true",
                "/usr/local/bin/my-agent-lume notify --agent claude",
                "agent-lume-helper hook-hermes",
                "python3 /opt/agent-lume hook-hermes",
                "/bin/sh -c '/opt/agent-lume hook-hermes'",
                "'/opt/agent-lume hook-hermes",
                "",
            ] {
                t.expect(!SetupCommand.isOurCommandString(command), "not owned: \(command)")
            }

            // The sub-command predicate is exact too.
            t.expect(SetupCommand.isOurCommandString("/opt/agent-lume hook-hermes", running: ["hook-hermes"]), "hook-hermes matches")
            t.expect(SetupCommand.isOurCommandString("exec \"/opt/agent-lume\" hook-hermes --quiet", running: ["hook-hermes"]), "leading exec is peeled")
            t.expect(!SetupCommand.isOurCommandString("/opt/agent-lume notify --agent approval --detach", running: ["hook-hermes"]), "notify is not the hook")
            t.expect(!SetupCommand.isOurCommandString("/opt/agent-lume hook-agy", running: ["hook-hermes"]), "hook-agy is a different hook")
            t.expect(!SetupCommand.isOurCommandString("echo \"/opt/agent-lume hook-hermes\"", running: ["hook-hermes"]), "a wrapper is never ours")
        },

        // MARK: - setup: Claude Code

        TestCase("setupClaudeMerge") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let original = """
            {
              "model": "opus",
              "permissions": { "allow": ["Bash"] },
              "hooks": {
                "Stop": [
                  { "hooks": [ { "type": "command", "command": "echo done", "timeout": 3 } ] }
                ]
              }
            }
            """
            writeHome(".claude/settings.json", original, in: home)
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")

            let outcome = manager.install(agent: .claude)
            t.expect(outcome.detected, "claude detected")
            t.equal(outcome.changes.count, 1, "one config file")
            t.equal(outcome.changes.first?.status, .updated, "settings.json updated")
            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "backup written")
            t.equal(readHome(".claude/settings.json.bak-agent-lume", in: home), original, "backup is the untouched original")

            guard let text = readHome(".claude/settings.json", in: home), let root = jsonObject(text) else {
                t.expect(false, "settings.json unreadable")
                return
            }
            t.equal(root["model"] as? String, "opus", "model preserved")
            t.equal((root["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash"], "permissions preserved")

            let hooks = root["hooks"] as? [String: Any]
            let stop = commands(hooks?["Stop"])
            t.expect(stop.contains("echo done"), "existing Stop hook kept")
            t.expect(stop.contains("/opt/agent-lume notify --agent claude --detach"), "claude Stop hook added")

            let notification = hooks?["Notification"] as? [Any]
            t.equal(notification?.count, 1, "one Notification group")
            let group = notification?.first as? [String: Any]
            t.equal(group?["matcher"] as? String, "permission_prompt|elicitation_dialog", "notification matcher")
            t.equal(commands(group?["hooks"]), ["/opt/agent-lume notify --agent approval --detach"], "approval hook")

            let preToolUse = hooks?["PreToolUse"] as? [Any]
            t.equal(preToolUse?.count, 1, "one PreToolUse group")
            let question = preToolUse?.first as? [String: Any]
            t.equal(question?["matcher"] as? String, "AskUserQuestion", "AskUserQuestion matcher")
            t.equal(commands(question?["hooks"]), ["/opt/agent-lume notify --agent approval --detach"], "mid-flow question approval hook")

            t.equal(manager.install(agent: .claude).changes.first?.status, .unchanged, "re-run is idempotent")

            let moved = SetupManager(homeDir: home, binaryPath: "/usr/local/bin/agent-lume")
            t.equal(moved.install(agent: .claude).changes.first?.status, .updated, "path change rewrites")
            guard let updatedText = readHome(".claude/settings.json", in: home), let updated = jsonObject(updatedText) else {
                t.expect(false, "updated settings.json unreadable")
                return
            }
            let all = commands(updated)
            t.expect(!all.contains { $0.contains("/opt/agent-lume") }, "stale path gone")
            t.equal(all.filter { $0.contains("agent-lume") }.count, 3, "still exactly three hooks")
            t.expect(all.contains("/usr/local/bin/agent-lume notify --agent claude --detach"), "Stop path refreshed")
            t.expect(all.contains("/usr/local/bin/agent-lume notify --agent approval --detach"), "Notification path refreshed")
            t.equal(
                commands((updated["hooks"] as? [String: Any])?["PreToolUse"]),
                ["/usr/local/bin/agent-lume notify --agent approval --detach"],
                "PreToolUse path refreshed"
            )

            t.equal(moved.remove(agent: .claude).changes.first?.status, .updated, "remove rewrites")
            guard let strippedText = readHome(".claude/settings.json", in: home), let stripped = jsonObject(strippedText) else {
                t.expect(false, "stripped settings.json unreadable")
                return
            }
            t.equal(commands(stripped).filter { $0.contains("agent-lume") }.count, 0, "all agent-lume hooks stripped")
            t.expect(commands(stripped).contains("echo done"), "user hook survives")
            t.equal(stripped["model"] as? String, "opus", "settings survive removal")
            t.expect((stripped["hooks"] as? [String: Any])?["Notification"] == nil, "empty Notification array dropped")
            t.expect((stripped["hooks"] as? [String: Any])?["PreToolUse"] == nil, "empty PreToolUse array dropped")
            t.equal(moved.remove(agent: .claude).changes.first?.status, .unchanged, "second remove is a no-op")

            let fresh = ClaudeSettingsEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(fresh.changed, "fresh settings.json created")
            t.expect(fresh.text.contains("\"hooks\""), "fresh file has hooks")
            t.expect(!ClaudeSettingsEditor.apply(text: fresh.text, binaryPath: "/opt/agent-lume").changed, "fresh file is a fixed point")
            t.expect(!ClaudeSettingsEditor.remove(text: nil).changed, "removing from nothing is a no-op")
        },

        TestCase("setupClaudeKeepsForeignShapes") { t in
            let broken = ClaudeSettingsEditor.apply(text: "{ nope", binaryPath: "/opt/agent-lume")
            t.expect(!broken.changed, "invalid JSON untouched")
            t.isNotNil(broken.skipReason, "invalid JSON explains the skip")

            let scalarHooks = ClaudeSettingsEditor.apply(text: #"{"hooks": "nope"}"#, binaryPath: "/opt/agent-lume")
            t.expect(!scalarHooks.changed, "scalar hooks untouched")
            t.isNotNil(scalarHooks.skipReason, "scalar hooks explains the skip")

            let foreign = """
            {
              "hooks": {
                "Notification": [
                  { "matcher": "something_else", "hooks": [ { "type": "command", "command": "echo keep", "timeout": 2 } ] }
                ]
              }
            }
            """
            let merged = ClaudeSettingsEditor.apply(text: foreign, binaryPath: "/opt/agent-lume")
            t.expect(merged.changed, "matcher group added")
            guard let root = jsonObject(merged.text) else { t.expect(false, "merged hooks unreadable"); return }
            let notification = (root["hooks"] as? [String: Any])?["Notification"] as? [Any]
            t.equal(notification?.count, 2, "foreign Notification group preserved")
            t.equal(notification?.first.flatMap { ($0 as? [String: Any])?["matcher"] as? String }, "something_else", "foreign matcher intact")
            t.equal(commands(notification?.first), ["echo keep"], "foreign command intact")
        },

        TestCase("claudePreToolUseCoexistence") { t in
            let bin = "/opt/agent-lume"
            // A user (or another tool) already owns both PreToolUse shapes we care about:
            // a Bash guard that blocks on failure, and its own AskUserQuestion notifier.
            let foreign = """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "Bash",
                    "onFailure": "block",
                    "hooks": [
                      { "type": "command", "command": "agent-enclave guard", "timeout": 4 }
                    ]
                  },
                  {
                    "matcher": "AskUserQuestion",
                    "hooks": [
                      { "type": "command", "command": "/usr/local/bin/other-notifier ask", "timeout": 4 }
                    ]
                  }
                ]
              }
            }
            """
            let applied = ClaudeSettingsEditor.apply(text: foreign, binaryPath: bin)
            t.expect(applied.changed, "our PreToolUse group is added")
            guard let root = jsonObject(applied.text) else { t.expect(false, "merged settings unreadable"); return }
            let groups = (root["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(groups.count, 3, "foreign groups are never grafted onto")
            t.equal(groups.first?["matcher"] as? String, "Bash", "foreign Bash matcher intact")
            t.equal(groups.first?["onFailure"] as? String, "block", "foreign onFailure intact")
            t.equal(commands(groups.first?["hooks"]), ["agent-enclave guard"], "foreign Bash command intact")
            t.equal(groups[1]["matcher"] as? String, "AskUserQuestion", "foreign question matcher intact")
            t.equal(commands(groups[1]["hooks"]), ["/usr/local/bin/other-notifier ask"], "foreign question command intact")
            t.equal(groups.last?["matcher"] as? String, "AskUserQuestion", "our sibling group carries the matcher")
            t.equal(commands(groups.last?["hooks"]), ["\(bin) notify --agent approval --detach"], "our approval hook is alone")

            t.expect(!ClaudeSettingsEditor.apply(text: applied.text, binaryPath: bin).changed, "the merged shape is a fixed point")

            // A lookalike program is not ours, so it must never be rewritten or removed.
            let lookalike = #"{"hooks":{"PreToolUse":[{"matcher":"AskUserQuestion","hooks":[{"type":"command","command":"/usr/local/bin/my-agent-lume notify","timeout":4}]}]}}"#
            let untouched = ClaudeSettingsEditor.apply(text: lookalike, binaryPath: bin)
            t.expect(untouched.changed, "our group is still added next to the lookalike")
            guard let lookalikeRoot = jsonObject(untouched.text) else { t.expect(false, "lookalike settings unreadable"); return }
            let lookalikeGroups = (lookalikeRoot["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(lookalikeGroups.count, 2, "the lookalike keeps its own group")
            t.equal(commands(lookalikeGroups.first?["hooks"]), ["/usr/local/bin/my-agent-lume notify"], "lookalike command intact")
            let lookalikeRemoved = ClaudeSettingsEditor.remove(text: untouched.text)
            t.expect(lookalikeRemoved.changed, "remove drops only ours")
            guard let finalRoot = jsonObject(lookalikeRemoved.text) else { t.expect(false, "stripped lookalike unreadable"); return }
            let survivors = (finalRoot["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(survivors.count, 1, "the lookalike group survives removal")
            t.equal(commands(survivors.first?["hooks"]), ["/usr/local/bin/my-agent-lume notify"], "lookalike untouched to the byte")

            let removed = ClaudeSettingsEditor.remove(text: applied.text)
            t.expect(removed.changed, "remove rewrites the merged file")
            guard let stripped = jsonObject(removed.text) else { t.expect(false, "stripped settings unreadable"); return }
            let remaining = (stripped["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(remaining.count, 2, "both foreign groups survive removal")
            t.equal(remaining.first?["onFailure"] as? String, "block", "onFailure survives removal")
            t.equal(commands(remaining.compactMap { $0["hooks"] }).sorted(), ["/usr/local/bin/other-notifier ask", "agent-enclave guard"], "foreign commands survive removal")
        },

        // MARK: - setup: Antigravity

        TestCase("setupAntigravityHooks") { t in
            let existing = """
            {
              "other-tool": { "Stop": [ { "type": "command", "command": "echo hi", "timeout": 1 } ] },
              "settings": { "enabled": true }
            }
            """
            let applied = AntigravityHooksEditor.apply(text: existing, binaryPath: "/opt/agent-lume")
            t.expect(applied.changed, "agent-lume key added")
            guard let root = jsonObject(applied.text) else { t.expect(false, "hooks.json unreadable"); return }
            t.expect(root["other-tool"] != nil, "other hook keys untouched")
            t.equal((root["settings"] as? [String: Any])?["enabled"] as? Bool, true, "settings untouched")
            let entry = ((root["agent-lume"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first
            t.equal(entry?["type"] as? String, "command", "entry type")
            t.equal(entry?["command"] as? String, "/opt/agent-lume hook-agy", "entry command")
            t.equal(entry?["timeout"] as? Int, 5, "entry timeout")

            t.equal(
                ((root["agent-lume"] as? [String: Any])?["Stop"] as? [Any])?.count,
                1,
                "exactly one Stop entry"
            )
            let preToolGroups = (root["agent-lume"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
            t.equal(preToolGroups?.count, 1, "exactly one PreToolUse group")
            t.equal(preToolGroups?.first?["matcher"] as? String, "ask_question|notify_user|request_user_input", "user-prompt matcher")
            let preToolEntry = (preToolGroups?.first?["hooks"] as? [[String: Any]])?.first
            t.equal(preToolEntry?["type"] as? String, "command", "PreToolUse entry type")
            t.equal(preToolEntry?["command"] as? String, "/opt/agent-lume hook-agy", "PreToolUse command")
            t.equal(preToolEntry?["timeout"] as? Int, 5, "PreToolUse timeout")

            // Upgrading a v1.3 Stop-only install grows the PreToolUse group in place.
            let stopOnly = #"{"agent-lume":{"Stop":[{"type":"command","command":"~/.local/bin/agent-lume hook-agy","timeout":5}]}}"#
            let upgraded = AntigravityHooksEditor.apply(text: stopOnly, binaryPath: "/opt/agent-lume")
            t.expect(upgraded.changed, "a Stop-only install is upgraded")
            guard let upgradeRoot = jsonObject(upgraded.text) else { t.expect(false, "upgraded hooks.json unreadable"); return }
            t.expect((upgradeRoot["agent-lume"] as? [String: Any])?["PreToolUse"] != nil, "PreToolUse added on upgrade")
            t.equal(((upgradeRoot["agent-lume"] as? [String: Any])?["Stop"] as? [Any])?.count, 1, "the Stop entry is not duplicated")
            t.expect(!upgraded.text.contains("~/.local/bin"), "the stale path is rewritten")
            t.expect(!AntigravityHooksEditor.apply(text: upgraded.text, binaryPath: "/opt/agent-lume").changed, "the upgrade is a fixed point")

            t.expect(!AntigravityHooksEditor.apply(text: applied.text, binaryPath: "/opt/agent-lume").changed, "idempotent")

            let moved = AntigravityHooksEditor.apply(text: applied.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path updated")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume hook-agy"), "new path written")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")

            let removed = AntigravityHooksEditor.remove(text: moved.text)
            t.expect(removed.changed, "agent-lume key removed")
            guard let stripped = jsonObject(removed.text) else { t.expect(false, "stripped hooks.json unreadable"); return }
            t.expect(stripped["agent-lume"] == nil, "agent-lume gone")
            t.expect(stripped["other-tool"] != nil, "other tool kept")
            t.expect(!AntigravityHooksEditor.remove(text: removed.text).changed, "second remove is a no-op")

            let created = AntigravityHooksEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(created.changed, "fresh file created")
            t.expect(created.text.contains("\"agent-lume\""), "fresh file names the key")

            let broken = AntigravityHooksEditor.apply(text: "{ nope", binaryPath: "/opt/agent-lume")
            t.expect(!broken.changed, "invalid JSON untouched")
            t.isNotNil(broken.skipReason, "invalid JSON explains the skip")
        },

        // MARK: - setup: Codex

        TestCase("setupCodexTOML") { t in
            let original = """
            # my config
            model = "gpt-5"
            approval_policy = "never"

            [model]
            effort = "high"
            """
            let applied = CodexConfigEditor.apply(text: original, binaryPath: "/opt/agent-lume")
            t.expect(applied.changed, "notify inserted")
            t.expect(applied.text.contains("notify = ["), "notify array")
            t.expect(applied.text.contains("--agent codex"), "codex notify command")
            t.expect(applied.text.contains("# my config"), "comment preserved")
            t.expect(applied.text.contains("approval_policy = \"never\""), "other keys preserved")

            if let notify = applied.text.range(of: "notify ="), let table = applied.text.range(of: "[model]") {
                t.expect(notify.lowerBound < table.lowerBound, "notify precedes the first table header")
            } else {
                t.expect(false, "notify or table marker missing")
            }
            t.equal(applied.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "single notify line")

            t.expect(!CodexConfigEditor.apply(text: applied.text, binaryPath: "/opt/agent-lume").changed, "idempotent")

            let moved = CodexConfigEditor.apply(text: applied.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path update rewrites")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume"), "new path present")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")
            t.equal(moved.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "still one notify line")

            let removal = CodexConfigEditor.remove(text: moved.text)
            t.expect(removal.changed, "notify removed")
            t.expect(!removal.text.contains("notify"), "no notify left")
            t.expect(removal.text.contains("[model]"), "table preserved")
            t.expect(!CodexConfigEditor.remove(text: removal.text).changed, "second remove is a no-op")

            let fresh = CodexConfigEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(fresh.changed, "missing file created")
            t.equal(fresh.text.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 1, "created file is just notify")
        },

        TestCase("setupCodexKeepsForeignNotify") { t in
            let unrelated = "notify = [\"say\", \"done\"]\n\n[model]\nx = 1\n"
            let skipped = CodexConfigEditor.apply(text: unrelated, binaryPath: "/opt/agent-lume")
            t.expect(!skipped.changed, "unrelated notify not clobbered")
            t.expect(skipped.skipReason?.contains("notify") == true, "skip reason names the existing notify")
            t.expect(!CodexConfigEditor.remove(text: unrelated).changed, "remove leaves foreign notify alone")

            let multiline = """
            notify = [
              "/bin/sh",
              "-c",
              "exec \\"/old/agent-lume\\" notify --agent codex --detach",
            ]

            [model]
            x = 1
            """
            let collapsed = CodexConfigEditor.apply(text: multiline, binaryPath: "/opt/agent-lume")
            t.expect(collapsed.changed, "multiline notify rewritten")
            t.equal(collapsed.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "collapsed to one line")
            t.expect(collapsed.text.contains("[model]"), "table kept")
            t.expect(collapsed.text.contains("exec \\\"/opt/agent-lume\\\""), "quoted executable inside the shell script")

            let noTable = CodexConfigEditor.apply(text: "model = \"gpt-5\"\n", binaryPath: "/opt/agent-lume")
            t.expect(noTable.changed, "notify appended without tables")
            t.expect(noTable.text.contains("notify = ["), "notify present")

            let spaced = CodexConfigEditor.canonicalLine(binaryPath: "/opt/My Tools/agent-lume")
            t.expect(spaced.contains("exec \\\"/opt/My Tools/agent-lume\\\""), "paths with spaces stay quoted")
        },

        // MARK: - setup: Hermes

        TestCase("setupHermesConfigEditor") { t in
            let bin = "/opt/agent-lume"

            let empty = HermesConfigEditor.apply(text: nil, binaryPath: bin)
            t.expect(empty.changed, "hooks block created")
            t.expect(empty.text.contains("hooks:"), "hooks key written")
            t.expect(empty.text.contains("  on_session_end:"), "session-end event written")
            t.expect(empty.text.contains("  on_human_input_request:"), "human-input event written")
            t.equal(empty.text.components(separatedBy: "\n").filter { $0.contains("command: \"/opt/agent-lume hook-hermes\"") }.count, 2, "both events carry the command")
            t.equal(empty.text.components(separatedBy: "\n").filter { $0 == "      timeout: 5" }.count, 2, "both events carry a timeout")
            t.expect(!HermesConfigEditor.apply(text: empty.text, binaryPath: bin).changed, "idempotent")

            let withOther = """
            model: hermes

            hooks:
              on_subagent_stop:
                - command: "echo hi"
            """
            let merged = HermesConfigEditor.apply(text: withOther, binaryPath: bin)
            t.expect(merged.changed, "added to an existing hooks block")
            t.equal(merged.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "never a second top-level hooks key")
            t.expect(merged.text.contains("on_subagent_stop"), "other event preserved")
            t.expect(merged.text.contains("echo hi"), "other command preserved")
            t.expect(merged.text.contains("on_human_input_request"), "human-input event added")
            t.equal(merged.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "both of our hooks added")
            t.expect(!HermesConfigEditor.apply(text: merged.text, binaryPath: bin).changed, "merged form is a fixed point")

            let withSessionEnd = """
            hooks:
              on_session_end:
                - command: "echo first"
                  timeout: 3
              other:
                - command: "echo other"
            """
            let appended = HermesConfigEditor.apply(text: withSessionEnd, binaryPath: bin)
            t.expect(appended.changed, "item appended to the existing list")
            t.expect(appended.text.contains("echo first"), "existing session-end item kept")
            t.expect(appended.text.contains("echo other"), "sibling event kept")
            t.expect(appended.text.contains("on_human_input_request"), "human-input event added alongside the sibling")
            t.equal(appended.text.components(separatedBy: "\n").filter { $0.contains("- command:") }.count, 4, "four commands")
            if let first = appended.text.range(of: "echo first"),
               let ours = appended.text.range(of: "hook-hermes"),
               let other = appended.text.range(of: "echo other") {
                t.expect(first.lowerBound < ours.lowerBound && ours.lowerBound < other.lowerBound, "item lands inside on_session_end")
            } else {
                t.expect(false, "ordering markers missing")
            }
            t.expect(!HermesConfigEditor.apply(text: appended.text, binaryPath: bin).changed, "appended form is a fixed point")

            let moved = HermesConfigEditor.apply(text: appended.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path updated in place")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume hook-hermes"), "new path present")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")
            t.equal(moved.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "exactly one hook line per event")

            let inline = HermesConfigEditor.apply(text: "hooks: {}\n", binaryPath: bin)
            t.expect(!inline.changed, "inline hooks not rewritten")
            t.isNotNil(inline.skipReason, "inline hooks explains the skip")
        },

        TestCase("setupHermesTwoEventUpgrade") { t in
            let bin = "/opt/agent-lume"
            // A v1.3.3 install plus a foreign agent-enclave `pre_tool_call` approval.
            let legacy = """
            model: hermes

            hooks:
              pre_tool_call:
                - command: "agent-enclave guard"
                  timeout: 4
              on_session_end:
                - command: "/old/agent-lume hook-hermes"
                  timeout: 5
            """
            let upgraded = HermesConfigEditor.apply(text: legacy, binaryPath: bin)
            t.expect(upgraded.changed, "the legacy install is upgraded")
            t.expect(upgraded.text.contains("pre_tool_call:"), "foreign event header survives")
            t.expect(upgraded.text.contains("agent-enclave guard"), "foreign command survives")
            t.expect(upgraded.text.contains("/opt/agent-lume hook-hermes"), "our path is refreshed")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(upgraded.text.contains("on_human_input_request:"), "the second event is added")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "one hook per event, no duplicate")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "one hooks block")
            t.expect(!HermesConfigEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the upgrade is a fixed point")

            // A command that merely mentions agent-lume is somebody else's hook.
            let lookalike = """
            hooks:
              on_session_end:
                - command: "echo \"check agent-lume status\""
                  timeout: 2
            """
            let grown = HermesConfigEditor.apply(text: lookalike, binaryPath: bin)
            t.expect(grown.changed, "our hook is added next to the lookalike")
            t.expect(grown.text.contains("echo \"check agent-lume status\""), "the lookalike command is untouched")
            t.equal(grown.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "both events are still wired")
            let shrunk = HermesConfigEditor.remove(text: grown.text)
            t.expect(shrunk.text.contains("echo \"check agent-lume status\""), "remove never claims the lookalike")
            t.expect(!shrunk.text.contains("hook-hermes"), "our hooks are gone")

            // Quoted command lines with trailing YAML `# comments` must still be claimed and removable.
            let commented = """
            model: hermes
            other_section:
              on_session_end:
            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"  # our notifier
                  timeout: 5
              on_human_input_request:
                - command: '/opt/agent-lume hook-hermes' # single-quoted note
                  timeout: 5
            """
            let adopted = HermesConfigEditor.apply(text: commented, binaryPath: bin)
            t.equal(
                adopted.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count,
                2,
                "commented quoted hooks are adopted without duplicating"
            )
            let cleanedCommented = HermesConfigEditor.remove(text: commented)
            t.expect(cleanedCommented.changed, "remove deletes commented quoted hooks")
            t.expect(!cleanedCommented.text.contains("hook-hermes"), "no commented hook survives remove")
            t.expect(cleanedCommented.text.contains("other_section:\n  on_session_end:"), "empty header outside hooks: survives remove")
        },

        TestCase("setupHermesCRLFUpgrade") { t in
            let bin = "/opt/agent-lume"
            // A config file edited on Windows: every line ends CRLF.
            let crlf = "model: hermes\r\n\r\nhooks:\r\n  pre_tool_call:\r\n    - command: \"agent-enclave guard\"\r\n  on_session_end:\r\n    - command: \"/old/agent-lume hook-hermes\"\r\n      timeout: 5\r\n"
            let upgraded = HermesConfigEditor.apply(text: crlf, binaryPath: bin)
            t.expect(upgraded.changed, "a CRLF install is upgraded")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "no duplicate hooks block")
            t.expect(upgraded.text.contains("pre_tool_call:"), "foreign event survives CRLF input")
            t.expect(upgraded.text.contains("on_human_input_request:"), "the second event is added")
            t.expect(!upgraded.text.contains("\r"), "the rewritten file uses clean line endings")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(!HermesConfigEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the CRLF upgrade is a fixed point")

            let stripped = HermesConfigEditor.remove(text: upgraded.text)
            t.expect(!stripped.text.contains("hook-hermes"), "our hooks are removed")
            t.expect(stripped.text.contains("agent-enclave guard"), "the foreign hook survives removal")
        },

        TestCase("setupHermesConfigRemoval") { t in
            let installed = """
            model: hermes

            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let stripped = HermesConfigEditor.remove(text: installed)
            t.expect(stripped.changed, "both hooks removed")
            t.expect(!stripped.text.contains("hook-hermes"), "commands gone")
            t.expect(!stripped.text.contains("on_session_end"), "empty event dropped")
            t.expect(!stripped.text.contains("on_human_input_request"), "empty human-input event dropped")
            t.expect(!stripped.text.contains("hooks:"), "empty hooks block dropped")
            t.equal(stripped.text, "model: hermes\n", "file back to its pre-install shape")
            t.expect(!HermesConfigEditor.remove(text: stripped.text).changed, "second remove is a no-op")

            let withSibling = """
            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              other:
                - command: "echo other"
            """
            let kept = HermesConfigEditor.remove(text: withSibling)
            t.expect(kept.changed, "hooks removed")
            t.expect(!kept.text.contains("on_session_end"), "empty event header dropped")
            t.expect(!kept.text.contains("on_human_input_request"), "empty human-input header dropped")
            t.expect(kept.text.contains("hooks:"), "hooks block kept for the sibling")
            t.expect(kept.text.contains("echo other"), "sibling preserved")

            // agent-enclave's pre_tool_call must survive byte-for-byte.
            let withForeign = """
            hooks:
              pre_tool_call:
                - command: "agent-enclave guard"
                  timeout: 4
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let preserved = HermesConfigEditor.remove(text: withForeign)
            t.expect(!preserved.text.contains("hook-hermes"), "our hooks removed")
            t.expect(preserved.text.contains("pre_tool_call:"), "foreign event header preserved")
            t.equal(preserved.text.components(separatedBy: "\n").filter { $0.contains("agent-enclave guard") }.count, 1, "foreign command preserved exactly once")
            t.expect(preserved.text.contains("timeout: 4"), "foreign timeout preserved")
            t.expect(preserved.text.contains("hooks:"), "hooks block stays for the foreign event")

            let unrelated = "hooks:\n  other:\n    - command: \"echo\"\n"
            t.expect(!HermesConfigEditor.remove(text: unrelated).changed, "unrelated file untouched")
        },

        TestCase("setupHermesCommentOnlyBlockRemoval") { t in
            // Removing our only items must not leave `on_session_end:` as a null key
            // just because the user left a comment inside it.
            let annotated = """
            model: hermes

            hooks:
              # agent-lume
              on_session_end:
                # turn finished
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let stripped = HermesConfigEditor.remove(text: annotated)
            t.expect(!stripped.text.contains("hook-hermes"), "both hooks removed")
            t.expect(!stripped.text.contains("on_session_end:"), "the comment-only event header is dropped")
            t.expect(!stripped.text.contains("on_human_input_request:"), "the empty human-input event is dropped")
            t.expect(!stripped.text.contains("hooks:"), "the comment-only hooks block is dropped")
            t.equal(stripped.text, "model: hermes\n", "nothing but the original key remains")
            t.expect(!HermesConfigEditor.remove(text: stripped.text).changed, "second remove is a no-op")
        },

        TestCase("setupHermesAllowlistEditor") { t in
            let bin = "/opt/agent-lume"
            let fresh = HermesAllowlistEditor.apply(text: nil, binaryPath: bin)
            t.expect(fresh.changed, "allowlist created")
            guard let created = jsonObject(fresh.text) else { t.expect(false, "allowlist unreadable"); return }
            let entries = created["approvals"] as? [[String: Any]]
            t.equal(entries?.count, 2, "one approval per event")
            t.equal(entries?.first?["event"] as? String, "on_session_end", "session-end approval event")
            t.equal(entries?.last?["event"] as? String, "on_human_input_request", "human-input approval event")
            t.equal(entries?.first?["command"] as? String, "/opt/agent-lume hook-hermes", "approval command")

            let existing = """
            {
              "version": 2,
              "approvals": [
                { "event": "on_session_end", "command": "/old/agent-lume hook-hermes" },
                { "event": "on_tool_call", "command": "make deploy" }
              ]
            }
            """
            let merged = HermesAllowlistEditor.apply(text: existing, binaryPath: bin)
            t.expect(merged.changed, "allowlist updated")
            guard let root = jsonObject(merged.text) else { t.expect(false, "merged allowlist unreadable"); return }
            t.equal(root["version"] as? Int, 2, "other keys preserved")
            let approvals = root["approvals"] as? [[String: Any]] ?? []
            t.equal(approvals.count, 3, "no duplicate approval, the missing event is added")
            t.equal(approvals.first?["command"] as? String, "/opt/agent-lume hook-hermes", "path refreshed")
            t.expect(approvals.contains { $0["event"] as? String == "on_human_input_request" && $0["command"] as? String == "/opt/agent-lume hook-hermes" }, "human-input approval added")
            t.expect(approvals.contains { $0["command"] as? String == "make deploy" }, "unrelated approval kept")
            t.expect(!HermesAllowlistEditor.apply(text: merged.text, binaryPath: bin).changed, "idempotent")

            let removed = HermesAllowlistEditor.remove(text: merged.text)
            t.expect(removed.changed, "approvals removed")
            guard let after = jsonObject(removed.text) else { t.expect(false, "stripped allowlist unreadable"); return }
            let remaining = after["approvals"] as? [[String: Any]] ?? []
            t.equal(remaining.count, 1, "only the unrelated approval remains")
            t.equal(remaining.first?["command"] as? String, "make deploy", "unrelated approval survives")
            t.expect(!HermesAllowlistEditor.remove(text: removed.text).changed, "second remove is a no-op")
        },

        TestCase("setupHermesAllowlistTwoEventUpgrade") { t in
            let bin = "/opt/agent-lume"
            // v1.3.3 wired only on_session_end; agent-enclave owns pre_tool_call.
            let legacy = """
            {
              "approvals": [
                { "event": "on_session_end", "command": "/old/agent-lume hook-hermes" },
                { "event": "pre_tool_call", "command": "agent-enclave guard" }
              ]
            }
            """
            let upgraded = HermesAllowlistEditor.apply(text: legacy, binaryPath: bin)
            t.expect(upgraded.changed, "the allowlist is upgraded")
            guard let root = jsonObject(upgraded.text) else { t.expect(false, "upgraded allowlist unreadable"); return }
            let approvals = root["approvals"] as? [[String: Any]] ?? []
            t.equal(approvals.count, 3, "both of ours plus the foreign approval")
            t.equal(approvals.filter { $0["event"] as? String == "on_session_end" }.count, 1, "no duplicate session-end approval")
            t.equal(approvals.filter { $0["event"] as? String == "on_human_input_request" && $0["command"] as? String == "/opt/agent-lume hook-hermes" }.count, 1, "human-input approval added")
            t.expect(approvals.contains { $0["event"] as? String == "pre_tool_call" && $0["command"] as? String == "agent-enclave guard" }, "agent-enclave pre_tool_call preserved")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(!HermesAllowlistEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the upgrade is a fixed point")

            let stripped = HermesAllowlistEditor.remove(text: upgraded.text)
            guard let strippedRoot = jsonObject(stripped.text) else { t.expect(false, "stripped allowlist unreadable"); return }
            let survivors = strippedRoot["approvals"] as? [[String: Any]] ?? []
            t.equal(survivors.count, 1, "only the foreign approval survives removal")
            t.equal(survivors.first?["event"] as? String, "pre_tool_call", "agent-enclave event intact")
            t.equal(survivors.first?["command"] as? String, "agent-enclave guard", "agent-enclave command intact")
        },

        TestCase("setupHermesProfiles") { t in
            let home = makeHome()
            defer { cleanup(home) }
            writeHome(".hermes/config.yaml", "model: hermes\n", in: home)
            writeHome(".hermes/profiles/alpha/config.yaml", "model: alpha\n", in: home)
            writeHome(".hermes/profiles/beta/config.yaml", "model: beta\n", in: home)
            makeDirectory(".hermes/profiles/notes", in: home)

            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")
            let outcome = manager.install(agent: .hermes)
            t.expect(outcome.detected, "hermes detected")
            t.equal(manager.hermesHomes().map { $0.label }, ["default", "alpha", "beta"], "profile discovery")
            t.equal(outcome.changes.count, 6, "config + allowlist for default and two profiles")
            t.expect(outcome.changes.allSatisfy { $0.status.isWrite }, "every file written")

            for relative in [".hermes/config.yaml", ".hermes/profiles/alpha/config.yaml", ".hermes/profiles/beta/config.yaml"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(text.contains("hook-hermes"), "\(relative) wired")
                t.expect(text.contains("on_session_end:"), "\(relative) wires session end")
                t.expect(text.contains("on_human_input_request:"), "\(relative) wires human input")
                t.equal(text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "\(relative) has one hook per event")
                t.expect(text.contains("model:"), "\(relative) keeps existing keys")
                t.expect(existsHome(relative + ".bak-agent-lume", in: home), "\(relative) backed up")
            }
            t.equal(readHome(".hermes/config.yaml.bak-agent-lume", in: home), "model: hermes\n", "backup is byte-identical")
            for relative in [".hermes/shell-hooks-allowlist.json", ".hermes/profiles/alpha/shell-hooks-allowlist.json", ".hermes/profiles/beta/shell-hooks-allowlist.json"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(text.contains("hook-hermes"), "\(relative) approves the hook")
                let approvals = (jsonObject(text)?["approvals"] as? [[String: Any]]) ?? []
                t.equal(approvals.count, 2, "\(relative) approves both events")
                t.equal(
                    Set(approvals.compactMap { $0["event"] as? String }),
                    Set(["on_session_end", "on_human_input_request"]),
                    "\(relative) names both events"
                )
            }

            let again = manager.install(agent: .hermes)
            t.expect(again.changes.allSatisfy { $0.status == .unchanged }, "hermes re-run is idempotent")
            t.equal(readHome(".hermes/config.yaml.bak-agent-lume", in: home), "model: hermes\n", "re-run does not overwrite the backup")

            let removal = manager.remove(agent: .hermes)
            t.expect(removal.changes.allSatisfy { $0.status.isWrite }, "removal rewrites")
            for relative in [".hermes/config.yaml", ".hermes/profiles/alpha/config.yaml", ".hermes/profiles/beta/config.yaml"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(!text.contains("hook-hermes"), "\(relative) cleaned")
                t.expect(!text.contains("hooks:"), "\(relative) has no empty hooks block")
            }
        },

        // MARK: - setup: dry run & manager safety

        TestCase("setupDryRunIsReadOnly") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let settings = "{\n  \"model\": \"opus\"\n}\n"
            let codex = "model = \"gpt-5\"\n"
            writeHome(".claude/settings.json", settings, in: home)
            writeHome(".codex/config.toml", codex, in: home)
            makeDirectory(".gemini/config", in: home)

            let dry = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)
            let outcomes = dry.install(agents: [.claude, .antigravity, .codex])
            let statuses = outcomes.flatMap { $0.changes }.map { $0.status }

            t.expect(statuses.contains(.updated), "dry run reports would-update")
            t.expect(statuses.contains(.created), "dry run reports would-create")
            t.equal(readHome(".claude/settings.json", in: home), settings, "dry run left settings.json untouched")
            t.equal(readHome(".codex/config.toml", in: home), codex, "dry run left config.toml untouched")
            t.expect(!existsHome(".claude/settings.json.bak-agent-lume", in: home), "no backup in dry run")
            t.expect(!existsHome(".gemini/config/hooks.json", in: home), "dry run created nothing")
            t.expect(!existsHome(".gemini/config/hooks.json.bak-agent-lume", in: home), "no stray backup")

            let real = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")
            t.equal(real.install(agent: .claude).changes.first?.status, .updated, "real run updates")
            t.equal(readHome(".claude/settings.json.bak-agent-lume", in: home), settings, "backup holds the original")

            let configured = readHome(".claude/settings.json", in: home)
            _ = dry.remove(agents: [.claude])
            t.equal(readHome(".claude/settings.json", in: home), configured, "dry-run remove is read-only")

            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "remove keeps the backup")
            _ = real.remove(agents: [.claude])
            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "cleanup never deletes a backup")
        },

        // MARK: - setup: CLI

        TestCase("setupPromptNeverWritesOnEof") { t in
            t.expect(!SetupPrompt.confirmed(nil), "EOF is a no")
            t.expect(!SetupPrompt.confirmed("n"), "n is a no")
            t.expect(!SetupPrompt.confirmed("N"), "N is a no")
            t.expect(!SetupPrompt.confirmed("  no  "), "padded no is a no")
            t.expect(SetupPrompt.confirmed(""), "bare Enter is a yes")
            t.expect(SetupPrompt.confirmed("  "), "whitespace Enter is a yes")
            t.expect(SetupPrompt.confirmed("y"), "y is a yes")
        },

        TestCase("cliParsingSetup") { t in
            if case let .setup(bare)? = try? CLIParser.parse(["setup"]) {
                t.equal(bare.agents, [], "bare setup auto-detects")
                t.expect(!bare.assumeYes && !bare.dryRun && !bare.remove && !bare.noPreview, "flags default off")
                t.isNil(bare.binary, "no binary override")
            } else {
                t.expect(false, "bare setup did not parse")
            }

            if case let .setup(named)? = try? CLIParser.parse(["setup", "claude", "codex"]) {
                t.equal(named.agents, [.claude, .codex], "explicit agents")
            } else {
                t.expect(false, "named setup did not parse")
            }

            if case let .setup(aliased)? = try? CLIParser.parse(["setup", "agy", "chatgpt", "CLAUDE"]) {
                t.equal(aliased.agents, [.antigravity, .codex, .claude], "aliases resolve, order preserved")
            } else {
                t.expect(false, "alias setup did not parse")
            }

            if case let .setup(deduped)? = try? CLIParser.parse(["setup", "claude", "claude-code", "anthropic"]) {
                t.equal(deduped.agents, [.claude], "duplicates collapse")
            } else {
                t.expect(false, "dedupe setup did not parse")
            }

            if case let .setup(flagged)? = try? CLIParser.parse([
                "setup", "hermes", "--yes", "--dry-run", "--remove", "--no-preview", "--binary", "/tmp/agent-lume",
            ]) {
                t.expect(flagged.assumeYes, "--yes")
                t.expect(flagged.dryRun, "--dry-run")
                t.expect(flagged.remove, "--remove")
                t.expect(flagged.noPreview, "--no-preview")
                t.equal(flagged.binary, "/tmp/agent-lume", "--binary value")
            } else {
                t.expect(false, "flagged setup did not parse")
            }

            if case let .setup(short)? = try? CLIParser.parse(["setup", "-y"]) {
                t.expect(short.assumeYes, "-y")
            } else {
                t.expect(false, "-y did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["setup", "frobnicate"]) }, "unknown agent rejected")
            t.throwsError({ _ = try CLIParser.parse(["setup", "--wat"]) }, "unknown setup flag rejected")
            t.throwsError({ _ = try CLIParser.parse(["setup", "--binary"]) }, "missing binary value rejected")

            do {
                _ = try CLIParser.parse(["setup", "frobnicate"])
            } catch let error as CLIError {
                t.expect(error.description.contains("claude"), "error lists valid agents")
            } catch {
                t.expect(false, "unexpected error type")
            }

            t.expect(CLIParser.usageText.contains("agent-lume setup"), "usage documents setup")
            t.expect(CLIParser.usageText.contains("--remove"), "usage documents --remove")
        },

        // MARK: - v1.3.1 login self-heal (hermetic)

        TestCase("setupStabilizesHomebrewCellarPath") { t in
            // Temp roots live under /var, itself a symlink to /private/var, so
            // full-path equality needs a pre-resolved root.
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let home = root.appendingPathComponent("agent-lume-homebrew-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }

            let prefix = home.appendingPathComponent("opt/homebrew", isDirectory: true)
            let cellar = prefix.appendingPathComponent("Cellar/agent-lume/1.3.1/bin/agent-lume")
            try? FileManager.default.createDirectory(at: cellar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "#!/bin/sh\nexit 0\n".write(to: cellar, atomically: true, encoding: .utf8)

            let stable = prefix.appendingPathComponent("bin/agent-lume")
            try? FileManager.default.createDirectory(at: stable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.createSymbolicLink(
                atPath: stable.path,
                withDestinationPath: "../Cellar/agent-lume/1.3.1/bin/agent-lume"
            )

            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: cellar.path),
                stable.path,
                "a Cellar binary resolves to the stable prefix/bin symlink"
            )
            t.equal(SetupManager.stabilizeHomebrewPath(cellar.path), stable.path, "stabilize returns the symlink path")

            // An explicit --binary override always wins verbatim.
            t.equal(
                SetupManager.resolveBinaryPath(override: cellar.path, homeDir: home, executablePath: "/usr/bin/agent-lume"),
                cellar.path,
                "override beats the running executable and is never stabilized"
            )
            t.equal(
                SetupManager.resolveBinaryPath(override: "/opt/bin/agent-lume", homeDir: home, executablePath: cellar.path),
                "/opt/bin/agent-lume",
                "override is written literally"
            )
            t.equal(
                SetupManager.resolveBinaryPath(override: stable.path, homeDir: home, executablePath: "/usr/bin/agent-lume"),
                stable.path,
                "a symlinked override stays on the stable link instead of collapsing into the Cellar"
            )

            // Without a live stable symlink the Cellar path is the only option.
            try? FileManager.default.removeItem(at: stable)
            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: cellar.path),
                cellar.path,
                "a missing stable symlink leaves the Cellar path alone"
            )
            t.equal(SetupManager.stabilizeHomebrewPath(cellar.path), cellar.path, "no dangling rewrite")

            // Only `<prefix>/bin/agent-lume` tails are stabilized.
            t.equal(
                SetupManager.stabilizeHomebrewPath("\(prefix.path)/Cellar/agent-lume/1.3.1/libexec/agent-lume"),
                "\(prefix.path)/Cellar/agent-lume/1.3.1/libexec/agent-lume",
                "non-bin tails are untouched"
            )
            t.equal(
                SetupManager.stabilizeHomebrewPath("/usr/local/bin/agent-lume"),
                "/usr/local/bin/agent-lume",
                "non-Cellar paths are untouched"
            )
            t.equal(
                SetupManager.stabilizeHomebrewPath("/opt/homebrew/Cellar/other-tool/1.0/bin/agent-lume"),
                "/opt/homebrew/Cellar/other-tool/1.0/bin/agent-lume",
                "another formula's Cellar is untouched"
            )
        },

        TestCase("loginAgentPlistRenderAndLifecycle") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let binary = "/opt/homebrew/bin/agent-lume"

            guard let data = try? LoginAgent.renderPlist(binaryPath: binary),
                  let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let plist = object as? [String: Any] else {
                t.expect(false, "the login plist did not render as a property list")
                return
            }
            t.equal(plist["Label"] as? String, "com.agent-lume.login", "label")
            t.equal(plist["RunAtLoad"] as? Bool, true, "RunAtLoad is true")
            t.isNil(plist["KeepAlive"], "no KeepAlive: the job must not restart")
            t.equal(plist["LimitLoadToSessionType"] as? String, "Aqua", "Aqua GUI session only")
            t.equal(plist["ProcessType"] as? String, "Background", "background process type")
            t.equal(plist["Nice"] as? Int, 10, "nice 10")
            t.equal(plist["ProgramArguments"] as? [String], [binary, "boot"], "empty agents boot the auto-heal path")

            let text = String(decoding: data, as: UTF8.self)
            t.expect(text.hasPrefix("<?xml"), "rendered as XML, not hand-built text")
            t.expect(!text.contains("KeepAlive"), "KeepAlive appears nowhere in the plist")

            guard let scopedData = try? LoginAgent.renderPlist(binaryPath: binary, agents: [.codex, .claude, .codex]),
                  let scopedObject = try? PropertyListSerialization.propertyList(from: scopedData, format: nil),
                  let scoped = scopedObject as? [String: Any] else {
                t.expect(false, "the scoped login plist did not render")
                return
            }
            t.equal(
                scoped["ProgramArguments"] as? [String],
                [binary, "boot", "claude", "codex"],
                "explicit agents are deduplicated into canonical order"
            )

            let plistURL = LoginAgent.plistURL(homeDir: home)
            let dry = LoginAgentManager(homeDir: home, binaryPath: binary, dryRun: true)
            t.expect(!dry.isInstalled(), "nothing installed yet")
            t.equal(dry.install().status, .created, "dry run reports the plist it would create")
            t.expect(!FileManager.default.fileExists(atPath: plistURL.path), "dry run wrote nothing")

            let manager = LoginAgentManager(homeDir: home, binaryPath: binary)
            t.equal(manager.install().status, .created, "first install creates the plist")
            t.expect(manager.isInstalled(), "plist exists")
            let attributes = try? FileManager.default.attributesOfItem(atPath: plistURL.path)
            t.equal((attributes?[.posixPermissions] as? NSNumber)?.intValue, 0o644, "plist is mode 0644")
            t.equal(manager.install().status, .unchanged, "a byte-identical re-install is a no-op")

            let moved = LoginAgentManager(homeDir: home, binaryPath: "/usr/local/bin/agent-lume")
            t.equal(moved.install().status, .updated, "a new binary rewrites the plist")
            t.equal(manager.install(agents: [.claude]).status, .updated, "a narrower agent set rewrites the plist")
            guard let rewritten = try? Data(contentsOf: plistURL),
                  let rewrittenObject = try? PropertyListSerialization.propertyList(from: rewritten, format: nil),
                  let rewrittenPlist = rewrittenObject as? [String: Any] else {
                t.expect(false, "the rewritten plist is unreadable")
                return
            }
            t.equal(
                rewrittenPlist["ProgramArguments"] as? [String],
                [binary, "boot", "claude"],
                "the plist follows the binary and agent set it was installed with"
            )

            t.equal(dry.remove().status, .removed, "dry run reports the removal")
            t.expect(manager.isInstalled(), "dry run kept the plist")
            t.equal(manager.remove().status, .removed, "real remove deletes the plist")
            t.expect(!manager.isInstalled(), "plist gone")
            t.equal(manager.remove().status, .absent, "removing again reports absent")
            t.equal(dry.remove().status, .absent, "dry run on a missing plist reports absent")
        },

        TestCase("bootRunnerHealsDriftedHooksAndStaleState") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let stateDir = makeTempDir("boot-state")
            defer { removeTempDir(stateDir) }
            let binary = "/opt/agent-lume"
            let now = Date().timeIntervalSince1970

            writeHome(".claude/settings.json", "{\n  \"model\": \"opus\"\n}\n", in: home)
            writeHome(
                ".gemini/config/hooks.json",
                """
                {
                  "other-tool": { "Stop": [ { "type": "command", "command": "echo hi", "timeout": 1 } ] },
                  "agent-lume": { "Stop": [ { "type": "command", "command": "~/.local/bin/agent-lume hook-agy", "timeout": 5 } ] }
                }

                """,
                in: home
            )
            makeDirectory(".codex", in: home)
            writeHome(
                ".hermes/config.yaml",
                "model: hermes\n\nhooks:\n  on_session_end:\n    - command: \"/opt/agent-lume hook-hermes\"\n      timeout: 5\n",
                in: home
            )
            writeHome(
                ".hermes/shell-hooks-allowlist.json",
                "{\n  \"approvals\": [\n    { \"event\": \"on_session_end\", \"command\": \"/opt/agent-lume hook-hermes\" }\n  ]\n}\n",
                in: home
            )

            let pidURL = stateDir.appendingPathComponent(AwakeController.pidFileName)
            let store = AwakeLeaseStore(directory: stateDir)
            let queue = PendingQueue(directory: stateDir)
            let expiredLeases = "[\n  { \"session\": \"pre-reboot\", \"createdAt\": 1000, \"expiresAt\": 1060, \"minBatteryPercent\": 20 }\n]\n"
            try? "424242".write(to: pidURL, atomically: true, encoding: .utf8)
            try? expiredLeases.write(to: store.fileURL, atomically: true, encoding: .utf8)
            try? queue.record(
                PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: now),
                maxWaitSeconds: 3600,
                now: now
            )

            func treeSnapshot(_ root: URL) -> [String: Data] {
                var files: [String: Data] = [:]
                guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                    return files
                }
                for case let url as URL in walker {
                    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    files[url.path] = isDirectory ? Data("<dir>".utf8) : ((try? Data(contentsOf: url)) ?? Data())
                }
                return files
            }

            let homeBefore = treeSnapshot(home)
            let stateBefore = treeSnapshot(stateDir)

            let dry = BootRunner(homeDir: home, stateDir: stateDir, binaryPath: binary, dryRun: true)
            let dryReport = dry.run()
            t.equal(dryReport.healedAgents, [.claude, .antigravity, .codex, .hermes], "dry run reports the drifted agents")
            t.equal(dryReport.unchangedAgents, [], "a Stop-only Hermes install is drifted too")
            t.equal(dryReport.skippedAgents, [], "nothing skipped")
            t.expect(dryReport.cleanedStaleAwakePID, "dry run spots the stale awake.pid")
            t.expect(dryReport.cleanedExpiredAwakeStore, "dry run spots the expired lease store")
            t.equal(dryReport.pendingRevisitCount, 1, "the surviving glow is counted")
            t.expect(!dryReport.startedRevisitWatcher, "dry run never spawns the watcher")
            t.equal(treeSnapshot(home), homeBefore, "dry run wrote nothing under the temp home")
            t.equal(treeSnapshot(stateDir), stateBefore, "dry run wrote nothing to the state directory")

            var watcherSpawns = 0
            let real = BootRunner(homeDir: home, stateDir: stateDir, binaryPath: binary) {
                watcherSpawns += 1
                return true
            }
            let report = real.run()
            t.equal(report.healedAgents, [.claude, .antigravity, .codex, .hermes], "the real run heals the same agents")
            t.equal(report.unchangedAgents, [], "every agent was drifted")
            t.expect(report.cleanedStaleAwakePID, "stale awake.pid swept")
            t.expect(report.cleanedExpiredAwakeStore, "expired leases cleared")
            t.equal(report.pendingRevisitCount, 1, "the pending glow survives the sweep")
            t.expect(report.startedRevisitWatcher, "the replay watcher is resumed")
            t.equal(watcherSpawns, 1, "exactly one watcher spawn")

            let hooksText = readHome(".gemini/config/hooks.json", in: home) ?? ""
            t.expect(hooksText.contains("/opt/agent-lume hook-agy"), "hooks.json now points at the absolute binary")
            t.expect(!hooksText.contains("~/.local/bin"), "the tilde path is gone")
            t.expect(hooksText.contains("other-tool"), "foreign hook keys survive the repair")
            t.expect(hooksText.contains("PreToolUse"), "the repair upgrades to PreToolUse")
            t.expect(hooksText.contains("ask_question|notify_user|request_user_input"), "the mid-flow matcher is wired")
            t.expect((readHome(".claude/settings.json", in: home) ?? "").contains("notify --agent claude"), "claude Stop hook wired")
            t.expect((readHome(".claude/settings.json", in: home) ?? "").contains("AskUserQuestion"), "claude mid-flow hook wired")
            t.expect((readHome(".codex/config.toml", in: home) ?? "").contains("notify = ["), "codex notify wired")
            let hermesConfig = readHome(".hermes/config.yaml", in: home) ?? ""
            t.expect(hermesConfig.contains("on_human_input_request:"), "the boot upgrade adds Hermes human-input wiring")
            let allowlist = jsonObject(readHome(".hermes/shell-hooks-allowlist.json", in: home) ?? "")
            t.equal((allowlist?["approvals"] as? [[String: Any]])?.count, 2, "the boot upgrade approves both Hermes events")
            t.expect(!FileManager.default.fileExists(atPath: pidURL.path), "stale awake.pid removed")
            t.expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "expired lease store removed")
            t.equal(queue.all(maxWaitSeconds: 3600).count, 1, "the pending glow is still queued")

            let again = real.run()
            t.equal(again.healedAgents, [], "a second boot heals nothing")
            t.equal(again.unchangedAgents.count, 4, "all four agents are wired")
            t.expect(!again.cleanedStaleAwakePID, "no stale pid on the second boot")
            t.expect(!again.cleanedExpiredAwakeStore, "no expired store on the second boot")

            // A live holder owns awake.lock: none of its files may be touched.
            try? "12345".write(to: pidURL, atomically: true, encoding: .utf8)
            try? expiredLeases.write(to: store.fileURL, atomically: true, encoding: .utf8)
            let lockURL = stateDir.appendingPathComponent(AwakeController.lockName)
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "the test takes the awake lock")
            let busy = real.run()
            t.expect(!busy.cleanedStaleAwakePID, "no sweep while a holder owns the awake lock")
            t.expect(!busy.cleanedExpiredAwakeStore, "no lease clear while a holder owns the awake lock")
            t.expect(FileManager.default.fileExists(atPath: pidURL.path), "awake.pid survives a live holder")
            t.expect(FileManager.default.fileExists(atPath: store.fileURL.path), "the lease store survives a live holder")
            flock(descriptor, LOCK_UN)
            close(descriptor)

            // An explicit agent subset only touches the agents it names.
            writeHome(".codex/config.toml", "model = \"gpt-5\"\n", in: home)
            let driftedCodex = readHome(".codex/config.toml", in: home)
            let scoped = real.run(explicitAgents: [.claude])
            t.equal(scoped.healedAgents, [], "a scoped boot heals nothing new for claude")
            t.equal(scoped.unchangedAgents, [.claude], "only the named agent is consulted")
            t.equal(scoped.skippedAgents, [], "nothing skipped")
            t.equal(readHome(".codex/config.toml", in: home), driftedCodex, "codex is untouched by a scoped boot")
        },

        TestCase("setupDetectsDualInstalledBinaries") { t in
            let home = makeHome()
            defer { cleanup(home) }

            func makeExecutable(_ relative: String, _ body: String) -> String {
                let url = home.appendingPathComponent(relative)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? body.write(to: url, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: 0o755)],
                    ofItemAtPath: url.path
                )
                return url.path
            }

            let local = makeExecutable("local/agent-lume", "#!/bin/sh\nexit 0\n")
            let brew = makeExecutable("brew/agent-lume", "#!/bin/sh\nsleep 1\n")

            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [local, brew]),
                [brew],
                "a second distinct executable is reported"
            )

            // A symlink to the active binary is the same install, not a duplicate.
            let linkURL = home.appendingPathComponent("link/agent-lume")
            try? FileManager.default.createDirectory(
                at: linkURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: brew)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: brew, homeDir: home, candidates: [linkURL.path, brew]),
                [],
                "a symlink to the same binary is not a duplicate"
            )

            // Two links to the same target collapse into one report.
            let secondLink = home.appendingPathComponent("link2/agent-lume")
            try? FileManager.default.createDirectory(
                at: secondLink.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(atPath: secondLink.path, withDestinationPath: brew)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [linkURL.path, secondLink.path]),
                [linkURL.path],
                "duplicate targets are reported once"
            )

            // Non-executable and missing candidates are ignored.
            let plain = home.appendingPathComponent("plain/agent-lume")
            try? FileManager.default.createDirectory(
                at: plain.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? "not a program\n".write(to: plain, atomically: true, encoding: .utf8)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [plain.path]),
                [],
                "a non-executable file is ignored"
            )
            t.equal(
                SetupManager.otherInstalledBinaries(
                    activeBinaryPath: local,
                    homeDir: home,
                    candidates: [home.appendingPathComponent("gone/agent-lume").path]
                ),
                [],
                "a missing candidate is ignored"
            )

            t.equal(
                SetupManager.standardBinaryCandidates(homeDir: home),
                [
                    home.appendingPathComponent(".local/bin/agent-lume").path,
                    "/opt/homebrew/bin/agent-lume",
                    "/usr/local/bin/agent-lume",
                ],
                "standard candidates cover curl and both Homebrew prefixes"
            )

            // Detection is strictly read-only.
            let before = try? Data(contentsOf: URL(fileURLWithPath: brew))
            _ = SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home)
            t.equal(try? Data(contentsOf: URL(fileURLWithPath: brew)), before, "detection mutates nothing")
        },

        // MARK: - v1.5: Cursor (Grok Build)

        TestCase("setupCursorHooksEditor") { t in
            let home = makeHome()
            defer { cleanup(home) }
            makeDirectory(".cursor", in: home)
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")

            // Fresh install.
            let fresh = manager.install(agent: .cursor)
            t.expect(fresh.detected, "Cursor detected")
            t.equal(fresh.changes.count, 1, "one hooks file")
            t.equal(fresh.changes.first?.status, .created, "hooks.json created")
            guard let created = readHome(".cursor/hooks.json", in: home), let root = jsonObject(created) else {
                t.expect(false, "hooks.json is readable JSON")
                return
            }
            t.equal(root["version"] as? Int, 1, "schema version 1 is written")
            t.equal(
                commands(root),
                ["/opt/agent-lume notify --agent grok --detach"],
                "the stop hook runs the grok preset"
            )

            // Idempotent.
            t.equal(manager.install(agent: .cursor).changes.first?.status, .unchanged, "second install is a no-op")

            // Foreign hooks coexist and are never grafted onto.
            let foreign = """
            {
              "version": 1,
              "hooks": {
                "beforeShellExecution": [
                  { "command": "/usr/bin/true", "failClosed": true }
                ],
                "stop": [
                  { "command": "/usr/local/bin/other-hook", "failClosed": true }
                ]
              }
            }
            """
            writeHome(".cursor/hooks.json", foreign, in: home)
            t.equal(manager.install(agent: .cursor).changes.first?.status, .updated, "foreign file updated")
            guard let merged = readHome(".cursor/hooks.json", in: home), let mergedRoot = jsonObject(merged) else {
                t.expect(false, "merged hooks.json is readable")
                return
            }
            t.equal(mergedRoot["version"] as? Int, 1, "version stays 1")
            let hooks = mergedRoot["hooks"] as? [String: Any]
            let stop = hooks?["stop"] as? [[String: Any]] ?? []
            t.equal(stop.count, 2, "foreign stop entry kept, ours added beside it")
            t.equal(stop.first?["failClosed"] as? Bool, true, "foreign failClosed decision preserved")
            t.equal(stop.first?["command"] as? String, "/usr/local/bin/other-hook", "foreign command untouched")
            t.equal(stop.last?["command"] as? String, "/opt/agent-lume notify --agent grok --detach", "our entry appended")
            let shell = hooks?["beforeShellExecution"] as? [[String: Any]] ?? []
            t.equal(shell.first?["failClosed"] as? Bool, true, "beforeShellExecution untouched")

            // A user's own binary that merely matches our name is not claimed.
            writeHome(
                ".cursor/hooks.json",
                "{\"version\": 1, \"hooks\": {\"stop\": [{\"command\": \"/usr/bin/true\"}]}}\n",
                in: home
            )
            t.equal(manager.remove(agent: .cursor).changes.first?.status, .unchanged, "foreign-only stop is left alone")

            // Clean removal of our entry only.
            _ = manager.install(agent: .cursor)
            let removed = manager.remove(agent: .cursor)
            t.equal(removed.changes.first?.status, .updated, "our entry removed")
            guard let after = readHome(".cursor/hooks.json", in: home), let afterRoot = jsonObject(after) else {
                t.expect(false, "hooks.json readable after removal")
                return
            }
            t.equal(
                commands(afterRoot),
                ["/usr/bin/true"],
                "only the foreign command survives removal"
            )
            t.equal(afterRoot["version"] as? Int, 1, "version is preserved on removal")

            // Removing twice is a quiet no-op.
            t.equal(manager.remove(agent: .cursor).changes.first?.status, .unchanged, "second removal changes nothing")
        },

        TestCase("setupCursorHooksRejectsBadShapes") { t in
            // Malformed JSON is never rewritten; an array-typed hooks block is skipped.
            t.equal(
                CursorHooksEditor.apply(text: "{not json", binaryPath: "/opt/agent-lume").skipReason,
                "existing hooks.json is not valid JSON — left untouched",
                "invalid JSON is skipped"
            )
            t.isNotNil(
                CursorHooksEditor.apply(text: "{\"hooks\": []}", binaryPath: "/opt/agent-lume").skipReason,
                "an array hooks block is skipped"
            )
            t.isNotNil(
                CursorHooksEditor.apply(text: "{\"hooks\": {\"stop\": {}}}", binaryPath: "/opt/agent-lume").skipReason,
                "a non-array stop block is skipped"
            )
            t.isNotNil(CursorHooksEditor.remove(text: "{not json").skipReason, "remove on invalid JSON is skipped")
            t.equal(CursorHooksEditor.remove(text: "{not json").changed, false, "invalid JSON stays untouched")
        },

        // MARK: - v1.5: Gemini CLI

        TestCase("setupGeminiSettingsMerge") { t in
            let home = makeHome()
            defer { cleanup(home) }
            writeHome(
                ".gemini/settings.json",
                """
                {
                  "theme": "GitHub",
                  "security": { "auth": { "selectedType": "oauth" } },
                  "hooks": {
                    "BeforeTool": [
                      {
                        "matcher": "write_file",
                        "hooks": [
                          { "name": "guard", "type": "command", "command": "/usr/bin/true", "timeout": 1000 }
                        ]
                      }
                    ],
                    "Notification": [
                      {
                        "matcher": "ToolPermission",
                        "hooks": [
                          { "name": "mine", "type": "command", "command": "/usr/local/bin/foreign" }
                        ]
                      }
                    ]
                  }
                }
                """,
                in: home
            )
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")
            let outcome = manager.install(agent: .gemini)
            t.expect(outcome.detected, "Gemini CLI detected from settings.json")
            t.equal(outcome.changes.first?.status, .updated, "settings.json updated")

            guard let text = readHome(".gemini/settings.json", in: home), let root = jsonObject(text) else {
                t.expect(false, "settings.json readable")
                return
            }
            t.equal(root["theme"] as? String, "GitHub", "theme preserved")
            t.isNotNil(root["security"], "security block preserved")
            let hooks = root["hooks"] as? [String: Any]

            let afterAgent = hooks?["AfterAgent"] as? [[String: Any]] ?? []
            t.equal(afterAgent.count, 1, "one AfterAgent group")
            let afterEntries = afterAgent.first?["hooks"] as? [[String: Any]] ?? []
            t.equal(afterEntries.count, 1, "one AfterAgent entry")
            t.equal(afterEntries.first?["command"] as? String, "/opt/agent-lume notify --agent gemini --detach", "gemini preset")
            t.equal(afterEntries.first?["timeout"] as? Int, 5000, "5000 ms timeout")

            let notification = hooks?["Notification"] as? [[String: Any]] ?? []
            t.equal(notification.count, 2, "a foreign ToolPermission group is never grafted onto")
            t.equal(notification.first?["matcher"] as? String, "ToolPermission", "foreign matcher intact")
            t.equal(
                (notification.first?["hooks"] as? [[String: Any]])?.count,
                1,
                "foreign group keeps exactly its own command"
            )
            t.equal(notification.last?["matcher"] as? String, "ToolPermission", "our group carries the matcher")
            let approvalEntries = notification.last?["hooks"] as? [[String: Any]] ?? []
            t.equal(approvalEntries.first?["command"] as? String, "/opt/agent-lume notify --agent approval --detach", "approval preset")
            t.equal(approvalEntries.first?["timeout"] as? Int, 5000, "approval timeout")

            let beforeTool = hooks?["BeforeTool"] as? [[String: Any]] ?? []
            t.equal(beforeTool.count, 1, "unrelated hook groups untouched")

            // Idempotent.
            t.equal(manager.install(agent: .gemini).changes.first?.status, .unchanged, "second install is a no-op")

            // Removal keeps every foreign key and drops only our hooks.
            t.equal(manager.remove(agent: .gemini).changes.first?.status, .updated, "our hooks removed")
            guard let cleaned = readHome(".gemini/settings.json", in: home), let cleanedRoot = jsonObject(cleaned) else {
                t.expect(false, "settings.json readable after removal")
                return
            }
            t.equal(cleanedRoot["theme"] as? String, "GitHub", "theme survives removal")
            t.isNotNil(cleanedRoot["security"], "security survives removal")
            let cleanedHooks = cleanedRoot["hooks"] as? [String: Any]
            t.isNil(cleanedHooks?["AfterAgent"], "our AfterAgent group is gone")
            t.equal((cleanedHooks?["Notification"] as? [Any])?.count, 1, "foreign Notification group survives")
            t.equal((cleanedHooks?["BeforeTool"] as? [Any])?.count, 1, "BeforeTool survives")
            t.expect(!commands(cleanedRoot).contains { $0.contains("agent-lume") }, "no agent-lume command remains")
        },

        TestCase("setupGeminiRejectsBadShapes") { t in
            t.isNotNil(
                GeminiCLISettingsEditor.apply(text: "{not json", binaryPath: "/opt/agent-lume").skipReason,
                "invalid JSON is skipped"
            )
            t.isNotNil(
                GeminiCLISettingsEditor.apply(text: "{\"hooks\": {\"AfterAgent\": 3}}", binaryPath: "/opt/agent-lume").skipReason,
                "a non-array hook block is skipped"
            )
            t.equal(GeminiCLISettingsEditor.apply(text: nil, binaryPath: "/bin/x").changed, true, "a nil file is a fresh install")
        },

        // MARK: - v1.5: OpenCode

        TestCase("setupOpenCodePluginEditor") { t in
            let home = makeHome()
            defer { cleanup(home) }
            makeDirectory(".config/opencode", in: home)
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")

            let fresh = manager.install(agent: .opencode)
            t.expect(fresh.detected, "OpenCode detected")
            t.equal(fresh.changes.first?.status, .created, "plugin created")
            guard let plugin = readHome(".config/opencode/plugins/agent-lume.js", in: home) else {
                t.expect(false, "plugin file exists")
                return
            }
            t.expect(plugin.hasPrefix(OpenCodePluginEditor.managedMarker), "managed marker leads the file")
            t.expect(plugin.contains("session.idle"), "idle completion wired")
            t.expect(plugin.contains("session.error"), "error wired")
            t.expect(plugin.contains("permission.updated"), "permission.updated wired")
            t.expect(plugin.contains("permission.asked"), "permission.asked wired")
            t.expect(plugin.contains("/opt/agent-lume"), "absolute binary path embedded")
            t.expect(plugin.contains("--detach"), "fires detached")

            t.equal(manager.install(agent: .opencode).changes.first?.status, .unchanged, "second install is a no-op")

            // A hand-written plugin is never overwritten...
            let handwritten = "export const Mine = async () => ({});\n"
            writeHome(".config/opencode/plugins/agent-lume.js", handwritten, in: home)
            let skipped = manager.install(agent: .opencode)
            t.equal(skipped.changes.first?.status, .skipped, "hand-written plugin install is skipped")
            t.equal(readHome(".config/opencode/plugins/agent-lume.js", in: home), handwritten, "hand-written plugin untouched")

            // ...and never deleted.
            let refused = manager.remove(agent: .opencode)
            t.equal(refused.changes.first?.status, .skipped, "hand-written plugin removal is refused")
            t.equal(readHome(".config/opencode/plugins/agent-lume.js", in: home), handwritten, "hand-written plugin survives remove")

            // A managed plugin is deleted cleanly, and removing twice is a no-op.
            try? FileManager.default.removeItem(at: home.appendingPathComponent(".config/opencode/plugins/agent-lume.js"))
            t.equal(manager.install(agent: .opencode).changes.first?.status, .created, "managed plugin recreated")
            let removed = manager.remove(agent: .opencode)
            t.equal(removed.changes.first?.status, .removed, "managed plugin deleted")
            t.expect(!existsHome(".config/opencode/plugins/agent-lume.js", in: home), "file is gone")
            t.equal(manager.remove(agent: .opencode).changes.first?.status, .absent, "second removal is absent")
        },

        TestCase("setupDryRunNeverWritesNewAgents") { t in
            let home = makeHome()
            defer { cleanup(home) }
            makeDirectory(".cursor", in: home)
            makeDirectory(".config/opencode", in: home)
            writeHome(".gemini/settings.json", "{}\n", in: home)
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)

            let outcomes = manager.install(agents: [.cursor, .gemini, .opencode])
            t.equal(
                outcomes.map { $0.changes.first?.status },
                [.created, .updated, .created],
                "dry run reports the plan (settings.json already exists)"
            )
            t.expect(!existsHome(".cursor/hooks.json", in: home), "no hooks.json written")
            t.equal(readHome(".gemini/settings.json", in: home), "{}\n", "settings.json untouched")
            t.expect(!existsHome(".config/opencode/plugins/agent-lume.js", in: home), "no plugin written")
            let cursorFiles = (try? FileManager.default.contentsOfDirectory(
                atPath: home.appendingPathComponent(".cursor").path
            )) ?? []
            t.equal(cursorFiles.count, 0, "no backups or strays under ~/.cursor")
        },
    ]
}
