import fs from "node:fs";
import path from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { viewerHandbackUrl, viewerLatestUrl } from "./artifacts.js";
import { CliError } from "./errors.js";
import { BLOCKS_GUIDE } from "./handbackBlocks.js";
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
  pros: z.array(z.string()).optional().describe("≤3 short reasons for, ≤60 each"),
  cons: z.array(z.string()).optional().describe("≤3 short reasons against, ≤60 each"),
  media: z.number().int().optional().describe("thumbnail for this option: index into media"),
  recommended: z.boolean().optional().describe("your pick; at most one"),
});

const ask = z.object({
  kind: z.enum(["choice", "steps", "access", "text"]),
  id: z.string().optional().describe("short id, lowercase; default q1, q2…"),
  question: z.string().describe("≤200 characters"),
  options: z.array(option).optional().describe("choice: 2–4 options. steps: defaults to Passed/Failed (All done/Stuck for todo). access: defaults to It's set up"),
  steps: z.array(z.string()).optional().describe("steps only: what the user does, ≤8 lines of ≤120"),
  checklist: z.enum(["test", "todo"]).optional().describe("steps only: test (default) = steps to try, marked Works/Broken; todo = actions the user must take (merge, deploy, send), marked Done/Stuck"),
  need: z.string().optional().describe("access only: exactly what to set up, ≤200"),
});

const HANDBACK_DESCRIPTION =
  "Hand the thread back to the user when you finish or need them. It reaches their phone, so keep it short: " +
  "status (decide, test, access, failed, fyi, done), title ≤60, summary ≤140 (the notification text: what you did and what you need), " +
  "did (≤5 lines), and for decide/test/access at least one ask. Attach the screenshots or recordings the work produced " +
  "in media. Then compose the card from blocks (stats, compare slider, bars, callout, diff for text changes…, see the blocks field): the user " +
  "reads that, not your terminal. Options are drawn as cards, so give each a detail or pros/cons instead of repeating " +
  "them in a block; a steps ask becomes a checklist the user marks step by step. Text only is fine for done and fyi. " +
  "Use attach for a longer or scripted report. A new handback replaces your previous open one. " +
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
        blocks: z.array(z.record(z.string(), z.unknown())).optional().describe(BLOCKS_GUIDE),
        html: z.string().optional().describe(
          "older way to add a visual, prefer blocks: static HTML for the card, shown under the question (≤50KB). Built-in styles; classes: " +
            "compare (children side by side, add pick to one), before / after, ok / warn / bad pills, " +
            "steps (an ol), kv (a dl), diagram (box / arrow children; add col to stack). No scripts, " +
            "remote images or CDNs: images must be data: URLs or inline SVG.",
        ),
        htmlPath: z.string().optional().describe("path to a file with the card HTML, instead of html"),
        media: z.array(z.string()).optional().describe(
          "paths to screenshots or recordings the work produced (png, jpg, webp, gif, mp4, mov, webm; up to 8). " +
            "Shown first on the card. When the work made images or video, attach them: they are the visual.",
        ),
        attach: z.string().optional().describe("path to an .html/.md file or a directory with index.html, attached as a full report"),
        visual: z.string().optional().describe("old name for attach"),
        agent: z.string().optional().describe("which agent you are: claude-code, codex, pi"),
      },
    },
    async ({ visual, attach, htmlPath, media, ...input }) => {
      try {
        if (htmlPath && input.html) throw new CliError("INVALID_INPUT", "handback: pass html or htmlPath, not both");
        const html = htmlPath ? fs.readFileSync(path.resolve(htmlPath), "utf8") : input.html;
        const report = attach ?? visual;
        const handback = await postHandback({ ...input, ...(html ? { html } : {}) }, {
          visual: report ? path.resolve(report) : undefined,
          media: media?.map((m) => path.resolve(m)),
        });
        const port = isServerRunning()?.port ?? DEFAULT_PORT;
        const url = handback.visual ? viewerLatestUrl({ port }, handback.visual.projectId ?? handback.projectId, handback.visual.slug) : undefined;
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
        "or nothing for every unread reply to this session. A reply with sketchFile carries a drawing the user made: open that image.",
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
