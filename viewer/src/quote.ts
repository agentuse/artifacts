import type { CommentQuote } from "./types";

const MAX_QUOTE_CHARS = 1000;
const CONTEXT_CHARS = 80;

/** A cut can land between the two halves of an emoji; drop the stray half. */
function dropBrokenPairs(text: string): string {
  return text.replace(/^[\uDC00-\uDFFF]|[\uD800-\uDBFF]$/g, "");
}

function collapse(text: string): string {
  return text.replace(/\s+/g, " ");
}

/**
 * What gets saved for a selection. The context is what tells apart a phrase
 * that appears more than once, so it survives the quote being long. Returns
 * null for a selection with nothing in it.
 */
export function buildQuote(selected: string, textBefore: string, textAfter: string): CommentQuote | null {
  const text = selected.trim();
  if (!text) return null;
  const clipped = text.length > MAX_QUOTE_CHARS ? `${dropBrokenPairs(text.slice(0, MAX_QUOTE_CHARS))}…` : text;
  // Whitespace trimmed off the selection belongs to the context, or the words
  // on either side of the passage read as joined to it.
  const lead = selected.slice(0, selected.length - selected.trimStart().length);
  const trail = selected.slice(selected.trimEnd().length);
  const before = dropBrokenPairs(collapse(textBefore + lead).slice(-CONTEXT_CHARS)).trimStart();
  const after = dropBrokenPairs(collapse(trail + textAfter).slice(0, CONTEXT_CHARS)).trimEnd();
  return { text: clipped, ...(before ? { before } : {}), ...(after ? { after } : {}) };
}

const MAX_FRAME_TEXT_CHARS = 5000;
const MAX_SELECTOR_CHARS = 300;
/** The shape the injected script produces. The user never sees this, so it can't be free text. */
const SELECTOR_SHAPE = /^\S+(?: > \S+)*$/;

/** The last line of a selection, in viewport pixels. */
export interface SelectionAnchor {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

const BUTTON_WIDTH = 124;
const BUTTON_HEIGHT = 40;
const EDGE_MARGIN = 8;
const SELECTION_GAP = 16;
/** iOS draws its own Copy menu just past the selection and it can't be moved, so go past that too. */
const TOUCH_SELECTION_GAP = 68;

function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), Math.max(min, max));
}

/**
 * Where the Comment button's top centre goes: under the end of the selection,
 * or above that line when there's no room, and always on screen.
 */
export function commentButtonPosition(
  anchor: SelectionAnchor,
  viewport: { width: number; height: number },
  touch = false,
): { left: number; top: number } {
  const gap = touch ? TOUCH_SELECTION_GAP : SELECTION_GAP;
  const below = anchor.bottom + gap;
  const fitsBelow = below + BUTTON_HEIGHT + EDGE_MARGIN <= viewport.height;
  const top = fitsBelow ? below : anchor.top - gap - BUTTON_HEIGHT;
  return {
    left: clamp(anchor.right, BUTTON_WIDTH / 2 + EDGE_MARGIN, viewport.width - BUTTON_WIDTH / 2 - EDGE_MARGIN),
    top: clamp(top, EDGE_MARGIN, viewport.height - BUTTON_HEIGHT - EDGE_MARGIN),
  };
}

function parseAnchor(raw: unknown): SelectionAnchor | null {
  if (!raw || typeof raw !== "object") return null;
  const { left, top, right, bottom } = raw as Record<string, unknown>;
  const sides = [left, top, right, bottom];
  if (!sides.every((side) => typeof side === "number" && Number.isFinite(side))) return null;
  return { left, top, right, bottom } as SelectionAnchor;
}

export type FrameCommentMessage =
  | { kind: "selection"; quote: CommentQuote | null; anchor?: SelectionAnchor }
  | { kind: "picked"; quote: CommentQuote }
  | { kind: "pick-cancelled" };

/**
 * Reads what an HTML artifact's injected script reports. Artifact code can send
 * these too, so nothing about them is trusted. HTML quotes carry no before/after
 * context, whose text the user wouldn't see. The selector isn't shown either, so
 * only one shaped like a selector gets through.
 */
export function parseFrameCommentMessage(data: unknown): FrameCommentMessage | null {
  if (!data || typeof data !== "object") return null;
  const { type, text, selector, rect } = data as { type?: unknown; text?: unknown; selector?: unknown; rect?: unknown };
  if (type === "agentuse:pick-cancelled") return { kind: "pick-cancelled" };
  if (type !== "agentuse:selection" && type !== "agentuse:picked") return null;
  const built = typeof text === "string" ? buildQuote(text.slice(0, MAX_FRAME_TEXT_CHARS), "", "") : null;
  const location = typeof selector === "string" ? selector.trim() : "";
  const usable = location.length <= MAX_SELECTOR_CHARS && SELECTOR_SHAPE.test(location);
  const quote = built && usable ? { ...built, selector: location } : built;
  if (type === "agentuse:selection") {
    const anchor = quote ? parseAnchor(rect) : null;
    return { kind: "selection", quote, ...(anchor ? { anchor } : {}) };
  }
  return quote ? { kind: "picked", quote } : null;
}
