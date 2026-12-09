/** canvas.json, read for drawing. The server checked it at submit (src/canvas.ts); this only lays it out. */

export type FrameKind = "html" | "image";

export interface CanvasFrame {
  file: string;
  title: string;
  kind: FrameKind;
  x: number;
  y: number;
  width: number;
  /** Images without one take their height from the picture once it loads. */
  height: number;
  autoHeight: boolean;
}

export interface SavedFrame {
  file: string;
  index: number;
}

export function restoredFrameIndex(frames: Pick<CanvasFrame, "file">[], saved?: SavedFrame): number | null {
  if (!saved) return null;
  // A page can use the same file more than once. Prefer the original occurrence.
  if (frames[saved.index]?.file === saved.file) return saved.index;
  const index = frames.findIndex(frame => frame.file === saved.file);
  return index >= 0 ? index : null;
}

export type NoteColor = "yellow" | "gray" | "blue" | "green" | "pink" | "purple" | "orange";
const NOTE_COLORS = new Set<string>(["yellow", "gray", "blue", "green", "pink", "purple", "orange"]);

/** Text on the board: a title over a row of frames, or a sticky that explains them. */
export interface CanvasNote {
  text: string;
  kind: "title" | "sticky";
  color: NoteColor;
  x: number;
  y: number;
  /** Titles without one stay on one line. */
  width?: number;
}

export interface CanvasPage {
  name: string;
  frames: CanvasFrame[];
  notes: CanvasNote[];
}

export interface CanvasDoc {
  title?: string;
  pages: CanvasPage[];
}

export interface Rect {
  x: number;
  y: number;
  width: number;
  height: number;
}

const HTML_SIZE = { width: 1280, height: 800 };
const IMAGE_WIDTH = 800;
/** Room between frames placed for the agent, wide enough for a frame's label. */
export const FRAME_GAP = 80;

interface RawFrame {
  file?: unknown;
  title?: unknown;
  x?: unknown;
  y?: unknown;
  width?: unknown;
  height?: unknown;
}

const num = (value: unknown): number | undefined => (typeof value === "number" && Number.isFinite(value) ? value : undefined);
const str = (value: unknown): string | undefined => (typeof value === "string" && value.trim() ? value.trim() : undefined);

export function parseCanvas(text: string): CanvasDoc {
  const raw = JSON.parse(text) as { title?: unknown; pages?: unknown };
  const pages = Array.isArray(raw.pages) ? raw.pages : [];
  return {
    title: str(raw.title),
    pages: pages.map((page: { name?: unknown; frames?: unknown; notes?: unknown }, index) => ({
      name: str(page?.name) ?? `Page ${index + 1}`,
      frames: layoutFrames(Array.isArray(page?.frames) ? (page.frames as RawFrame[]) : []),
      notes: readNotes(Array.isArray(page?.notes) ? (page.notes as RawNote[]) : []),
    })),
  };
}

/**
 * Frames the agent placed keep their spot. The rest go in one row to the right
 * of everything placed, in the order listed, so an agent can list files and
 * get a readable board without doing any geometry.
 */
function layoutFrames(raw: RawFrame[]): CanvasFrame[] {
  const placed = raw.filter((f) => num(f.x) !== undefined && num(f.y) !== undefined);
  let cursor = placed.length
    ? Math.max(...placed.map((f) => num(f.x)! + (num(f.width) ?? defaultWidth(f)))) + FRAME_GAP
    : 0;
  const top = placed.length ? Math.min(...placed.map((f) => num(f.y)!)) : 0;
  return raw.flatMap((f) => {
    const file = str(f.file)?.replace(/^\.\//, "");
    if (!file) return [];
    const kind: FrameKind = /\.html?$/i.test(file) ? "html" : "image";
    const width = num(f.width) ?? defaultWidth(f);
    const givenHeight = num(f.height);
    const height = givenHeight ?? (kind === "html" ? HTML_SIZE.height : Math.round(width * 0.75));
    let x = num(f.x);
    let y = num(f.y);
    if (x === undefined || y === undefined) {
      x = cursor;
      y = top;
      cursor += width + FRAME_GAP;
    }
    const title = str(f.title) ?? file.split("/").pop()!.replace(/\.[^.]+$/, "");
    return [{ file, title, kind, x, y, width, height, autoHeight: kind === "image" && givenHeight === undefined }];
  });
}

interface RawNote {
  text?: unknown;
  kind?: unknown;
  color?: unknown;
  x?: unknown;
  y?: unknown;
  width?: unknown;
}

export const TITLE_SIZE = 72;
export const STICKY_SIZE = 20;
export const STICKY_PADDING = 20;
export const STICKY_WIDTH = 320;
const LINE_HEIGHT = 1.35;

function readNotes(raw: RawNote[]): CanvasNote[] {
  return raw.flatMap((n) => {
    const text = typeof n.text === "string" ? n.text.trim() : "";
    const x = num(n.x);
    const y = num(n.y);
    if (!text || x === undefined || y === undefined) return [];
    const kind = n.kind === "title" ? "title" : "sticky";
    const color = typeof n.color === "string" && NOTE_COLORS.has(n.color) ? (n.color as NoteColor) : "yellow";
    return [{ text, kind, color, x, y, width: num(n.width) ?? (kind === "sticky" ? STICKY_WIDTH : undefined) }];
  });
}

/**
 * Where a note sits, for fitting the page. Its height is drawn by the text, so
 * this is an estimate from the line count: close enough to keep it in view.
 */
export function noteRect(note: CanvasNote): Rect {
  const size = note.kind === "title" ? TITLE_SIZE : STICKY_SIZE;
  const padding = note.kind === "title" ? 0 : STICKY_PADDING;
  const longest = Math.max(...note.text.split("\n").map((line) => line.length));
  const width = note.width ?? Math.ceil(longest * size * 0.55);
  const perLine = Math.max(1, Math.floor((width - padding * 2) / (size * 0.5)));
  const lines = note.text.split("\n").reduce((sum, line) => sum + Math.max(1, Math.ceil(line.length / perLine)), 0);
  return { x: note.x, y: note.y, width, height: lines * size * LINE_HEIGHT + padding * 2 };
}

/** Everything drawn on a page: its frames and its notes. */
export function pageBounds(frames: readonly Rect[], notes: readonly CanvasNote[]): Rect | null {
  return boundsOf([...frames, ...notes.map(noteRect)]);
}

function defaultWidth(f: RawFrame): number {
  return /\.html?$/i.test(String(f.file ?? "")) ? HTML_SIZE.width : IMAGE_WIDTH;
}

export function boundsOf(frames: readonly Rect[]): Rect | null {
  if (frames.length === 0) return null;
  const left = Math.min(...frames.map((f) => f.x));
  const top = Math.min(...frames.map((f) => f.y));
  const right = Math.max(...frames.map((f) => f.x + f.width));
  const bottom = Math.max(...frames.map((f) => f.y + f.height));
  return { x: left, y: top, width: right - left, height: bottom - top };
}

export interface View {
  x: number;
  y: number;
  scale: number;
}

/** Below this on-screen width a frame is a blank box: a live page that small shows nothing and costs a renderer. */
export const MIN_LIVE_WIDTH = 48;

/**
 * Which frames get a live page. Every live frame is a whole document (scripts,
 * fonts, often a CSS framework compiling in the page), so a board that kept every
 * frame it ever showed got slower with each pan and zoom, and on an iPhone the web
 * view was killed for memory zooming into a big board. So only frames on or near
 * the screen are live, at most `max`, the ones taking most of the screen first;
 * one already live stays a little longer (`live`), so panning back and forth near
 * an edge doesn't reload it, and the selected frame stays while it's near at all.
 */
export function liveFrames(
  frames: readonly Rect[],
  view: View,
  viewport: { width: number; height: number },
  options: { live: ReadonlySet<number>; selected: number | null; max: number },
): Set<number> {
  const screen = { x: -view.x / view.scale, y: -view.y / view.scale, width: viewport.width / view.scale, height: viewport.height / view.scale };
  const grow = (r: Rect, by: number) => ({ x: r.x - r.width * by, y: r.y - r.height * by, width: r.width * (1 + 2 * by), height: r.height * (1 + 2 * by) });
  const near = grow(screen, 0.5);
  const keep = grow(screen, 1);
  const candidates: { index: number; onScreen: number; wasLive: boolean; distance: number }[] = [];
  frames.forEach((frame, index) => {
    const wasLive = options.live.has(index);
    const wide = frame.width * view.scale >= (wasLive ? MIN_LIVE_WIDTH / 2 : MIN_LIVE_WIDTH);
    if (!wide || !overlaps(frame, wasLive || index === options.selected ? keep : near)) return;
    const onScreen = overlapArea(frame, screen);
    const distance = Math.hypot(frame.x + frame.width / 2 - (screen.x + screen.width / 2), frame.y + frame.height / 2 - (screen.y + screen.height / 2));
    candidates.push({ index, onScreen, wasLive, distance });
  });
  candidates.sort((a, b) => b.onScreen - a.onScreen || Number(b.wasLive) - Number(a.wasLive) || a.distance - b.distance);
  const chosen = new Set(candidates.slice(0, options.max).map((c) => c.index));
  if (options.selected != null && candidates.some((c) => c.index === options.selected)) chosen.add(options.selected);
  return chosen;
}

function overlaps(a: Rect, b: Rect): boolean {
  return a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y;
}

function overlapArea(a: Rect, b: Rect): number {
  const w = Math.min(a.x + a.width, b.x + b.width) - Math.max(a.x, b.x);
  const h = Math.min(a.y + a.height, b.y + b.height) - Math.max(a.y, b.y);
  return w > 0 && h > 0 ? w * h : 0;
}

export const MIN_SCALE = 0.02;
export const MAX_SCALE = 4;

export function clampScale(scale: number): number {
  return Math.min(MAX_SCALE, Math.max(MIN_SCALE, scale));
}

/**
 * The view that shows `rect` whole and centred, never enlarged past `maxScale`.
 * `left` is room the viewport keeps clear on its left, for a panel over the board.
 */
export function fitView(
  rect: Rect,
  viewport: { width: number; height: number; left?: number },
  padding: number,
  maxScale = 1,
): View {
  const left = viewport.left ?? 0;
  const width = viewport.width - left;
  const scale = clampScale(
    Math.min(
      (width - padding * 2) / Math.max(rect.width, 1),
      (viewport.height - padding * 2) / Math.max(rect.height, 1),
      maxScale,
    ),
  );
  return {
    scale,
    x: left + (width - rect.width * scale) / 2 - rect.x * scale,
    y: (viewport.height - rect.height * scale) / 2 - rect.y * scale,
  };
}

/** Zoom by `factor` keeping the world point under (px, py) where it is on screen. */
export function zoomAt(view: View, factor: number, px: number, py: number): View {
  const scale = clampScale(view.scale * factor);
  const k = scale / view.scale;
  return { scale, x: px - (px - view.x) * k, y: py - (py - view.y) * k };
}

/** A page in the address bar, so a link opens the board on the page it was copied from. */
export function pageFromHash(hash: string): string | undefined {
  const match = /(?:^#|&)page=([^&]*)/.exec(hash);
  if (!match) return undefined;
  try {
    return decodeURIComponent(match[1]!);
  } catch {
    return undefined;
  }
}
