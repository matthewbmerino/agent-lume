import Foundation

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
