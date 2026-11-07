import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import type { AddressInfo } from "node:net";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { readFeedEntries } from "../src/feed.js";
import { rootDir } from "../src/paths.js";
import { handle } from "../src/server.js";
import { deleteArtifactAndShare, forgetProjectAndShares, shareArtifact } from "../src/share.js";
import { submitArtifact } from "../src/store.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const allowed = { "content-type": "application/json", "x-artifacts-share": "1" };

let root: string;
let project: string;
const submit = async () => {
  const file = path.join(project, "report.md");
  fs.writeFileSync(file, "# Report\n");
  return (await submitArtifact({ target: file })).entry;
};
beforeEach(() => {
  root = tempStorageRoot();
  project = tempProjectDir();
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  rmStorageRoot(root);
  fs.rmSync(project, { recursive: true, force: true });
});

describe("DELETE /api/entry/:id", () => {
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
  const del = (id: string, headers: Record<string, string> = allowed) =>
    fetch(`${base}/api/entry/${id}`, { method: "DELETE", headers });

  it("deletes the artifact and reports it", async () => {
    const entry = await submit();
    const res = await del(entry.id);
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ removed: [{ slug: "report", rev: 1 }], shareRevoked: false });
    expect(readFeedEntries()).toEqual([]);
    expect((await del(entry.id)).status).toBe(404);
  });

  it("refuses a cross-site page or a request without the viewer's header", async () => {
    const entry = await submit();
    expect((await del(entry.id, { ...allowed, origin: "https://evil.example" })).status).toBe(403);
    expect((await del(entry.id, { "content-type": "application/json" })).status).toBe(403);
    expect(readFeedEntries()).toHaveLength(1);
  });
});

describe("deleteArtifactAndShare", () => {
  const url = `https://share.example.com/s/${"a".repeat(43)}`;
  const id = `shr_${"b".repeat(32)}`;
  const share = async () => {
    vi.stubEnv("ARTIFACTS_CLOUD_URL", "https://cloud.example.com");
    vi.stubEnv("ARTIFACTS_CLOUD_API_KEY", "key");
    vi.stubGlobal("fetch", vi.fn(async () => Response.json({ id, url })));
    const entry = await submit();
    await shareArtifact(entry);
    return entry;
  };

  it("revokes the cloud share before deleting", async () => {
    const entry = await share();
    const cloud = vi.fn(async () => new Response(null, { status: 204 }));
    vi.stubGlobal("fetch", cloud);
    const out = await deleteArtifactAndShare(entry);
    expect(out.shareRevoked).toBe(true);
    const [target, init] = cloud.mock.calls[0] as unknown as [string, RequestInit];
    expect(target).toBe(`https://cloud.example.com/v1/shares/${id}`);
    expect(init.method).toBe("DELETE");
    expect(readFeedEntries()).toEqual([]);
  });

  it("deletes nothing when the revoke fails, so a public link can't outlive the artifact", async () => {
    const entry = await share();
    vi.stubGlobal("fetch", vi.fn(async () => new Response("no", { status: 500 })));
    await expect(deleteArtifactAndShare(entry)).rejects.toThrow();
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("refuses without the cloud key once this machine has shared anything", async () => {
    const entry = await share();
    vi.stubEnv("ARTIFACTS_CLOUD_API_KEY", "");
    await expect(deleteArtifactAndShare(entry)).rejects.toThrow(/cloud key/);
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("needs no key on a machine that has never shared", async () => {
    vi.stubEnv("ARTIFACTS_CLOUD_API_KEY", "");
    const entry = await submit();
    expect(fs.existsSync(path.join(rootDir(), "share-cache"))).toBe(false);
    expect((await deleteArtifactAndShare(entry)).shareRevoked).toBe(false);
  });
});

describe("forgetting a project", () => {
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

  const url = `https://share.example.com/s/${"a".repeat(43)}`;
  const id = `shr_${"b".repeat(32)}`;
  const share = async () => {
    vi.stubEnv("ARTIFACTS_CLOUD_URL", "https://cloud.example.com");
    vi.stubEnv("ARTIFACTS_CLOUD_API_KEY", "key");
    vi.stubGlobal("fetch", vi.fn(async () => Response.json({ id, url })));
    const entry = await submit();
    await shareArtifact(entry);
    return entry;
  };

  it("revokes the project's shares, then deletes it", async () => {
    const entry = await share();
    const cloud = vi.fn(async () => new Response(null, { status: 204 }));
    vi.stubGlobal("fetch", cloud);
    expect(await forgetProjectAndShares(entry.projectId)).toEqual({ droppedArtifacts: 1, sharesRevoked: 1 });
    const [target, init] = cloud.mock.calls[0] as unknown as [string, RequestInit];
    expect(target).toBe(`https://cloud.example.com/v1/shares/${id}`);
    expect(init.method).toBe("DELETE");
    expect(readFeedEntries()).toEqual([]);
  });

  it("deletes nothing when a revoke fails", async () => {
    const entry = await share();
    vi.stubGlobal("fetch", vi.fn(async () => new Response("no", { status: 500 })));
    await expect(forgetProjectAndShares(entry.projectId)).rejects.toThrow();
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("refuses without the cloud key once this machine has shared anything", async () => {
    const entry = await share();
    vi.stubEnv("ARTIFACTS_CLOUD_API_KEY", "");
    await expect(forgetProjectAndShares(entry.projectId)).rejects.toThrow(/cloud key/);
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("is gated, and reports an unknown project", async () => {
    const entry = await submit();
    const del = (projectId: string, headers: Record<string, string> = allowed) =>
      fetch(`${base}/api/projects/${projectId}`, { method: "DELETE", headers });
    expect((await del(entry.projectId, { ...allowed, origin: "https://evil.example" })).status).toBe(403);
    expect(readFeedEntries()).toHaveLength(1);
    expect((await del("proj_none")).status).toBe(404);
    const res = await del(entry.projectId);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ droppedArtifacts: 1, sharesRevoked: 0 });
    expect(readFeedEntries()).toEqual([]);
  });
});
