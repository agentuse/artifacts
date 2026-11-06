import { useEffect, useRef, useState } from "react";
import { MessageSquarePlus, MousePointerClick, X } from "lucide-react";
import { buildQuote, commentButtonPosition, type SelectionAnchor } from "../quote";
import type { FrameSelection } from "./Render";
import type { CommentQuote } from "../types";

/** The bodies rendered in the viewer's own DOM. HTML and PDF are sandboxed frames it can't see into. */
const SELECTABLE_BODY = ".markdown-body, .plain-text";
/**
 * Tapping the button can clear the selection before the click lands on a
 * phone, so a cleared selection only hides the button after a moment.
 */
const HIDE_DELAY_MS = 250;

function elementOf(node: Node | null): Element | null {
  return node instanceof Element ? node : node?.parentElement ?? null;
}

interface Selected {
  quote: CommentQuote;
  anchor?: SelectionAnchor;
}

function readSelection(): Selected | null {
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null;
  const root = elementOf(selection.anchorNode)?.closest(SELECTABLE_BODY);
  if (!root || !root.contains(selection.focusNode)) return null;
  const range = selection.getRangeAt(0);
  const before = document.createRange();
  before.selectNodeContents(root);
  // The metadata panel isn't prose, so it's no help locating a passage.
  const frontmatter = root.querySelector(".frontmatter");
  if (frontmatter && !frontmatter.contains(range.startContainer)) before.setStartAfter(frontmatter);
  before.setEnd(range.startContainer, range.startOffset);
  const after = document.createRange();
  after.selectNodeContents(root);
  after.setStart(range.endContainer, range.endOffset);
  const quote = buildQuote(selection.toString(), before.toString(), after.toString());
  if (!quote) return null;
  const lines = [...range.getClientRects()].filter((r) => r.width > 0 && r.height > 0);
  const end = lines[lines.length - 1] ?? range.getBoundingClientRect();
  return { quote, anchor: { left: end.left, top: end.top, right: end.right, bottom: end.bottom } };
}

/** Appears by the end of the selection. Anything without a position sits at the bottom of the screen. */
export function SelectionComment(props: {
  disabled: boolean;
  /** What's selected inside an HTML artifact's frame, which has no selection here to read. */
  frameSelection: FrameSelection | null;
  onComment: (quote: CommentQuote) => void;
}) {
  const [selected, setSelected] = useState<Selected | null>(null);
  const frameSelection = useRef(props.frameSelection);
  frameSelection.current = props.frameSelection;
  const update = useRef<() => void>(() => {});

  useEffect(() => {
    if (props.disabled) {
      setSelected(null);
      return;
    }
    let hide: number | undefined;
    const onChange = () => {
      window.clearTimeout(hide);
      const next = readSelection() ?? frameSelection.current;
      if (next) setSelected(next);
      else hide = window.setTimeout(() => setSelected(null), HIDE_DELAY_MS);
    };
    update.current = onChange;
    onChange();
    document.addEventListener("selectionchange", onChange);
    window.addEventListener("scroll", onChange, { capture: true, passive: true });
    window.addEventListener("resize", onChange);
    return () => {
      update.current = () => {};
      window.clearTimeout(hide);
      document.removeEventListener("selectionchange", onChange);
      window.removeEventListener("scroll", onChange, { capture: true });
      window.removeEventListener("resize", onChange);
    };
  }, [props.disabled]);

  useEffect(() => update.current(), [props.frameSelection]);

  if (!selected) return null;
  const position = selected.anchor
    ? commentButtonPosition(
        selected.anchor,
        { width: window.innerWidth, height: window.innerHeight },
        window.matchMedia("(pointer: coarse)").matches,
      )
    : undefined;
  return (
    <button
      type="button"
      className="selection-comment"
      style={position ? { left: position.left, top: position.top, bottom: "auto" } : undefined}
      // Keep the desktop selection alive through the press.
      onMouseDown={(e) => e.preventDefault()}
      onClick={() => {
        window.getSelection()?.removeAllRanges();
        setSelected(null);
        props.onComment(selected.quote);
      }}
    >
      <MessageSquarePlus size={16} strokeWidth={2} aria-hidden="true" />
      Comment
    </button>
  );
}

/** Says what the page is waiting for while the user chooses an element in an HTML artifact. */
export function ElementPickBar(props: { onAllComments: () => void; onCancel: () => void }) {
  return (
    <div className="element-pick-bar" role="status">
      <MousePointerClick className="element-pick-icon" size={20} strokeWidth={2} aria-hidden="true" />
      <span className="element-pick-text">Pick an element</span>
      <div className="element-pick-actions">
        <button type="button" className="element-pick-all" onClick={props.onAllComments}>
          All comments
        </button>
        <button type="button" className="element-pick-cancel" onClick={props.onCancel} aria-label="Cancel" title="Cancel (esc)">
          <X size={18} strokeWidth={2} />
        </button>
      </div>
    </div>
  );
}
