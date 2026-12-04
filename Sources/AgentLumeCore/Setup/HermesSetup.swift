import Foundation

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
