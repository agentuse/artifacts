import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { handbackMediaFile, postHandback } from "../src/handbacks.js";
import { handle } from "../src/server.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const done = { status: "done", title: "Screens rendered", summary: "Six App Store screens and a header video." };

describe("handback media", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => rmStorageRoot(root));

  function file(name: string, bytes: number): string {
    const p = path.join(project, name);
    fs.writeFileSync(p, Buffer.alloc(bytes, 7));
    return p;
  }

  it("copies screenshots and videos in order and records what they are", async () => {
    const h = await postHandback(done, { cwd: project, media: [file("screen-1.png", 10), file("Header.MOV", 20)] });
    expect(h.media).toEqual([
      { name: "screen-1.png", type: "image", bytes: 10 },
      { name: "Header.MOV", type: "video", bytes: 20 },
    ]);
    expect(fs.statSync(handbackMediaFile(h, 1)!).size).toBe(20);
    expect(handbackMediaFile(h, 2)).toBeUndefined();
  });

  it("rejects what a card can't show, and too many files, before writing anything", async () => {
    await expect(postHandback(done, { cwd: project, media: [file("notes.pdf", 5)] })).rejects.toThrow(/isn't an image or video/);
    const nine = Array.from({ length: 9 }, (_, i) => file(`s${i}.png`, 1));
    await expect(postHandback(done, { cwd: project, media: nine })).rejects.toThrow(/limit is 8/);
    await expect(postHandback(done, { cwd: project, media: [path.join(project, "missing.png")] })).rejects.toThrow(/can't read/);
    expect(fs.existsSync(path.join(root, "handbacks.jsonl"))).toBe(false);
  });

  it("serves media with byte ranges, so a video can seek", async () => {
    const h = await postHandback(done, { cwd: project, media: [file("demo.mp4", 1000)] });
    const server = http.createServer((req, res) => void handle(req, res, { dist: project }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    const full = await fetch(`${base}/api/handbacks/${h.id}/media/0`);
    expect(full.status).toBe(200);
    expect(full.headers.get("content-type")).toBe("video/mp4");
    const part = await fetch(`${base}/api/handbacks/${h.id}/media/0`, { headers: { range: "bytes=100-199" } });
    expect(part.status).toBe(206);
    expect((await part.arrayBuffer()).byteLength).toBe(100);
    expect((await fetch(`${base}/api/handbacks/${h.id}/media/1`)).status).toBe(404);
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });
});
