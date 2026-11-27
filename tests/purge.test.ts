import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import path from "node:path";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { readFeedEntries } from "../src/feed.js";
import { handbackMediaFile, postHandback } from "../src/handbacks.js";
import { setPinned } from "../src/pins.js";
import { findPurgeItems, parseAge, parseSize, purge } from "../src/purge.js";
import { handle } from "../src/server.js";
import { bundleDir, submitArtifact } from "../src/store.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const DAY = 86_400_000;
const decide = {
  status: "decide", title: "Pick a cut", summary: "Two cuts",
  asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
};
const done = { status: "done", title: "Shorts built", summary: "All rendered" };

describe("purge", () => {
  let server: http.Server;
  let base: string;
  let dist: string;
  let root: string;
  let project: string;

  beforeAll(async () => {
    dist = tempProjectDir();
    server = http.createServer((req, res) => void handle(req, res, { dist }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });
  afterAll(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(dist, { recursive: true, force: true });
  });
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  function file(name: string, bytes: number): string {
    const p = path.join(project, name);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p, Buffer.alloc(bytes, name.length));
    return p;
  }

  it("refuses to run without a size or an age", async () => {
    await expect(purge({})).rejects.toThrow(/--larger-than, --older-than/);
  });

  it("lists by size on a dry run and deletes nothing", async () => {
    const big = (await submitArtifact({ target: file("big.mp4", 3000) })).entry;
    await submitArtifact({ target: file("small.md", 10) });
    const out = await purge({ largerThan: 1000, dryRun: true });
    expect(out.items.map((i) => i.kind === "artifact" && i.id)).toEqual([big.id]);
    expect(out.freedBytes).toBe(3000);
    expect(fs.existsSync(bundleDir(big))).toBe(true);
    expect((await fetch(`${base}/api/store/${big.id}`)).status).toBe(200);
  });

  it("deletes the files but keeps the feed line, marked deleted, and serves 410", async () => {
    const big = (await submitArtifact({ target: file("big.mp4", 3000) })).entry;
    const before = await fetch(`${base}/api/entry/${big.id}`);
    await purge({ largerThan: 1000 });
    expect(fs.existsSync(bundleDir(big))).toBe(false);
    expect(readFeedEntries().map((e) => e.id)).toEqual([big.id]);
    const after = await fetch(`${base}/api/entry/${big.id}`, { headers: { "if-none-match": before.headers.get("etag")! } });
    expect(after.status).toBe(200);
    expect((await after.json()).entry.purgedAt).toMatch(/^\d{4}-/);
    expect((await fetch(`${base}/api/store/${big.id}`)).status).toBe(410);
    expect((await fetch(`${base}/api/raw/${big.id}`)).status).toBe(410);
    expect((await purge({ largerThan: 1000, dryRun: true })).items).toHaveLength(0);
  });

  it("filters by age, and by both together", async () => {
    await submitArtifact({ target: file("big.mp4", 3000) });
    await submitArtifact({ target: file("small.md", 10) });
    expect(findPurgeItems({ olderThanMs: DAY })).toHaveLength(0);
    expect(findPurgeItems({ olderThanMs: DAY }, Date.now() + 2 * DAY)).toHaveLength(2);
    expect(findPurgeItems({ olderThanMs: DAY, largerThan: 1000 }, Date.now() + 2 * DAY)).toHaveLength(1);
  });

  it("skips pinned artifacts and handbacks still waiting, with their reports", async () => {
    const pinned = (await submitArtifact({ target: file("dash.mp4", 3000) })).entry;
    setPinned(pinned, true);
    const waiting = await postHandback(decide, { cwd: project, media: [file("cut.mp4", 3000)], visual: file("report/clip.mp4", 3000) });
    const settled = await postHandback(done, { cwd: project, media: [file("short.mp4", 3000), file("thumb.png", 10)] });
    const items = findPurgeItems({ largerThan: 1000 });
    expect(items).toEqual([expect.objectContaining({ kind: "media", handbackId: settled.id, index: 0, name: "short.mp4" })]);

    await purge({ largerThan: 1000 });
    expect(handbackMediaFile(settled, 0)).toBeUndefined();
    expect(handbackMediaFile(settled, 1)).toBeDefined();
    expect(handbackMediaFile(waiting, 0)).toBeDefined();
    const listed = await (await fetch(`${base}/api/handbacks`)).json();
    const shown = listed.handbacks.find((h: { id: string }) => h.id === settled.id);
    expect(shown.media[0].purgedAt).toMatch(/^\d{4}-/);
    expect(shown.media[1].purgedAt).toBeUndefined();
    expect((await fetch(`${base}/api/handbacks/${settled.id}/media/0`)).status).toBe(410);
  });

  it("makes a fresh revision when the same content is submitted after a purge", async () => {
    const target = file("big.mp4", 3000);
    const first = (await submitArtifact({ target })).entry;
    await purge({ largerThan: 1000 });
    const again = await submitArtifact({ target });
    expect(again.deduped).toBe(false);
    expect(again.entry.rev).toBe(first.rev + 1);
    expect((await fetch(`${base}/api/store/${again.entry.id}`)).status).toBe(200);
  });

  it("reads sizes and ages the way people type them", () => {
    expect(parseSize("20MB")).toBe(20 * 1024 ** 2);
    expect(parseSize("500k")).toBe(500 * 1024);
    expect(parseSize("1.5GiB")).toBe(1.5 * 1024 ** 3);
    expect(parseAge("30d")).toBe(30 * DAY);
    expect(parseAge("2w")).toBe(14 * DAY);
    expect(() => parseSize("big")).toThrow(/isn't a size/);
    expect(() => parseAge("30")).toThrow(/isn't an age/);
  });
});
