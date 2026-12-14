import fs from "node:fs";
import path from "node:path";
import { CliError } from "./errors.js";
import { handbackBlocksPath } from "./paths.js";
import { diffText, type DiffParagraph } from "./textDiff.js";

/**
 * The components a handback is composed from, drawn by the Inbox and the
 * iPhone app rather than written as HTML by the agent. Like GPT-6's
 * Intelligent UI: the agent picks the shape that fits (a before/after slider,
 * stats, bars), and the client draws it the same way everywhere, natively, and
 * can make it interactive. The question itself stays in `asks`, which the
 * Inbox draws as choice cards and checklists.
 *
 * Images are never URLs: a block points at the handback's own media by index,
 * so nothing remote ever loads and the files are the ones the agent attached.
 */
export type HandbackBlock =
  | { type: "text"; title?: string; body: string }
  | { type: "gallery"; media: number[]; caption?: string }
  | { type: "compare"; before: number; after: number; caption?: string }
  | { type: "stats"; items: { value: string; label: string; was?: string; change?: string; tone?: Tone }[] }
  | { type: "bars"; title?: string; items: { label: string; value: number; display?: string; highlight?: boolean }[] }
  | { type: "items"; items: { title: string; text?: string; media?: number; recommended?: boolean }[] }
  | { type: "facts"; items: { label: string; value: string }[] }
  | { type: "timeline"; title?: string; items: { text: string; when?: string }[] }
  | { type: "callout"; tone: Tone | "info"; title: string; text?: string }
  /** Posted as before/after text; stored as the diff, so both clients draw the same one. */
  | { type: "diff"; title?: string; note?: string; removed: number; added: number; paragraphs: DiffParagraph[] };

type Tone = "good" | "bad" | "warn";

/** What agents are told about blocks: the MCP tool field and the CLI docs say the same. */
export const BLOCKS_GUIDE =
  "Components the Inbox draws, in order, between the summary and the question (≤12). Pick the shape that fits the work; " +
  "media fields are indexes into the media you attach (0 is the first). " +
  "text {title?, body ≤600}; gallery {media:[i…], caption?}: screenshots in a mosaic; " +
  "compare {before:i, after:i, caption?}: a slider over two images of the same screen; " +
  "stats {items:[{value ≤16, label ≤60, was?, change?, tone?: good|bad|warn}] 1–4}; " +
  "bars {title?, items:[{label ≤24, value: number, display?, highlight?}] 1–10}: ranked values; " +
  "items {items:[{title, text?, media?, recommended?}] 1–6}: swipeable cards (concepts, results); " +
  "facts {items:[{label ≤24, value ≤140}] 1–8}; timeline {title?, items:[{text, when?}] 1–8}; " +
  "callout {tone: info|good|warn|bad, title ≤80, text? ≤280}: something blocked or risky. " +
  "diff {title? ≤80, before ≤8000, after ≤8000, note? ≤280}: text changes (a script, copy, a doc) drawn word by word, " +
  "removed struck through and added highlighted, unchanged paragraphs folded; one block per document. " +
  "Media not used by a block shows as a gallery at the top.";

export const BLOCK_TYPES = ["text", "gallery", "compare", "stats", "bars", "items", "facts", "timeline", "callout", "diff"] as const;
const MAX_BLOCKS = 12;
/** Blocks live in their own file. Diff blocks carry whole documents, so the cap leaves room for a few scripts. */
export const MAX_BLOCKS_BYTES = 96 * 1024;
const MAX_DIFF_SIDE = 8000;

function bad(message: string): never {
  throw new CliError("INVALID_INPUT", `handback: ${message}`);
}

function record(value: unknown, field: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) bad(`${field} must be an object`);
  return value as Record<string, unknown>;
}

function str(value: unknown, field: string, max: number, opts: { optional?: boolean; multiline?: boolean } = {}): string | undefined {
  if (value === undefined || value === null || value === "") {
    if (opts.optional) return undefined;
    bad(`${field} is required`);
  }
  if (typeof value !== "string") bad(`${field} must be a string`);
  let clean = value.replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "").trim();
  if (!opts.multiline) clean = clean.replace(/\s*\n\s*/g, " ");
  if (!clean) {
    if (opts.optional) return undefined;
    bad(`${field} is required`);
  }
  if ([...clean].length > max) bad(`${field} is ${[...clean].length} characters; the limit is ${max}.`);
  return clean;
}

function items(value: unknown, field: string, min: number, max: number): unknown[] {
  if (!Array.isArray(value)) bad(`${field} must be a list`);
  if (value.length < min || value.length > max) bad(`${field} needs ${min} to ${max} items; it has ${value.length}`);
  return value;
}

function mediaIndex(value: unknown, field: string, mediaCount: number): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < 0) bad(`${field} must be a media index: 0 for the first --media file`);
  if (value >= mediaCount) {
    bad(`${field} is ${value}, but the handback has ${mediaCount} media file${mediaCount === 1 ? "" : "s"}. Attach it with --media (media in MCP); 0 is the first.`);
  }
  return value;
}

function tone(value: unknown, field: string, allowInfo: boolean): Tone | "info" | undefined {
  if (value === undefined) return undefined;
  const allowed = allowInfo ? ["good", "bad", "warn", "info"] : ["good", "bad", "warn"];
  if (typeof value !== "string" || !allowed.includes(value)) bad(`${field} must be one of ${allowed.join(", ")}`);
  return value as Tone | "info";
}

function opt<K extends string, V>(key: K, value: V | undefined): { [P in K]?: V } {
  return (value === undefined ? {} : { [key]: value }) as { [P in K]?: V };
}

function parseBlock(raw: unknown, i: number, mediaCount: number): HandbackBlock {
  const f = `blocks[${i}]`;
  const b = record(raw, f);
  switch (b.type) {
    case "text":
      return { type: "text", ...opt("title", str(b.title, `${f}.title`, 80, { optional: true })), body: str(b.body, `${f}.body`, 600, { multiline: true })! };
    case "gallery":
      return {
        type: "gallery",
        media: items(b.media, `${f}.media`, 1, 8).map((m, j) => mediaIndex(m, `${f}.media[${j}]`, mediaCount)),
        ...opt("caption", str(b.caption, `${f}.caption`, 140, { optional: true })),
      };
    case "compare":
      return {
        type: "compare",
        before: mediaIndex(b.before, `${f}.before`, mediaCount),
        after: mediaIndex(b.after, `${f}.after`, mediaCount),
        ...opt("caption", str(b.caption, `${f}.caption`, 140, { optional: true })),
      };
    case "stats":
      return {
        type: "stats",
        items: items(b.items, `${f}.items`, 1, 4).map((raw, j) => {
          const s = record(raw, `${f}.items[${j}]`);
          const g = `${f}.items[${j}]`;
          return {
            value: str(s.value, `${g}.value`, 16)!,
            label: str(s.label, `${g}.label`, 60)!,
            ...opt("was", str(s.was, `${g}.was`, 16, { optional: true })),
            ...opt("change", str(s.change, `${g}.change`, 12, { optional: true })),
            ...opt("tone", tone(s.tone, `${g}.tone`, false) as Tone | undefined),
          };
        }),
      };
    case "bars":
      return {
        type: "bars",
        ...opt("title", str(b.title, `${f}.title`, 80, { optional: true })),
        items: items(b.items, `${f}.items`, 1, 10).map((raw, j) => {
          const s = record(raw, `${f}.items[${j}]`);
          const g = `${f}.items[${j}]`;
          if (typeof s.value !== "number" || !Number.isFinite(s.value) || s.value < 0) bad(`${g}.value must be a number of 0 or more; put the text to show in display`);
          return {
            label: str(s.label, `${g}.label`, 24)!,
            value: s.value,
            ...opt("display", str(s.display, `${g}.display`, 16, { optional: true })),
            ...(s.highlight === true ? { highlight: true } : {}),
          };
        }),
      };
    case "items": {
      const list = items(b.items, `${f}.items`, 1, 6).map((raw, j) => {
        const s = record(raw, `${f}.items[${j}]`);
        const g = `${f}.items[${j}]`;
        return {
          title: str(s.title, `${g}.title`, 60)!,
          ...opt("text", str(s.text, `${g}.text`, 140, { optional: true })),
          ...opt("media", s.media === undefined ? undefined : mediaIndex(s.media, `${g}.media`, mediaCount)),
          ...(s.recommended === true ? { recommended: true } : {}),
        };
      });
      return { type: "items", items: list };
    }
    case "facts":
      return {
        type: "facts",
        items: items(b.items, `${f}.items`, 1, 8).map((raw, j) => {
          const s = record(raw, `${f}.items[${j}]`);
          return { label: str(s.label, `${f}.items[${j}].label`, 24)!, value: str(s.value, `${f}.items[${j}].value`, 140)! };
        }),
      };
    case "timeline":
      return {
        type: "timeline",
        ...opt("title", str(b.title, `${f}.title`, 80, { optional: true })),
        items: items(b.items, `${f}.items`, 1, 8).map((raw, j) => {
          const s = record(raw, `${f}.items[${j}]`);
          return { text: str(s.text, `${f}.items[${j}].text`, 120)!, ...opt("when", str(s.when, `${f}.items[${j}].when`, 24, { optional: true })) };
        }),
      };
    case "callout":
      return {
        type: "callout",
        tone: tone(b.tone, `${f}.tone`, true) ?? "info",
        title: str(b.title, `${f}.title`, 80)!,
        ...opt("text", str(b.text, `${f}.text`, 280, { optional: true })),
      };
    case "diff": {
      const before = str(b.before, `${f}.before`, MAX_DIFF_SIDE, { optional: true, multiline: true }) ?? "";
      const after = str(b.after, `${f}.after`, MAX_DIFF_SIDE, { optional: true, multiline: true }) ?? "";
      if (!before && !after) bad(`${f} needs before or after text`);
      return {
        type: "diff",
        ...opt("title", str(b.title, `${f}.title`, 80, { optional: true })),
        ...opt("note", str(b.note, `${f}.note`, 280, { optional: true })),
        ...diffText(before, after),
      };
    }
    default:
      bad(`${f}.type must be one of ${BLOCK_TYPES.join(", ")}`);
  }
}

/**
 * Check the blocks an agent sent against the media it attached. Errors say
 * exactly what to fix, since the agent reads them.
 */
export function parseHandbackBlocks(raw: unknown, mediaCount: number): HandbackBlock[] | undefined {
  if (raw === undefined || raw === null) return undefined;
  const list = items(raw, "blocks", 0, MAX_BLOCKS);
  if (!list.length) return undefined;
  const blocks = list.map((b, i) => parseBlock(b, i, mediaCount));
  const bytes = Buffer.byteLength(JSON.stringify(blocks));
  if (bytes > MAX_BLOCKS_BYTES) bad(`blocks add up to ${bytes} bytes; the limit is ${MAX_BLOCKS_BYTES}. Keep what the user needs to decide and attach a report for the rest.`);
  return blocks;
}

export function writeHandbackBlocks(id: string, blocks: HandbackBlock[]): void {
  const file = handbackBlocksPath(id);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, JSON.stringify(blocks));
  fs.renameSync(tmp, file);
}

/** A handback never changes once posted, so its blocks are read once per process. */
const cache = new Map<string, HandbackBlock[]>();

export function readHandbackBlocks(handback: { id: string; hasBlocks?: boolean }): HandbackBlock[] | undefined {
  if (!handback.hasBlocks) return undefined;
  const file = handbackBlocksPath(handback.id);
  const hit = cache.get(file);
  if (hit) return hit;
  try {
    const blocks = JSON.parse(fs.readFileSync(file, "utf8")) as HandbackBlock[];
    cache.set(file, blocks);
    return blocks;
  } catch {
    return undefined;
  }
}
