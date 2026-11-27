import fs from "node:fs";
import { CliError } from "./errors.js";
import { appendJsonLine, readFeedEntries } from "./feed.js";
import { handbackMediaFile, readHandbacks, type Handback } from "./handbacks.js";
import { withLock } from "./lock.js";
import { purgesPath } from "./paths.js";
import { isPinned } from "./pins.js";
import { bundleDir, removeBundle } from "./store.js";

/**
 * Purging frees disk without forgetting: it deletes the stored files of an
 * artifact revision or of one handback screenshot or video, and keeps the feed
 * line and the handback, so both clients can say "deleted to free space"
 * instead of showing a broken page. A separate log, because a feed entry and a
 * handback are snapshots; a purge is a later fact about them.
 */
type PurgeLine =
  | { kind: "entry"; id: string; bytes: number; at: string }
  | { kind: "media"; handbackId: string; index: number; bytes: number; at: string };

export interface Purges {
  entries: Map<string, string>;
  /** handbackId -> media index -> purgedAt. */
  media: Map<string, Map<number, string>>;
}

export function purgesStamp(): string {
  const file = purgesPath();
  try {
    const stat = fs.statSync(file);
    return `${file}:${stat.mtimeMs}:${stat.size}`;
  } catch {
    return `${file}:empty`;
  }
}

function parseLine(raw: string): PurgeLine | undefined {
  if (!raw.trim()) return undefined;
  try {
    const line = JSON.parse(raw) as PurgeLine;
    if (line.kind === "entry" && typeof line.id === "string") return line;
    if (line.kind === "media" && typeof line.handbackId === "string" && Number.isInteger(line.index)) return line;
  } catch {
    /* A hand-edited log should degrade, not brick the viewer. */
  }
  return undefined;
}

let cache: { stamp: string; purges: Purges } | undefined;

export function readPurges(): Purges {
  const stamp = purgesStamp();
  if (cache?.stamp === stamp) return cache.purges;
  const purges: Purges = { entries: new Map(), media: new Map() };
  let raw = "";
  try {
    raw = fs.readFileSync(purgesPath(), "utf8");
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== "ENOENT") throw new CliError("IO_ERROR", `cannot read purges: ${(e as Error).message}`);
  }
  for (const line of raw.split("\n").map(parseLine)) {
    if (!line) continue;
    if (line.kind === "entry") purges.entries.set(line.id, line.at);
    else {
      const media = purges.media.get(line.handbackId) ?? new Map<number, string>();
      media.set(line.index, line.at);
      purges.media.set(line.handbackId, media);
    }
  }
  cache = { stamp, purges };
  return purges;
}

export interface PurgeFilter {
  /** Only items bigger than this many bytes. */
  largerThan?: number;
  /** Only items submitted or posted more than this many milliseconds ago. */
  olderThanMs?: number;
}

export type PurgeItem =
  | { kind: "artifact"; id: string; slug: string; rev: number; title: string; bytes: number; createdAt: string }
  | { kind: "media"; handbackId: string; index: number; name: string; title: string; bytes: number; createdAt: string };

const WAITING_STATUSES = new Set(["decide", "test", "access", "failed"]);

/** Still in Needs you: its screenshots are how the user answers, so they stay. */
function waitingOnUser(h: Handback): boolean {
  return h.state === "open" && WAITING_STATUSES.has(h.status);
}

/**
 * What a purge with this filter would delete, largest first. Skipped: pinned
 * artifacts (a dashboard is pinned to stay), a handback still waiting for an
 * answer, and the report attached to one.
 */
export function findPurgeItems(filter: PurgeFilter, now = Date.now()): PurgeItem[] {
  if (filter.largerThan === undefined && filter.olderThanMs === undefined) {
    throw new CliError("INVALID_INPUT", "purge needs --larger-than, --older-than, or both, so it never deletes everything by accident");
  }
  const matches = (bytes: number, createdAt: string) =>
    (filter.largerThan === undefined || bytes > filter.largerThan) &&
    (filter.olderThanMs === undefined || now - Date.parse(createdAt) > filter.olderThanMs);
  const purges = readPurges();
  const handbacks = readHandbacks();
  const waiting = handbacks.filter(waitingOnUser);
  const waitingReports = new Set(waiting.flatMap((h) => (h.visual ? [h.visual.entryId] : [])));
  const items: PurgeItem[] = [];

  for (const entry of readFeedEntries()) {
    if (purges.entries.has(entry.id) || waitingReports.has(entry.id)) continue;
    if (!matches(entry.size, entry.submittedAt) || isPinned(entry) || !fs.existsSync(bundleDir(entry))) continue;
    items.push({ kind: "artifact", id: entry.id, slug: entry.slug, rev: entry.rev, title: entry.title, bytes: entry.size, createdAt: entry.submittedAt });
  }
  for (const h of handbacks) {
    if (waitingOnUser(h)) continue;
    (h.media ?? []).forEach((m, index) => {
      if (purges.media.get(h.id)?.has(index) || !matches(m.bytes, h.createdAt) || !handbackMediaFile(h, index)) return;
      items.push({ kind: "media", handbackId: h.id, index, name: m.name, title: h.title, bytes: m.bytes, createdAt: h.createdAt });
    });
  }
  return items.sort((a, b) => b.bytes - a.bytes);
}

export async function purge(filter: PurgeFilter & { dryRun?: boolean }): Promise<{ dryRun: boolean; items: PurgeItem[]; freedBytes: number }> {
  const dryRun = !!filter.dryRun;
  const run = () => {
    const items = findPurgeItems(filter);
    if (!dryRun) {
      const entries = new Map(readFeedEntries().map((e) => [e.id, e]));
      const handbacks = new Map(readHandbacks().map((h) => [h.id, h]));
      for (const item of items) {
        const at = new Date().toISOString();
        // The log line goes first: a crash then leaves files marked deleted,
        // never a missing file shown as if it were there.
        if (item.kind === "artifact") {
          appendJsonLine(purgesPath(), { kind: "entry", id: item.id, bytes: item.bytes, at }, "purge line too large");
          const entry = entries.get(item.id);
          if (entry) removeBundle(entry);
        } else {
          appendJsonLine(purgesPath(), { kind: "media", handbackId: item.handbackId, index: item.index, bytes: item.bytes, at }, "purge line too large");
          const handback = handbacks.get(item.handbackId);
          const file = handback ? handbackMediaFile(handback, item.index) : undefined;
          if (file) fs.rmSync(file, { force: true });
        }
      }
    }
    return { dryRun, items, freedBytes: items.reduce((sum, i) => sum + i.bytes, 0) };
  };
  return dryRun ? run() : withLock(async () => run());
}

const SIZE_UNITS: Record<string, number> = { b: 1, k: 1024, m: 1024 ** 2, g: 1024 ** 3 };
const AGE_UNITS: Record<string, number> = { h: 3_600_000, d: 86_400_000, w: 604_800_000 };

/** "20MB", "500k", "1.5g": binary units, like the sizes the CLI prints. */
export function parseSize(raw: string): number {
  const m = /^(\d+(?:\.\d+)?)\s*([bkmg])?(?:i?b)?$/i.exec(raw.trim());
  if (!m) throw new CliError("INVALID_INPUT", `--larger-than: "${raw}" isn't a size; try 20MB, 500KB or 1GB`);
  return Math.round(Number(m[1]) * SIZE_UNITS[(m[2] ?? "b").toLowerCase()]!);
}

/** "12h", "30d", "2w". */
export function parseAge(raw: string): number {
  const m = /^(\d+)\s*([hdw])$/i.exec(raw.trim());
  if (!m) throw new CliError("INVALID_INPUT", `--older-than: "${raw}" isn't an age; try 12h, 30d or 2w`);
  return Number(m[1]) * AGE_UNITS[m[2]!.toLowerCase()]!;
}
