import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import type { AddressInfo } from "node:net";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { handle, parseRange } from "../src/server";
import { META_CSP } from "../src/sanitize";
import { submitArtifact } from "../src/store";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers";

describe("parseRange", () => {
  it("no header serves the whole file", () => {
    expect(parseRange(undefined, 100)).toBeNull();
  });
  it("open-ended and closed ranges", () => {
    expect(parseRange("bytes=0-", 100)).toEqual({ start: 0, end: 99 });
    expect(parseRange("bytes=10-19", 100)).toEqual({ start: 10, end: 19 });
    expect(parseRange("bytes=90-500", 100)).toEqual({ start: 90, end: 99 });
  });
  it("suffix range", () => {
    expect(parseRange("bytes=-10", 100)).toEqual({ start: 90, end: 99 });
  });
  it("unsatisfiable", () => {
    expect(parseRange("bytes=100-", 100)).toBe("bad");
    expect(parseRange("bytes=20-10", 100)).toBe("bad");
  });
  it("multi-range falls back to the whole file", () => {
    expect(parseRange("bytes=0-1,5-6", 100)).toBeNull();
  });
});

describe("bundle media responses", () => {
  let server: http.Server;
  let base: string;
  let root: string;
  let project: string;

  beforeAll(async () => {
    root = tempStorageRoot();
    project = tempProjectDir();
    server = http.createServer((req, res) => void handle(req, res, { dist: project }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });
  afterAll(async () => {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("streams bundled video ranges and serves media/captions with inert headers", async () => {
    fs.writeFileSync(path.join(project, "index.html"), '<video src="clip.mp4" controls></video>');
    const assets: Array<[string, string, string]> = [
      ["clip.mp4", "video/mp4", "default-src 'none'; media-src 'self'"],
      ["voice.m4a", "audio/mp4", "default-src 'none'; media-src 'self'"],
      ["captions.vtt", "text/vtt; charset=utf-8", "default-src 'none'"],
    ];
    for (const [name] of assets) fs.writeFileSync(path.join(project, name), "0123456789");
    const { entry } = await submitArtifact({ target: project });
    const url = `${base}/api/store/${entry.id}/`;
    for (const [name, mime, csp] of assets) {
      const response = await fetch(url + name, { headers: { range: "bytes=0-1" } });
      expect(response.status).toBe(206);
      expect(response.headers.get("content-type")).toBe(mime);
      expect(response.headers.get("accept-ranges")).toBe("bytes");
      expect(response.headers.get("content-range")).toBe("bytes 0-1/10");
      expect(response.headers.get("content-length")).toBe("2");
      expect(response.headers.get("x-content-type-options")).toBe("nosniff");
      expect(response.headers.get("content-security-policy")).toBe(csp);
      expect(await response.text()).toBe("01");
    }
    const html = await fetch(url);
    const policy = html.headers.get("content-security-policy");
    expect(policy).toBe(META_CSP.replace("media-src 'self' https: data: blob:;", `media-src 'self' https: data: blob: ${url};`));
    expect(await html.text()).toContain(`content="${policy}"`);

    // Never reflect a forwarded host into the policy or grant other ports.
    const forwarded = await new Promise<http.IncomingMessage>((resolve, reject) => {
      http.get(url, { headers: { host: "viewer.example" } }, resolve).on("error", reject);
    });
    forwarded.resume();
    expect(forwarded.headers["content-security-policy"]).toBe(META_CSP);
  });

  // Opened directly, Chrome plays a video in its own media document, which
  // fetches the file under the response's CSP: "default-src 'none'" left an empty 0:00 player.
  it("lets a directly opened video load itself, and keeps images locked down", async () => {
    const dir = tempProjectDir();
    fs.writeFileSync(path.join(dir, "index.html"), "<img src=a.png>");
    fs.writeFileSync(path.join(dir, "a.png"), "png");
    fs.writeFileSync(path.join(dir, "b.webm"), "webm");
    const { entry } = await submitArtifact({ target: dir });
    const video = await fetch(`${base}/api/store/${entry.id}/b.webm`);
    expect(video.headers.get("content-security-policy")).toMatch(/(^|;\s*)media-src 'self'(;|$)/);
    const image = await fetch(`${base}/api/store/${entry.id}/a.png`);
    expect(image.headers.get("content-security-policy")).toBe("default-src 'none'");
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("answers HEAD on store and raw files with GET's headers and no body", async () => {
    const dir = tempProjectDir();
    const file = path.join(dir, "sample.mp4");
    fs.writeFileSync(file, "0123456789");
    const { entry } = await submitArtifact({ target: file });
    for (const url of [`${base}/api/store/${entry.id}/sample.mp4`, `${base}/api/raw/${entry.id}`]) {
      const get = await fetch(url);
      await get.arrayBuffer();
      const head = await fetch(url, { method: "HEAD" });
      expect(head.status).toBe(200);
      for (const name of ["content-type", "content-length", "accept-ranges", "content-security-policy", "content-disposition", "cache-control"]) {
        expect(head.headers.get(name), `${url} ${name}`).toBe(get.headers.get(name));
      }
      expect(await head.text()).toBe("");
      const ranged = await fetch(url, { method: "HEAD", headers: { range: "bytes=0-1" } });
      expect(ranged.status).toBe(206);
      expect(ranged.headers.get("content-range")).toBe("bytes 0-1/10");
    }
    fs.rmSync(dir, { recursive: true, force: true });
  });
});
