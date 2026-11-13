import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { fetchHandbackHtml } from "../api";

/**
 * Built-in styles for card HTML, so an agent only has to send semantic markup.
 * They use the viewer's own colour tokens (custom properties inherit into the
 * shadow root), so a card follows light and dark mode. The named classes are
 * the layouts handbacks keep needing; the MCP tool description lists them.
 * An agent's own <style> loads after these and only reaches its own card.
 */
const BASE_CSS = `
:host { display: block; --bad: #dc2626; --bad-soft: rgba(220, 38, 38, 0.10); }
@media (prefers-color-scheme: dark) { :host { --bad: #f87171; --bad-soft: rgba(248, 113, 113, 0.12); } }
.root { font-size: 14px; line-height: 1.5; color: var(--fg); overflow-wrap: anywhere; }
.root > :first-child { margin-top: 0; }
.root > :last-child { margin-bottom: 0; }
h1, h2, h3, h4, h5, h6 { margin: 14px 0 6px; line-height: 1.3; font-weight: 650; }
h1 { font-size: 19px; } h2 { font-size: 17px; } h3 { font-size: 15px; } h4, h5, h6 { font-size: 14px; }
p { margin: 6px 0; }
ul, ol { margin: 6px 0; padding-left: 20px; }
li { margin: 2px 0; }
a { color: var(--accent); }
code, kbd, samp, pre { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12.5px; }
code { padding: 0 4px; border: 1px solid var(--border); border-radius: 5px; background: var(--pane-bg); }
pre { margin: 8px 0; padding: 10px 12px; border: 1px solid var(--border); border-radius: 8px; background: var(--pane-bg); overflow-x: auto; white-space: pre; }
pre code { padding: 0; border: 0; background: none; }
table { width: 100%; margin: 8px 0; border-collapse: collapse; font-size: 13px; }
th, td { padding: 6px 8px; border-bottom: 1px solid var(--border); text-align: left; vertical-align: top; }
th { color: var(--muted); font-size: 12px; font-weight: 600; }
img, svg { max-width: 100%; height: auto; }
figure { margin: 10px 0; }
figcaption { margin-top: 4px; color: var(--muted); font-size: 12px; }
blockquote { margin: 8px 0; padding-left: 12px; border-left: 3px solid var(--border-strong); color: var(--muted); }
hr { margin: 12px 0; border: 0; border-top: 1px solid var(--border); }
mark { background: var(--accent-soft); color: inherit; }
.muted { color: var(--muted); }

.compare { display: grid; grid-template-columns: repeat(auto-fit, minmax(130px, 1fr)); gap: 8px; margin: 8px 0; }
.compare > * { margin: 0; padding: 10px 12px; border: 1px solid var(--border-strong); border-radius: 10px; }
.compare > .pick { padding: 9px 11px; border: 2px solid var(--accent); background: var(--accent-soft); }

.before, .after { margin: 8px 0; padding: 8px 12px; border-left: 3px solid; border-radius: 8px; background: var(--pane-bg); }
.compare > .before, .compare > .after { border-left-width: 3px; }
.before { border-color: var(--bad); }
.after { border-color: var(--accent); }
.before::before, .after::before {
  display: block; margin-bottom: 4px;
  font: 600 11px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace; letter-spacing: 0.04em; text-transform: uppercase;
}
.before::before { content: "Before"; color: var(--bad); }
.after::before { content: "After"; color: var(--accent); }

.ok, .warn, .bad { display: inline-block; padding: 1px 8px; border-radius: 999px; font-size: 12px; font-weight: 600; }
.ok { background: var(--accent-soft); color: var(--accent); }
.warn { background: var(--warn-soft); color: var(--warn); }
.bad { background: var(--bad-soft); color: var(--bad); }

.steps { margin: 8px 0; padding: 0; list-style: none; counter-reset: step; }
.steps > li { position: relative; min-height: 22px; margin: 8px 0; padding-left: 32px; counter-increment: step; }
.steps > li::before {
  content: counter(step); position: absolute; left: 0; top: 0;
  display: grid; place-items: center; width: 22px; height: 22px; border-radius: 50%;
  background: var(--fg); color: var(--bg); font-size: 12px; font-weight: 700;
}

.kv { display: grid; grid-template-columns: max-content 1fr; gap: 4px 14px; margin: 8px 0; }
.kv dt { color: var(--muted); font-size: 13px; }
.kv dd { margin: 0; }

.diagram { display: flex; flex-wrap: wrap; align-items: center; justify-content: center; gap: 6px; margin: 10px 0; }
.diagram.col { flex-direction: column; }
.diagram .box { padding: 8px 12px; border: 1.5px solid var(--fg); border-radius: 10px; background: var(--tile-bg); font-size: 13px; text-align: center; }
.diagram .box.pick, .diagram .box.new { border-color: var(--accent); background: var(--accent-soft); }
.diagram .arrow { color: var(--muted); font-size: 13px; text-align: center; }
.diagram .arrow:empty::before { content: "→"; font-size: 16px; }
.diagram.col .arrow:empty::before { content: "↓"; }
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
      <div ref={hostRef} className="hb-html" />
      {tall && (
        <button type="button" className="btn hb-html-more" onClick={() => setExpanded(!expanded)}>
          {expanded ? "Show less" : "Show all"}
        </button>
      )}
    </div>
  );
}
