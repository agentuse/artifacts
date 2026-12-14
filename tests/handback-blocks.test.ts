import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { addHandbackReply, postHandback, takeReplies } from "../src/handbacks.js";
import { handle } from "../src/server.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const decide = {
  status: "decide",
  title: "Screens: new look",
  summary: "Rings motif, bigger phones.",
  asks: [{
    kind: "choice",
    question: "Publish?",
    options: [
      { label: "Restart + publish", recommended: true, pros: ["12-hour clocks"], cons: ["Closes simulators"], media: 0 },
      { label: "Publish as is" },
    ],
  }],
};

describe("handback blocks", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => rmStorageRoot(root));

  function png(name: string): string {
    const p = path.join(project, name);
    fs.writeFileSync(p, Buffer.alloc(4, 1));
    return p;
  }

  it("stores blocks beside the log and serves them with the handback", async () => {
    const blocks = [
      { type: "compare", before: 1, after: 0, caption: "Drag to compare" },
      { type: "stats", items: [{ value: "46", was: "64", change: "−28%", tone: "good", label: "Stress at 7pm" }] },
      { type: "bars", items: [{ label: "Cal AI", value: 10, display: "$1–10m" }, { label: "New apps", value: 0.1, highlight: true }] },
      { type: "callout", tone: "bad", title: "Clocks still 24-hour" },
    ];
    const h = await postHandback({ ...decide, blocks }, { cwd: project, media: [png("after.png"), png("before.png")] });
    expect(h.hasBlocks).toBe(true);
    expect(fs.readFileSync(path.join(root, "handbacks.jsonl"), "utf8")).not.toContain("Clocks still");
    expect(h.asks[0]).toMatchObject({ options: [{ pros: ["12-hour clocks"], cons: ["Closes simulators"], media: 0 }, {}] });

    const server = http.createServer((req, res) => void handle(req, res, { dist: project }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    const body = await (await fetch(`${base}/api/handbacks`)).json() as { handbacks: { blocks?: unknown[] }[] };
    expect(body.handbacks[0]!.blocks).toEqual(blocks);
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });

  it("rejects a block pointing at media that wasn't attached, an unknown type, or a long field, before writing anything", async () => {
    await expect(postHandback({ ...decide, blocks: [{ type: "gallery", media: [0, 1] }] }, { cwd: project, media: [png("a.png")] }))
      .rejects.toThrow(/media\[1\] is 1, but the handback has 1 media file/);
    await expect(postHandback({ ...decide, blocks: [{ type: "chart" }] }, { cwd: project, media: [png("a.png")] }))
      .rejects.toThrow(/blocks\[0\]\.type must be one of/);
    await expect(postHandback({ ...decide, blocks: [{ type: "stats", items: [{ value: "x".repeat(17), label: "l" }] }] }, { cwd: project, media: [png("a.png")] }))
      .rejects.toThrow(/value is 17 characters; the limit is 16/);
    await expect(postHandback(decide, { cwd: project }))
      .rejects.toThrow(/points at media 0, but the handback has 0 media files/);
    expect(fs.existsSync(path.join(root, "handbacks.jsonl"))).toBe(false);
  });

  it("stores a diff block as the computed diff and rejects one with no text or an over-long side", async () => {
    const h = await postHandback({
      status: "fyi",
      title: "Script changes",
      summary: "One edit.",
      blocks: [{ type: "diff", title: "Graduation", note: "One line.", before: "Intro.\n\nOur program helps.", after: "Intro.\n\nWhen it's ready, our program helps." }],
    }, { cwd: project });
    expect(h.hasBlocks).toBe(true);
    const stored = JSON.parse(fs.readFileSync(path.join(root, "handback-blocks", `${h.id}.json`), "utf8"));
    expect(stored[0]).toMatchObject({ type: "diff", title: "Graduation", note: "One line.", removed: 1, added: 4 });
    expect(stored[0].paragraphs[0]).toEqual({ kind: "same", text: "Intro." });
    expect(stored[0].before).toBeUndefined();

    await expect(postHandback({ ...decide, blocks: [{ type: "diff", before: "", after: " " }] }, { cwd: project }))
      .rejects.toThrow(/blocks\[0\] needs before or after text/);
    await expect(postHandback({ ...decide, blocks: [{ type: "diff", before: "x".repeat(8001), after: "y" }] }, { cwd: project }))
      .rejects.toThrow(/before is 8001 characters; the limit is 8000/);
  });

  it("records a checklist step by step and tells the agent which steps broke", async () => {
    const h = await postHandback({
      status: "test",
      title: "Build 8 on your Duo",
      summary: "Two things to check.",
      asks: [{ kind: "steps", question: "Check on the Duo", steps: ["Open Today", "Step back a day"] }],
    }, { cwd: project });
    expect(() => addHandbackReply(h.id, { askId: "q1", steps: ["works"] })).toThrow(/each of the 2 steps/);
    addHandbackReply(h.id, { askId: "q1", optionId: "failed", steps: ["works", "broken"], text: "Yesterday is blank" });
    const [reply] = takeReplies({ handbackId: h.id });
    expect(reply).toMatchObject({
      option: "Failed",
      steps: ["works", "broken"],
      checked: [{ step: "Open Today", result: "works" }, { step: "Step back a day", result: "broken" }],
    });
  });
});
