import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { dropComments, readComments } from "../src/comments.js";
import { appendFeedEntry, type FeedEntry } from "../src/feed.js";
import { takeReplies } from "../src/handbacks.js";
import { handbacksPath, sketchesDir } from "../src/paths.js";
import { handle } from "../src/server.js";
import { sketchFile } from "../src/sketches.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const entry: FeedEntry = {
  id: "art_1", projectId: "proj_a", projectName: "a", slug: "report", rev: 1, title: "T", tags: [],
  type: "html", entry: "index.html", files: 1, size: 1, contentHash: "h", sourcePath: "/index.html",
  submittedAt: new Date().toISOString(),
};
const handback = {
  type: "handback", id: "hb_0123456789abcdef", projectId: "proj_a", projectName: "a",
  createdAt: new Date().toISOString(), status: "decide", title: "Pick one", summary: "Two ways",
  did: [], links: [],
  asks: [{ kind: "text", id: "q", question: "What's wrong with it?" }],
};
const allowed = { "content-type": "application/json", "x-artifacts-share": "1" };
const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.from("rest of the image")]);
const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from("rest")]);

describe("sketches", () => {
  let server: http.Server;
  let base: string;
  let root: string;
  let dist: string;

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
    appendFeedEntry(entry);
    fs.writeFileSync(handbacksPath(), JSON.stringify(handback) + "\n");
  });
  afterEach(() => rmStorageRoot(root));

  const post = (url: string, body: unknown) => fetch(base + url, { method: "POST", headers: allowed, body: JSON.stringify(body) });

  it("saves a drawing as a comment on its own and serves it back", async () => {
    const created = await post("/api/entry/art_1/comments", { body: "", sketch: png.toString("base64") });
    expect(created.status).toBe(200);
    const comment = await created.json();
    expect(comment.sketch).toMatch(/^sk_[a-f0-9]{16}\.png$/);
    expect(fs.readFileSync(sketchFile(comment.sketch)!)).toEqual(png);
    expect(readComments()[0]!.sketch).toBe(comment.sketch);

    const served = await fetch(`${base}/api/sketches/${comment.sketch}`);
    expect(served.status).toBe(200);
    expect(served.headers.get("content-type")).toBe("image/png");
    expect(Buffer.from(await served.arrayBuffer())).toEqual(png);
  });

  it("refuses anything that isn't a PNG or JPEG and writes nothing", async () => {
    for (const sketch of [Buffer.from("<svg onload=alert(1)>").toString("base64"), "not base64!", 5]) {
      expect((await post("/api/entry/art_1/comments", { body: "look", sketch })).status).toBe(400);
    }
    expect(readComments()).toEqual([]);
    expect(fs.existsSync(sketchesDir())).toBe(false);
  });

  it("only serves names it could have written", async () => {
    for (const name of ["..%2Ffeed.jsonl", "sk_0123456789abcdef.svg", "sk_0123456789abcdef.png"]) {
      expect((await fetch(`${base}/api/sketches/${name}`)).status).toBe(404);
    }
  });

  it("hands the agent the image path with a reply", async () => {
    const res = await post(`/api/handbacks/${handback.id}/replies`, { answers: [{ askId: "q", sketch: jpeg.toString("base64") }] });
    expect(res.status).toBe(200);
    const [reply] = takeReplies({ handbackId: handback.id });
    expect(reply!.sketch).toMatch(/\.jpg$/);
    expect(fs.readFileSync(reply!.sketchFile!)).toEqual(jpeg);
  });

  it("deletes a comment's drawing with the comment", async () => {
    const comment = await (await post("/api/entry/art_1/comments", { body: "x", sketch: png.toString("base64") })).json();
    dropComments("proj_a", "report");
    expect(sketchFile(comment.sketch)).toBeUndefined();
  });
});
