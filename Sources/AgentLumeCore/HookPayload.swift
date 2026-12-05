import Foundation
import SQLite3

#if canImport(AgentLumeEngine)
import AgentLumeEngine
#endif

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
    /// Antigravity tools that mean "the user is needed right now".
    static let antigravityUserPromptTools: Set<String> = [
        "ask_question", "notify_user", "request_user_input", "ask_user",
    ]

    /// Hermes events that fire right before a human is asked for something:
    /// the unified CLI/Gateway approval, `clarify` questions, sudo prompts and
    /// MCP elicitations.
    static let hermesHumanInputEvents: Set<String> = [
        "on_human_input_request", "pre_approval_request", "on_session_prompt",
    ]

    /// Antigravity `Stop` and `PreToolUse` hook routing.
    ///
    /// - `PreToolUse` for a user-prompt tool -> approval, any other tool -> no-op.
    /// - `Stop`: ERROR -> error preset, USER_CANCELED -> silent no-op,
    ///   anything else -> antigravity.
    public static func antigravity(payload: Data?) -> NotificationDecision {
        guard let payload, !payload.isEmpty else {
            return .noOp("empty-stdin")
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload),
              let dict = object as? [String: Any] else {
            return .noOp("malformed-json")
        }

        if let event = hookEventName(dict), normalizedEvent(event) == "pretooluse" {
            guard let tool = toolName(dict)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tool.isEmpty else {
                return .noOp("preToolUse-ignored")
            }
            guard antigravityUserPromptTools.contains(tool.lowercased()) else {
                return .noOp("preToolUse-ignored")
            }
            return .notify("approval", "preToolUse=\(tool)")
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

    /// Antigravity's stdout contract. `PreToolUse` requires an explicit
    /// `decision`; an empty `{}` can fail its validation, so every other event
    /// keeps the historical `{}` reply.
    public static func antigravityResponseJSON(payload: Data?) -> String {
        guard let payload,
              !payload.isEmpty,
              let dict = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let event = hookEventName(dict),
              normalizedEvent(event) == "pretooluse" else {
            return "{}"
        }
        return "{\"decision\":\"allow\"}"
    }

    /// Hermes `on_session_end` / `on_human_input_request` hook routing.
    /// A human-input event -> approval, interrupted -> no-op, failed -> error,
    /// otherwise hermes.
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

        if let event = firstString(["hook_event_name", "event"], in: [dict, extra, nested]),
           hermesHumanInputEvents.contains(event.lowercased()) {
            return .notify("approval", "event=\(event)")
        }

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

    static func hookEventName(_ dict: [String: Any]) -> String? {
        firstString(["hookEventName", "hook_event_name"], in: [dict])
    }

    private static func toolName(_ dict: [String: Any]) -> String? {
        for key in ["toolCall", "tool_call"] {
            if let nested = dict[key] as? [String: Any], let name = nested["name"] as? String {
                return name
            }
        }
        for key in ["toolName", "tool_name"] {
            if let name = dict[key] as? String { return name }
        }
        return nil
    }

    /// Case-insensitive event key, with `_`/`-` folded away so `PreToolUse`,
    /// `pre_tool_use` and `pretooluse` all match.
    static func normalizedEvent(_ raw: String) -> String {
        raw.lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace }
    }

    private static func firstString(_ keys: [String], in sources: [[String: Any]]) -> String? {
        for source in sources {
            for key in keys {
                if let value = source[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
        }
        return nil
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
        // Hermes itself orchestrates delegated agents (subagents, oneshots, cron);
        // it is consulted last so a real outer orchestrator still wins.
        if hasValue(environment["HERMES_SESSION_ID"]) {
            return "hermes"
        }
        return nil
    }

    /// True when the current process or hook payload belongs to a nested subagent.
    public static func isNestedSubagent(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        payload: Data? = nil
    ) -> Bool {
        if hasValue(environment["HERMES_PARENT_SESSION_ID"])
            || hasValue(environment["HERMES_DELEGATED"])
            || hasValue(environment["HERMES_DELEGATED_CHILD_CONTEXT"]) {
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
            let extra = dict["extra"] as? [String: Any] ?? [:]
            if let event = (dict["hook_event_name"] as? String) ?? (dict["event"] as? String),
               event.lowercased().contains("subagent") {
                return true
            }
            if let isSubagent = dict["isSubagent"] as? Bool, isSubagent {
                return true
            }
            if nonEmptyString(dict["parentConversationId"]) != nil
                || nonEmptyString(dict["parent_session_id"]) != nil
                || nonEmptyString(extra["parent_session_id"]) != nil {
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

        let speaker = Preset.canonicalName(sourceAgent ?? canonicalPreset)
        if let outer = outerOrchestrator(environment: environment) {
            if speaker != outer && speaker != "custom" {
                return "calm:delegated-by-\(outer)"
            }
        }

        if canonicalPreset != "error",
           isWaitingOnBackgroundTasks(payload: payload) {
            return "calm:background-tasks-active"
        }

        if speaker == "hermes",
           let payload, !payload.isEmpty,
           let reason = hermesSessionSuppressionReason(
               payload: payload,
               preset: canonicalPreset,
               environment: environment
           ) {
            return reason
        }
        return nil
    }

    /// True when a hook payload (such as Antigravity `Stop`) explicitly signals that
    /// background tasks or subagents are still running (`"fullyIdle": false`).
    public static func isWaitingOnBackgroundTasks(payload: Data?) -> Bool {
        guard let payload,
              !payload.isEmpty,
              let dict = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            return false
        }
        let extra = dict["extra"] as? [String: Any] ?? [:]
        for container in [dict, extra] {
            for key in ["fullyIdle", "fully_idle"] {
                if let raw = container[key], isExplicitFalse(raw) {
                    return true
                }
            }
        }
        return false
    }

    private static func isExplicitFalse(_ raw: Any) -> Bool {
        guard let number = raw as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID() && !number.boolValue
    }

    /// Inspects a Hermes hook payload (and, when executed inside a long-lived Hermes
    /// gateway daemon that lacks caller env vars, performs a read-only `state.db` lookup
    /// by `session_id`) to suppress automated / delegated / subagent sessions and
    /// intermediate parent turns while async delegations are still running in calm mode.
    private static func hermesSessionSuppressionReason(
        payload: Data,
        preset: String,
        environment: [String: String]
    ) -> String? {
        guard let dict = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            return nil
        }
        let extra = dict["extra"] as? [String: Any] ?? [:]

        if nonEmptyString(extra["kanban_task_id"]) != nil || nonEmptyString(dict["kanban_task_id"]) != nil {
            return "calm:hermes-kanban"
        }
        for key in ["source", "platform"] {
            if let value = nonEmptyString(extra[key]) ?? nonEmptyString(dict[key]) {
                let normalized = value.lowercased()
                if HermesSessionLookup.automatedSources.contains(normalized) {
                    return "calm:hermes-\(normalized)"
                }
            }
        }
        for key in ["turn_origin", "origin"] {
            if let value = nonEmptyString(extra[key]) ?? nonEmptyString(dict[key]) {
                let normalized = value.lowercased()
                if HermesSessionLookup.automatedOrigins.contains(normalized) {
                    return "calm:hermes-\(normalized)"
                }
            }
        }

        guard let sessionId = nonEmptyString(dict["session_id"]) ?? nonEmptyString(extra["session_id"]) else {
            return nil
        }
        let profile = nonEmptyString(dict["profile"]) ?? nonEmptyString(extra["profile"])
        guard let info = HermesSessionLookup.lookup(
            sessionId: sessionId,
            profile: profile,
            environment: environment
        ) else {
            return nil
        }

        if let parent = info.parentSessionId, !parent.isEmpty {
            return "calm:nested-subagent"
        }
        let normalizedSource = info.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if HermesSessionLookup.automatedSources.contains(normalizedSource) {
            return "calm:hermes-\(normalizedSource)"
        }
        if preset != "error", info.hasActiveDelegations {
            return "calm:hermes-delegations-active"
        }
        return nil
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func hasValue(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "0" && trimmed.lowercased() != "false"
    }
}

// MARK: - Hermes gateway session lookup

public struct HermesSessionInfo: Equatable {
    public var source: String
    public var parentSessionId: String?
    public var hasActiveDelegations: Bool

    public init(source: String, parentSessionId: String? = nil, hasActiveDelegations: Bool = false) {
        self.source = source
        self.parentSessionId = parentSessionId
        self.hasActiveDelegations = hasActiveDelegations
    }
}

public enum HermesSessionLookup {
    /// Non-interactive / delegated / automated Hermes session sources that should stay
    /// silent in `calm` mode (interactive human chats like `desktop`, `gui`, `cli`,
    /// `local`, `telegram`, etc. continue to glow).
    public static let automatedSources: Set<String> = [
        "oneshot",
        "subagent",
        "cron",
        "kanban",
        "tool",
        "webhook",
        "push",
        "api_server",
        "acp",
        "hermes_flow",
        "vulcan_delegate",
    ]

    /// Turn origins that represent internal background passes (such as post-turn
    /// memory/skill reviews) reusing an interactive session id.
    public static let automatedOrigins: Set<String> = automatedSources.union([
        "background_review",
    ])

    /// Max age for an uncompleted child session or async delegation to still count
    /// as live (prevents an orphaned row from a past crash from muting a session forever).
    static let activeDelegationMaxAgeSeconds: TimeInterval = 3600

    /// Candidate `state.db` locations in priority order (`HERMES_HOME` first, then
    /// named profile home if applicable, then root `state.db`, then sibling profiles
    /// under `<hermesRoot>/profiles/*/state.db` so multiplexed gateway sessions are
    /// found even when `profile` is omitted from the hook payload).
    public static func candidateStateDBURLs(
        profile: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        var urls: [URL] = []
        var seen: Set<String> = []
        func appendUnique(_ url: URL) {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted { urls.append(url) }
        }

        let home = environment["HOME"] ?? NSHomeDirectory()
        let defaultHermesRoot = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".hermes", isDirectory: true)

        let hermesRoot: URL
        if let rawHome = environment["HERMES_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHome.isEmpty {
            let expanded = (rawHome as NSString).expandingTildeInPath
            let homeURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            appendUnique(homeURL.appendingPathComponent("state.db"))
            // If HERMES_HOME points inside `<root>/profiles/<name>`, derive `<root>`
            // so sibling profile DBs and the root DB stay discoverable while keeping
            // custom temp roots hermetic in tests.
            let parent = homeURL.deletingLastPathComponent()
            if parent.lastPathComponent == "profiles" {
                hermesRoot = parent.deletingLastPathComponent()
            } else {
                hermesRoot = homeURL
            }
        } else {
            hermesRoot = defaultHermesRoot
        }

        if let profile = profile?.trimmingCharacters(in: .whitespacesAndNewlines),
           !profile.isEmpty,
           profile.lowercased() != "default",
           !profile.contains("/"),
           !profile.contains("..") {
            appendUnique(
                hermesRoot
                    .appendingPathComponent("profiles", isDirectory: true)
                    .appendingPathComponent(profile, isDirectory: true)
                    .appendingPathComponent("state.db")
            )
        }

        appendUnique(hermesRoot.appendingPathComponent("state.db"))

        let profilesDir = hermesRoot.appendingPathComponent("profiles", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: profilesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                appendUnique(entry.appendingPathComponent("state.db"))
            }
        }
        return urls
    }

    /// Read-only primary-key lookup in Hermes's `state.db`. Fails open (`nil`) if the DB
    /// is absent, unreadable, locked, or the session is not present.
    public static func lookup(
        sessionId: String,
        profile: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HermesSessionInfo? {
        let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }
        for url in candidateStateDBURLs(profile: profile, environment: environment) {
            if let info = lookup(sessionId: trimmedId, at: url) {
                return info
            }
        }
        return nil
    }

    public static func lookup(
        sessionId: String,
        at dbURL: URL,
        now: Date = Date()
    ) -> HermesSessionInfo? {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbURL.path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 100)

        let sql = "SELECT source, parent_session_id FROM sessions WHERE id = ?1 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, sessionId, -1, transient) == SQLITE_OK else {
            return nil
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return nil
        }

        let source = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
        let parentRaw = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
        let parent = parentRaw.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let cutoff = now.timeIntervalSince1970 - activeDelegationMaxAgeSeconds
        let activeDelegations = hasActiveChildWork(sessionId: sessionId, cutoffEpoch: cutoff, in: db)
        return HermesSessionInfo(
            source: source,
            parentSessionId: parent,
            hasActiveDelegations: activeDelegations
        )
    }

    /// True when `sessionId` currently owns an unfinished child session or an
    /// in-flight `async_delegations` row newer than `cutoffEpoch`. Missing tables
    /// or columns on older/minimal schemas fail open (`false`).
    private static func hasActiveChildWork(
        sessionId: String,
        cutoffEpoch: Double,
        in db: OpaquePointer
    ) -> Bool {
        let childSQL = """
            SELECT 1 FROM sessions
            WHERE parent_session_id = ?1
              AND ended_at IS NULL
              AND started_at >= ?2
            LIMIT 1;
            """
        if queryReturnsRow(sql: childSQL, sessionId: sessionId, cutoffEpoch: cutoffEpoch, in: db) {
            return true
        }

        let asyncFullSQL = """
            SELECT 1 FROM async_delegations
            WHERE (parent_session_id = ?1 OR origin_ui_session_id = ?1 OR origin_session_id = ?1)
              AND completed_at IS NULL
              AND LOWER(COALESCE(state, '')) NOT IN ('completed', 'failed', 'cancelled', 'canceled', 'error', 'expired')
              AND updated_at >= ?2
            LIMIT 1;
            """
        if let matched = tryQueryReturnsRow(sql: asyncFullSQL, sessionId: sessionId, cutoffEpoch: cutoffEpoch, in: db) {
            return matched
        }

        // Older Hermes schemas omit `origin_session_id`.
        let asyncLegacySQL = """
            SELECT 1 FROM async_delegations
            WHERE (parent_session_id = ?1 OR origin_ui_session_id = ?1)
              AND completed_at IS NULL
              AND LOWER(COALESCE(state, '')) NOT IN ('completed', 'failed', 'cancelled', 'canceled', 'error', 'expired')
              AND updated_at >= ?2
            LIMIT 1;
            """
        return queryReturnsRow(sql: asyncLegacySQL, sessionId: sessionId, cutoffEpoch: cutoffEpoch, in: db)
    }

    private static func queryReturnsRow(
        sql: String,
        sessionId: String,
        cutoffEpoch: Double,
        in db: OpaquePointer
    ) -> Bool {
        tryQueryReturnsRow(sql: sql, sessionId: sessionId, cutoffEpoch: cutoffEpoch, in: db) ?? false
    }

    private static func tryQueryReturnsRow(
        sql: String,
        sessionId: String,
        cutoffEpoch: Double,
        in db: OpaquePointer
    ) -> Bool? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, sessionId, -1, transient) == SQLITE_OK,
              sqlite3_bind_double(stmt, 2, cutoffEpoch) == SQLITE_OK else {
            return false
        }
        return sqlite3_step(stmt) == SQLITE_ROW
    }
}
