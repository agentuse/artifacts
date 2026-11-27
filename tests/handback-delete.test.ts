import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import path from "node:path";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { readFeedEntries } from "../src/feed.js";
import { addHandbackReplies, findHandback, postHandback, readHandbacks, setHandbackDismissed } from "../src/handbacks.js";
import { handbackBlocksPath, handbackHtmlPath, handbackMediaDir, handbacksPath, pushStatePath, sketchesDir } from "../src/paths.js";
import { handle } from "../src/server.js";
import { deleteHandbackAndReport } from "../src/share.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const decide = {
  status: "decide",
  title: "Ship it?",
  summary: "Built and tested.",
  html: "<p>Card</p>",
  blocks: [{ type: "gallery", media: [0] }],
  asks: [
    { kind: "choice", id: "q", question: "Ship?", options: [{ id: "y", label: "Yes" }, { id: "n", label: "No" }] },
    { kind: "text", id: "t", question: "Anything else?" },
  ],
};
const png = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);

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

function file(name: string, body: string | Buffer = "x"): string {
  const p = path.join(project, name);
  fs.writeFileSync(p, body);
  return p;
}

describe("deleting a handback", () => {
  it("leaves no line or file of it behind, and other handbacks untouched", async () => {
    const gone = await postHandback(decide, { cwd: project, media: [file("shot.png", png)] });
    const kept = await postHandback({ ...decide, title: "Keep me" }, { cwd: project, media: [file("other.png", png)] });
    setHandbackDismissed(gone.id, true);
    setHandbackDismissed(gone.id, false);
    const [reply] = addHandbackReplies(gone.id, [{ askId: "q", optionId: "y", sketch: png.toString("base64") }]);
    addHandbackReplies(kept.id, [{ askId: "q", optionId: "n" }]);
    fs.writeFileSync(pushStatePath(), JSON.stringify({ pushed: [gone.id, kept.id] }));
    fs.appendFileSync(handbacksPath(), "not json, hand-edited\n");

    expect(await deleteHandbackAndReport(gone.id)).toEqual({ deleted: gone.id, report: "none" });

    const log = fs.readFileSync(handbacksPath(), "utf8");
    expect(log).not.toContain(gone.id);
    expect(log).not.toContain(reply!.id);
    expect(log).toContain("not json, hand-edited");
    expect(readHandbacks().map((h) => h.id)).toEqual([kept.id]);
    expect(findHandback(kept.id)).toMatchObject({ title: "Keep me", state: "open", replies: [{ optionId: "n" }] });
    expect(fs.existsSync(handbackMediaDir(gone.id))).toBe(false);
    expect(fs.existsSync(handbackHtmlPath(gone.id))).toBe(false);
    expect(fs.existsSync(handbackBlocksPath(gone.id))).toBe(false);
    expect(fs.readdirSync(sketchesDir())).toEqual([]);
    expect(fs.existsSync(handbackMediaDir(kept.id))).toBe(true);
    expect(JSON.parse(fs.readFileSync(pushStatePath(), "utf8"))).toEqual({ pushed: [kept.id] });
  });

  it("deletes the attached report, unless another handback still shows it", async () => {
    const report = file("report.md", "# Report\n");
    const first = await postHandback(decide, { cwd: project, visual: report, media: [file("a.png", png)] });
    const second = await postHandback(decide, { cwd: project, visual: report, media: [file("b.png", png)] });
    expect((await deleteHandbackAndReport(second.id)).report).toBe("kept");
    expect(readFeedEntries()).toHaveLength(1);
    expect((await deleteHandbackAndReport(first.id)).report).toBe("deleted");
    expect(readFeedEntries()).toEqual([]);
  });

  it("refuses one that doesn't exist", async () => {
    await expect(deleteHandbackAndReport("hb_0000000000000000")).rejects.toThrow(/doesn't exist/);
  });
});

describe("DELETE /api/handbacks/:id", () => {
  let server: http.Server;
  let base: string;
  beforeAll(async () => {
    server = http.createServer((req, res) => void handle(req, res, { dist: project }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });
  afterAll(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });
  const allowed = { "content-type": "application/json", "x-artifacts-share": "1" };
  const del = (id: string, headers: Record<string, string> = allowed) =>
    fetch(`${base}/api/handbacks/${id}`, { method: "DELETE", headers });

  it("deletes for the viewer only, then answers 404", async () => {
    const h = await postHandback(decide, { cwd: project, media: [file("shot.png", png)] });
    expect((await del(h.id, { ...allowed, origin: "https://evil.example" })).status).toBe(403);
    expect((await del(h.id, { "content-type": "application/json" })).status).toBe(403);
    expect(findHandback(h.id)).toBeDefined();
    const res = await del(h.id);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ deleted: h.id, report: "none" });
    expect(findHandback(h.id)).toBeUndefined();
    expect((await del(h.id)).status).toBe(404);
  });
});
