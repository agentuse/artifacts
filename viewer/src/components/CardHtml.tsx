import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { fetchHandbackHtml } from "../api";
import { CARD_CSS } from "../../../src/cardStyles";

/**
 * The shared card styles, plus the one rule that only makes sense in a shadow
 * root: the viewer's colour tokens inherit in, `--bad` is the card's own.
 */
const BASE_CSS = `
:host { display: block; --bad: #dc2626; --bad-soft: rgba(220, 38, 38, 0.10); }
@media (prefers-color-scheme: dark) { :host { --bad: #f87171; --bad-soft: rgba(248, 113, 113, 0.12); } }
${CARD_CSS}`;

/** Taller than this, the card shows the top and a "Show all" button. */
const FOLD_PX = 560;

export function CardHtml(props: { handbackId: string }) {
  const hostRef = useRef<HTMLDivElement>(null);
  const [html, setHtml] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  const [tall, setTall] = useState(false);
  const [expanded, setExpanded] = useState(false);

  useEffect(() => {
    let alive = true;
    fetchHandbackHtml(props.handbackId)
      .then((text) => alive && setHtml(text))
      .catch(() => alive && setFailed(true));
    return () => {
      alive = false;
    };
  }, [props.handbackId]);

  useLayoutEffect(() => {
    const host = hostRef.current;
    if (!host || html === null) return;
    // The server already sanitized this. The shadow root keeps its CSS and the
    // Inbox's apart; the page CSP stops any script that got through.
    const root = host.shadowRoot ?? host.attachShadow({ mode: "open" });
    root.innerHTML = `<style>${BASE_CSS}</style><div class="root">${html}</div>`;
    setTall(host.scrollHeight > FOLD_PX + 40);
  }, [html]);

  if (failed) return <p className="hb-error">The card's visual didn't load.</p>;
  return (
    <div className={"hb-html-wrap" + (tall && !expanded ? " folded" : "")}>
      <div ref={hostRef} className="hb-html" />
      {tall && (
        <button type="button" className="btn hb-html-more" onClick={() => setExpanded(!expanded)}>
          {expanded ? "Show less" : "Show all"}
        </button>
      )}
    </div>
  );
}
