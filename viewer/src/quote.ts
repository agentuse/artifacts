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

export type FrameCommentMessage =
  | { kind: "selection"; quote: CommentQuote | null }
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
  const { type, text, selector } = data as { type?: unknown; text?: unknown; selector?: unknown };
  if (type === "agentuse:pick-cancelled") return { kind: "pick-cancelled" };
  if (type !== "agentuse:selection" && type !== "agentuse:picked") return null;
  const built = typeof text === "string" ? buildQuote(text.slice(0, MAX_FRAME_TEXT_CHARS), "", "") : null;
  const location = typeof selector === "string" ? selector.trim() : "";
  const usable = location.length <= MAX_SELECTOR_CHARS && SELECTOR_SHAPE.test(location);
  const quote = built && usable ? { ...built, selector: location } : built;
  if (type === "agentuse:selection") return { kind: "selection", quote };
  return quote ? { kind: "picked", quote } : null;
}
