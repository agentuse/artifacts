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

export interface CanvasPage {
  name: string;
  frames: CanvasFrame[];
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
    pages: pages.map((page: { name?: unknown; frames?: unknown }, index) => ({
      name: str(page?.name) ?? `Page ${index + 1}`,
      frames: layoutFrames(Array.isArray(page?.frames) ? (page.frames as RawFrame[]) : []),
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
