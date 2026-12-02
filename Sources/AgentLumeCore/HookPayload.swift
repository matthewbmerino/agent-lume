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
    public static func notifyArguments(for decision: NotificationDecision, detach: Bool = true) -> [String]? {
        guard let preset = decision.presetName else { return nil }
        var args = ["notify", "--agent", preset]
        if detach { args.append("--detach") }
        return args
    }
}
