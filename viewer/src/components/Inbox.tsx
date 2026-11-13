import { useEffect, useRef, useState } from "react";
import { ArrowLeft, Check, ChevronRight, FileText, Send } from "lucide-react";
import { postHandbackReply } from "../api";
import { ArtifactPreview } from "./Render";
import { CardHtml } from "./CardHtml";
import { RelativeTime } from "./RelativeTime";
import type { Handback, HandbackAsk, HandbackReply, HandbackStatus } from "../types";

const NEEDS_YOU: ReadonlySet<HandbackStatus> = new Set(["decide", "test", "access"]);
const STATUS_LABEL: Record<HandbackStatus, string> = {
  decide: "Decide",
  test: "Test",
  access: "Needs access",
  failed: "Failed",
  fyi: "FYI",
  done: "Done",
};

/** Open and waiting on the user: what the Inbox button counts. */
export function needsYou(handback: Handback): boolean {
  return handback.state === "open" && NEEDS_YOU.has(handback.status);
}

export function Inbox(props: {
  handbacks: Handback[] | null;
  /** The card a link pointed at: scrolled into view once it has loaded. */
  focusId?: string;
  error: string | null;
  onBack: () => void;
  onOpenReport: (handback: Handback) => void;
  onReplied: () => void;
}) {
  // Replaced cards stay hidden unless a link points at one.
  const handbacks = (props.handbacks ?? []).filter((h) => h.state !== "superseded" || h.id === props.focusId);
  const waiting = handbacks.filter(needsYou);
  const rest = handbacks.filter((h) => !needsYou(h));
  const focusFound = !!props.focusId && handbacks.some((h) => h.id === props.focusId);
  const scrolled = useRef(false);
  useEffect(() => {
    // Once only: the 5s poll re-renders, and scrolling back would fight the reader.
    if (!focusFound || scrolled.current) return;
    scrolled.current = true;
    document.getElementById(`hb-${props.focusId}`)?.scrollIntoView({ block: "start" });
  }, [focusFound, props.focusId]);
  // Only cards that need you, or the one a link pointed at, mount their report:
  // an HTML report is an iframe, and the Earlier list can grow long.
  const card = (h: Handback) => (
    <HandbackCard
      key={h.id}
      handback={h}
      focused={h.id === props.focusId}
      preview={needsYou(h) || h.id === props.focusId}
      onOpenReport={props.onOpenReport}
      onReplied={props.onReplied}
    />
  );

  return (
    <div className="feed inbox">
      <header className="feed-head">
        <div className="feed-head-row">
          <button type="button" className="icon-btn" onClick={props.onBack} aria-label="Back to artifacts">
            <ArrowLeft size={20} strokeWidth={1.75} aria-hidden="true" />
          </button>
          <div className="feed-title">
            <h1>Inbox</h1>
            {props.handbacks && (
              <span className="mono secondary">{waiting.length ? `${waiting.length} need you` : "nothing waiting"}</span>
            )}
          </div>
        </div>
      </header>

      <main className="inbox-main">
        {props.error && <div className="feed-message error">{props.error}</div>}
        {props.focusId && props.handbacks && !focusFound && (
          <div className="feed-message">That handback isn't here any more.</div>
        )}
        {!props.error && props.handbacks && handbacks.length === 0 && (
          <div className="feed-message">
            <p>No handbacks yet. Agents post one when they finish or need you.</p>
            <p className="mono">artifacts handback hb.json --visual report.html</p>
          </div>
        )}
        {waiting.length > 0 && (
          <section aria-label="Needs you">
            <h2 className="side-heading">Needs you</h2>
            <div className="cards">
              {waiting.map(card)}
            </div>
          </section>
        )}
        {rest.length > 0 && (
          <section aria-label="Earlier">
            <h2 className="side-heading">Earlier</h2>
            <div className="cards">
              {rest.map(card)}
            </div>
          </section>
        )}
      </main>
    </div>
  );
}

function StatusPill(props: { status: HandbackStatus }) {
  const tone = NEEDS_YOU.has(props.status) ? "wait" : props.status === "failed" ? "fail" : "quiet";
  return (
    <span className={`hb-pill hb-${tone}`}>
      {tone === "wait" && <svg aria-hidden="true" width="8" height="8" viewBox="0 0 8 8"><path d="M4 0 8 4 4 8 0 4z" fill="currentColor" /></svg>}
      {tone === "quiet" && <Check size={12} strokeWidth={2.25} aria-hidden="true" />}
      {tone === "fail" && <span aria-hidden="true">×</span>}
      {STATUS_LABEL[props.status]}
    </span>
  );
}

function HandbackCard(props: {
  handback: Handback;
  focused: boolean;
  preview: boolean;
  onOpenReport: (h: Handback) => void;
  onReplied: () => void;
}) {
  const h = props.handback;
  const report = h.visualEntry;
  // Earlier cards load their visual on request: they can pile up.
  const [showHtml, setShowHtml] = useState(false);
  return (
    <article
      id={`hb-${h.id}`}
      className={"card hb-card" + (h.state === "superseded" ? " hb-old" : "") + (props.focused ? " hb-focused" : "")}
    >
      <div className="hb-top">
        <StatusPill status={h.status} />
        <span className="mono secondary hb-meta">
          {h.projectName}{h.agent ? ` · ${h.agent}` : ""} · <RelativeTime iso={h.createdAt} />
        </span>
      </div>
      <h3 className="hb-title">{h.title}</h3>
      <p className="hb-summary">{h.summary}</p>
      {h.asks.map((ask) => (
        <Ask key={ask.id} handback={h} ask={ask} reply={h.replies.filter((r) => r.askId === ask.id).at(-1)} onReplied={props.onReplied} />
      ))}
      {h.hasHtml && (props.preview || showHtml) && <CardHtml handbackId={h.id} />}
      {h.hasHtml && !props.preview && !showHtml && (
        <button type="button" className="btn hb-html-show" onClick={() => setShowHtml(true)}>Show visual</button>
      )}
      {report && props.preview && (
        <button type="button" className="hb-visual" onClick={() => props.onOpenReport(h)} aria-label={`Open report: ${report.title}`}>
          <span className={"hb-visual-body " + report.type}>
            <ArtifactPreview entry={report} width={720} />
          </span>
          <span className="hb-visual-foot">
            <FileText size={16} strokeWidth={1.75} aria-hidden="true" />
            <span>Open report</span>
            <ChevronRight size={16} strokeWidth={1.75} aria-hidden="true" />
          </span>
        </button>
      )}
      {h.did.length > 0 && (
        <details className="hb-did-wrap">
          <summary>What it did · {h.did.length}</summary>
          <ul className="hb-did">
            {h.did.map((line, i) => <li key={i}><span aria-hidden="true">✓</span>{line}</li>)}
          </ul>
        </details>
      )}
      {h.state === "superseded" && <p className="mono secondary hb-note">Replaced by a newer handback from this agent.</p>}
      {((report && !props.preview) || h.links.length > 0) && (
        <div className="hb-links">
          {report && !props.preview && (
            <button type="button" className="btn" onClick={() => props.onOpenReport(h)}>
              <FileText size={16} strokeWidth={1.75} aria-hidden="true" />
              Open report
            </button>
          )}
          {h.links.map((link) => (
            <a key={link.url} className="btn" href={link.url} target="_blank" rel="noreferrer noopener">{link.label}</a>
          ))}
        </div>
      )}
    </article>
  );
}

function replyState(reply: HandbackReply): string {
  if (reply.readAt) return "The agent read it";
  if (reply.deliveredAt) return "Sent to the agent";
  return "Waiting to reach the agent";
}

function Ask(props: { handback: Handback; ask: HandbackAsk; reply?: HandbackReply; onReplied: () => void }) {
  const { handback, ask, reply } = props;
  const [text, setText] = useState("");
  // Tapping an option only selects it, so a note can go with it. Sending on tap
  // left no way to add one: the card was answered before the note was typed.
  const [selected, setSelected] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const answerable = handback.state !== "superseded" && !reply;
  const options = ask.kind === "text" ? [] : ask.options;
  const chosen = reply?.optionId ? options.find((o) => o.id === reply.optionId) : undefined;
  const marked = chosen?.id ?? selected;
  const canSend = !busy && (selected !== null || text.trim() !== "");

  const send = async (answer: { optionId?: string; text?: string }) => {
    setBusy(true);
    setError(null);
    try {
      await postHandbackReply(handback.id, { askId: ask.id, ...answer });
      setText("");
      setSelected(null);
      props.onReplied();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="hb-ask">
      <p className="hb-question">{ask.question}</p>
      {ask.kind === "steps" && (
        <ol className="hb-steps">{ask.steps.map((step, i) => <li key={i}>{step}</li>)}</ol>
      )}
      {ask.kind === "access" && <p className="hb-need mono">{ask.need}</p>}
      {options.length > 0 && (
        <div className={"hb-options" + (marked ? " has-mark" : "")}>
          {options.map((o) => (
            <button
              key={o.id}
              type="button"
              className={"hb-option" + (o.recommended ? " pick" : "") + (marked === o.id ? " chosen" : "")}
              disabled={!answerable || busy}
              aria-pressed={marked === o.id}
              onClick={() => setSelected(selected === o.id ? null : o.id)}
            >
              {o.recommended && <span className="mono hb-pick">agent's pick</span>}
              <span className="hb-option-label">{o.label}</span>
              {o.detail && <span className="hb-option-detail">{o.detail}</span>}
            </button>
          ))}
        </div>
      )}
      {answerable && (
        <form
          className="hb-reply"
          onSubmit={(e) => {
            e.preventDefault();
            if (canSend) void send({ ...(selected ? { optionId: selected } : {}), ...(text.trim() ? { text } : {}) });
          }}
        >
          <label className="sr-only"htmlFor={`reply-${handback.id}-${ask.id}`}>Reply to the agent</label>
          <input
            id={`reply-${handback.id}-${ask.id}`}
            value={text}
            onChange={(e) => setText(e.target.value)}
            placeholder={options.length ? "Add a note…" : "Reply to the agent…"}
            disabled={busy}
          />
          <button type="submit" className="btn hb-send" disabled={!canSend}>
            <Send size={16} strokeWidth={1.75} aria-hidden="true" />
            Send
          </button>
        </form>
      )}
      {reply && (
        <p className="hb-answered">
          <Check size={14} strokeWidth={2} aria-hidden="true" />
          <span>
            {chosen ? <strong>{chosen.label}</strong> : null}
            {chosen && reply.text ? " · " : null}
            {reply.text}
            <span className="mono secondary"> · {replyState(reply)}</span>
          </span>
        </p>
      )}
      {error && <p className="hb-error">{error}</p>}
    </div>
  );
}
