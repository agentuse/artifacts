import fs from "node:fs";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { addHandbackReply } from "../src/handbacks.js";
import { createMcpServer } from "../src/mcp.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

type ToolResult = { isError?: boolean; content: { type: string; text: string }[] };

describe("handback MCP tools", () => {
  let root: string;
  let project: string;
  let client: Client;
  let cwd: string;

  beforeEach(async () => {
    root = tempStorageRoot();
    project = tempProjectDir();
    cwd = process.cwd();
    process.chdir(project);
    const [clientSide, serverSide] = InMemoryTransport.createLinkedPair();
    await createMcpServer("test").connect(serverSide);
    client = new Client({ name: "test", version: "1" });
    await client.connect(clientSide);
  });
  afterEach(async () => {
    await client.close();
    process.chdir(cwd);
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  const call = async (name: string, args: Record<string, unknown>) =>
    (await client.callTool({ name, arguments: args })) as ToolResult;

  it("lists the two tools", async () => {
    const { tools } = await client.listTools();
    expect(tools.map((t) => t.name).sort()).toEqual(["handback", "handback_replies"]);
  });

  it("returns the limit error to the agent instead of failing the call", async () => {
    const res = await call("handback", { status: "done", title: "Shipped", summary: "x".repeat(141) });
    expect(res.isError).toBe(true);
    expect(res.content[0]?.text).toMatch(/limit is 140/);
  });

  it("posts with a visual relative to the agent's directory, then reads the reply once", async () => {
    fs.writeFileSync(path.join(project, "report.md"), "# Report\n");
    const posted = await call("handback", {
      status: "decide",
      title: "Pick one",
      summary: "Two ways to go",
      visual: "report.md",
      asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
    });
    expect(posted.isError).toBeFalsy();
    const { id, url, inboxUrl } = JSON.parse(posted.content[0]!.text) as { id: string; url: string; inboxUrl: string };
    expect(url).toContain("/report");
    expect(inboxUrl).toMatch(new RegExp(`/inbox/${id}$`));
    addHandbackReply(id, { askId: "q", optionId: "b" });
    const first = JSON.parse((await call("handback_replies", { id })).content[0]!.text) as { replies: { option: string }[] };
    expect(first.replies.map((r) => r.option)).toEqual(["B"]);
    const second = JSON.parse((await call("handback_replies", {})).content[0]!.text) as { replies: unknown[] };
    expect(second.replies).toEqual([]);
  });
});
