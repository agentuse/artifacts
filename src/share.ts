import fs from "node:fs";
import path from "node:path";
import { createHash, randomUUID } from "node:crypto";
import type { IncomingMessage } from "node:http";
import { CliError } from "./errors.js";
import { feedEntryRevisions, latestPerSlug, readFeedEntries, type ArtifactRef, type FeedEntry } from "./feed.js";
import { deleteHandback, findHandback, readHandbacks } from "./handbacks.js";
import { rootDir } from "./paths.js";
import { readPurges } from "./purge.js";
import { forgetPushed } from "./push.js";
import { bundleDir, deleteArtifact, forgetProjectArtifacts, isCardReport, MAX_BUNDLE_FILES } from "./store.js";

export interface SharedArtifact { id: string; url: string }
interface ShareRecord extends SharedArtifact { rev: number; contentHash: string }
export interface SharingState { state: "share" | "shared" | "update"; url?: string }
function scopeFor(entry: FeedEntry, origin: string, key: string) {
  return digest(JSON.stringify([rootDir(), entry.projectId, entry.slug, origin, digest(key)]));
}
function readRecord(entry: FeedEntry, origin: string, key: string): ShareRecord | undefined {
  const dir = path.join(rootDir(), "share-cache");
  function read(name: string) {
    try {
      const value = JSON.parse(fs.readFileSync(path.join(dir, `${name}.json`), "utf8"));
      return /^shr_[a-f0-9]{32}$/.test(value.id) && validShareUrl(value.url) && !fs.existsSync(path.join(dir, `revoked-${value.id}`)) ? value : undefined;
    } catch { return undefined; }
  }
  const current = read(scopeFor(entry, origin, key));
  if (current && Number.isInteger(current.rev)) return current;
  // Adopt the newest link created by the previous per-revision cache format.
  const revisions = readFeedEntries().filter(e => e.projectId === entry.projectId && e.slug === entry.slug).sort((a,b) => b.rev-a.rev);
  for (const revision of revisions) {
    const old = read(digest(JSON.stringify([rootDir(), revision.id, revision.contentHash, origin, digest(key)])));
    if (old) return { ...old, rev: revision.rev, contentHash: revision.contentHash };
  }
}
export function sharingState(entry: FeedEntry): SharingState {
  if (!isSharingConfigured()) return { state: "share" };
  const { origin, key } = config();
  const cached = readRecord(entry, origin, key);
  return cached ? { state: entry.rev > cached.rev ? "update" : "shared", url: cached.url } : { state: "share" };
}
export class ShareError extends Error {
  constructor(public status: number, message: string) { super(message); }
}
const pending = new Map<string, { entryId: string; request: Promise<SharedArtifact> }>();
const digest = (value: string | Buffer) => createHash("sha256").update(value).digest("hex");

// A Tailscale name (tailscale serve / a Tailscale Service). Only Tailscale can
// point a ts.net name at this machine, so it is not a DNS-rebinding vector.
const TAILNET_HOST = /^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+ts\.net$/i;

/** A cross-origin form must never be able to publish a private local artifact. */
export function allowShareRequest(req: Pick<IncomingMessage, "headers">): boolean {
  if (req.headers["x-artifacts-share"] !== "1" ||
      !/^application\/json(?:;|$)/i.test(req.headers["content-type"] ?? "")) return false;
  const host = req.headers.host ?? "";
  const origin = req.headers.origin;
  if (/^(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$/.test(host)) {
    if (!origin) return true; // Non-browser clients still need the explicit header.
    try {
      const url = new URL(origin);
      return ["http:", "https:"].includes(url.protocol) && ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
    } catch { return false; }
  }
  // Through Tailscale the viewer must be the same https origin as the host it
  // was served from. Browsers omit Origin on same-origin GETs (the share list),
  // so fall back to Sec-Fetch-Site, which page scripts cannot set.
  if (!TAILNET_HOST.test(host)) return false;
  return origin ? origin === `https://${host.toLowerCase()}` : req.headers["sec-fetch-site"] === "same-origin";
}

function config() {
  const raw = process.env.ARTIFACTS_CLOUD_URL?.trim();
  const key = process.env.ARTIFACTS_CLOUD_API_KEY?.trim();
  if (!raw || !key) throw new ShareError(503, "Sharing is not configured. Set ARTIFACTS_CLOUD_URL and ARTIFACTS_CLOUD_API_KEY on the local server.");
  let url: URL;
  try { url = new URL(raw); } catch { throw new ShareError(503, "ARTIFACTS_CLOUD_URL must be a valid server origin."); }
  if (url.username || url.password || url.search || url.hash || url.pathname !== "/" ||
      (url.protocol !== "https:" && !(url.protocol === "http:" && ["localhost", "127.0.0.1"].includes(url.hostname)))) {
    throw new ShareError(503, "ARTIFACTS_CLOUD_URL must be HTTPS, or a local development server.");
  }
  return { origin: url.origin, key };
}

/** Reports configuration availability without exposing any credentials. */
export function isSharingConfigured(): boolean {
  try { config(); return true; } catch { return false; }
}

/** `existingOnly` pushes to an already-shared link and never creates a new one. */
export async function shareArtifact(entry: FeedEntry, opts: { existingOnly?: boolean } = {}): Promise<SharedArtifact> {
  // The cloud page only knows how to draw one entry file; a canvas would publish as its bare JSON.
  if (entry.type === "canvas") throw new ShareError(400, "A canvas can't be shared to the cloud yet.");
  const { origin, key } = config();
  const scope = scopeFor(entry, origin, key);
  const existing = pending.get(scope);
  if (existing) {
    if (existing.entryId === entry.id) return existing.request;
    await existing.request; return shareArtifact(entry, opts);
  }
  const request = upload(entry, origin, key, scope, opts.existingOnly ?? false).finally(() => pending.delete(scope));
  pending.set(scope, { entryId: entry.id, request });
  return request;
}

/**
 * A share link names the artifact, not one revision of it: push every newer
 * revision of an already-shared artifact to its existing URL. Never creates a
 * new share. Returns how many were pushed and which failed (left in "update").
 */
export async function syncSharedArtifacts(): Promise<{ updated: number; failed: Array<{ entry: FeedEntry; error: unknown }> }> {
  const result = { updated: 0, failed: [] as Array<{ entry: FeedEntry; error: unknown }> };
  if (!isSharingConfigured()) return result;
  for (const entry of latestPerSlug(readFeedEntries())) {
    if (sharingState(entry).state !== "update" || readPurges().entries.has(entry.id)) continue;
    try { await shareArtifact(entry, { existingOnly: true }); result.updated++; }
    catch (error) {
      // Revoked in the cloud: the card is back to "share", which is not a failure.
      if (!(error instanceof ShareError && error.status === 410)) result.failed.push({ entry, error });
    }
  }
  return result;
}

async function cloudFetch(url: string, key: string, init: RequestInit = {}): Promise<Response> {
  try {
    return await fetch(url, { ...init, headers: { ...init.headers, authorization: `Bearer ${key}` },
      redirect: "error", signal: AbortSignal.timeout(120_000) });
  } catch { throw new ShareError(502, "Could not reach the sharing service. Please retry."); }
}

function failure(status: number): ShareError {
  const messages: Record<number, string> = {
    401: "The sharing API key was rejected. Check the local server configuration.",
    409: "This artifact is already being shared. Please retry shortly.",
    413: "The artifact is too large to share. Bundles allow 25 MiB; HTML and Markdown files allow 2 MiB each.",
    429: "Too many sharing requests. Please retry shortly.",
  };
  return new ShareError(502, messages[status] ?? "The sharing service could not accept this artifact. Please retry.");
}

async function upload(entry: FeedEntry, origin: string, key: string, scope: string, existingOnly: boolean): Promise<SharedArtifact> {
  const cacheDir = path.join(rootDir(), "share-cache");
  const cachePath = path.join(cacheDir, `${scope}.json`);
  let cached = readRecord(entry, origin, key);
  if (cached && /^shr_[a-f0-9]{32}$/.test(cached.id) && validShareUrl(cached.url)) {
    const status = await cloudFetch(`${origin}/v1/shares/${cached.id}`, key);
    if (status.ok) {
      const value = await status.json() as { status: string };
      if (value.status === "active") {
        if (entry.rev <= cached.rev) return { id: cached.id, url: cached.url };
      } else cached = undefined;
    } else if (status.status !== 404) throw failure(status.status);
    else cached = undefined;
  }
  if (!cached && existingOnly) {
    const stale = readRecord(entry, origin, key);
    if (stale) markRevoked(stale.id);
    throw new ShareError(410, "The shared link was removed in the cloud.");
  }

  const { files, manifest } = prepareBundle(entry);
  const manifestJson = JSON.stringify({ ...manifest, artifact: { projectId: entry.projectId, slug: entry.slug, revision: entry.rev } });
  const body = new FormData();
  body.append("manifest", manifestJson);
  files.forEach((f, i) => body.append(`file${i}`, new Blob([new Uint8Array(f.bytes)]), f.path));
  const response = await cloudFetch(`${origin}/v1/shares${cached ? `/${cached.id}` : ""}`, key, { method: cached ? "PUT" : "POST", body,
    headers: { "idempotency-key": digest(JSON.stringify([entry.id, manifestJson])) } });
  if (!response.ok) throw failure(response.status);
  let result: SharedArtifact;
  try { result = await response.json() as SharedArtifact; }
  catch { throw new ShareError(502, "The sharing service returned an invalid response."); }
  if (!/^shr_[a-f0-9]{32}$/.test(result.id) || !validShareUrl(result.url)) throw new ShareError(502, "The sharing service returned an invalid link.");
  const shared = { id: result.id, url: result.url };
  fs.mkdirSync(cacheDir, { recursive: true, mode: 0o700 });
  const temp = `${cachePath}.${randomUUID()}.tmp`;
  fs.writeFileSync(temp, JSON.stringify({ ...shared, rev: entry.rev, contentHash: entry.contentHash }), { mode: 0o600 });
  fs.renameSync(temp, cachePath);
  return shared;
}

/** The cloud's own limit, and prepareBundle holds every file in memory, so it stays well under the local cap. */
const MAX_SHARE_BYTES = 25 * 1024 * 1024;

function prepareBundle(entry: FeedEntry) {
  const root = bundleDir(entry);
  const files: Array<{ path: string; bytes: Buffer }> = [];
  let size = 0;
  function walk(dir: string, prefix = "") {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      if (ent.isSymbolicLink()) throw new ShareError(400, "The stored bundle contains a symbolic link.");
      const abs = path.join(dir, ent.name);
      const rel = prefix ? `${prefix}/${ent.name}` : ent.name;
      if (ent.isDirectory()) { walk(abs, rel); continue; }
      if (!ent.isFile()) throw new ShareError(400, "The stored bundle contains an unsupported filesystem entry.");
      // Check before reading so externally modified stores cannot exhaust memory.
      size += fs.statSync(abs).size;
      if (size > MAX_SHARE_BYTES || files.length >= MAX_BUNDLE_FILES) throw new ShareError(413, "The artifact exceeds the 25 MiB or 200-file sharing limit.");
      files.push({ path: rel, bytes: fs.readFileSync(abs) });
    }
  }
  try { walk(root); } catch (error) {
    if (error instanceof ShareError) throw error;
    throw new ShareError(404, "The stored artifact is no longer available.");
  }
  files.sort((a, b) => a.path.localeCompare(b.path));
  const manifest = { version: 1, title: entry.title, entry: entry.entry,
    files: files.map((f, i) => ({ part: `file${i}`, path: f.path, size: f.bytes.length, sha256: digest(f.bytes) })) };
  return { files, manifest };
}

function validShareUrl(value: unknown): value is string {
  if (typeof value !== "string") return false;
  try {
    const url = new URL(value);
    return !url.username && !url.password && !url.search && !url.hash && /^\/s\/[A-Za-z0-9_-]{43}$/.test(url.pathname) &&
      (url.protocol === "https:" || (url.protocol === "http:" && ["localhost", "127.0.0.1"].includes(url.hostname)));
  } catch { return false; }
}


export interface ManagedShare extends SharedArtifact {
  title: string; status: string; files: number; size: number;
  artifact: { projectId: string; slug: string; revision: number } | null;
  publishedAt: string | null; createdAt: string; expiresAt: string | null; fingerprint: string;
}

function markRevoked(id: string) {
  const dir = path.join(rootDir(), "share-cache");
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(dir, `revoked-${id}`), "", { mode: 0o600 });
}

export async function listSharedArtifacts(cursor?: string): Promise<{ shares: ManagedShare[]; nextCursor: string | null }> {
  const { origin, key } = config();
  const query = new URLSearchParams({ limit: "20" });
  if (cursor) query.set("cursor", cursor);
  const response = await cloudFetch(`${origin}/v1/shares?${query}`, key);
  if (!response.ok) throw failure(response.status);
  const page = await response.json() as { shares: ManagedShare[]; nextCursor: string | null };
  if (!Array.isArray(page.shares) || page.shares.some(s => !/^shr_[a-f0-9]{32}$/.test(s.id) || !validShareUrl(s.url))) throw new ShareError(502, "Invalid share list from the cloud.");
  // Legacy metadata is filled only if the immutable local snapshot exactly
  // matches the cloud fingerprint, never just because the artifact names match.
  const entries = readFeedEntries();
  for (const share of page.shares) {
    if (share.status !== "active") { markRevoked(share.id); continue; }
    if (share.artifact) continue;
    const entry = entries.find(e => {
      const cached = readRecord(e, origin, key);
      return cached?.id === share.id && cached.rev === e.rev;
    });
    if (!entry) continue;
    try {
      const { manifest } = prepareBundle(entry);
      if (digest(JSON.stringify(manifest)) !== share.fingerprint) continue;
      const artifact = { projectId: entry.projectId, slug: entry.slug, revision: entry.rev };
      const patched = await cloudFetch(`${origin}/v1/shares/${share.id}`, key, {
        method: "PATCH", headers: { "content-type": "application/json" },
        body: JSON.stringify({ artifact, fingerprint: share.fingerprint }),
      });
      if (patched.ok) share.artifact = artifact;
    } catch { /* A pruned local snapshot must not prevent cloud management. */ }
  }
  return page;
}

export async function removeSharedArtifact(id: string): Promise<void> {
  if (!/^shr_[a-f0-9]{32}$/.test(id)) throw new ShareError(400, "Invalid share ID.");
  const { origin, key } = config();
  const response = await cloudFetch(`${origin}/v1/shares/${id}`, key, { method: "DELETE" });
  if (!response.ok && response.status !== 404) throw failure(response.status);
  markRevoked(id);
}

/**
 * Without the key we can't tell which link is this artifact's, or revoke it, so
 * a machine that has shared anything refuses rather than leave a public link
 * serving something the user deleted.
 */
async function revokeArtifactShare(entry: FeedEntry): Promise<boolean> {
  if (!isSharingConfigured()) {
    const records = (() => {
      try { return fs.readdirSync(path.join(rootDir(), "share-cache")); } catch { return []; }
    })();
    if (records.some((name) => name.endsWith(".json"))) {
      throw new ShareError(503, "Can't check for a shared link to revoke without the cloud key. Start the viewer (artifacts serve), which holds it, and retry.");
    }
    return false;
  }
  const { origin, key } = config();
  // A first upload still running would create its link after this check.
  await pending.get(scopeFor(entry, origin, key))?.request.catch(() => undefined);
  const record = readRecord(entry, origin, key);
  if (!record) return false;
  await removeSharedArtifact(record.id);
  return true;
}

/** The link goes first: if revoking fails, nothing is deleted and the user can retry. */
export async function deleteArtifactAndShare(artifact: ArtifactRef) {
  const newest = feedEntryRevisions(readFeedEntries(), artifact.projectId, artifact.slug)[0];
  if (!newest) throw new CliError("INVALID_INPUT", `no artifact "${artifact.slug}" in project ${artifact.projectId}`);
  const shareRevoked = await revokeArtifactShare(newest);
  return { ...await deleteArtifact(artifact), shareRevoked };
}

/**
 * Deletes a handback for good, with the report attached to it: the report
 * first, like any artifact delete (its share revoked before anything goes, so
 * a failed revoke deletes nothing), unless another handback still shows the
 * same report or it was published in its own right. Then every Inbox line and file of the handback, and its push
 * record. What the agent itself kept (its transcript) is out of reach here.
 */
export async function deleteHandbackAndReport(handbackId: string) {
  const handback = findHandback(handbackId);
  if (!handback) throw new CliError("INVALID_INPUT", "That handback doesn't exist.");
  const entries = readFeedEntries();
  const reportOf = (entryId: string | undefined) => (entryId ? entries.find((e) => e.id === entryId) : undefined);
  const report = reportOf(handback.visual?.entryId);
  const reportInUse = !!report && readHandbacks().some((other) => {
    const theirs = other.id !== handbackId ? reportOf(other.visual?.entryId) : undefined;
    return theirs?.projectId === report.projectId && theirs.slug === report.slug;
  });
  const newestReport = report && feedEntryRevisions(entries, report.projectId, report.slug)[0];
  const published = !!newestReport && !isCardReport(newestReport);
  const reportDeleted = report && !reportInUse && !published ? await deleteArtifactAndShare(report) : undefined;
  await deleteHandback(handbackId);
  forgetPushed(handbackId);
  return { deleted: handbackId, report: reportDeleted ? "deleted" : report ? "kept" : "none" };
}

/** Links go first here too. A failed revoke deletes nothing; the links already revoked stay revoked, and a retry finishes the rest. */
export async function forgetProjectAndShares(projectId: string) {
  const artifacts = latestPerSlug(readFeedEntries()).filter((entry) => entry.projectId === projectId);
  let sharesRevoked = 0;
  for (const entry of artifacts) if (await revokeArtifactShare(entry)) sharesRevoked++;
  return { droppedArtifacts: await forgetProjectArtifacts(projectId), sharesRevoked };
}
