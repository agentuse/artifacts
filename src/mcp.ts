import path from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { viewerHandbackUrl, viewerLatestUrl } from "./artifacts.js";
import { CliError } from "./errors.js";
import { postHandback, takeReplies } from "./handbacks.js";
import { captureOrigin } from "./notify.js";
import { resolveProject } from "./project.js";
import { DEFAULT_PORT, isServerRunning } from "./server.js";

/**
 * The same handback commands as the CLI, as MCP tools. It runs as a local stdio
 * server inside the agent's own process tree on purpose: it can read the
 * visual file the agent wrote, and it inherits the agent's Herdr pane, which
 * is how a reply finds its way back to this agent.
 *
 * The schema here is a guide for the model; `parseHandbackInput()` is what
 * enforces the limits, and its errors come back as the tool result.
 */
const option = z.object({
  id: z.string().optional().describe("short id, lowercase; default o1, o2…"),
  label: z.string().describe("button text, ≤24 characters"),
  detail: z.string().optional().describe("one line under the label, ≤80"),
  recommended: z.boolean().optional().describe("your pick; at most one"),
});

const ask = z.object({
  kind: z.enum(["choice", "steps", "access", "text"]),
  id: z.string().optional().describe("short id, lowercase; default q1, q2…"),
  question: z.string().describe("≤200 characters"),
  options: z.array(option).optional().describe("choice: 2–4 options. steps: defaults to Passed/Failed. access: defaults to It's set up"),
  steps: z.array(z.string()).optional().describe("steps only: what the user does to test, ≤8 lines of ≤120"),
  need: z.string().optional().describe("access only: exactly what to set up, ≤200"),
});

const HANDBACK_DESCRIPTION =
  "Hand the thread back to the user when you finish or need them. It reaches their phone, so keep it short: " +
  "status (decide, test, access, failed, fyi, done), title ≤60, summary ≤140 (the notification text: what you did and what you need), " +
  "did (≤5 lines), and for decide/test/access at least one ask. For decide, test and failed, attach a visual report " +
  "(an HTML or markdown file, passed as visual): a diagram of the change, before and after screenshots, or the options " +
  "side by side. The Inbox shows it under the question, and the user reads that, not your terminal. Text only is fine " +
  "for done and fyi. A new handback replaces your previous open one. " +
  "When the user answers, a message in your terminal tells you to call handback_replies.";

function result(value: unknown): { content: { type: "text"; text: string }[] } {
  return { content: [{ type: "text", text: JSON.stringify(value, null, 2) }] };
}

function failure(err: unknown): { isError: true; content: { type: "text"; text: string }[] } {
  const message = err instanceof CliError || err instanceof Error ? err.message : String(err);
  return { isError: true, content: [{ type: "text", text: message }] };
}

export function createMcpServer(version: string): McpServer {
  const server = new McpServer({ name: "agentuse-artifacts", version });

  server.registerTool(
    "handback",
    {
      title: "Hand back to the user",
      description: HANDBACK_DESCRIPTION,
      inputSchema: {
        status: z.enum(["decide", "test", "access", "failed", "fyi", "done"]),
        title: z.string(),
        summary: z.string(),
        did: z.array(z.string()).optional(),
        asks: z.array(ask).optional(),
        links: z.array(z.object({ label: z.string(), url: z.string() })).optional(),
        visual: z.string().optional().describe("path to an .html/.md file or a directory with index.html"),
        agent: z.string().optional().describe("which agent you are: claude-code, codex, pi"),
      },
    },
    async ({ visual, ...input }) => {
      try {
        const handback = await postHandback(input, { visual: visual ? path.resolve(visual) : undefined });
        const port = isServerRunning()?.port ?? DEFAULT_PORT;
        const url = handback.visual ? viewerLatestUrl({ port }, handback.projectId, handback.visual.slug) : undefined;
        const inboxUrl = viewerHandbackUrl({ port }, handback.id);
        return result({
          id: handback.id,
          status: handback.status,
          inboxUrl,
          ...(url ? { url } : {}),
          next: "End your reply to the user with inboxUrl, so they can open the card and answer.",
        });
      } catch (e) {
        return failure(e);
      }
    },
  );

  server.registerTool(
    "handback_replies",
    {
      title: "Read the user's replies",
      description:
        "Read the user's answers to your handbacks and mark them read. Pass the handback id from the message in your terminal, " +
        "or nothing for every unread reply to this session.",
      inputSchema: { id: z.string().optional() },
    },
    async ({ id }) => {
      try {
        const replies = takeReplies(
          id ? { handbackId: id } : { sessionId: captureOrigin()?.sessionId, projectId: resolveProject().projectId },
        );
        return result({ replies });
      } catch (e) {
        return failure(e);
      }
    },
  );

  return server;
}

export async function runMcpServer(version: string): Promise<void> {
  await createMcpServer(version).connect(new StdioServerTransport());
}
