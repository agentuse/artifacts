import fs from "node:fs";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  addHandbackReply,
  markRepliesDelivered,
  parseHandbackInput,
  postHandback,
  readHandbacks,
  takeReplies,
} from "../src/handbacks.js";
import { readFeedEntries } from "../src/feed.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const decide = {
  status: "decide",
  title: "Migrate agent files to v3 schema",
  summary: "12 files moved, tests pass. Drop the old tools: key now?",
  did: ["Moved 12 agent files", "All 214 tests pass"],
  asks: [
    {
      kind: "choice",
      id: "tools-key",
      question: "Drop the old tools: key now, or keep it one release?",
      options: [
        { id: "drop", label: "Drop it now", recommended: true },
        { id: "keep", label: "Keep it one release" },
      ],
    },
  ],
};

describe("handbacks", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("rejects a header that won't fit a notification, saying by how much", () => {
    expect(() => parseHandbackInput({ ...decide, summary: "x".repeat(141) })).toThrow(/141 characters; the limit is 140/);
    expect(() => parseHandbackInput({ ...decide, title: "y".repeat(61) })).toThrow(/limit is 60/);
  });

  it("rejects card HTML over 50KB, saying by how much", () => {
    expect(() => parseHandbackInput({ ...decide, html: "x".repeat(50_001) })).toThrow(/50001 bytes; the limit is 50000/);
  });

  it("requires an ask when the status is waiting on the user", () => {
    expect(() => parseHandbackInput({ ...decide, asks: [] })).toThrow(/at least one ask/);
    expect(parseHandbackInput({ status: "done", title: "Shipped", summary: "Released 0.7.0" }).asks).toEqual([]);
  });

  it("checks options: 2 to 4, unique ids, one pick at most", () => {
    const ask = decide.asks[0]!;
    expect(() => parseHandbackInput({ ...decide, asks: [{ ...ask, options: [ask.options[0]] }] })).toThrow(/2 to 4 options/);
    expect(() =>
      parseHandbackInput({ ...decide, asks: [{ ...ask, options: ask.options.map((o) => ({ ...o, recommended: true })) }] }),
    ).toThrow(/more than one option/);
    expect(() =>
      parseHandbackInput({ ...decide, asks: [{ ...ask, options: [ask.options[0], ask.options[0]] }] }),
    ).toThrow(/repeats the id/);
  });

  it("gives test steps Passed/Failed and access asks a done option by default", () => {
    const input = parseHandbackInput({
      status: "test",
      title: "Fix iPad onboarding crash",
      summary: "3 steps on the iPad",
      asks: [
        { kind: "steps", question: "Does onboarding finish?", steps: ["Install build 412", "Run onboarding"] },
        { kind: "access", question: "Save the token", need: "CF_PAGES_TOKEN in 1Password" },
      ],
    });
    const [steps, access] = input.asks;
    expect(steps?.kind === "steps" && steps.options.map((o) => o.id)).toEqual(["passed", "failed"]);
    expect(access?.kind === "access" && access.options.map((o) => o.id)).toEqual(["done"]);
    expect(input.asks.map((a) => a.id)).toEqual(["q1", "q2"]);
  });

  it("marks a todo checklist Done/Stuck and tells the agent which actions are stuck", async () => {
    const todo = {
      status: "test",
      title: "Ship the erasure",
      summary: "Your steps to finish it",
      asks: [{ kind: "steps", checklist: "todo", question: "Ship it", steps: ["Merge the PR", "Deploy"] }],
    };
    const [ask] = parseHandbackInput(todo).asks;
    expect(ask).toMatchObject({ checklist: "todo", options: [{ id: "passed", label: "All done" }, { id: "failed", label: "Stuck" }] });
    expect(() => parseHandbackInput({ ...todo, asks: [{ ...todo.asks[0], checklist: "chores" }] })).toThrow(/checklist must be/);
    const handback = await postHandback(parseHandbackInput(todo), { cwd: project });
    addHandbackReply(handback.id, { askId: "q1", optionId: "failed", steps: ["works", "broken"] });
    const [read] = takeReplies({ handbackId: handback.id });
    expect(read).toMatchObject({ checklist: "todo", option: "Stuck", checked: [{ step: "Merge the PR", result: "works" }, { step: "Deploy", result: "broken" }] });
  });

  it("strips control characters and folds newlines in one-line fields", () => {
    const input = parseHandbackInput({ ...decide, title: "Line\none\x1b[31m red" });
    expect(input.title).toBe("Line one[31m red");
  });

  it("files a handback with its visual under the handback's project", async () => {
    const report = path.join(project, "report.html");
    fs.writeFileSync(report, "<h1>Report</h1>");
    const handback = await postHandback(decide, { visual: report, cwd: project });
    const [entry] = readFeedEntries();
    expect(handback.visual?.entryId).toBe(entry?.id);
    expect(entry?.tags).toEqual(["handback"]);
    expect(entry?.projectId).toBe(handback.projectId);
    expect(readHandbacks()[0]?.state).toBe("open");
  });

  it("checks a reply against what the agent offered and folds it into the state", async () => {
    const handback = await postHandback(decide, { cwd: project });
    expect(() => addHandbackReply(handback.id, { askId: "nope", optionId: "drop" })).toThrow(/isn't part of/);
    expect(() => addHandbackReply(handback.id, { askId: "tools-key", optionId: "other" })).toThrow(/isn't one the agent offered/);
    expect(() => addHandbackReply(handback.id, { askId: "tools-key" })).toThrow(/Pick an option/);
    const reply = addHandbackReply(handback.id, { askId: "tools-key", optionId: "drop", text: "go ahead\x07" });
    expect(reply.text).toBe("go ahead");
    expect(readHandbacks()[0]?.state).toBe("answered");
  });

  it("hands each reply to the agent once, with the question and the option label", async () => {
    const handback = await postHandback(decide, { cwd: project });
    const reply = addHandbackReply(handback.id, { askId: "tools-key", optionId: "drop" });
    markRepliesDelivered([reply.id]);
    const [read] = takeReplies({ handbackId: handback.id });
    expect(read).toMatchObject({ option: "Drop it now", question: decide.asks[0]!.question });
    expect(takeReplies({ handbackId: handback.id })).toEqual([]);
    const [folded] = readHandbacks()[0]!.replies;
    expect(folded?.deliveredAt).toBeTruthy();
    expect(folded?.readAt).toBeTruthy();
  });

  it("publishes no report when the handback is rejected", async () => {
    const report = path.join(project, "report.md");
    fs.writeFileSync(report, "# Report");
    await expect(postHandback(decide, { cwd: project, visual: report, media: ["/missing.png"] })).rejects.toThrow(/can't read/);
    expect(readFeedEntries()).toEqual([]);
  });

  it("keeps the open question when the handback replacing it is refused as too large", async () => {
    const bin = path.join(project, "herdr");
    fs.writeFileSync(bin, `#!/bin/sh\necho '{"result":{"agent":{"agent_session":{"value":"s1"}}}}'\n`, { mode: 0o755 });
    Object.assign(process.env, { HERDR_ENV: "1", HERDR_PANE_ID: "w1:p1", HERDR_BIN_PATH: bin });
    try {
      const first = await postHandback(decide, { cwd: project });
      const steps = Array(8).fill("語".repeat(120));
      const asks = [1, 2, 3].map(() => ({ kind: "steps", question: "Try it", steps }));
      await expect(postHandback({ ...decide, status: "test", asks }, { cwd: project })).rejects.toThrow(/too large/);
      expect(readHandbacks().map((h) => [h.id, h.state])).toEqual([[first.id, "open"]]);
      const second = await postHandback(decide, { cwd: project });
      expect(readHandbacks().map((h) => [h.id, h.state])).toEqual([[second.id, "open"], [first.id, "superseded"]]);
    } finally {
      delete process.env.HERDR_ENV;
      delete process.env.HERDR_PANE_ID;
      delete process.env.HERDR_BIN_PATH;
    }
  });

  it("refuses replies to a handback the same agent has replaced", async () => {
    // Supersede only applies with an agent session; simulate one on the stored lines.
    const first = await postHandback(decide, { cwd: project });
    const file = path.join(root, "handbacks.jsonl");
    fs.appendFileSync(file, JSON.stringify({ type: "superseded", id: first.id, at: new Date().toISOString() }) + "\n");
    expect(() => addHandbackReply(first.id, { askId: "tools-key", optionId: "drop" })).toThrow(/newer handback/);
    expect(readHandbacks()[0]?.state).toBe("superseded");
  });
});
