import Foundation

// MARK: - OpenCode

/// Manages `~/.config/opencode/plugins/agent-lume.js`.
///
/// Unlike the JSON editors this owns a whole file, so it is deliberately
/// conservative in both directions: an existing hand-written plugin is never
/// overwritten, and `--remove` deletes the file only when it still carries the
/// managed header. Anything else is reported as skipped and left alone.
public enum OpenCodePluginEditor {
    /// First line of every plugin agent-lume writes. Ownership, not a heuristic.
    public static let managedMarker = "// Managed by agent-lume setup"

    public static func isManaged(_ text: String) -> Bool {
        text.contains(managedMarker)
    }

    public static func apply(text: String?, binaryPath: String) -> SetupEdit {
        let original = text ?? ""
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !isManaged(original) {
            return .skip("\(SetupAgent.opencode.configPath) exists and was not written by setup — left untouched")
        }
        let rendered = pluginSource(binaryPath: binaryPath)
        if rendered == original { return .noChange(original) }
        return .update(rendered)
    }

    public static func remove(text: String?) -> SetupEdit {
        guard let original = text, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .noChange("")
        }
        guard isManaged(original) else {
            return .skip("\(SetupAgent.opencode.configPath) was not written by setup — left untouched")
        }
        return .delete()
    }

    /// The plugin body. Every failure path is swallowed: a glow must never
    /// break the agent session it is reporting on.
    public static func pluginSource(binaryPath: String) -> String {
        """
        // Managed by agent-lume setup
        // Regenerate: agent-lume setup opencode --yes
        // Remove:     agent-lume setup opencode --remove --yes
        import { spawn } from "node:child_process";

        const BINARY = "\(jsString(binaryPath))";

        function fire(preset) {
          try {
            const child = spawn(BINARY, ["notify", "--agent", preset, "--detach"], {
              detached: true,
              stdio: "ignore",
            });
            child.on("error", () => {});
            child.unref();
          } catch {
            // A glow is a courtesy, never a dependency.
          }
        }

        export const AgentLumePlugin = async () => ({
          event: async ({ event }) => {
            const type = event && event.type;
            if (type === "session.idle") {
              fire("custom");
            } else if (type === "session.error") {
              fire("error");
            } else if (type === "permission.updated" || type === "permission.asked") {
              fire("approval");
            }
          },
        });

        """
    }

    /// Single-quoted JS string literal, with quotes and backslashes escaped.
    static func jsString(_ raw: String) -> String {
        var escaped = ""
        for character in raw {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            default: escaped.append(character)
            }
        }
        return escaped
    }
}
