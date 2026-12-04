import Foundation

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
