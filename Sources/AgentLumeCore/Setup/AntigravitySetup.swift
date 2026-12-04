import Foundation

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
