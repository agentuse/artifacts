import fs from "node:fs";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { MAX_CARD_HTML_BYTES } from "./cardHtml.js";
import { parseHandbackBlocks, writeHandbackBlocks } from "./handbackBlocks.js";
import { CliError } from "./errors.js";
import { appendJsonLine } from "./feed.js";
import { captureOrigin, type AgentOrigin } from "./notify.js";
import { withLock } from "./lock.js";
import { handbackBlocksPath, handbackHtmlPath, handbackMediaDir, handbacksPath } from "./paths.js";
import { resolveProject } from "./project.js";
import { submitCardReport } from "./store.js";
import { decodeSketch, removeSketches, saveSketch, sketchFile, type DecodedSketch } from "./sketches.js";

/**
 * A handback is what an agent leaves when it hands the thread back: a fixed
 * header (status, title, summary, what it needs from you) that fits a phone
 * notification, plus an optional visual report submitted as an ordinary
 * artifact. The header has hard limits because a notification cuts off
 * whatever doesn't fit, and a cut-off ask is the problem this exists to fix.
 *
 * The log is append-only like the feed and comments: a reply, its delivery and
 * a superseded handback are later lines, folded on read.
 */
export const HANDBACK_STATUSES = ["decide", "test", "access", "failed", "fyi", "done"] as const;
export type HandbackStatus = (typeof HANDBACK_STATUSES)[number];
/** Statuses that are waiting on the user and so must say what they need. */
const NEEDS_YOU: ReadonlySet<HandbackStatus> = new Set(["decide", "test", "access"]);

export interface HandbackOption {
  id: string;
  label: string;
  detail?: string;
  /** Short reasons for and against, shown on the option's card. */
  pros?: string[];
  cons?: string[];
  /** A thumbnail: index into the handback's media. */
  media?: number;
  /** The agent's pick. At most one per ask. */
  recommended?: boolean;
}

export type HandbackAsk =
  | { kind: "choice"; id: string; question: string; options: HandbackOption[] }
  | { kind: "steps"; id: string; question: string; steps: string[]; options: HandbackOption[]; checklist?: "todo" }
  | { kind: "access"; id: string; question: string; need: string; options: HandbackOption[] }
  | { kind: "text"; id: string; question: string };

export interface HandbackLink {
  label: string;
  url: string;
}

export interface HandbackInput {
  status: HandbackStatus;
  title: string;
  summary: string;
  did: string[];
  asks: HandbackAsk[];
  links: HandbackLink[];
  /** Who wrote it, as the agent says: claude-code, codex, pi… */
  agent?: string;
  /**
   * The card's own visual: static HTML shown under the question, sanitized when
   * served. Stored in its own file, so a parsed handback carries it only on the
   * way in.
   */
  html?: string;
  /**
   * Components to draw (stats, a before/after slider…), checked against the
   * media once it is known. Stored in its own file like the HTML.
   */
  blocks?: unknown;
}

/** One test step as the user marked it. */
export type StepResult = "works" | "broken";

export interface HandbackReply {
  id: string;
  handbackId: string;
  askId: string;
  optionId?: string;
  text?: string;
  /** On a steps ask: each step as marked, in order. */
  steps?: StepResult[];
  /** What the user drew, as a file in the sketches folder. */
  sketch?: string;
  createdAt: string;
  /** The agent's pane accepted a pointer to this reply. */
  deliveredAt?: string;
  /** The agent fetched it. */
  readAt?: string;
}

/**
 * A screenshot or recording the agent attached: usually the actual output the
 * user wants to see (App Store screens, a demo video), so cards show these first.
 */
export interface HandbackMedia {
  /** The file name as given, for captions and downloads. */
  name: string;
  type: "image" | "video";
  bytes: number;
}

export interface Handback extends Omit<HandbackInput, "html" | "blocks"> {
  id: string;
  projectId: string;
  projectName: string;
  createdAt: string;
  /** The attached report, submitted as an ordinary artifact, when there is one. */
  /** `projectId` is missing on older handbacks, whose report is always in their own project. */
  visual?: { entryId: string; slug: string; projectId?: string };
  /** The card has HTML at handbackHtmlPath(id). */
  hasHtml?: boolean;
  /** The card has components at handbackBlocksPath(id). */
  hasBlocks?: boolean;
  /** Served from /api/handbacks/:id/media/:index, in this order. */
  media?: HandbackMedia[];
  origin?: AgentOrigin;
  supersededAt?: string;
  /** The user put it aside without answering (handled elsewhere, or nothing to say). */
  dismissedAt?: string;
  /** Set when the server put it aside, from what Herdr or Rex showed of the agent, not the user. */
  handledElsewhere?: HandledElsewhere;
  /** The user brought it back to Needs you; the server leaves it there from then on. */
  restoredAt?: string;
  replies: HandbackReply[];
  state: "open" | "answered" | "superseded" | "dismissed";
}

/**
 * Why a handback left Needs you without an Inbox answer: the agent's pane is
 * closed or runs another session (nobody left to answer), or the agent went
 * back to work after resting, which means it was answered in the terminal.
 */
export type HandledElsewhere = "agent_closed" | "agent_resumed";

type StoredHandback = Omit<Handback, "replies" | "state" | "supersededAt" | "dismissedAt" | "handledElsewhere" | "restoredAt">;

type HandbackLine =
  | ({ type: "handback" } & StoredHandback)
  | ({ type: "reply" } & Omit<HandbackReply, "deliveredAt" | "readAt">)
  | { type: "superseded"; id: string; at: string }
  | { type: "dismissed"; id: string; at: string; reason?: HandledElsewhere }
  | { type: "restored"; id: string; at: string }
  | { type: "delivered" | "read"; id: string; at: string };

const LIMITS = {
  title: 60,
  summary: 140,
  did: 5,
  didLine: 100,
  asks: 3,
  question: 200,
  options: 4,
  label: 24,
  detail: 80,
  steps: 8,
  step: 120,
  need: 200,
  links: 5,
  linkLabel: 40,
  reasons: 3,
  reason: 60,
  reply: 2000,
  agent: 32,
} as const;
const SAFE_ID = /^[a-z0-9][a-z0-9_-]{0,31}$/;
const DEFAULT_STEP_OPTIONS: HandbackOption[] = [
  { id: "passed", label: "Passed" },
  { id: "failed", label: "Failed" },
];
/** Same ids, so clients derive the answer from the marks either way. */
const DEFAULT_TODO_OPTIONS: HandbackOption[] = [
  { id: "passed", label: "All done" },
  { id: "failed", label: "Stuck" },
];
const DEFAULT_ACCESS_OPTIONS: HandbackOption[] = [{ id: "done", label: "It's set up" }];

/** Everything here can end up in an agent's terminal or on a lock screen. */
function stripControls(text: string): string {
  return text.replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "");
}

function bad(message: string): never {
  throw new CliError("INVALID_INPUT", `handback: ${message}`);
}

function text(value: unknown, field: string, max: number, opts: { optional?: boolean; multiline?: boolean } = {}): string | undefined {
  if (value === undefined || value === null || value === "") {
    if (opts.optional) return undefined;
    bad(`${field} is required`);
  }
  if (typeof value !== "string") bad(`${field} must be a string`);
  let clean = stripControls(value).trim();
  if (!opts.multiline) clean = clean.replace(/\s*\n\s*/g, " ");
  if (!clean) {
    if (opts.optional) return undefined;
    bad(`${field} is required`);
  }
  if ([...clean].length > max) bad(`${field} is ${[...clean].length} characters; the limit is ${max}. Shorten it, it has to fit a phone notification.`);
  return clean;
}

function list(value: unknown, field: string, max: number): unknown[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) bad(`${field} must be a list`);
  if (value.length > max) bad(`${field} has ${value.length} items; the limit is ${max}`);
  return value;
}

function record(value: unknown, field: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) bad(`${field} must be an object`);
  return value as Record<string, unknown>;
}

function parseOptions(raw: unknown, field: string, fallback?: HandbackOption[]): HandbackOption[] {
  if (raw === undefined && fallback) return fallback;
  const items = list(raw, field, LIMITS.options);
  if (items.length < (fallback ? 1 : 2)) bad(`${field} needs ${fallback ? "at least 1 option" : "2 to 4 options"}`);
  const seen = new Set<string>();
  const options = items.map((item, i) => {
    const o = record(item, `${field}[${i}]`);
    const id = o.id === undefined ? `o${i + 1}` : String(o.id);
    if (!SAFE_ID.test(id)) bad(`${field}[${i}].id must be lowercase letters, digits, - or _`);
    if (seen.has(id)) bad(`${field} repeats the id "${id}"`);
    seen.add(id);
    const detail = text(o.detail, `${field}[${i}].detail`, LIMITS.detail, { optional: true });
    const reasons = (key: "pros" | "cons") =>
      list(o[key], `${field}[${i}].${key}`, LIMITS.reasons).map((r, j) => text(r, `${field}[${i}].${key}[${j}]`, LIMITS.reason)!);
    const pros = reasons("pros");
    const cons = reasons("cons");
    if (o.media !== undefined && (typeof o.media !== "number" || !Number.isInteger(o.media) || o.media < 0)) {
      bad(`${field}[${i}].media must be a media index: 0 for the first --media file`);
    }
    return {
      id,
      label: text(o.label, `${field}[${i}].label`, LIMITS.label)!,
      ...(detail ? { detail } : {}),
      ...(pros.length ? { pros } : {}),
      ...(cons.length ? { cons } : {}),
      ...(typeof o.media === "number" ? { media: o.media } : {}),
      ...(o.recommended === true ? { recommended: true } : {}),
    };
  });
  if (options.filter((o) => o.recommended).length > 1) bad(`${field} marks more than one option as recommended`);
  return options;
}

function parseAsk(raw: unknown, i: number): HandbackAsk {
  const field = `asks[${i}]`;
  const a = record(raw, field);
  const id = a.id === undefined ? `q${i + 1}` : String(a.id);
  if (!SAFE_ID.test(id)) bad(`${field}.id must be lowercase letters, digits, - or _`);
  const question = text(a.question, `${field}.question`, LIMITS.question)!;
  switch (a.kind) {
    case "choice":
      return { kind: "choice", id, question, options: parseOptions(a.options, `${field}.options`) };
    case "steps": {
      const steps = list(a.steps, `${field}.steps`, LIMITS.steps).map((s, j) => text(s, `${field}.steps[${j}]`, LIMITS.step)!);
      if (!steps.length) bad(`${field}.steps needs at least one step`);
      if (a.checklist !== undefined && a.checklist !== "test" && a.checklist !== "todo") {
        bad(`${field}.checklist must be "test" (steps to try, marked Works or Broken) or "todo" (actions to do, marked Done or Stuck)`);
      }
      const todo = a.checklist === "todo";
      const options = parseOptions(a.options, `${field}.options`, todo ? DEFAULT_TODO_OPTIONS : DEFAULT_STEP_OPTIONS);
      return { kind: "steps", id, question, steps, options, ...(todo ? { checklist: "todo" as const } : {}) };
    }
    case "access":
      return {
        kind: "access",
        id,
        question,
        need: text(a.need, `${field}.need`, LIMITS.need)!,
        options: parseOptions(a.options, `${field}.options`, DEFAULT_ACCESS_OPTIONS),
      };
    case "text":
      return { kind: "text", id, question };
    default:
      bad(`${field}.kind must be one of choice, steps, access, text`);
  }
}

/** Check what an agent sent. Errors say exactly what to fix, since the agent reads them. */
export function parseHandbackInput(raw: unknown): HandbackInput {
  const h = record(raw, "the handback");
  if (!HANDBACK_STATUSES.includes(h.status as HandbackStatus)) {
    bad(`status must be one of ${HANDBACK_STATUSES.join(", ")}`);
  }
  const status = h.status as HandbackStatus;
  const asks = list(h.asks, "asks", LIMITS.asks).map(parseAsk);
  const ids = new Set<string>();
  for (const ask of asks) {
    if (ids.has(ask.id)) bad(`asks repeats the id "${ask.id}"`);
    ids.add(ask.id);
  }
  if (NEEDS_YOU.has(status) && !asks.length) bad(`a "${status}" handback must include at least one ask saying what you need`);
  const links = list(h.links, "links", LIMITS.links).map((item, i) => {
    const l = record(item, `links[${i}]`);
    const url = text(l.url, `links[${i}].url`, 2000)!;
    if (!/^https?:\/\//i.test(url)) bad(`links[${i}].url must start with http:// or https://`);
    return { label: text(l.label, `links[${i}].label`, LIMITS.linkLabel)!, url };
  });
  const agent = text(h.agent, "agent", LIMITS.agent, { optional: true });
  const html = parseHtml(h.html);
  return {
    status,
    title: text(h.title, "title", LIMITS.title)!,
    summary: text(h.summary, "summary", LIMITS.summary)!,
    did: list(h.did, "did", LIMITS.did).map((d, i) => text(d, `did[${i}]`, LIMITS.didLine)!),
    asks,
    links,
    ...(agent ? { agent } : {}),
    ...(html ? { html } : {}),
    ...(h.blocks !== undefined ? { blocks: h.blocks } : {}),
  };
}

function parseHtml(value: unknown): string | undefined {
  if (value === undefined || value === null || value === "") return undefined;
  if (typeof value !== "string") bad("html must be a string");
  const bytes = Buffer.byteLength(value);
  if (bytes > MAX_CARD_HTML_BYTES) {
    bad(`html is ${bytes} bytes; the limit is ${MAX_CARD_HTML_BYTES}. Keep the card to what the user needs to decide, and attach a report for the rest.`);
  }
  return value.trim() || undefined;
}

/** The card HTML as the agent sent it, or undefined. The server sanitizes it on the way out. */
export function readHandbackHtml(handback: Pick<Handback, "id" | "hasHtml">): string | undefined {
  if (!handback.hasHtml) return undefined;
  try {
    return fs.readFileSync(handbackHtmlPath(handback.id), "utf8");
  } catch {
    return undefined;
  }
}

function writeHandbackHtml(id: string, html: string): void {
  const file = handbackHtmlPath(id);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, html);
  fs.renameSync(tmp, file);
}

const MEDIA_TYPES: Record<string, { type: HandbackMedia["type"]; mime: string }> = {
  ".png": { type: "image", mime: "image/png" },
  ".jpg": { type: "image", mime: "image/jpeg" },
  ".jpeg": { type: "image", mime: "image/jpeg" },
  ".webp": { type: "image", mime: "image/webp" },
  ".gif": { type: "image", mime: "image/gif" },
  ".mp4": { type: "video", mime: "video/mp4" },
  ".m4v": { type: "video", mime: "video/mp4" },
  ".mov": { type: "video", mime: "video/quicktime" },
  ".webm": { type: "video", mime: "video/webm" },
};
export const MAX_MEDIA_FILES = 8;
const MAX_MEDIA_BYTES = 500 * 1024 * 1024;

/** What a stored media file is served as, from its extension. */
export function mediaMime(name: string): string | undefined {
  return MEDIA_TYPES[path.extname(name).toLowerCase()]?.mime;
}

/** Checked before anything is written, so a bad file fails the whole handback. */
function checkMedia(paths: string[]): { source: string; name: string; type: HandbackMedia["type"]; bytes: number }[] {
  if (paths.length > MAX_MEDIA_FILES) {
    throw new CliError("INVALID_INPUT", `handback: ${paths.length} media files; the limit is ${MAX_MEDIA_FILES}. Pick the ones that show the result.`);
  }
  let total = 0;
  return paths.map((source) => {
    const kind = MEDIA_TYPES[path.extname(source).toLowerCase()];
    if (!kind) throw new CliError("INVALID_INPUT", `handback: ${source} isn't an image or video the card can show (png, jpg, webp, gif, mp4, mov, webm).`);
    let stat: fs.Stats;
    try {
      stat = fs.statSync(source);
    } catch {
      throw new CliError("INVALID_INPUT", `handback: can't read ${source}.`);
    }
    if (!stat.isFile()) throw new CliError("INVALID_INPUT", `handback: ${source} isn't a file.`);
    total += stat.size;
    if (total > MAX_MEDIA_BYTES) throw new CliError("INVALID_INPUT", "handback: media files add up to more than 500MB; attach fewer or shorter ones.");
    return { source, name: path.basename(source), type: kind.type, bytes: stat.size };
  });
}

/** Copied into a temp folder and renamed into place, like an artifact bundle. */
function copyMedia(id: string, files: ReturnType<typeof checkMedia>): HandbackMedia[] {
  const dir = handbackMediaDir(id);
  const tmp = `${dir}.tmp.${process.pid}`;
  fs.mkdirSync(tmp, { recursive: true });
  files.forEach((f, i) => fs.copyFileSync(f.source, path.join(tmp, `${i}${path.extname(f.name).toLowerCase()}`)));
  fs.renameSync(tmp, dir);
  return files.map(({ name, type, bytes }) => ({ name, type, bytes }));
}

/** The stored file for one attached media item, or undefined. */
export function handbackMediaFile(handback: Pick<Handback, "id" | "media">, index: number): string | undefined {
  const item = handback.media?.[index];
  if (!item) return undefined;
  const file = path.join(handbackMediaDir(handback.id), `${index}${path.extname(item.name).toLowerCase()}`);
  return fs.existsSync(file) ? file : undefined;
}

export function handbacksStamp(): string {
  const file = handbacksPath();
  try {
    const stat = fs.statSync(file);
    return `${file}:${stat.mtimeMs}:${stat.size}`;
  } catch {
    return `${file}:empty`;
  }
}

function parseLine(raw: string): HandbackLine | undefined {
  if (!raw.trim()) return undefined;
  try {
    const line = JSON.parse(raw) as HandbackLine;
    switch (line.type) {
      case "handback":
        return typeof line.id === "string" && typeof line.title === "string" && Array.isArray(line.asks) ? line : undefined;
      case "reply":
        return typeof line.id === "string" && typeof line.handbackId === "string" && typeof line.askId === "string" ? line : undefined;
      case "superseded":
      case "dismissed":
      case "restored":
      case "delivered":
      case "read":
        return typeof line.id === "string" && typeof line.at === "string" ? line : undefined;
    }
  } catch {
    /* A hand-edited log should degrade, not brick the viewer. */
  }
  return undefined;
}

function readLines(): HandbackLine[] {
  let raw: string;
  try {
    raw = fs.readFileSync(handbacksPath(), "utf8");
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw new CliError("IO_ERROR", `cannot read handbacks: ${(e as Error).message}`);
  }
  return raw.split("\n").map(parseLine).filter((line): line is HandbackLine => !!line);
}

function stateOf(h: Omit<Handback, "state">): Handback["state"] {
  if (h.supersededAt) return "superseded";
  if (h.asks.length && h.asks.every((ask) => h.replies.some((r) => r.askId === ask.id))) return "answered";
  if (h.dismissedAt) return "dismissed";
  return "open";
}

/** Every handback with its replies and state, newest first. */
export function readHandbacks(): Handback[] {
  const byId = new Map<string, Omit<Handback, "state">>();
  const replies = new Map<string, HandbackReply>();
  for (const line of readLines()) {
    if (line.type === "handback") {
      const { type: _type, ...stored } = line;
      byId.set(line.id, { ...stored, replies: [] });
    } else if (line.type === "reply") {
      const handback = byId.get(line.handbackId);
      if (!handback) continue;
      const { type: _type, ...reply } = line;
      handback.replies.push(reply);
      replies.set(reply.id, reply);
    } else if (line.type === "superseded") {
      const handback = byId.get(line.id);
      if (handback) handback.supersededAt = line.at;
    } else if (line.type === "dismissed") {
      const handback = byId.get(line.id);
      if (handback) {
        handback.dismissedAt = line.at;
        handback.handledElsewhere = line.reason;
      }
    } else if (line.type === "restored") {
      const handback = byId.get(line.id);
      if (handback) {
        handback.dismissedAt = undefined;
        handback.handledElsewhere = undefined;
        handback.restoredAt = line.at;
      }
    } else {
      const reply = replies.get(line.id);
      if (reply) reply[line.type === "delivered" ? "deliveredAt" : "readAt"] = line.at;
    }
  }
  return [...byId.values()].map((h) => ({ ...h, state: stateOf(h) })).reverse();
}

export function findHandback(id: string): Handback | undefined {
  return readHandbacks().find((h) => h.id === id);
}

function append(line: HandbackLine): void {
  appendJsonLine(handbacksPath(), line, "That handback is too large. Shorten the asks or move detail into the visual report.");
}

export interface PostHandbackOptions {
  /** A file or directory to submit as the attached report. */
  visual?: string;
  /** Screenshots and recordings to show on the card, in order. */
  media?: string[];
  /** Directory that names the project; defaults to the process cwd. */
  cwd?: string;
}

/**
 * Record a handback. A newer handback from the same agent session replaces the
 * open one: the agent has moved on, so the old question is no longer the one
 * to answer.
 */
export async function postHandback(rawInput: unknown, opts: PostHandbackOptions = {}): Promise<Handback> {
  const { html, blocks: rawBlocks, ...input } = parseHandbackInput(rawInput);
  const cwd = opts.cwd ?? process.cwd();
  const project = resolveProject(cwd);
  const mediaFiles = checkMedia(opts.media ?? []);
  const blocks = parseHandbackBlocks(rawBlocks, mediaFiles.length);
  for (const ask of input.asks) {
    if (ask.kind === "text") continue;
    for (const o of ask.options) {
      if (o.media !== undefined && o.media >= mediaFiles.length) {
        throw new CliError("INVALID_INPUT", `handback: the option "${o.label}" points at media ${o.media}, but the handback has ${mediaFiles.length} media file${mediaFiles.length === 1 ? "" : "s"}. Attach it with --media; 0 is the first.`);
      }
    }
  }
  // Filed under the handback's project, not wherever the agent wrote the file (often a scratch dir).
  // After every check above, so a rejected handback doesn't leave its report in the feed.
  const visual = opts.visual ? await submitCardReport(opts.visual, input.title, cwd) : undefined;
  const origin = captureOrigin();
  const id = `hb_${randomBytes(8).toString("hex")}`;
  // Written before the log line, so a card never points at HTML or media that isn't there.
  if (html) writeHandbackHtml(id, html);
  if (blocks) writeHandbackBlocks(id, blocks);
  const media = mediaFiles.length ? copyMedia(id, mediaFiles) : undefined;
  const stored: StoredHandback = {
    id,
    projectId: project.projectId,
    projectName: project.name,
    createdAt: new Date().toISOString(),
    ...input,
    ...(visual ? { visual: { entryId: visual.id, slug: visual.slug, projectId: visual.projectId } } : {}),
    ...(html ? { hasHtml: true } : {}),
    ...(blocks ? { hasBlocks: true } : {}),
    ...(media ? { media } : {}),
    ...(origin ? { origin } : {}),
  };
  // First, because it can be refused as too large, and the old question must then stay open.
  append({ type: "handback", ...stored });
  if (origin) {
    const at = stored.createdAt;
    // Only a card still waiting is replaced. An answered one is the record of
    // what the user decided, and hiding it lost that history.
    for (const old of readHandbacks()) {
      if (old.id !== id && old.state === "open" && old.origin?.sessionId === origin.sessionId) append({ type: "superseded", id: old.id, at });
    }
  }
  return { ...stored, replies: [], state: "open" };
}

/**
 * Puts a waiting handback aside without answering, or brings it back. The
 * agent is not told: the user dismisses one they answered in the terminal or
 * that needs no answer, and waking the agent for that would only interrupt it.
 */
export function setHandbackDismissed(handbackId: string, dismissed: boolean): Handback {
  const handback = findHandback(handbackId);
  if (!handback) throw new CliError("INVALID_INPUT", "That handback doesn't exist.");
  if (dismissed && handback.state !== "open") {
    throw new CliError("INVALID_INPUT", "Only a handback still waiting on you can be dismissed.");
  }
  if (!dismissed && handback.state !== "dismissed") {
    throw new CliError("INVALID_INPUT", "That handback isn't dismissed.");
  }
  append({ type: dismissed ? "dismissed" : "restored", id: handbackId, at: new Date().toISOString() });
  return findHandback(handbackId)!;
}

/**
 * Removes a handback from this Mac's Inbox as if it was never posted: every
 * log line about it (the handback, its replies, their delivery and reads, its
 * dismiss and supersede lines), its media, card HTML and components, and the
 * drawings sent with its replies. A locked rewrite of the log, not a "deleted"
 * line, because the user asked for it gone, not hidden; other lines are kept
 * byte for byte, malformed ones included. Returns what was removed, so the
 * caller can drop the attached report and the push record too.
 */
export async function deleteHandback(handbackId: string): Promise<Handback> {
  return withLock(() => {
    const handback = findHandback(handbackId);
    if (!handback) throw new CliError("INVALID_INPUT", "That handback doesn't exist.");
    const replyIds = new Set(handback.replies.map((r) => r.id));
    const raw = fs.readFileSync(handbacksPath(), "utf8");
    const kept = raw.split("\n").filter((text) => {
      const line = parseLine(text);
      if (!line) return text.trim() !== "";
      if (line.type === "reply") return line.handbackId !== handbackId;
      if (line.type === "delivered" || line.type === "read") return !replyIds.has(line.id);
      return line.id !== handbackId;
    });
    const tmp = `${handbacksPath()}.tmp.${process.pid}`;
    const fd = fs.openSync(tmp, "w");
    try {
      fs.writeFileSync(fd, kept.length ? kept.join("\n") + "\n" : "");
      fs.fsyncSync(fd);
    } finally {
      fs.closeSync(fd);
    }
    fs.renameSync(tmp, handbacksPath());
    fs.rmSync(handbackMediaDir(handbackId), { recursive: true, force: true });
    fs.rmSync(handbackHtmlPath(handbackId), { force: true });
    fs.rmSync(handbackBlocksPath(handbackId), { force: true });
    removeSketches(handback.replies.flatMap((r) => (r.sketch ? [r.sketch] : [])));
    return handback;
  });
}

/**
 * The server's own dismiss, for a handback the user plainly dealt with outside
 * the Inbox. Never after the user restored it: that is the user saying it
 * still needs them. Returns whether it moved.
 */
export function settleHandback(handbackId: string, reason: HandledElsewhere): boolean {
  const handback = findHandback(handbackId);
  if (!handback || handback.state !== "open" || handback.restoredAt) return false;
  append({ type: "dismissed", id: handbackId, at: new Date().toISOString(), reason });
  return true;
}

export type ReplyInput = { askId?: unknown; optionId?: unknown; text?: unknown; steps?: unknown; sketch?: unknown };

/** The user's answer to one ask. Options are checked against what the agent offered. */
export function addHandbackReply(handbackId: string, raw: ReplyInput): HandbackReply {
  return addHandbackReplies(handbackId, [raw])[0]!;
}

/**
 * Answers to several asks, sent together so the agent is woken once with all
 * of them rather than starting work on the first. Every answer is checked
 * before any is written.
 */
export function addHandbackReplies(handbackId: string, answers: ReplyInput[]): HandbackReply[] {
  const handback = findHandback(handbackId);
  if (!handback) throw new CliError("INVALID_INPUT", "That handback doesn't exist.");
  if (handback.state === "superseded") {
    throw new CliError("INVALID_INPUT", "The agent has posted a newer handback since this one. Answer that one instead.");
  }
  if (!answers.length) throw new CliError("INVALID_INPUT", "Pick an option or write a reply first.");
  const askIds = answers.map((a) => a.askId);
  if (new Set(askIds).size !== askIds.length) throw new CliError("INVALID_INPUT", "Each question takes one answer.");
  const built = answers.map((raw) => buildReply(handback, raw));
  const replies = built.map(({ reply, sketch }) => (sketch ? { ...reply, sketch: saveSketch(sketch) } : reply));
  for (const reply of replies) append({ type: "reply", ...reply });
  return replies;
}

function buildReply(handback: Handback, raw: ReplyInput): { reply: HandbackReply; sketch?: DecodedSketch } {
  const ask = handback.asks.find((a) => a.id === raw.askId);
  if (!ask) throw new CliError("INVALID_INPUT", "That question isn't part of this handback.");
  const optionId = typeof raw.optionId === "string" && raw.optionId ? raw.optionId : undefined;
  if (optionId && (ask.kind === "text" || !ask.options.some((o) => o.id === optionId))) {
    throw new CliError("INVALID_INPUT", "That option isn't one the agent offered.");
  }
  const replyText = typeof raw.text === "string" ? stripControls(raw.text).trim() : "";
  if ([...replyText].length > LIMITS.reply) throw new CliError("INVALID_INPUT", `That reply is too long. The limit is ${LIMITS.reply} characters.`);
  let steps: StepResult[] | undefined;
  if (raw.steps !== undefined && raw.steps !== null) {
    if (ask.kind !== "steps") throw new CliError("INVALID_INPUT", "Only a test checklist takes step results.");
    if (!Array.isArray(raw.steps) || raw.steps.length !== ask.steps.length || !raw.steps.every((r) => r === "works" || r === "broken")) {
      throw new CliError("INVALID_INPUT", `Mark each of the ${ask.steps.length} steps as works or broken.`);
    }
    steps = raw.steps as StepResult[];
  }
  const sketch = decodeSketch(raw.sketch);
  if (!optionId && !replyText && !steps && !sketch) throw new CliError("INVALID_INPUT", "Pick an option or write a reply first.");
  const reply: HandbackReply = {
    id: `rp_${randomBytes(8).toString("hex")}`,
    handbackId: handback.id,
    askId: ask.id,
    ...(optionId ? { optionId } : {}),
    ...(replyText ? { text: replyText } : {}),
    ...(steps ? { steps } : {}),
    createdAt: new Date().toISOString(),
  };
  return { reply, ...(sketch ? { sketch } : {}) };
}

export function markRepliesDelivered(ids: string[]): void {
  const at = new Date().toISOString();
  for (const id of ids) append({ type: "delivered", id, at });
}

/** What an agent reads back: each unread reply with the question and option it answers. */
export interface ReadReply extends HandbackReply {
  question: string;
  option?: string;
  /** Each test step with how the user marked it. */
  checked?: { step: string; result: StepResult }[];
  /** The checklist was actions to do, so works reads as done and broken as stuck. */
  checklist?: "todo";
  /** Absolute path of the sketch, for the agent to open. */
  sketchFile?: string;
}

/**
 * Unread replies on one handback, or on every handback from this agent session
 * (or, with no session, this project). Reading marks them read.
 */
export function takeReplies(scope: { handbackId?: string; sessionId?: string; projectId?: string }): ReadReply[] {
  const handbacks = readHandbacks().filter((h) =>
    scope.handbackId ? h.id === scope.handbackId
      : scope.sessionId ? h.origin?.sessionId === scope.sessionId
      : h.projectId === scope.projectId,
  );
  if (scope.handbackId && !handbacks.length) throw new CliError("INVALID_INPUT", "That handback doesn't exist.");
  const at = new Date().toISOString();
  const out: ReadReply[] = [];
  for (const h of handbacks.slice().reverse()) {
    for (const reply of h.replies) {
      if (reply.readAt) continue;
      const ask = h.asks.find((a) => a.id === reply.askId);
      const option = ask && ask.kind !== "text" ? ask.options.find((o) => o.id === reply.optionId)?.label : undefined;
      const checked = ask?.kind === "steps" && reply.steps
        ? reply.steps.map((result, i) => ({ step: ask.steps[i] ?? `Step ${i + 1}`, result }))
        : undefined;
      append({ type: "read", id: reply.id, at });
      const sketchAt = reply.sketch ? sketchFile(reply.sketch) : undefined;
      out.push({ ...reply, ...(sketchAt ? { sketchFile: sketchAt } : {}), readAt: at, question: ask?.question ?? "", ...(option ? { option } : {}), ...(checked ? { checked } : {}), ...(ask?.kind === "steps" && ask.checklist ? { checklist: ask.checklist } : {}) });
    }
  }
  return out;
}
