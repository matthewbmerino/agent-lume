// Managed by agent-lume setup
// Regenerate: agent-lume setup opencode --yes
// Remove:     agent-lume setup opencode --remove --yes
import { spawn } from "node:child_process";

// `agent-lume setup` rewrites this with the resolved absolute path. Node never
// expands `~`, so the template resolves $HOME itself.
const HOME = process.env.HOME || "";
const BINARY = HOME + "/.local/bin/agent-lume";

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
