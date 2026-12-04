import Foundation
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
