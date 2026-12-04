import Foundation

// MARK: - Cursor (Grok Build)

/// Merges a `stop` hook into `~/.cursor/hooks.json`.
///
/// Cursor's file is a flat `{ "version": 1, "hooks": { "<event>": [ { "command": … } ] } }`
/// map. Only `hooks.stop` is ours: every other event — `beforeShellExecution`,
/// `afterShellExecution`, the MCP hooks — and every `failClosed` decision is
/// foreign and kept exactly as it was. Entries are never merged into a foreign
/// entry, so a user's `{"command": …, "failClosed": true}` keeps its meaning.
public enum CursorHooksEditor {
    public static let hookEvent = "stop"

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

        var hooks: [String: Any] = [:]
        if let existing = root["hooks"] {
            guard let dict = existing as? [String: Any] else {
                return .skip("existing hooks block is not an object — merge hooks/cursor-hooks.json manually")
            }
            hooks = dict
        }
        guard let entries = entries(hooks[hookEvent]) else {
            return .skip("existing \(hookEvent) hooks are not in the expected shape — merge hooks/cursor-hooks.json manually")
        }
        guard let merged = merge(entries, command: SetupCommand.cursorStop(binaryPath)) else {
            return .skip("existing \(hookEvent) hooks are not in the expected shape — merge hooks/cursor-hooks.json manually")
        }
        hooks[hookEvent] = merged
        root["hooks"] = hooks
        // Cursor rejects a hooks file with no schema version; a file that already
        // declares one keeps it.
        if root["version"] == nil { root["version"] = 1 }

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
        guard var hooks = root["hooks"] as? [String: Any],
              let raw = hooks[hookEvent] as? [Any] else {
            return .noChange(original)
        }

        let survivors = raw.compactMap { $0 as? [String: Any] }
        guard survivors.count == raw.count else { return .noChange(original) }
        let kept = survivors.filter { !SetupJSON.isOurCommand($0) }
        if kept.count == survivors.count { return .noChange(original) }
        if kept.isEmpty {
            hooks.removeValue(forKey: hookEvent)
        } else {
            hooks[hookEvent] = kept
        }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }

        if SetupJSON.canonical(root) == before { return .noChange(original) }
        guard let rendered = SetupJSON.render(root) else {
            return .skip("could not serialise hooks.json — left untouched")
        }
        return .update(rendered)
    }

    private static func entries(_ raw: Any?) -> [[String: Any]]? {
        guard let raw else { return [] }
        guard let array = raw as? [Any] else { return nil }
        let dicts = array.compactMap { $0 as? [String: Any] }
        guard dicts.count == array.count else { return nil }
        return dicts
    }

    /// Exactly one agent-lume entry, in the slot the first one held, with every
    /// foreign entry untouched.
    private static func merge(_ entries: [[String: Any]], command: String) -> [[String: Any]]? {
        var result: [[String: Any]] = []
        var placed = false
        for entry in entries {
            guard SetupJSON.isOurCommand(entry) else {
                result.append(entry)
                continue
            }
            if placed { continue }
            var canonical = entry
            canonical["command"] = command
            result.append(canonical)
            placed = true
        }
        if !placed {
            result.append(["command": command])
        }
        return result
    }
}
