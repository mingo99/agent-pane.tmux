/** Load with: pi -e /path/to/agent-pane.tmux/extensions/pi.ts */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { fileURLToPath } from "node:url";

export default function (pi: ExtensionAPI) {
  const adapter = fileURLToPath(new URL("../scripts/agent_task_event.sh", import.meta.url));
  let failed = false;

  async function report(event: string, ...args: string[]) {
    if (!process.env.TMUX_PANE) return;
    // A missing tmux server or plugin must never interrupt an agent run.
    try {
      await pi.exec("bash", [adapter, event, ...args], { timeout: 5000 });
    } catch {
      // Status reporting is best effort.
    }
  }

  pi.on("agent_start", async () => {
    failed = false;
    await report("start", "Pi turn");
  });
  pi.on("message_end", async (event) => {
    if (event.message.role === "assistant") {
      failed = event.message.stopReason === "error" || event.message.stopReason === "aborted";
    }
  });
  // agent_end can be followed by retries or queued work; only notify once idle.
  pi.on("agent_settled", async (event) => {
    await report(event.aborted || failed ? "failed" : "done");
  });
  pi.on("session_start", async (_event, ctx) => {
    await report("clear");
    const id = ctx?.sessionManager?.getSessionId?.();
    if (id) await report("identify", "Pi", id);
  });
  pi.on("session_shutdown", async () => { await report("forget"); await report("clear"); });
}
