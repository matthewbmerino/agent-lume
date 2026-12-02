import Foundation

public enum HookKind: String, Equatable {
    case antigravityStop
    case hermesSessionEnd
}

public struct NotificationDecision: Equatable {
    public enum Action: Equatable {
        case notify(preset: String)
        case noOp
    }

    public let action: Action
    public let reason: String

    public init(action: Action, reason: String) {
        self.action = action
        self.reason = reason
    }

    public var isNoOp: Bool { action == .noOp }

    public var presetName: String? {
        if case let .notify(preset) = action { return preset }
        return nil
    }

    public static func notify(_ preset: String, _ reason: String) -> NotificationDecision {
        NotificationDecision(action: .notify(preset: preset), reason: reason)
    }

    public static func noOp(_ reason: String) -> NotificationDecision {
        NotificationDecision(action: .noOp, reason: reason)
    }
}

public enum HookDecision {
    /// Antigravity `Stop` hook routing.
    /// ERROR -> error preset, USER_CANCELED -> silent no-op, anything else -> antigravity.
    public static func antigravity(payload: Data?) -> NotificationDecision {
        guard let payload, !payload.isEmpty else {
            return .noOp("empty-stdin")
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload),
              let dict = object as? [String: Any] else {
            return .noOp("malformed-json")
        }

        let rawReason = (dict["terminationReason"] as? String)
            ?? (dict["termination_reason"] as? String)
            ?? (dict["reason"] as? String)

        guard let rawReason, !rawReason.isEmpty else {
            // A Stop hook fired with a payload we don't recognise as a cancellation:
            // treat it as a normal completion.
            return .notify("antigravity", "missing-terminationReason")
        }

        switch rawReason.uppercased() {
        case "ERROR", "FAILED", "FAILURE":
            return .notify("error", "terminationReason=\(rawReason.uppercased())")
        case "USER_CANCELED", "USER_CANCELLED", "CANCELED", "CANCELLED":
            return .noOp("user-canceled")
        case "NO_TOOL_CALL", "COMPLETED", "COMPLETE", "NORMAL", "SUCCESS", "STOPPED":
            return .notify("antigravity", "terminationReason=\(rawReason.uppercased())")
        default:
            return .notify("antigravity", "terminationReason=\(rawReason.uppercased())")
        }
    }

    /// Hermes `on_session_end` / `subagent_stop` hook routing.
    /// interrupted -> no-op, failed -> error, otherwise hermes.
    public static func hermes(payload: Data?) -> NotificationDecision {
        guard let payload, !payload.isEmpty else {
            return .noOp("empty-stdin")
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload),
              let dict = object as? [String: Any] else {
            return .noOp("malformed-json")
        }

        let extra = dict["extra"] as? [String: Any] ?? [:]
        let nested = dict["payload"] as? [String: Any] ?? [:]

        func flag(_ key: String) -> Bool {
            for source in [extra, dict, nested] {
                if let value = source[key] {
                    return HookDecision.truthy(value)
                }
            }
            return false
        }

        if flag("interrupted") { return .noOp("interrupted") }
        if flag("failed") { return .notify("error", "failed") }
        if flag("completed") { return .notify("hermes", "completed") }
        return .notify("hermes", "session-end")
    }

    public static func truthy(_ value: Any) -> Bool {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            switch s.lowercased() {
            case "true", "yes", "1", "failed", "error": return true
            default: return false
            }
        case let d as [String: Any]: return !d.isEmpty
        case let a as [Any]: return !a.isEmpty
        case is NSNull: return false
        default: return false
        }
    }

    /// Arguments used to spawn the notifier for a decision (nil => do nothing).
    public static func notifyArguments(
        for decision: NotificationDecision,
        source: String? = nil,
        detach: Bool = true
    ) -> [String]? {
        guard let preset = decision.presetName else { return nil }
        var args = ["notify", "--agent", preset]
        if let source, !source.isEmpty {
            args.append(contentsOf: ["--source", source])
        }
        if detach { args.append("--detach") }
        return args
    }
}

// MARK: - Delegation filtering (calm vs lively mode)

public enum DelegationFilter {
    /// Detects an outer orchestrating agent from inherited environment variables.
    public static func outerOrchestrator(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if hasValue(environment["ANTIGRAVITY_AGENT"]) || hasValue(environment["ANTIGRAVITY_CONVERSATION_ID"]) {
            return "antigravity"
        }
        if hasValue(environment["CLAUDECODE"]) || hasValue(environment["CLAUDE_CODE_ENTRYPOINT"]) {
            return "claude"
        }
        if hasValue(environment["CODEX_THREAD_ID"]) || hasValue(environment["CODEX_SANDBOX"]) {
            return "codex"
        }
        if hasValue(environment["CURSOR_AGENT"]) {
            return "grok"
        }
        return nil
    }

    /// True when the current process or hook payload belongs to a nested subagent.
    public static func isNestedSubagent(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        payload: Data? = nil
    ) -> Bool {
        if hasValue(environment["HERMES_PARENT_SESSION_ID"]) || hasValue(environment["HERMES_DELEGATED"]) {
            return true
        }
        if let metaText = environment["ANTIGRAVITY_SOURCE_METADATA"],
           let metaData = metaText.data(using: .utf8),
           let meta = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
           let conversationId = meta["conversationId"] as? String,
           let rootId = meta["rootConversationId"] as? String,
           !conversationId.isEmpty, !rootId.isEmpty, conversationId != rootId {
            return true
        }
        if let payload,
           !payload.isEmpty,
           let dict = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] {
            if let event = (dict["hook_event_name"] as? String) ?? (dict["event"] as? String),
               event.lowercased().contains("subagent") {
                return true
            }
            if let isSubagent = dict["isSubagent"] as? Bool, isSubagent {
                return true
            }
            if let parent = dict["parentConversationId"] as? String, !parent.isEmpty {
                return true
            }
            if let conversationId = dict["conversationId"] as? String,
               let rootId = dict["rootConversationId"] as? String,
               !conversationId.isEmpty, !rootId.isEmpty, conversationId != rootId {
                return true
            }
        }
        return false
    }

    /// Returns a short reason when `calm` mode should suppress this notification,
    /// or nil when the glow should fire normally.
    public static func suppressionReason(
        mode: NotificationMode,
        preset: String,
        sourceAgent: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        payload: Data? = nil
    ) -> String? {
        guard mode == .calm else { return nil }

        let canonicalPreset = Preset.canonicalName(preset)
        // Approvals always break through so a human-in-the-loop prompt never stalls silently.
        if canonicalPreset == "approval" { return nil }

        if isNestedSubagent(environment: environment, payload: payload) {
            return "calm:nested-subagent"
        }

        if let outer = outerOrchestrator(environment: environment) {
            let speaker = Preset.canonicalName(sourceAgent ?? canonicalPreset)
            if speaker != outer && speaker != "custom" {
                return "calm:delegated-by-\(outer)"
            }
        }
        return nil
    }

    private static func hasValue(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "0" && trimmed.lowercased() != "false"
    }
}
