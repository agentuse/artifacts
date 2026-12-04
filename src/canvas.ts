import fs from "node:fs";
import path from "node:path";
import { z } from "zod";
import { CliError } from "./errors.js";

/**
 * A canvas is a directory whose canvas.json lays out pages of frames, each
 * frame an HTML page or an image from the same directory. The viewer draws it
 * as a pan-and-zoom board. Checked at submit so a typo fails loudly for the
 * agent instead of drawing an empty board for the user.
 */
export const CANVAS_FILE = "canvas.json";

const FRAME_EXTENSIONS = new Set([".html", ".htm", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg"]);
const MAX_PAGES = 50;
const MAX_FRAMES_PER_PAGE = 200;
const MAX_NOTES_PER_PAGE = 200;

const dimension = z.number().positive().max(20_000);
const coordinate = z.number().min(-1_000_000).max(1_000_000);

const frameSchema = z.strictObject({
  file: z.string().min(1),
  title: z.string().max(120).optional(),
  x: coordinate.optional(),
  y: coordinate.optional(),
  width: dimension.optional(),
  height: dimension.optional(),
});

export const NOTE_COLORS = ["yellow", "gray", "blue", "green", "pink", "purple", "orange"] as const;

/** Text on the board itself: a title over a row of frames, or a sticky that explains them. */
const noteSchema = z.strictObject({
  text: z.string().trim().min(1).max(2_000),
  x: coordinate,
  y: coordinate,
  kind: z.enum(["title", "sticky"]).optional(),
  width: dimension.optional(),
  color: z.enum(NOTE_COLORS).optional(),
});

const pageSchema = z.strictObject({
  name: z.string().trim().min(1).max(80),
  frames: z.array(frameSchema).max(MAX_FRAMES_PER_PAGE),
  notes: z.array(noteSchema).max(MAX_NOTES_PER_PAGE).optional(),
});

const canvasSchema = z.strictObject({
  title: z.string().trim().min(1).max(120).optional(),
  pages: z.array(pageSchema).min(1).max(MAX_PAGES),
});

export type CanvasDocument = z.infer<typeof canvasSchema>;

/** Parse and check a canvas.json against the files that will be stored with it. */
export function readCanvas(absPath: string, bundleFiles: ReadonlySet<string>): CanvasDocument {
  let raw: unknown;
  try {
    raw = JSON.parse(fs.readFileSync(absPath, "utf8"));
  } catch (e) {
    throw invalid(`is not valid JSON: ${(e as Error).message}`);
  }
  const parsed = canvasSchema.safeParse(raw);
  if (!parsed.success) {
    const issues = parsed.error.issues.map((issue) => `${issue.path.join(".") || "(root)"}: ${issue.message}`);
    throw invalid(issues.join("; "));
  }
  const names = new Set<string>();
  for (const [p, page] of parsed.data.pages.entries()) {
    if (names.has(page.name)) throw invalid(`pages.${p}.name: "${page.name}" is used by another page`);
    names.add(page.name);
    for (const [f, frame] of page.frames.entries()) {
      const where = `pages.${p}.frames.${f}.file`;
      const rel = frame.file.replace(/^\.\//, "");
      if (!FRAME_EXTENSIONS.has(path.extname(rel).toLowerCase())) {
        throw invalid(`${where}: "${frame.file}" must be an HTML page or an image (png, jpg, webp, gif, svg)`);
      }
      if (!bundleFiles.has(rel)) throw invalid(`${where}: "${frame.file}" is not in the directory`);
    }
  }
  return parsed.data;
}

function invalid(detail: string): CliError {
  return new CliError("INVALID_INPUT", `${CANVAS_FILE} ${detail}`);
}
