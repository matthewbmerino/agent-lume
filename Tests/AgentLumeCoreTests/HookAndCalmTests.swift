/// Hook payload routing, spawn arguments and calm/lively delegation rules.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static let hookAndCalmCases: [TestCase] = [

        TestCase("antigravityHookRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.antigravity(payload: json.data(using: .utf8))
            }
            t.equal(decide("{\"terminationReason\":\"NO_TOOL_CALL\",\"fullyIdle\":true}").presetName, "antigravity", "NO_TOOL_CALL")
            t.equal(decide("{\"terminationReason\":\"ERROR\"}").presetName, "error", "ERROR")
            t.equal(decide("{\"terminationReason\":\"error\"}").presetName, "error", "lowercase error")
            t.expect(decide("{\"terminationReason\":\"USER_CANCELED\"}").isNoOp, "USER_CANCELED is a no-op")
            t.expect(decide("{\"terminationReason\":\"USER_CANCELLED\"}").isNoOp, "USER_CANCELLED spelling")
            t.equal(decide("{\"fullyIdle\":true}").presetName, "antigravity", "missing reason treated as completion")
            t.equal(decide("{\"terminationReason\":\"WEIRD_NEW_REASON\"}").presetName, "antigravity", "unknown reason")
            t.expect(decide("not json at all").isNoOp, "malformed stdin is a no-op")
            t.expect(HookDecision.antigravity(payload: nil).isNoOp, "nil payload is a no-op")
            t.expect(HookDecision.antigravity(payload: Data()).isNoOp, "empty payload is a no-op")
            t.expect(decide("[1,2,3]").isNoOp, "non-object JSON is a no-op")
            t.expect(decide("{\"terminationReason\":\"ERROR\"}").reason.contains("ERROR"), "reason string captured")
        },

        TestCase("antigravityPreToolUseRouting") { t in
            func payload(_ object: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            }
            func decide(_ object: [String: Any]) -> NotificationDecision {
                HookDecision.antigravity(payload: payload(object))
            }

            for tool in ["ask_question", "notify_user", "request_user_input", "ask_user", "Ask_Question"] {
                let decision = decide(["hookEventName": "PreToolUse", "toolCall": ["name": tool]])
                t.equal(decision.presetName, "approval", "\(tool) asks the user")
                t.expect(decision.reason.contains(tool), "\(tool) is named in the reason")
            }
            t.equal(
                decide(["hook_event_name": "pre_tool_use", "tool_call": ["name": "ask_question"]]).presetName,
                "approval",
                "snake_case event and tool call keys"
            )
            t.equal(
                decide(["hookEventName": "PreToolUse", "toolName": "notify_user"]).presetName,
                "approval",
                "flat toolName fallback"
            )
            t.equal(
                decide(["hookEventName": "PreToolUse", "tool_name": "request_user_input"]).presetName,
                "approval",
                "flat tool_name fallback"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse", "toolCall": ["name": "bash"]]).isNoOp,
                "an ordinary tool is ignored"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse", "toolCall": ["name": "  "]]).isNoOp,
                "a blank tool name is ignored"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse"]).isNoOp,
                "PreToolUse without a tool is ignored"
            )

            // Stop routing is untouched by the new branch.
            t.equal(decide(["terminationReason": "NO_TOOLL_CALL"]).presetName, "antigravity", "Stop still completes")
            t.equal(decide(["hookEventName": "Stop", "terminationReason": "ERROR"]).presetName, "error", "Stop still errors")

            // stdout contract: PreToolUse needs an explicit decision, everything else `{}`.
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hookEventName": "PreToolUse", "toolCall": ["name": "bash"]])),
                #"{"decision":"allow"}"#,
                "PreToolUse answers allow even when it glows nothing"
            )
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hook_event_name": "pre_tool_use"])),
                #"{"decision":"allow"}"#,
                "snake_case PreToolUse answers allow"
            )
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hookEventName": "Stop"])),
                "{}",
                "Stop keeps the historical empty object"
            )
            t.equal(HookDecision.antigravityResponseJSON(payload: nil), "{}", "nil payload answers {}")
            t.equal(HookDecision.antigravityResponseJSON(payload: Data("not json".utf8)), "{}", "malformed payload answers {}")

            // A mid-flow question must break through calm mode even inside a delegated,
            // not-fully-idle Antigravity subagent.
            let delegated = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"child-2","rootConversationId":"root-1"}"#,
            ]
            let approvalPayload = payload([
                "hookEventName": "PreToolUse",
                "toolCall": ["name": "ask_question"],
                "fullyIdle": false,
            ])
            t.isNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "approval",
                    sourceAgent: "antigravity",
                    environment: delegated,
                    payload: approvalPayload
                ),
                "PreToolUse ask_question breaks through calm mode inside a subagent"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "antigravity",
                    sourceAgent: "antigravity",
                    environment: delegated,
                    payload: approvalPayload
                ),
                "the same subagent's completion is still muted"
            )
        },

        TestCase("hermesHookRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.hermes(payload: json.data(using: .utf8))
            }
            t.equal(decide("{\"hook_event_name\":\"on_session_end\",\"extra\":{\"completed\":true,\"failed\":false,\"interrupted\":false}}").presetName, "hermes", "completed")
            t.equal(decide("{\"extra\":{\"failed\":true}}").presetName, "error", "failed")
            t.expect(decide("{\"extra\":{\"interrupted\":true}}").isNoOp, "interrupted no-op")
            t.expect(decide("{\"extra\":{\"failed\":true,\"interrupted\":true}}").isNoOp, "interrupted wins over failed")
            t.equal(decide("{\"failed\":\"true\"}").presetName, "error", "stringly bool")
            t.equal(decide("{\"failed\":1}").presetName, "error", "numeric bool")
            t.equal(decide("{\"hook_event_name\":\"on_session_end\"}").presetName, "hermes", "bare session end")
            t.expect(decide("").isNoOp, "empty is a no-op")
            t.expect(decide("{oops").isNoOp, "malformed is a no-op")
        },

        TestCase("hermesHumanInputRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.hermes(payload: json.data(using: .utf8))
            }

            for event in ["on_human_input_request", "pre_approval_request", "on_session_prompt", "ON_HUMAN_INPUT_REQUEST"] {
                let decision = decide("{\"hook_event_name\":\"\(event)\"}")
                t.equal(decision.presetName, "approval", "\(event) needs a human")
                t.expect(decision.reason.contains(event), "\(event) is named in the reason")
            }
            t.equal(
                decide("{\"event\":\"on_human_input_request\"}").presetName,
                "approval",
                "the short event key works too"
            )
            t.equal(
                decide("{\"extra\":{\"event\":\"on_human_input_request\"}}").presetName,
                "approval",
                "an event nested in extra works too"
            )
            // The approval branch wins over a stale completion flag.
            t.equal(
                decide("{\"hook_event_name\":\"on_human_input_request\",\"extra\":{\"completed\":true}}").presetName,
                "approval",
                "human input outranks a completion flag"
            )
            t.equal(
                decide("{\"hook_event_name\":\"on_session_end\",\"extra\":{\"completed\":true}}").presetName,
                "hermes",
                "session end still completes normally"
            )

            let delegated = ["ANTIGRAVITY_AGENT": "1"]
            t.isNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "approval",
                    sourceAgent: "hermes",
                    environment: delegated
                ),
                "Hermes approval breaks through calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "hermes",
                    sourceAgent: "hermes",
                    environment: delegated
                ),
                "Hermes completion stays muted in calm mode"
            )
        },

        TestCase("hookSpawnArguments") { t in
            let notify = NotificationDecision.notify("error", "failed")
            t.equal(HookDecision.notifyArguments(for: notify), ["notify", "--agent", "error", "--detach"], "notify argv")
            t.equal(HookDecision.notifyArguments(for: notify, detach: false), ["notify", "--agent", "error"], "inline argv")
            t.isNil(HookDecision.notifyArguments(for: .noOp("cancel")), "no-op spawns nothing")
        },

        // MARK: - v1.2: calm vs lively notification mode

        TestCase("notificationModeAndDelegationFilter") { t in
            t.equal(NotificationMode.defaultMode, .calm, "calm is the default mode")
            t.equal(NotificationMode.resolve("calm"), .calm, "calm parses")
            t.equal(NotificationMode.resolve("LIVELY"), .lively, "lively parses case-insensitively")
            t.equal(NotificationMode.resolve("top-level"), .calm, "top-level alias")
            t.isNil(NotificationMode.resolve("hyper"), "unknown mode is nil")

            let inAgy = ["ANTIGRAVITY_AGENT": "1"]
            let inClaude = ["CLAUDECODE": "1"]
            let inCodex = ["CODEX_THREAD_ID": "t-123"]
            let cleanEnv: [String: String] = [:]

            t.equal(DelegationFilter.outerOrchestrator(environment: inAgy), "antigravity", "detects Antigravity parent")
            t.equal(DelegationFilter.outerOrchestrator(environment: inClaude), "claude", "detects Claude parent")
            t.equal(DelegationFilter.outerOrchestrator(environment: inCodex), "codex", "detects Codex parent")
            t.isNil(DelegationFilter.outerOrchestrator(environment: cleanEnv), "clean shell has no parent orchestrator")

            // Calm mode suppresses delegated child completions and child errors.
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: inAgy),
                "Hermes inside Antigravity is muted in calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: inAgy),
                "Hermes error inside Antigravity is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: inAgy),
                "top-level Antigravity glows in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "antigravity", environment: inAgy),
                "top-level Antigravity error glows in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: inAgy),
                "approval ALWAYS breaks through in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: cleanEnv),
                "standalone Hermes glows in calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "codex", sourceAgent: nil, environment: inClaude),
                "Codex inside Claude Code is muted in calm mode"
            )

            // Nested subagents of the same orchestrator are muted in calm mode.
            let hermesChild = ["HERMES_PARENT_SESSION_ID": "sess-1"]
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: hermesChild),
                "nested Hermes subagent is muted in calm mode"
            )
            let agySubagentEnv = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"child-2","rootConversationId":"root-1"}"#,
            ]
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: agySubagentEnv),
                "nested Antigravity subagent is muted in calm mode"
            )
            let agyRootEnv = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"root-1","rootConversationId":"root-1"}"#,
            ]
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: agyRootEnv),
                "root Antigravity conversation glows in calm mode"
            )
            let subagentPayload = Data(#"{"hook_event_name":"subagent_stop","completed":true}"#.utf8)
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: cleanEnv, payload: subagentPayload),
                "subagent_stop payload is muted in calm mode"
            )

            // Lively mode never suppresses delegated children or subagents.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: inAgy),
                "lively mode glows for delegated Hermes"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: hermesChild),
                "lively mode glows for nested Hermes subagents"
            )
        },

        TestCase("modeConfigPromptAndCLI") { t in
            let dir = makeTempDir("mode-config")
            defer { removeTempDir(dir) }
            let configURL = dir.appendingPathComponent("config.json")

            // setMode creates a clean minimal config and preserves existing fields.
            try? ConfigLoader.setMode(.lively, at: configURL)
            t.equal(ConfigLoader.load(from: configURL).config.resolvedMode, .lively, "lively persisted")

            let custom = ##"{"version":1,"display":"cursor","presets":{"claude":{"color":"#112233"}}}"##
            try? custom.write(to: configURL, atomically: true, encoding: .utf8)
            try? ConfigLoader.setMode(.calm, at: configURL)
            let reloaded = ConfigLoader.load(from: configURL).config
            t.equal(reloaded.resolvedMode, .calm, "mode updated to calm")
            t.equal(reloaded.resolvedDisplay, .cursor, "existing display preserved")
            t.equal(reloaded.preset(for: "claude").colorHex, "#112233", "existing preset preserved")

            // SetupPrompt.chooseMode safety.
            t.isNil(SetupPrompt.chooseMode(nil, fallback: .calm), "EOF returns nil")
            t.equal(SetupPrompt.chooseMode("", fallback: .calm), .calm, "Enter accepts calm fallback")
            t.equal(SetupPrompt.chooseMode("   ", fallback: .lively), .lively, "Enter accepts lively fallback")
            t.equal(SetupPrompt.chooseMode("1", fallback: .lively), .calm, "1 chooses calm")
            t.equal(SetupPrompt.chooseMode("2", fallback: .calm), .lively, "2 chooses lively")
            t.equal(SetupPrompt.chooseMode("lively", fallback: .calm), .lively, "lively word works")
            t.isNil(SetupPrompt.chooseMode("9", fallback: .calm), "invalid choice returns nil")

            // CLI parsing for mode command and --mode/--source flags.
            t.equal(try? CLIParser.parse(["mode"]), .mode(nil), "bare mode queries current mode")
            t.equal(try? CLIParser.parse(["mode", "calm"]), .mode(.calm), "mode calm")
            t.equal(try? CLIParser.parse(["mode", "lively"]), .mode(.lively), "mode lively")
            t.throwsError({ _ = try CLIParser.parse(["mode", "loud"]) }, "unknown mode rejected")

            if case let .notify(n)? = try? CLIParser.parse(["notify", "--agent", "error", "--mode", "lively", "--source", "hermes"]) {
                t.equal(n.mode, .lively, "notify --mode")
                t.equal(n.source, "hermes", "notify --source")
            } else {
                t.expect(false, "notify --mode/--source did not parse")
            }
            if case let .setup(s)? = try? CLIParser.parse(["setup", "--mode", "lively", "--yes"]) {
                t.equal(s.mode, .lively, "setup --mode")
                t.expect(s.assumeYes, "setup --yes")
            } else {
                t.expect(false, "setup --mode did not parse")
            }

            // Runner suppresses delegated child glow before defer/draw in calm mode.
            let away = MockPresence(snapshotValue: PresenceSnapshot(isScreenLocked: true, isDisplayAsleep: false, isOnConsole: true, idleSeconds: 0))
            var suppressedReason: String?
            var deferred = false
            let runner = Runner(
                config: .defaultConfig,
                presenceProvider: away,
                stateDir: dir,
                environment: ["ANTIGRAVITY_AGENT": "1"],
                onDefer: { _ in deferred = true },
                onSuppress: { suppressedReason = $0 }
            )
            let hermesPreset = Preset.builtin("hermes")!
            let calmReq = PulseRequest(preset: hermesPreset, detach: false, mode: .calm, sourceAgent: "hermes")
            t.equal(runner.execute(calmReq), 0, "suppressed notify exits 0")
            t.equal(suppressedReason, "calm:delegated-by-antigravity", "calm suppresses delegated Hermes")
            t.expect(!deferred, "suppressed glow is never stashed into revisit queue")

            let livelyReq = PulseRequest(preset: hermesPreset, detach: false, mode: .lively, sourceAgent: "hermes")
            t.equal(runner.execute(livelyReq), 0, "lively notify exits 0")
            t.expect(deferred, "lively mode proceeds to defer/draw")
        },

        TestCase("hermesGatewayCalmModeSuppression") { t in
            let tempHome = makeTempDir("hermes-gateway-calm")
            defer { removeTempDir(tempHome) }

            let defaultHermesDir = tempHome.appendingPathComponent(".hermes", isDirectory: true)
            let bettingHermesDir = defaultHermesDir.appendingPathComponent("profiles/betting", isDirectory: true)
            try? FileManager.default.createDirectory(at: defaultHermesDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: bettingHermesDir, withIntermediateDirectories: true)

            let defaultDB = defaultHermesDir.appendingPathComponent("state.db")
            let bettingDB = bettingHermesDir.appendingPathComponent("state.db")

            t.expect(
                createHermesTestDB(
                    at: defaultDB,
                    rows: [
                        ("local-oneshot-1", "oneshot", nil),
                        ("local-cron-1", "cron", nil),
                        ("sub-worker-1", "subagent", "local-oneshot-1"),
                        ("child-desktop-1", "desktop", "local-parent-1"),
                        ("local-desktop-1", "desktop", nil),
                        ("local-cli-1", "cli", nil),
                        ("local-interactive-1", "local", nil),
                        ("local-telegram-1", "telegram", nil),
                    ]
                ),
                "created temp default state.db"
            )
            t.expect(
                createHermesTestDB(
                    at: bettingDB,
                    rows: [
                        ("local-betting-oneshot", "oneshot", nil),
                    ]
                ),
                "created temp betting profile state.db"
            )

            // Gateway daemon environment: NO ANTIGRAVITY_AGENT or outer orchestrator env vars.
            let gatewayEnv = [
                "HOME": tempHome.path,
                "HERMES_HOME": defaultHermesDir.path,
            ]

            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            // Delegated oneshot via gateway is suppressed in calm mode (both completion and error).
            let oneshotPayload = payload([
                "hook_event_name": "on_session_end",
                "session_id": "local-oneshot-1",
                "profile": "default",
                "extra": ["completed": true, "failed": false, "interrupted": false, "platform": "local"],
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "calm:hermes-oneshot",
                "gateway oneshot completion suppressed in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "calm:hermes-oneshot",
                "gateway oneshot error suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "gateway oneshot glows in lively mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "approval still breaks through in calm mode"
            )

            // Cron and subagent sessions are suppressed in calm mode.
            let cronPayload = payload(["session_id": "local-cron-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: cronPayload),
                "calm:hermes-cron",
                "gateway cron suppressed in calm mode"
            )
            let subagentPayload = payload(["session_id": "sub-worker-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: subagentPayload),
                "calm:nested-subagent",
                "gateway subagent with parent_session_id suppressed in calm mode"
            )
            let childDesktopPayload = payload(["session_id": "child-desktop-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: childDesktopPayload),
                "calm:nested-subagent",
                "any child session with parent_session_id suppressed in calm mode"
            )

            // Real interactive Hermes sessions still glow normally in calm mode.
            for interactiveId in ["local-desktop-1", "local-cli-1", "local-interactive-1", "local-telegram-1"] {
                let interactivePayload = payload(["session_id": interactiveId, "extra": ["completed": true]])
                t.isNil(
                    DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: interactivePayload),
                    "interactive Hermes session '\(interactiveId)' glows in calm mode"
                )
            }

            // Profile fallback when multiplexed gateway keeps HERMES_HOME at default root.
            let bettingPayload = payload([
                "session_id": "local-betting-oneshot",
                "profile": "betting",
                "extra": ["completed": true],
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: bettingPayload),
                "calm:hermes-oneshot",
                "named profile state.db resolves under ~/.hermes/profiles/<profile>"
            )

            // Direct payload hints (kanban_task_id, parent_session_id, source) work even without DB.
            let emptyEnv = ["HOME": tempHome.appendingPathComponent("no-hermes").path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["kanban_task_id": "task-42"]])),
                "calm:hermes-kanban",
                "kanban_task_id suppresses directly from payload"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["parent_session_id": "p-1"]])),
                "calm:nested-subagent",
                "parent_session_id suppresses directly from payload"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["source": "oneshot"]])),
                "calm:hermes-oneshot",
                "payload source=oneshot suppresses directly"
            )

            // Missing DB or unknown session_id fails open cleanly.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["session_id": "unknown-id"])),
                "missing state.db fails open"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: payload(["session_id": "not-in-db"])),
                "unknown session_id fails open"
            )

            // Path traversal profile names are ignored.
            let urls = HermesSessionLookup.candidateStateDBURLs(profile: "../escape", environment: ["HOME": tempHome.path])
            t.expect(!urls.contains { $0.path.contains("escape") }, "unsafe profile name ignored")
        },

        TestCase("antigravityFullyIdleCalmSuppression") { t in
            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            let pendingBg = payload([
                "terminationReason": "NO_TOOL_CALL",
                "fullyIdle": false,
                "conversationId": "conv-root-1",
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "calm:background-tasks-active",
                "Antigravity Stop with fullyIdle=false is suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "Antigravity Stop with fullyIdle=false still glows in lively mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "Antigravity ERROR still breaks through even when fullyIdle=false"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "approval still breaks through when fullyIdle=false"
            )

            let snakePending = payload(["terminationReason": "NO_TOOL_CALL", "fully_idle": false])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: snakePending),
                "calm:background-tasks-active",
                "snake_case fully_idle=false is also suppressed in calm mode"
            )

            let idleTrue = payload(["terminationReason": "NO_TOOL_CALL", "fullyIdle": true])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: idleTrue),
                "Antigravity Stop with fullyIdle=true glows normally in calm mode"
            )

            let omittedIdle = payload(["terminationReason": "NO_TOOL_CALL"])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: omittedIdle),
                "Antigravity Stop without fullyIdle glows normally"
            )

            let numericZero = payload(["terminationReason": "NO_TOOL_CALL", "fullyIdle": 0])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: numericZero),
                "integer 0 does not false-positive as boolean false"
            )
        },

        TestCase("hermesCalmModeProfileScanAndActiveDelegations") { t in
            let tempHome = makeTempDir("hermes-calm-delegations")
            defer { removeTempDir(tempHome) }

            let rootDir = tempHome.appendingPathComponent(".hermes", isDirectory: true)
            let bettingDir = rootDir.appendingPathComponent("profiles/betting", isDirectory: true)
            let deskDir = rootDir.appendingPathComponent("profiles/desk", isDirectory: true)
            try? FileManager.default.createDirectory(at: bettingDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: deskDir, withIntermediateDirectories: true)

            let now = Date().timeIntervalSince1970
            let recent = now - 30
            let stale = now - 7200

            func execSQL(_ dbURL: URL, _ sql: String) -> Bool {
                var db: OpaquePointer?
                guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
                    if let db { sqlite3_close(db) }
                    return false
                }
                defer { sqlite3_close(db) }
                return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
            }

            let rootDB = rootDir.appendingPathComponent("state.db")
            let bettingDB = bettingDir.appendingPathComponent("state.db")
            let deskDB = deskDir.appendingPathComponent("state.db")

            t.expect(execSQL(rootDB, """
                CREATE TABLE sessions (
                    id TEXT PRIMARY KEY,
                    source TEXT NOT NULL,
                    parent_session_id TEXT,
                    started_at REAL NOT NULL,
                    ended_at REAL
                );
                CREATE TABLE async_delegations (
                    delegation_id TEXT PRIMARY KEY,
                    origin_session TEXT NOT NULL DEFAULT '',
                    origin_ui_session_id TEXT NOT NULL DEFAULT '',
                    origin_session_id TEXT,
                    parent_session_id TEXT,
                    state TEXT NOT NULL,
                    dispatched_at REAL NOT NULL,
                    completed_at REAL,
                    updated_at REAL NOT NULL
                );
                INSERT INTO sessions VALUES ('parent-child-active', 'local', NULL, \(recent), NULL);
                INSERT INTO sessions VALUES ('child-running', 'subagent', 'parent-child-active', \(recent), NULL);
                INSERT INTO sessions VALUES ('parent-async-active', 'local', NULL, \(recent), NULL);
                INSERT INTO async_delegations VALUES ('deleg-1', '', '', 'parent-async-active', 'parent-async-active', 'running', \(recent), NULL, \(recent));
                INSERT INTO sessions VALUES ('parent-async-done', 'local', NULL, \(recent), NULL);
                INSERT INTO async_delegations VALUES ('deleg-2', '', '', 'parent-async-done', 'parent-async-done', 'completed', \(recent), \(recent), \(recent));
                INSERT INTO sessions VALUES ('parent-stale-orphan', 'local', NULL, \(recent), NULL);
                INSERT INTO sessions VALUES ('child-stale', 'subagent', 'parent-stale-orphan', \(stale), NULL);
                INSERT INTO async_delegations VALUES ('deleg-stale', '', '', 'parent-stale-orphan', 'parent-stale-orphan', 'running', \(stale), NULL, \(stale));
            """), "created root DB with active/completed/stale delegations")

            t.expect(execSQL(bettingDB, """
                CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT);
                INSERT INTO sessions VALUES ('20261203_153108_539012', 'subagent', 'local-betting-parent');
            """), "created betting profile DB")

            t.expect(execSQL(deskDB, """
                CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT);
                INSERT INTO sessions VALUES ('local-desk-cron-1', 'cron', NULL);
            """), "created desk profile DB")

            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            // Default gateway env without profile hint still discovers betting & desk profile DBs.
            let defaultEnv = ["HOME": tempHome.path, "HERMES_HOME": rootDir.path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "20261203_153108_539012"])),
                "calm:nested-subagent",
                "profile fallback scan suppresses betting subagent even when profile is omitted"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "local-desk-cron-1"])),
                "calm:hermes-cron",
                "profile fallback scan suppresses desk cron even when profile is omitted"
            )

            // HERMES_HOME pointing to a profile still discovers sibling profiles & root DB.
            let bettingEnv = ["HOME": tempHome.path, "HERMES_HOME": bettingDir.path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: bettingEnv, payload: payload(["session_id": "local-desk-cron-1"])),
                "calm:hermes-cron",
                "profile HERMES_HOME still discovers sibling profile DB"
            )

            // Parent with active child session or in-flight async delegation stays silent in calm mode.
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-child-active"])),
                "calm:hermes-delegations-active",
                "parent with unfinished child session suppressed in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "calm:hermes-delegations-active",
                "parent with in-flight async delegation suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "parent error breaks through even when async delegation is active"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "parent glows in lively mode even when async delegation is active"
            )

            // Completed delegations and stale (>1h) orphans do NOT mute the parent.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-done"])),
                "parent glows once async delegations are completed"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-stale-orphan"])),
                "stale (>1h) orphaned rows do not permanently mute parent"
            )

            // Payload platform & turn_origin direct hints work without DB.
            let noDBEnv = ["HOME": tempHome.appendingPathComponent("empty").path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: noDBEnv, payload: payload(["extra": ["platform": "cron"]])),
                "calm:hermes-cron",
                "payload extra.platform=cron suppresses directly"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: noDBEnv, payload: payload(["extra": ["turn_origin": "background_review"]])),
                "calm:hermes-background_review",
                "payload extra.turn_origin=background_review suppresses directly"
            )
        },

        TestCase("delegationFilterHermesOrchestratorAndChildContext") { t in
            let hermesSession = ["HERMES_SESSION_ID": "local-123"]
            t.equal(
                DelegationFilter.outerOrchestrator(environment: hermesSession),
                "hermes",
                "HERMES_SESSION_ID names Hermes as the orchestrator"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "claude", sourceAgent: "claude", environment: hermesSession),
                "calm:delegated-by-hermes",
                "Claude inside Hermes is muted in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "codex", sourceAgent: "codex", environment: hermesSession),
                "calm:delegated-by-hermes",
                "Codex inside Hermes is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: hermesSession),
                "the outer Hermes session still glows"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: hermesSession),
                "the outer Hermes error still glows"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "claude", environment: hermesSession),
                "approvals break through a Hermes parent"
            )

            let nestedInAntigravity = ["ANTIGRAVITY_AGENT": "1", "HERMES_SESSION_ID": "local-123"]
            t.equal(
                DelegationFilter.outerOrchestrator(environment: nestedInAntigravity),
                "antigravity",
                "Antigravity outranks Hermes when both are inherited"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: nestedInAntigravity),
                "calm:delegated-by-antigravity",
                "Hermes inside Antigravity is a delegated child"
            )

            let childContext = ["HERMES_DELEGATED_CHILD_CONTEXT": "1"]
            t.expect(
                DelegationFilter.isNestedSubagent(environment: childContext),
                "HERMES_DELEGATED_CHILD_CONTEXT marks a nested subagent"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: childContext),
                "calm:nested-subagent",
                "a delegated Hermes child is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: childContext),
                "lively mode glows for delegated children"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: childContext),
                "a nested child's approval still breaks through"
            )
        },
    ]
}
