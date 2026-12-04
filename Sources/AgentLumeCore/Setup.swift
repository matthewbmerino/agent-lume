import Foundation

// MARK: - Agents

/// AI coding agents agent-lume can wire itself into.
public enum SetupAgent: String, CaseIterable, Equatable {
    case claude
    case antigravity
    case codex
    case hermes

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .codex: return "Codex CLI"
        case .hermes: return "Hermes Agent"
        }
    }

    /// Directory that marks the agent as installed, relative to $HOME.
    public var detectionPath: String {
        switch self {
        case .claude: return ".claude"
        case .antigravity: return ".gemini/config"
        case .codex: return ".codex"
        case .hermes: return ".hermes"
        }
    }

    /// Config file agent-lume merges into, relative to $HOME.
    public var configPath: String {
        switch self {
        case .claude: return ".claude/settings.json"
        case .antigravity: return ".gemini/config/hooks.json"
        case .codex: return ".codex/config.toml"
        case .hermes: return ".hermes/config.yaml"
        }
    }

    /// Names users actually type. Canonical names always resolve too.
    public static let aliases: [String: SetupAgent] = [
        "agy": .antigravity,
        "claude-code": .claude,
        "anthropic": .claude,
        "chatgpt": .codex,
        "openai": .codex,
        "codex-cli": .codex,
        "hermes-agent": .hermes,
    ]

    public static func resolve(_ raw: String) -> SetupAgent? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let direct = SetupAgent(rawValue: key) { return direct }
        return aliases[key]
    }

    public static var names: String {
        allCases.map { $0.rawValue }.joined(separator: ", ")
    }
}

// MARK: - Results

public enum SetupStatus: String, Equatable {
    case created
    case updated
    case unchanged
    case removed
    case absent
    case skipped

    public var isWrite: Bool {
        self == .created || self == .updated || self == .removed
    }
}

public struct SetupChange: Equatable {
    public var path: String
    public var status: SetupStatus
    public var detail: String?

    public init(path: String, status: SetupStatus, detail: String? = nil) {
        self.path = path
        self.status = status
        self.detail = detail
    }
}

public struct SetupAgentOutcome: Equatable {
    public var agent: SetupAgent
    public var detected: Bool
    public var changes: [SetupChange]

    public init(agent: SetupAgent, detected: Bool, changes: [SetupChange]) {
        self.agent = agent
        self.detected = detected
        self.changes = changes
    }

    /// True when agent-lume hooks are in place for this agent after the run.
    public var isConfigured: Bool {
        changes.contains { $0.status == .created || $0.status == .updated || $0.status == .unchanged }
    }
}

/// Outcome of editing one file, before anything is written.
public struct SetupEdit: Equatable {
    public var text: String
    public var changed: Bool
    public var skipReason: String?

    public init(text: String, changed: Bool, skipReason: String? = nil) {
        self.text = text
        self.changed = changed
        self.skipReason = skipReason
    }

    public static func noChange(_ text: String) -> SetupEdit {
        SetupEdit(text: text, changed: false)
    }

    public static func update(_ text: String) -> SetupEdit {
        SetupEdit(text: text, changed: true)
    }

    public static func skip(_ reason: String) -> SetupEdit {
        SetupEdit(text: "", changed: false, skipReason: reason)
    }
}

// MARK: - Commands

public enum SetupCommand {
    /// Leaves safe paths bare so hand-edited configs stay readable, and quotes
    /// anything with spaces so GUI-launched hooks still find the binary.
    public static func shell(_ path: String) -> String {
        let safe = path.allSatisfy { character in
            character.isLetter || character.isNumber || "/._-+:@%".contains(character)
        }
        if safe && !path.isEmpty { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func claudeStop(_ binaryPath: String) -> String {
        "\(shell(binaryPath)) notify --agent claude --detach"
    }

    public static func claudeApproval(_ binaryPath: String) -> String {
        "\(shell(binaryPath)) notify --agent approval --detach"
    }

    public static func antigravity(_ binaryPath: String) -> String {
        "\(shell(binaryPath)) hook-agy"
    }

    public static func hermes(_ binaryPath: String) -> String {
        "\(shell(binaryPath)) hook-hermes"
    }

    /// Codex appends its JSON payload to the argv; the shell absorbs it.
    public static func codexScript(_ binaryPath: String) -> String {
        "exec \"\(binaryPath)\" notify --agent codex --detach"
    }

    // MARK: ownership

    /// Basename every agent-lume hook command must resolve to.
    public static let binaryName = "agent-lume"

    /// Splits a hook command line the way `/bin/sh` would for the simple cases
    /// hooks use: single/double quotes (including `'\''`), backslash escapes,
    /// `exec`, `/usr/bin/env` and leading `KEY=VALUE` assignments. A trailing
    /// unquoted `# comment` is dropped so hand-edited YAML stays claimable.
    /// Returns nil when the line has an unterminated quote.
    public static func argumentVector(_ raw: String) -> [String]? {
        var characters = Array(raw)
        // Drop a trailing YAML/shell comment that starts outside quotes.
        var cut = characters.count
        var inSingle = false
        var inDouble = false
        var escaped = false
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if escaped { escaped = false; index += 1; continue }
            switch character {
            case "\\" where !inSingle:
                escaped = true
            case "'" where !inDouble:
                inSingle.toggle()
            case "\"" where !inSingle:
                inDouble.toggle()
            case "#" where !inSingle && !inDouble:
                if index == 0 || characters[index - 1] == " " || characters[index - 1] == "\t" {
                    cut = index
                    index = characters.count
                    continue
                }
            default:
                break
            }
            index += 1
        }
        characters = Array(characters[..<cut])

        var tokens: [String] = []
        var current = ""
        var hasToken = false
        inSingle = false
        inDouble = false
        escaped = false
        for character in characters {
            if escaped {
                current.append(character)
                hasToken = true
                escaped = false
                continue
            }
            if inSingle {
                if character == "'" { inSingle = false } else { current.append(character); hasToken = true }
                continue
            }
            if inDouble {
                switch character {
                case "\"": inDouble = false
                case "\\": escaped = true
                default: current.append(character); hasToken = true
                }
                continue
            }
            switch character {
            case " ", "\t", "\n":
                if hasToken { tokens.append(current); current = ""; hasToken = false }
            case "'": inSingle = true; hasToken = true
            case "\"": inDouble = true; hasToken = true
            case "\\": escaped = true; hasToken = true
            default: current.append(character); hasToken = true
            }
        }
        if escaped || inSingle || inDouble { return nil }
        if hasToken { tokens.append(current) }
        return tokens
    }

    private static func isAssignment(_ token: String) -> Bool {
        guard let equals = token.firstIndex(of: "="), equals != token.startIndex else { return false }
        let name = token[..<equals]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func bareName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// True only when the *program* a hook command runs is an agent-lume binary.
    ///
    /// Deliberately exact: a wrapper that merely mentions agent-lume in its
    /// arguments (`echo "check agent-lume status"`), a lookalike binary
    /// (`my-agent-lume`), or a foreign shell script is never claimed, so setup
    /// can never rewrite or delete somebody else's hook.
    public static func isOurCommandString(_ raw: String) -> Bool {
        guard let argv = resolvedCommandArgv(raw),
              let program = argv.first,
              !program.isEmpty else { return false }
        return SetupCommand.bareName(program) == SetupCommand.binaryName
    }

    /// True when the command runs agent-lume with `expectedArguments` as its
    /// leading sub-command (`["hook-hermes"]`).
    public static func isOurCommandString(_ raw: String, running expectedArguments: [String]) -> Bool {
        guard let argv = resolvedCommandArgv(raw),
              let program = argv.first,
              bareName(program) == SetupCommand.binaryName else { return false }
        return Array(argv.dropFirst().prefix(expectedArguments.count)) == expectedArguments
    }

    private static let envOptionsWithArgument: Set<String> = [
        "-u", "--unset", "-C", "--chdir", "-P", "-S", "--split-string",
    ]

    /// Peels leading `KEY=VALUE` assignments, `exec`, and `/usr/bin/env` (with
    /// option-argument handling) so callers inspect the real executed command.
    private static func resolvedCommandArgv(_ raw: String) -> [String]? {
        guard var argv = argumentVector(raw) else { return nil }
        while let first = argv.first, isAssignment(first) && argv.count > 1 {
            argv.removeFirst()
        }
        if let first = argv.first, bareName(first) == "exec" {
            argv.removeFirst()
            while let next = argv.first, isAssignment(next) && argv.count > 1 {
                argv.removeFirst()
            }
        }
        if let first = argv.first, bareName(first) == "env" {
            argv.removeFirst()
            while let next = argv.first {
                if next == "--" {
                    argv.removeFirst()
                    break
                }
                if envOptionsWithArgument.contains(next) {
                    argv.removeFirst()
                    if !argv.isEmpty { argv.removeFirst() }
                    continue
                }
                if next.hasPrefix("-") || isAssignment(next) {
                    argv.removeFirst()
                    continue
                }
                break
            }
        }
        return argv
    }
}

// MARK: - Text helpers

enum SetupText {
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        // A config edited on Windows arrives with CRLF. Normalise here so the
        // YAML/TOML key predicates see `hooks:` and not `hooks:\r`, and so an
        // edit never leaves the file with mixed line endings.
        return parts.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    static func join(_ lines: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }

    static func indent(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " || character == "\t" { count += 1 } else { break }
        }
        return count
    }

    static func trimmed(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespaces)
    }

    static func isBlank(_ line: String) -> Bool { trimmed(line).isEmpty }

    static func isComment(_ line: String) -> Bool { trimmed(line).hasPrefix("#") }

    static func spaces(_ count: Int) -> String {
        String(repeating: " ", count: max(count, 0))
    }

    static func isKey(_ line: String, _ key: String) -> Bool {
        let text = trimmed(line)
        guard text.hasPrefix("\(key):") else { return false }
        let rest = text.dropFirst(key.count + 1)
        guard let first = rest.first else { return true }
        return first == " " || first == "#"
    }

    /// YAML value written after `key:` (nil for a bare key or a comment-only tail).
    static func inlineValue(_ line: String, _ key: String) -> String? {
        guard isKey(line, key) else { return nil }
        let text = trimmed(line).dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
        if text.isEmpty || text.hasPrefix("#") { return nil }
        return text
    }

    static func childIndent(_ lines: [String], after header: Int) -> Int? {
        var index = header + 1
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) { index += 1; continue }
            let indent = SetupText.indent(line)
            if indent == 0 { return nil }
            if isComment(line) { index += 1; continue }
            return indent
        }
        return nil
    }

    /// Last line belonging to the block started at `header`.
    static func blockEnd(_ lines: [String], header: Int, indent headerIndent: Int) -> Int {
        var end = header
        var index = header + 1
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) { index += 1; continue }
            if SetupText.indent(line) <= headerIndent { break }
            end = index
            index += 1
        }
        return end
    }

    static func collapseBlanks(_ lines: [String]) -> [String] {
        var output: [String] = []
        var blankRun = 0
        for line in lines {
            if isBlank(line) {
                blankRun += 1
                if blankRun > 1 { continue }
            } else {
                blankRun = 0
            }
            output.append(line)
        }
        while let last = output.last, isBlank(last) { output.removeLast() }
        return output
    }
}

// MARK: - JSON helpers

enum SetupJSON {
    static func object(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data),
              let dict = any as? [String: Any] else { return nil }
        return dict
    }

    /// Stable compact form used to decide whether a merge actually changed anything.
    static func canonical(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else {
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func render(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), var text = String(data: data, encoding: .utf8) else { return nil }
        if !text.hasSuffix("\n") { text += "\n" }
        return text
    }

    /// A hook entry belongs to us only when the program it runs is an
    /// agent-lume binary; a foreign command that merely mentions the name is
    /// left untouched.
    static func isOurCommand(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String else { return false }
        return SetupCommand.isOurCommandString(command)
    }
}

// MARK: - Claude Code

public enum ClaudeSettingsEditor {
    public static let notificationMatcher = "permission_prompt|elicitation_dialog"
    /// Claude Code's mid-flow question tool. Firing the bright yellow aura here
    /// matches Antigravity's `ask_question` and Hermes's `clarify`.
    public static let preToolMatcher = "AskUserQuestion"

    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        var root: [String: Any]
        if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            root = [:]
        } else {
            guard let parsed = SetupJSON.object(from: original) else {
                return .skip("existing settings.json is not valid JSON — left untouched")
            }
            root = parsed
        }
        let before = SetupJSON.canonical(root)

        var hooks: [String: Any] = [:]
        if let existing = root["hooks"] {
            guard let dict = existing as? [String: Any] else {
                return .skip("existing hooks block is not an object — merge hooks/claude-code-hooks.json manually")
            }
            hooks = dict
        }

        let targets: [(key: String, command: String, matcher: String?)] = [
            ("Stop", SetupCommand.claudeStop(binaryPath), nil),
            ("Notification", SetupCommand.claudeApproval(binaryPath), notificationMatcher),
            ("PreToolUse", SetupCommand.claudeApproval(binaryPath), preToolMatcher),
        ]

        for target in targets {
            guard let groups = groups(hooks[target.key]) else {
                return .skip("existing \(target.key) hooks are not in the expected shape — merge hooks/claude-code-hooks.json manually")
            }
            guard let merged = mergeGroups(groups, command: target.command, matcher: target.matcher) else {
                return .skip("existing \(target.key) hooks are not in the expected shape — merge hooks/claude-code-hooks.json manually")
            }
            hooks[target.key] = merged
        }

        root["hooks"] = hooks

        if SetupJSON.canonical(root) == before {
            return .noChange(original)
        }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise settings.json — left untouched")
        }
        return .update(rendered)
    }

    public static func remove(text: String?) -> SetupEdit {
        let original = text ?? ""
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noChange("") }
        guard var root = SetupJSON.object(from: original) else {
            return .skip("existing settings.json is not valid JSON — left untouched")
        }
        let before = SetupJSON.canonical(root)
        guard var hooks = root["hooks"] as? [String: Any] else { return .noChange(original) }

        for key in ["Stop", "Notification", "PreToolUse"] {
            guard let raw = hooks[key] as? [Any] else { continue }
            var survivors: [[String: Any]] = []
            for case let group as [String: Any] in raw {
                guard let entriesRaw = group["hooks"] as? [Any] else {
                    survivors.append(group)
                    continue
                }
                let entries = entriesRaw.compactMap { $0 as? [String: Any] }
                if entries.count != entriesRaw.count {
                    survivors.append(group)
                    continue
                }
                let kept = entries.filter { !SetupJSON.isOurCommand($0) }
                if kept.count == entries.count {
                    survivors.append(group)
                    continue
                }
                if kept.isEmpty { continue }
                var updated = group
                updated["hooks"] = kept
                survivors.append(updated)
            }
            if survivors.isEmpty {
                hooks.removeValue(forKey: key)
            } else {
                hooks[key] = survivors
            }
        }

        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }

        if SetupJSON.canonical(root) == before { return .noChange(original) }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise settings.json — left untouched")
        }
        return .update(rendered)
    }

    private static func groups(_ raw: Any?) -> [[String: Any]]? {
        guard let raw else { return [] }
        guard let array = raw as? [Any] else { return nil }
        let dicts = array.compactMap { $0 as? [String: Any] }
        guard dicts.count == array.count else { return nil }
        return dicts
    }

    private static func canonicalEntry(_ command: String, merging existing: [String: Any]? = nil) -> [String: Any] {
        var entry = existing ?? [:]
        entry["type"] = "command"
        entry["command"] = command
        entry["timeout"] = 5
        return entry
    }

    /// Ensures exactly one agent-lume entry lives in the target group(s) and
    /// keeps every non-agent-lume hook byte-for-byte where it was.
    ///
    /// A pure-foreign group is never grafted onto: a user's own
    /// `PreToolUse(AskUserQuestion)` group may carry `onFailure: "block"` or
    /// foreign hooks, and adding a second command there would change its
    /// meaning. We only grow a group that already holds an agent-lume entry;
    /// otherwise our entry goes in its own sibling group.
    private static func mergeGroups(_ groups: [[String: Any]], command: String, matcher: String?) -> [[String: Any]]? {
        var result: [[String: Any]] = []
        var placed = false

        for group in groups {
            var updated = group
            let groupMatcher = updated["matcher"] as? String
            let isTarget = matcher == nil || groupMatcher == matcher

            var entries: [[String: Any]] = []
            if let raw = updated["hooks"] {
                guard let array = raw as? [Any] else { return nil }
                let dicts = array.compactMap { $0 as? [String: Any] }
                guard dicts.count == array.count else { return nil }
                entries = dicts
            }

            var kept: [[String: Any]] = []
            var ownedHere = false
            for entry in entries {
                guard SetupJSON.isOurCommand(entry) else {
                    kept.append(entry)
                    continue
                }
                ownedHere = true
                if isTarget && !placed {
                    kept.append(canonicalEntry(command, merging: entry))
                    placed = true
                }
                // Duplicate or misplaced agent-lume entries are dropped.
            }
            if isTarget && ownedHere && !placed {
                kept.append(canonicalEntry(command))
                placed = true
            }
            if ownedHere && kept.isEmpty {
                // The group held only our entry and it moved: drop the husk.
                continue
            }
            if updated["hooks"] != nil || !kept.isEmpty {
                updated["hooks"] = kept
            }
            result.append(updated)
        }

        if !placed {
            var group: [String: Any] = ["hooks": [canonicalEntry(command)]]
            if let matcher { group["matcher"] = matcher }
            result.append(group)
        }
        return result
    }
}

// MARK: - Antigravity

public enum AntigravityHooksEditor {
    /// Tools that mean "the user is needed right now" in Antigravity.
    public static let preToolMatcher = "ask_question|notify_user|request_user_input"

    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        var root: [String: Any]
        if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            root = [:]
        } else {
            guard let parsed = SetupJSON.object(from: original) else {
                return .skip("existing hooks.json is not valid JSON — left untouched")
            }
            root = parsed
        }
        let before = SetupJSON.canonical(root)

        let command = SetupCommand.antigravity(binaryPath)
        // Rewritten wholesale so an older Stop-only block upgrades cleanly and a
        // second run is a byte-identical no-op.
        root["agent-lume"] = [
            "PreToolUse": [
                [
                    "matcher": preToolMatcher,
                    "hooks": [
                        [
                            "type": "command",
                            "command": command,
                            "timeout": 5,
                        ],
                    ],
                ],
            ],
            "Stop": [
                [
                    "type": "command",
                    "command": command,
                    "timeout": 5,
                ],
            ],
        ]

        if SetupJSON.canonical(root) == before { return .noChange(original) }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise hooks.json — left untouched")
        }
        return .update(rendered)
    }

    public static func remove(text: String?) -> SetupEdit {
        let original = text ?? ""
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noChange("") }
        guard var root = SetupJSON.object(from: original) else {
            return .skip("existing hooks.json is not valid JSON — left untouched")
        }
        let before = SetupJSON.canonical(root)
        root.removeValue(forKey: "agent-lume")
        if SetupJSON.canonical(root) == before { return .noChange(original) }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise hooks.json — left untouched")
        }
        return .update(rendered)
    }
}

// MARK: - Codex

public enum CodexConfigEditor {
    public static let marker = "agent-lume"

    /// Our own notify line always carries the Codex sub-command; a foreign
    /// `notify` array that merely mentions the binary name is never claimed.
    static func isOurLine(_ line: String) -> Bool {
        line.contains(marker) && line.contains("--agent codex --detach")
    }

    public static func canonicalLine(binaryPath: String) -> String {
        let script = "exec \"\(tomlEscape(binaryPath))\" notify --agent codex --detach"
        return "notify = [\"/bin/sh\", \"-c\", \"\(tomlEscape(script))\"]"
    }

    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        let canonical = canonicalLine(binaryPath: binaryPath)
        var lines = SetupText.lines(original)

        if let found = topLevelNotify(lines) {
            let existing = lines[found].joined(separator: "\n")
            if isOurLine(existing) {
                if existing == canonical { return .noChange(original) }
                lines.replaceSubrange(found, with: [canonical])
                return .update(SetupText.join(lines))
            }
            return .skip("existing notify hook found — merge hooks/codex-hooks.toml manually")
        }

        if lines.isEmpty {
            return .update(SetupText.join([canonical]))
        }

        let firstTable = lines.firstIndex { isTableHeader($0) }
        var block = [canonical]
        if let firstTable {
            if firstTable > 0 && !SetupText.isBlank(lines[firstTable - 1]) {
                block.insert("", at: 0)
            }
            block.append("")
            lines.insert(contentsOf: block, at: firstTable)
        } else {
            if !SetupText.isBlank(lines[lines.count - 1]) { lines.append("") }
            lines.append(contentsOf: block)
        }
        return .update(SetupText.join(SetupText.collapseBlanks(lines)))
    }

    public static func remove(text: String?) -> SetupEdit {
        let original = text ?? ""
        guard !original.isEmpty else { return .noChange("") }
        var lines = SetupText.lines(original)
        guard let found = topLevelNotify(lines) else { return .noChange(original) }
        let existing = lines[found].joined(separator: "\n")
        guard isOurLine(existing) else { return .noChange(original) }
        lines.removeSubrange(found)
        return .update(SetupText.join(SetupText.collapseBlanks(lines)))
    }

    /// Range of the top-level `notify = ...` statement (which may span lines).
    /// Top-level keys only exist before the first `[table]` header in TOML.
    static func topLevelNotify(_ lines: [String]) -> Range<Int>? {
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if isTableHeader(line) { return nil }
            guard SetupText.indent(line) == 0, !SetupText.isComment(line) else {
                index += 1
                continue
            }
            let text = SetupText.trimmed(line)
            if text.hasPrefix("notify") {
                let rest = text.dropFirst("notify".count)
                let key = rest.trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("=") {
                    var end = index
                    var balance = 0
                    repeat {
                        balance += bracketBalance(lines[end])
                        end += 1
                    } while balance > 0 && end < lines.count
                    if end <= index { end = index + 1 }
                    return index..<end
                }
            }
            index += 1
        }
        return nil
    }

    static func isTableHeader(_ line: String) -> Bool {
        guard SetupText.indent(line) == 0 else { return false }
        return SetupText.trimmed(line).hasPrefix("[")
    }

    static func bracketBalance(_ line: String) -> Int {
        var balance = 0
        var inString = false
        var escaped = false
        for character in line {
            if escaped { escaped = false; continue }
            switch character {
            case "\\" where inString: escaped = true
            case "\"": inString.toggle()
            case "[" where !inString: balance += 1
            case "]" where !inString: balance -= 1
            default: break
            }
        }
        return balance
    }

    static func tomlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Hermes config.yaml

public enum HermesConfigEditor {
    public static let commandToken = "hook-hermes"

    public static func command(binaryPath: String) -> String {
        "\(SetupCommand.shell(binaryPath)) \(commandToken)"
    }

    /// Both Hermes events agent-lume wires: turn completion, and the unified
    /// mid-flow "a human is needed" hook (approvals, `clarify`, sudo prompts and
    /// MCP elicitations). The latter is observer-only, so it can never block.
    public static let events = ["on_session_end", "on_human_input_request"]

    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        let canonical = command(binaryPath: binaryPath)
        var lines = SetupText.lines(original)

        guard let hooks = topLevelKey(lines, "hooks") else {
            var block: [String] = []
            if !lines.isEmpty && !SetupText.isBlank(lines[lines.count - 1]) { block.append("") }
            block.append("hooks:")
            for event in events {
                block.append(SetupText.spaces(2) + event + ":")
                block.append(SetupText.spaces(4) + "- command: " + yamlQuote(canonical))
                block.append(SetupText.spaces(6) + "timeout: 5")
            }
            lines.append(contentsOf: block)
            return .update(SetupText.join(lines))
        }

        if SetupText.inlineValue(lines[hooks], "hooks") != nil {
            return .skip("existing hooks: block has an inline value — merge hooks/hermes-hooks.yaml manually")
        }

        let childIndent = SetupText.childIndent(lines, after: hooks) ?? 2
        var changed = false

        for event in events {
            if let reason = ensureEvent(&lines, childIndent: childIndent, event: event, canonical: canonical, changed: &changed) {
                return .skip(reason)
            }
        }

        // Anything of ours left outside the two events (an older layout, a
        // hand-merged copy) is a duplicate: drop it so exactly one item per
        // event survives.
        if let hooks = topLevelKey(lines, "hooks") {
            var protected = IndexSet()
            for event in events {
                guard let header = directChild(lines, after: hooks, key: event, indent: childIndent) else { continue }
                let end = SetupText.blockEnd(lines, header: header, indent: childIndent)
                if end >= header { protected.insert(integersIn: header...end) }
            }
            for index in stride(from: lines.count - 1, through: 0, by: -1) {
                guard !protected.contains(index), isOurCommandLine(lines[index]) else { continue }
                removeItem(at: index, from: &lines)
                changed = true
            }
        }

        return changed ? .update(SetupText.join(lines)) : .noChange(original)
    }

    public static func remove(text: String?) -> SetupEdit {
        let original = text ?? ""
        var lines = SetupText.lines(original)
        var changed = false

        for index in stride(from: lines.count - 1, through: 0, by: -1) where isOurCommandLine(lines[index]) {
            removeItem(at: index, from: &lines)
            changed = true
        }
        guard changed else { return .noChange(original) }

        // Drop an event header inside `hooks:` that lost its last item, then an
        // empty hooks block. Scoped to `hooks:` so an unrelated nested section
        // elsewhere in the file is never touched.
        if let hooks = topLevelKey(lines, "hooks"),
           let childIndent = SetupText.childIndent(lines, after: hooks) {
            for event in events {
                guard let header = directChild(lines, after: hooks, key: event, indent: childIndent) else {
                    continue
                }
                let end = SetupText.blockEnd(lines, header: header, indent: childIndent)
                var hasContent = false
                if end > header {
                    for index in (header + 1)...end where !SetupText.isBlank(lines[index]) && !SetupText.isComment(lines[index]) {
                        hasContent = true
                        break
                    }
                }
                if !hasContent {
                    lines.removeSubrange(header...end)
                }
            }
        }

        if let header = lines.firstIndex(where: { SetupText.indent($0) == 0 && SetupText.isKey($0, "hooks") }) {
            let end = SetupText.blockEnd(lines, header: header, indent: 0)
            var hasContent = false
            if end > header {
                for index in (header + 1)...end where !SetupText.isBlank(lines[index]) && !SetupText.isComment(lines[index]) {
                    hasContent = true
                    break
                }
            }
            if !hasContent {
                lines.removeSubrange(header...end)
            }
        }

        return .update(SetupText.join(SetupText.collapseBlanks(lines)))
    }

    /// Ensures `event:` carries exactly one canonical agent-lume item. Returns a
    /// skip reason when the existing shape cannot be edited safely.
    private static func ensureEvent(
        _ lines: inout [String],
        childIndent: Int,
        event: String,
        canonical: String,
        changed: inout Bool
    ) -> String? {
        guard let hooks = topLevelKey(lines, "hooks") else { return nil }

        guard let header = directChild(lines, after: hooks, key: event, indent: childIndent) else {
            let end = SetupText.blockEnd(lines, header: hooks, indent: 0)
            let block = [
                SetupText.spaces(childIndent) + event + ":",
                SetupText.spaces(childIndent + 2) + "- command: " + yamlQuote(canonical),
                SetupText.spaces(childIndent + 4) + "timeout: 5",
            ]
            lines.insert(contentsOf: block, at: end + 1)
            changed = true
            return nil
        }

        if SetupText.inlineValue(lines[header], event) != nil {
            return "existing \(event): is not a list — merge hooks/hermes-hooks.yaml manually"
        }

        let end = SetupText.blockEnd(lines, header: header, indent: childIndent)
        var itemIndent = childIndent + 2
        var ours: [Int] = []
        if end > header {
            var sawItem = false
            for index in (header + 1)...end {
                guard !SetupText.isBlank(lines[index]) else { continue }
                if !sawItem {
                    itemIndent = SetupText.indent(lines[index])
                    sawItem = true
                }
                if isOurCommandLine(lines[index]) { ours.append(index) }
            }
        }

        if let first = ours.first {
            for index in ours.dropFirst().reversed() {
                removeItem(at: index, from: &lines)
                changed = true
            }
            if commandValue(lines[first]) != canonical {
                lines[first] = replacingCommandValue(lines[first], with: canonical)
                changed = true
            }
            return nil
        }

        let block = [
            SetupText.spaces(itemIndent) + "- command: " + yamlQuote(canonical),
            SetupText.spaces(itemIndent + 2) + "timeout: 5",
        ]
        lines.insert(contentsOf: block, at: end + 1)
        changed = true
        return nil
    }

    /// Removes one YAML list item (the `- command:` line and its indented
    /// properties). Indices above `index` shift down by one or two.
    private static func removeItem(at index: Int, from lines: inout [String]) {
        guard lines.indices.contains(index) else { return }
        let dashIndent = SetupText.indent(lines[index])
        lines.remove(at: index)
        if index < lines.count {
            let text = SetupText.trimmed(lines[index])
            if text.hasPrefix("timeout:") && SetupText.indent(lines[index]) > dashIndent {
                lines.remove(at: index)
            }
        }
    }

    // MARK: line predicates

    static func isOurCommandLine(_ line: String) -> Bool {
        // Unwrap the YAML quotes first: they wrap the *whole* shell command, so
        // feeding them to the shell tokenizer would swallow the arguments.
        let raw = commandValue(line)
        guard !raw.isEmpty else { return false }
        return SetupCommand.isOurCommandString(raw, running: [commandToken])
    }

    static func commandValue(_ line: String) -> String {
        var text = SetupText.trimmed(line)
        if text.hasPrefix("- ") { text = String(text.dropFirst(2)) }
        guard text.hasPrefix("command:") else { return "" }
        let raw = String(text.dropFirst("command:".count)).trimmingCharacters(in: .whitespaces)
        var value = stripTrailingYAMLComment(raw).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            value = String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    /// Strips an unquoted YAML `# comment` (preceded by whitespace) so quoted
    /// command lines with hand-written annotations unwrap cleanly.
    static func stripTrailingYAMLComment(_ value: String) -> String {
        let chars = Array(value)
        var inSingle = false
        var inDouble = false
        var escaped = false
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if inDouble {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
                index += 1
                continue
            }
            if inSingle {
                if ch == "'" {
                    if index + 1 < chars.count, chars[index + 1] == "'" {
                        index += 2
                        continue
                    }
                    inSingle = false
                }
                index += 1
                continue
            }
            if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
            } else if ch == "#", index == 0 || chars[index - 1] == " " || chars[index - 1] == "\t" {
                return String(chars[..<index])
            }
            index += 1
        }
        return value
    }

    static func replacingCommandValue(_ line: String, with value: String) -> String {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let dash = SetupText.trimmed(line).hasPrefix("- ") ? "- " : ""
        return indent + dash + "command: " + yamlQuote(value)
    }

    public static func yamlQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func topLevelKey(_ lines: [String], _ key: String) -> Int? {
        lines.firstIndex { SetupText.indent($0) == 0 && SetupText.isKey($0, key) }
    }

    static func directChild(_ lines: [String], after header: Int, key: String, indent: Int) -> Int? {
        var index = header + 1
        while index < lines.count {
            let line = lines[index]
            if SetupText.isBlank(line) { index += 1; continue }
            let lineIndent = SetupText.indent(line)
            if lineIndent == 0 { return nil }
            if lineIndent == indent && SetupText.isKey(line, key) { return index }
            index += 1
        }
        return nil
    }
}

// MARK: - Hermes shell-hooks-allowlist.json

public enum HermesAllowlistEditor {
    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        var root: [String: Any]
        if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            root = [:]
        } else {
            guard let parsed = SetupJSON.object(from: original) else {
                return .skip("existing shell-hooks-allowlist.json is not valid JSON — left untouched")
            }
            root = parsed
        }
        let before = SetupJSON.canonical(root)

        var approvals: [[String: Any]] = []
        if let raw = root["approvals"] {
            guard let array = raw as? [Any] else {
                return .skip("existing approvals entry is not a list — add the hook to shell-hooks-allowlist.json manually")
            }
            let dicts = array.compactMap { $0 as? [String: Any] }
            guard dicts.count == array.count else {
                return .skip("existing approvals entry is not a list — add the hook to shell-hooks-allowlist.json manually")
            }
            approvals = dicts
        }

        let command = SetupCommand.hermes(binaryPath)
        let events = HermesConfigEditor.events
        var placed = Set<String>()
        var merged: [[String: Any]] = []
        for entry in approvals {
            guard isOurs(entry) else {
                merged.append(entry)
                continue
            }
            // Keep one entry per event, re-pointed at this binary. An unknown
            // event on an entry of ours falls back to the first event.
            let declared = (entry["event"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
            let event = declared.flatMap { events.contains($0) ? $0 : nil } ?? events.first
            guard let event, !placed.contains(event) else { continue }
            var updated = entry
            updated["event"] = event
            updated["command"] = command
            merged.append(updated)
            placed.insert(event)
        }
        for event in events where !placed.contains(event) {
            merged.append(["event": event, "command": command])
        }
        root["approvals"] = merged

        if SetupJSON.canonical(root) == before { return .noChange(original) }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise shell-hooks-allowlist.json — left untouched")
        }
        return .update(rendered)
    }

    public static func remove(text: String?) -> SetupEdit {
        let original = text ?? ""
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noChange("") }
        guard var root = SetupJSON.object(from: original) else {
            return .skip("existing shell-hooks-allowlist.json is not valid JSON — left untouched")
        }
        guard let raw = root["approvals"] as? [Any] else { return .noChange(original) }
        let dicts = raw.compactMap { $0 as? [String: Any] }
        guard dicts.count == raw.count else { return .noChange(original) }

        let kept = dicts.filter { !isOurs($0) }
        guard kept.count != dicts.count else { return .noChange(original) }
        root["approvals"] = kept
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise shell-hooks-allowlist.json — left untouched")
        }
        return .update(rendered)
    }

    static func isOurs(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String else { return false }
        return SetupCommand.isOurCommandString(command, running: [HermesConfigEditor.commandToken])
    }
}

// MARK: - Manager

public struct SetupManager {
    public struct HermesHome: Equatable {
        public var label: String
        public var directory: URL
        public var configURL: URL
        public var allowlistURL: URL

        public init(label: String, directory: URL) {
            self.label = label
            self.directory = directory
            self.configURL = directory.appendingPathComponent("config.yaml")
            self.allowlistURL = directory.appendingPathComponent("shell-hooks-allowlist.json")
        }
    }

    public let homeDir: URL
    public let binaryPath: String
    public let dryRun: Bool
    private let fileManager: FileManager

    public init(homeDir: URL, binaryPath: String, dryRun: Bool = false, fileManager: FileManager = .default) {
        self.homeDir = homeDir
        self.binaryPath = binaryPath
        self.dryRun = dryRun
        self.fileManager = fileManager
    }

    /// Absolute path written into hooks: GUI-launched agents rarely have
    /// ~/.local/bin or /opt/homebrew/bin on PATH.
    public static func resolveBinaryPath(
        override: String? = nil,
        homeDir: URL,
        executablePath: String? = nil
    ) -> String {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (override as NSString).expandingTildeInPath
            // Deliberately not symlink-resolved: `--binary /opt/homebrew/bin/agent-lume`
            // must stay on the stable formula link instead of collapsing into the
            // Cellar path that `brew upgrade` deletes.
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        if let executablePath, !executablePath.isEmpty {
            let resolved = URL(fileURLWithPath: executablePath).standardizedFileURL.resolvingSymlinksInPath().path
            return stabilizeHomebrewPath(resolved)
        }
        return homeDir.appendingPathComponent(".local/bin/agent-lume").path
    }

    /// `brew upgrade` deletes `Cellar/agent-lume/<version>/` wholesale, which
    /// silently breaks every hook and LaunchAgent that points inside it. When the
    /// resolved binary lives in a Cellar and the formula's stable
    /// `<prefix>/bin/agent-lume` symlink resolves, prefer the stable path.
    ///
    /// Only the running-executable branch is stabilized: an explicit `--binary`
    /// override is written exactly as the user gave it.
    ///
    /// Only `<prefix>/bin/agent-lume` tails are stabilized.
    public static func stabilizeHomebrewPath(
        _ resolvedPath: String,
        fileManager: FileManager = .default
    ) -> String {
        let marker = "/Cellar/agent-lume/"
        guard let range = resolvedPath.range(of: marker) else { return resolvedPath }
        let prefix = String(resolvedPath[..<range.lowerBound])
        let tail = String(resolvedPath[range.upperBound...])
        guard !prefix.isEmpty, tail.hasSuffix("/bin/agent-lume") else { return resolvedPath }
        let candidate = prefix + "/bin/agent-lume"
        // fileExists follows symlinks, so this only succeeds when the stable
        // link actually points at a binary that exists right now.
        return fileManager.fileExists(atPath: candidate) ? candidate : resolvedPath
    }

    // MARK: dual install detection

    /// Standard locations where a second `agent-lume` install may live (e.g.
    /// curl `~/.local/bin` alongside Homebrew `/opt/homebrew/bin`).
    public static func standardBinaryCandidates(homeDir: URL) -> [String] {
        [
            homeDir.appendingPathComponent(".local/bin/agent-lume").path,
            "/opt/homebrew/bin/agent-lume",
            "/usr/local/bin/agent-lume",
        ]
    }

    /// Returns any executable in `candidates` that resolves to a different
    /// physical binary than `activeBinaryPath` (symlinks to the same file are ignored).
    /// Read-only: nothing is created, copied or modified.
    public static func otherInstalledBinaries(
        activeBinaryPath: String,
        homeDir: URL,
        candidates: [String]? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        let activeReal = URL(fileURLWithPath: activeBinaryPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path

        var seen: Set<String> = [activeReal]
        var found: [String] = []
        for candidate in candidates ?? standardBinaryCandidates(homeDir: homeDir) {
            guard fileManager.isExecutableFile(atPath: candidate) else { continue }
            let candidateReal = URL(fileURLWithPath: candidate)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            guard seen.insert(candidateReal).inserted else { continue }
            found.append(candidate)
        }
        return found
    }

    // MARK: detection

    public func detectedAgents() -> [SetupAgent] {
        SetupAgent.allCases.filter { agent in
            var isDirectory: ObjCBool = false
            let url = homeDir.appendingPathComponent(agent.detectionPath)
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    public func hermesHomes() -> [HermesHome] {
        let root = homeDir.appendingPathComponent(".hermes")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }

        var homes = [HermesHome(label: "default", directory: root)]
        let profiles = root.appendingPathComponent("profiles")
        guard let entries = try? fileManager.contentsOfDirectory(
            at: profiles,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return homes
        }

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue }
            var profileIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: entry.path, isDirectory: &profileIsDirectory),
                  profileIsDirectory.boolValue else { continue }
            guard fileManager.fileExists(atPath: entry.appendingPathComponent("config.yaml").path) else { continue }
            homes.append(HermesHome(label: name, directory: entry))
        }
        return homes
    }

    // MARK: install / remove

    public func install(agents: [SetupAgent]) -> [SetupAgentOutcome] {
        agents.map { install(agent: $0) }
    }

    public func remove(agents: [SetupAgent]) -> [SetupAgentOutcome] {
        agents.map { remove(agent: $0) }
    }

    public func install(agent: SetupAgent) -> SetupAgentOutcome {
        let changes: [SetupChange]
        switch agent {
        case .claude:
            let url = homeDir.appendingPathComponent(SetupAgent.claude.configPath)
            changes = [edit(url) { ClaudeSettingsEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .antigravity:
            let url = homeDir.appendingPathComponent(SetupAgent.antigravity.configPath)
            changes = [edit(url) { AntigravityHooksEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .codex:
            let url = homeDir.appendingPathComponent(SetupAgent.codex.configPath)
            changes = [edit(url) { CodexConfigEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .hermes:
            changes = hermesChanges(install: true)
        }
        return outcome(agent, changes)
    }

    public func remove(agent: SetupAgent) -> SetupAgentOutcome {
        let changes: [SetupChange]
        switch agent {
        case .claude:
            let url = homeDir.appendingPathComponent(SetupAgent.claude.configPath)
            changes = [edit(url) { ClaudeSettingsEditor.remove(text: $0) }]
        case .antigravity:
            let url = homeDir.appendingPathComponent(SetupAgent.antigravity.configPath)
            changes = [edit(url) { AntigravityHooksEditor.remove(text: $0) }]
        case .codex:
            let url = homeDir.appendingPathComponent(SetupAgent.codex.configPath)
            changes = [edit(url) { CodexConfigEditor.remove(text: $0) }]
        case .hermes:
            changes = hermesChanges(install: false)
        }
        return outcome(agent, changes)
    }

    private func hermesChanges(install: Bool) -> [SetupChange] {
        let homes = hermesHomes()
        guard !homes.isEmpty else {
            return [SetupChange(
                path: homeDir.appendingPathComponent(SetupAgent.hermes.configPath).path,
                status: .absent,
                detail: "no Hermes install found"
            )]
        }

        var changes: [SetupChange] = []
        for home in homes {
            if install {
                changes.append(edit(home.configURL) { HermesConfigEditor.apply(text: $0, binaryPath: binaryPath) })
                changes.append(edit(home.allowlistURL) { HermesAllowlistEditor.apply(text: $0, binaryPath: binaryPath) })
            } else {
                changes.append(edit(home.configURL) { HermesConfigEditor.remove(text: $0) })
                changes.append(edit(home.allowlistURL) { HermesAllowlistEditor.remove(text: $0) })
            }
        }
        return changes
    }

    private func outcome(_ agent: SetupAgent, _ changes: [SetupChange]) -> SetupAgentOutcome {
        SetupAgentOutcome(agent: agent, detected: detectedAgents().contains(agent), changes: changes)
    }

    // MARK: file IO

    private func fileExists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path)
    }

    private func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Strip a UTF-8 BOM so merges do not duplicate it.
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private func edit(_ url: URL, transform: (String?) -> SetupEdit) -> SetupChange {
        let exists = fileExists(url)
        var text: String?
        if exists {
            guard let loaded = read(url) else {
                return SetupChange(path: url.path, status: .skipped, detail: "could not read file — left untouched")
            }
            text = loaded
        }
        return persist(transform(text), at: url, existed: exists)
    }

    private func persist(_ edit: SetupEdit, at url: URL, existed: Bool) -> SetupChange {
        if let reason = edit.skipReason {
            return SetupChange(path: url.path, status: .skipped, detail: reason)
        }
        if !edit.changed {
            return SetupChange(path: url.path, status: existed ? .unchanged : .absent, detail: nil)
        }
        let status: SetupStatus = existed ? .updated : .created
        if dryRun { return SetupChange(path: url.path, status: status) }
        do {
            try write(edit.text, to: url, backup: existed)
        } catch {
            return SetupChange(path: url.path, status: .skipped, detail: "could not write: \(error.localizedDescription)")
        }
        return SetupChange(path: url.path, status: status)
    }

    private func write(_ text: String, to url: URL, backup: Bool) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var permissions: NSNumber?
        if backup {
            let backupURL = url.appendingPathExtension("bak-agent-lume")
            if !fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.copyItem(at: url, to: backupURL)
            }
            if let attributes = try? fileManager.attributesOfItem(atPath: url.path) {
                permissions = attributes[.posixPermissions] as? NSNumber
            }
        }

        guard let data = text.data(using: .utf8) else {
            throw NSError(domain: "agent-lume.setup", code: 1, userInfo: [NSLocalizedDescriptionKey: "not UTF-8"])
        }
        try data.write(to: url, options: .atomic)
        if let permissions {
            try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}

// MARK: - Presentation

public enum SetupPrompt {
    /// `[Y/n]` answer. Enter means yes, `n…` means no, and EOF (nil) means no:
    /// a closed stdin must never trigger writes.
    public static func confirmed(_ line: String?) -> Bool {
        guard let line else { return false }
        return !line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("n")
    }

    /// `[1/2]` mode selector. Enter accepts `fallback`; EOF (nil) returns nil so
    /// a closed stdin never silently applies changes.
    public static func chooseMode(_ line: String?, fallback: NotificationMode = .calm) -> NotificationMode? {
        guard let line else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return fallback }
        switch trimmed {
        case "1", "c", "calm", "quiet": return .calm
        case "2", "l", "lively", "all": return .lively
        default: return nil
        }
    }
}

public enum SetupFormat {
    public static func shorten(_ path: String, homeDir: URL) -> String {
        for home in [homeDir.path, homeDir.standardizedFileURL.path] {
            if path == home { return "~" }
            if path.hasPrefix(home + "/") { return "~/" + String(path.dropFirst(home.count + 1)) }
        }
        return path
    }

    public static func changeLine(agent: SetupAgent, change: SetupChange, homeDir: URL) -> String {
        let name = agent.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)
        let status = change.status.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
        var line = "  \(name)\(status)\(shorten(change.path, homeDir: homeDir))"
        if let detail = change.detail, !detail.isEmpty { line += " — \(detail)" }
        return line
    }
}
