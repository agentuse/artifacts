import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { fetchHandbackHtml } from "../api";
import { CARD_CSS } from "../../../src/cardStyles";

/**
 * The shared card styles, plus the one rule that only makes sense in a shadow
 * root: the viewer's colour tokens inherit in, `--bad` is the card's own.
 */
const BASE_CSS = `
:host {
  display: block;
  --accent: var(--good); --accent-soft: var(--good-bg);
  --warn-soft: var(--wait-bg); --bad: var(--failed); --bad-soft: var(--failed-bg);
  --pane-bg: var(--wash); --tile-bg: var(--surface);
}
${CARD_CSS}
h1, h2, h3, h4 { font-family: var(--serif); font-weight: 500; letter-spacing: -0.005em; }
h1 { font-size: 24px; } h2 { font-size: 20px; } h3 { font-size: 17px; }
a { color: var(--fg); text-underline-offset: 3px; }
.compare > * { border-color: var(--line); border-radius: 14px; background: var(--surface); }
.compare > .pick { border: 1.5px solid var(--ink); background: var(--surface); }
.before, .after { border-radius: 12px; }
.diagram .box { border-radius: 12px; border-color: var(--line); }
.diagram .box.pick, .diagram .box.new { border-color: var(--good); }
.steps > li::before { background: none; color: var(--fg); font: 500 18px/22px var(--serif); }
`;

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
      <div className="hb-html-clip">
        <div ref={hostRef} className="hb-html" />
      </div>
      {tall && (
        <button type="button" className="btn hb-html-more" onClick={() => setExpanded(!expanded)}>
          {expanded ? "Show less" : "Show all"}
        </button>
      )}
    </div>
  );
}
