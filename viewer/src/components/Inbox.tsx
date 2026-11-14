import { useEffect, useRef, useState } from "react";
import { ArrowLeft, Check, ChevronDown, ChevronLeft, ChevronRight, ChevronUp, FileText, Send } from "lucide-react";
import { postHandbackReply, setHandbackDismissed } from "../api";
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
/** Done is long and rarely reread: the rest sits behind "Show more". */
const DONE_SHOWN = 5;
/** Where the list and the open handback sit side by side. Matches the CSS. */
const WIDE = "(min-width: 800px)";

/** Open and waiting on the user: what the Inbox button counts. */
export function needsYou(handback: Handback): boolean {
  return handback.state === "open" && NEEDS_YOU.has(handback.status);
}

/** Agents report themselves as "claude-code", "Claude Code", "codex"…: show one name each. */
function agentName(agent: string | undefined): string | undefined {
  if (!agent) return undefined;
  // Some add a label after the name ("claude-code routine-short"): keep it.
  const match = /^(claude[-_ ]code|claude|codex)\b(.*)$/i.exec(agent.trim());
  if (!match) return agent;
  const name = match[1]!.toLowerCase().startsWith("codex") ? "Codex" : "Claude Code";
  return name + (match[2] ?? "");
}

/** "6 images, 1 video": what's on the card, for the row. */
function mediaCount(h: Handback): string {
  const media = h.media ?? [];
  const images = media.filter((m) => m.type === "image").length;
  const videos = media.length - images;
  return [images ? `${images} image${images === 1 ? "" : "s"}` : "", videos ? `${videos} video${videos === 1 ? "" : "s"}` : ""]
    .filter(Boolean)
    .join(", ");
}

function origin(h: Handback): string {
  return [h.projectName, agentName(h.agent)].filter(Boolean).join(" · ");
}

function replyState(reply: HandbackReply): string {
  if (reply.readAt) return "The agent read it";
  if (reply.deliveredAt) return "Sent to the agent";
  return "Waiting to reach the agent";
}

function useWide(): boolean {
  const [wide, setWide] = useState(() => window.matchMedia(WIDE).matches);
  useEffect(() => {
    const query = window.matchMedia(WIDE);
    const onChange = () => setWide(query.matches);
    query.addEventListener("change", onChange);
    return () => query.removeEventListener("change", onChange);
  }, []);
  return wide;
}

/** Keys for the open handback on a keyboard; ignored while typing. */
function useInboxKeys(enabled: boolean, onMove: (step: number) => void, detail: React.RefObject<HTMLElement>) {
  useEffect(() => {
    if (!enabled) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      const target = e.target as HTMLElement | null;
      // Typing needs every key. A focused row, button or link keeps Enter for
      // itself, but j/k and 1–4 still work, so the list can be driven from it.
      if (target?.closest("input, textarea, select, [contenteditable]")) return;
      // A list row is the exception: it is already open, so Enter sends from it.
      if (e.key === "Enter" && target?.closest("button, a, summary") && !target.closest(".ib-row")) return;
      const root = detail.current;
      if (e.key === "j") onMove(1);
      else if (e.key === "k") onMove(-1);
      else if (/^[1-4]$/.test(e.key) && root) {
        // The first question still waiting for an answer.
        const options = root.querySelectorAll<HTMLButtonElement>(".hb-ask.open .hb-option");
        options[Number(e.key) - 1]?.click();
      } else if (e.key === "Enter" && root) {
        const send = root.querySelector<HTMLButtonElement>(".hb-ask.open .hb-send:not(:disabled)");
        if (!send) return;
        send.click();
      } else return;
      e.preventDefault();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [enabled, onMove, detail]);
}

export function Inbox(props: {
  handbacks: Handback[] | null;
  /** `/inbox/:id`: the handback that is open. */
  focusId?: string;
  error: string | null;
  onBack: () => void;
  /** Open a handback, or go back to the list with `undefined`. `replace` keeps j/k out of history. */
  onSelect: (id: string | undefined, replace?: boolean) => void;
  onOpenReport: (handback: Handback) => void;
  onReplied: () => void;
}) {
  const wide = useWide();
  const all = props.handbacks ?? [];
  // Replaced handbacks stay hidden unless a link points at one.
  const visible = all.filter((h) => h.state !== "superseded");
  const waiting = visible.filter(needsYou);
  const answered = visible.filter((h) => h.state === "answered");
  const done = visible.filter((h) => !needsYou(h) && h.state !== "answered");
  const [showAllDone, setShowAllDone] = useState(false);
  const doneShown = showAllDone ? done : done.slice(0, DONE_SHOWN);
  const order = [...waiting, ...answered, ...doneShown];

  const linked = props.focusId ? all.find((h) => h.id === props.focusId) : undefined;
  // On a wide screen something is always open: the first thing that needs you.
  const open = linked ?? (wide && !props.focusId ? order[0] : undefined);
  const index = open ? order.findIndex((h) => h.id === open.id) : -1;
  const move = (step: number) => {
    const next = order[index + step] ?? (index === -1 ? order[0] : undefined);
    if (next) props.onSelect(next.id, true);
  };
  const detailRef = useRef<HTMLElement>(null);
  useInboxKeys(wide && !!open, move, detailRef);

  // A new handback opened: start it at the top, and keep its row in view.
  useEffect(() => {
    if (!open) return;
    detailRef.current?.scrollTo({ top: 0 });
    if (!wide) window.scrollTo({ top: 0 });
    else {
      const row = document.getElementById(`hb-row-${open.id}`);
      // Focus follows j/k when it was in the list, so Tab and Enter act on the new row.
      if (document.activeElement?.closest(".ib-list")) row?.focus({ preventScroll: true });
      row?.scrollIntoView({ block: "nearest" });
    }
  }, [open?.id, wide]);

  const row = (h: Handback) => (
    <InboxRow
      key={h.id}
      handback={h}
      selected={h.id === open?.id}
      onSelect={() => props.onSelect(h.id, wide)}
    />
  );
  const loaded = props.handbacks !== null;
  const missing = loaded && !!props.focusId && !linked;

  // Dismiss moves on to the next thing waiting (the list, on a phone) and
  // offers Undo for a few seconds, so a mis-tap costs nothing.
  const [undo, setUndo] = useState<{ id: string; title: string } | null>(null);
  const [dismissError, setDismissError] = useState<string | null>(null);
  useEffect(() => {
    if (!undo) return;
    const timer = window.setTimeout(() => setUndo(null), 6000);
    return () => window.clearTimeout(timer);
  }, [undo]);
  const dismiss = async (h: Handback, dismissed: boolean) => {
    setDismissError(null);
    try {
      await setHandbackDismissed(h.id, dismissed);
    } catch (e) {
      setDismissError((e as Error).message);
      return;
    }
    props.onReplied();
    if (!dismissed) {
      setUndo(null);
      return;
    }
    setUndo({ id: h.id, title: h.title });
    const next = waiting.find((w) => w.id !== h.id);
    if (wide && next) props.onSelect(next.id, true);
    else props.onSelect(undefined);
  };

  return (
    <div className={"ib" + (props.focusId ? " ib-has-open" : "")}>
      <header className="ib-head">
        <button type="button" className="icon-btn" onClick={props.onBack} aria-label="Back to artifacts">
          <ArrowLeft size={20} strokeWidth={2} aria-hidden="true" />
        </button>
        <h1>Inbox</h1>
        {loaded && (
          waiting.length
            ? <span className="ib-chip ib-chip-lg">{waiting.length} need you</span>
            : <span className="ib-quiet">nothing waiting</span>
        )}
      </header>

      <div className="ib-body">
        <nav className="ib-list" aria-label="Handbacks">
          {props.error && <p className="ib-message error">{props.error}</p>}
          {!props.error && loaded && visible.length === 0 && (
            <div className="ib-message">
              <p>No handbacks yet. Agents post one when they finish or need you.</p>
              <p className="mono">artifacts handback hb.json --html card.html</p>
            </div>
          )}
          {waiting.length > 0 && (
            <section aria-labelledby="ib-needs">
              <h2 id="ib-needs" className="ib-sec">Needs you · {waiting.length}</h2>
              <div className="ib-group">{waiting.map(row)}</div>
            </section>
          )}
          {answered.length > 0 && (
            <section aria-labelledby="ib-answered">
              <h2 id="ib-answered" className="ib-sec">You answered · {answered.length}</h2>
              <div className="ib-group">{answered.map(row)}</div>
            </section>
          )}
          {done.length > 0 && (
            <section aria-labelledby="ib-done">
              <h2 id="ib-done" className="ib-sec">Done · {done.length}</h2>
              <div className="ib-group">
                {doneShown.map(row)}
                {done.length > DONE_SHOWN && (
                  <button type="button" className="ib-more" onClick={() => setShowAllDone(!showAllDone)}>
                    {showAllDone ? "Show fewer" : `Show ${done.length - DONE_SHOWN} more`}
                  </button>
                )}
              </div>
            </section>
          )}
        </nav>

        <main className="ib-detail" ref={detailRef}>
          {missing && (
            <div className="ib-message">
              <p>That handback isn't here any more.</p>
              <button type="button" className="btn" onClick={() => props.onSelect(undefined)}>Back to the Inbox</button>
            </div>
          )}
          {open && (
            <HandbackDetail
              key={open.id}
              handback={open}
              position={index === -1 ? undefined : { index, total: order.length }}
              onPrev={index > 0 ? () => move(-1) : undefined}
              onNext={index < order.length - 1 ? () => move(1) : undefined}
              onClose={() => props.onSelect(undefined)}
              keys={wide}
              onOpenReport={props.onOpenReport}
              onReplied={props.onReplied}
              onDismiss={(dismissed) => void dismiss(open, dismissed)}
              dismissError={dismissError}
            />
          )}
        </main>
      </div>

      {undo && (
        <div className="ib-toast" role="status">
          <span>Dismissed “{undo.title}”</span>
          <button
            type="button"
            onClick={() => {
              const target = all.find((h) => h.id === undo.id);
              if (target) void dismiss(target, false);
            }}
          >
            Undo
          </button>
        </div>
      )}
    </div>
  );
}

function InboxRow(props: { handback: Handback; selected: boolean; onSelect: () => void }) {
  const h = props.handback;
  const waiting = needsYou(h);
  const answered = h.state === "answered";
  const href = `/inbox/${encodeURIComponent(h.id)}`;
  const onClick = (e: React.MouseEvent) => {
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.button !== 0) return;
    e.preventDefault();
    props.onSelect();
  };
  const className = "ib-row" + (props.selected ? " selected" : "");

  if (!waiting && !answered) {
    return (
      <a id={`hb-row-${h.id}`} href={href} className={className + " ib-row-done"} onClick={onClick} aria-current={props.selected || undefined}>
        {h.status === "failed" && <span className="ib-chip ib-chip-bad">Failed</span>}
        {h.state === "dismissed" && <span className="ib-chip ib-chip-quiet">Dismissed</span>}
        <span className="ib-title">{h.title}</span>
        <RelativeTime iso={h.createdAt} className="ib-age" short />
      </a>
    );
  }

  const unanswered = h.asks.filter((a) => !h.replies.some((r) => r.askId === a.id));
  const lastReply = h.replies.at(-1);
  const lastAsk = lastReply ? h.asks.find((a) => a.id === lastReply.askId) : undefined;
  const chosen = lastReply?.optionId && lastAsk && lastAsk.kind !== "text"
    ? lastAsk.options.find((o) => o.id === lastReply.optionId)?.label
    : undefined;

  return (
    <a id={`hb-row-${h.id}`} href={href} className={className} onClick={onClick} aria-current={props.selected || undefined}>
      <span className={"ib-mark" + (waiting ? "" : " ok")} aria-hidden="true">
        {waiting
          ? <svg width="10" height="10" viewBox="0 0 8 8"><path d="M4 0 8 4 4 8 0 4z" fill="currentColor" /></svg>
          : <Check size={16} strokeWidth={2.5} />}
      </span>
      <span className="ib-row-body">
        <span className="ib-line1">
          <span className={"ib-title" + (answered ? " ib-title-quiet" : "")}>{h.title}</span>
          <RelativeTime iso={h.createdAt} className="ib-age" short />
        </span>
        {waiting ? (
          <span className="ib-ask">
            <span className="ib-chip">{STATUS_LABEL[h.status]}</span>
            <span className="ib-ask-text">
              {unanswered[0]?.question ?? h.summary}
              {unanswered.length > 1 ? ` +${unanswered.length - 1}` : ""}
            </span>
          </span>
        ) : lastReply && (
          <span className="ib-ask">
            <span className="ib-ask-text">
              You: {chosen ? <strong>{chosen}</strong> : null}
              {chosen && lastReply.text ? " · " : null}
              {lastReply.text ? `“${lastReply.text}”` : null}
              {` · ${replyState(lastReply).toLowerCase()}`}
            </span>
          </span>
        )}
        {waiting && <span className="ib-meta">{[origin(h), mediaCount(h)].filter(Boolean).join(" · ")}</span>}
      </span>
    </a>
  );
}

function Pager(props: { position?: { index: number; total: number }; onPrev?: () => void; onNext?: () => void; keys: boolean }) {
  return (
    <div className="ib-pager">
      {props.position && <span className="ib-count">{props.position.index + 1} of {props.position.total}</span>}
      <button type="button" className="ib-step" onClick={props.onPrev} disabled={!props.onPrev} aria-label={props.keys ? "Previous handback (k)" : "Previous handback"}>
        <ChevronUp size={18} strokeWidth={2} aria-hidden="true" />
      </button>
      <button type="button" className="ib-step" onClick={props.onNext} disabled={!props.onNext} aria-label={props.keys ? "Next handback (j)" : "Next handback"}>
        <ChevronDown size={18} strokeWidth={2} aria-hidden="true" />
      </button>
    </div>
  );
}

function HandbackDetail(props: {
  handback: Handback;
  position?: { index: number; total: number };
  onPrev?: () => void;
  onNext?: () => void;
  onClose: () => void;
  keys: boolean;
  onOpenReport: (h: Handback) => void;
  onReplied: () => void;
  onDismiss: (dismissed: boolean) => void;
  dismissError: string | null;
}) {
  const h = props.handback;
  const report = h.visualEntry;
  const media = h.media ?? [];
  // Media is the result itself, so it gets its own full-width panel above the
  // question; the card HTML and report stay beside it as supporting detail.
  const hasVisual = h.hasHtml || !!report;
  const waiting = needsYou(h);
  const statusClass = waiting ? "" : h.status === "failed" ? " ib-chip-bad" : " ib-chip-quiet";
  const pager = <Pager position={props.position} onPrev={props.onPrev} onNext={props.onNext} keys={props.keys} />;

  return (
    <article className="ib-hb" aria-labelledby={`hb-title-${h.id}`}>
      <div className="ib-hb-bar">
        <button type="button" className="ib-back" onClick={props.onClose}>
          <ChevronLeft size={20} strokeWidth={2} aria-hidden="true" />
          Inbox
        </button>
        {pager}
      </div>

      <div className="ib-hb-head">
        <div className="ib-hb-titles">
          <div className="ib-hb-meta">
            <span className={"ib-chip" + statusClass}>{STATUS_LABEL[h.status]}</span>
            <span className="ib-meta">{origin(h)} · <RelativeTime iso={h.createdAt} /></span>
          </div>
          <h2 id={`hb-title-${h.id}`} className="ib-hb-title">{h.title}</h2>
          <p className="ib-hb-summary">{h.summary}</p>
        </div>
        <div className="ib-hb-pager-wide">{pager}</div>
      </div>

      {h.state === "superseded" && <p className="ib-note">Replaced by a newer handback from this agent.</p>}
      {h.state === "dismissed" && (
        <div className="ib-dismiss">
          <p>You dismissed this. The agent wasn't told; you can still answer it.</p>
          <button type="button" className="btn" onClick={() => props.onDismiss(false)}>Back to Needs you</button>
        </div>
      )}

      {media.length > 0 && (
        <section className="ib-panel" aria-label="Screenshots and recordings">
          <MediaGallery handbackId={h.id} media={media} />
        </section>
      )}

      {(h.asks.length > 0 || hasVisual) && (
        <div className={"ib-hb-grid" + (h.asks.length && hasVisual ? " two" : "")}>
          {h.asks.length > 0 && (
            <section className="ib-panel ib-asks" aria-label="Questions">
              {h.asks.map((ask) => (
                <Ask key={ask.id} handback={h} ask={ask} reply={h.replies.filter((r) => r.askId === ask.id).at(-1)} onReplied={props.onReplied} />
              ))}
            </section>
          )}
          {hasVisual && (
            <section className="ib-panel ib-visual" aria-label="Agent's visual">
              <span className="ib-label">Visual</span>
              {h.hasHtml && <CardHtml handbackId={h.id} />}
              {report && (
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
            </section>
          )}
        </div>
      )}

      {waiting && (
        <div className="ib-dismiss">
          <p>Answered it in the terminal, or nothing to say?</p>
          <button type="button" className="btn" onClick={() => props.onDismiss(true)}>Dismiss</button>
        </div>
      )}
      {props.dismissError && <p className="hb-error">{props.dismissError}</p>}

      {h.did.length > 0 && (
        <details className="ib-panel ib-did">
          <summary>What it did · {h.did.length}</summary>
          <ul className="hb-did">
            {h.did.map((line, i) => <li key={i}><Check size={14} strokeWidth={2.25} aria-hidden="true" />{line}</li>)}
          </ul>
        </details>
      )}

      {h.links.length > 0 && (
        <div className="hb-links">
          {h.links.map((link) => (
            <a key={link.url} className="btn" href={link.url} target="_blank" rel="noreferrer noopener">{link.label}</a>
          ))}
        </div>
      )}

      {props.keys && (
        <p className="ib-keys">
          <kbd>j</kbd><kbd>k</kbd> next and previous
          {waiting && <> · <kbd>1</kbd>–<kbd>4</kbd> pick an option · <kbd>Enter</kbd> send</>}
        </p>
      )}
    </article>
  );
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
    <div className={"hb-ask" + (answerable ? " open" : "")}>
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
          <label className="sr-only" htmlFor={`reply-${handback.id}-${ask.id}`}>Reply to the agent</label>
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

/**
 * The screenshots and recordings the agent attached: usually the result
 * itself, so they lead the visual. Images open full size; videos play inline.
 */
function MediaGallery(props: { handbackId: string; media: NonNullable<Handback["media"]> }) {
  const [open, setOpen] = useState<number | null>(null);
  const src = (i: number) => `/api/handbacks/${encodeURIComponent(props.handbackId)}/media/${i}`;
  const indexed = props.media.map((m, i) => ({ ...m, i }));
  const images = indexed.filter((m) => m.type === "image");
  const videos = indexed.filter((m) => m.type === "video");
  const step = (by: number) => {
    if (open === null) return;
    const at = images.findIndex((m) => m.i === open);
    const next = images[(at + by + images.length) % images.length];
    if (next) setOpen(next.i);
  };

  useEffect(() => {
    if (open === null) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setOpen(null);
      else if (e.key === "ArrowRight") step(1);
      else if (e.key === "ArrowLeft") step(-1);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  return (
    <div className="ib-media">
      {videos.map((m) => (
        <video key={m.i} className="ib-media-video" src={src(m.i)} controls playsInline muted preload="metadata" aria-label={m.name} />
      ))}
      {images.length > 0 && (
        <div className="ib-media-strip" role="list">
          {images.map((m) => (
            <button key={m.i} type="button" role="listitem" className="ib-media-thumb" onClick={() => setOpen(m.i)} aria-label={`Open ${m.name}`}>
              <img src={src(m.i)} alt={m.name} loading="lazy" />
            </button>
          ))}
        </div>
      )}
      {open !== null && (
        <div className="ib-lightbox" role="dialog" aria-modal="true" aria-label={props.media[open]?.name} onClick={() => setOpen(null)}>
          <img src={src(open)} alt={props.media[open]?.name} onClick={(e) => e.stopPropagation()} />
          <div className="ib-lightbox-bar" onClick={(e) => e.stopPropagation()}>
            {images.length > 1 && (
              <button type="button" className="ib-lightbox-btn" onClick={() => step(-1)} aria-label="Previous image">
                <ChevronLeft size={22} aria-hidden="true" />
              </button>
            )}
            <span className="ib-lightbox-name">{props.media[open]?.name}</span>
            {images.length > 1 && (
              <button type="button" className="ib-lightbox-btn" onClick={() => step(1)} aria-label="Next image">
                <ChevronRight size={22} aria-hidden="true" />
              </button>
            )}
            <button type="button" className="ib-lightbox-btn" onClick={() => setOpen(null)}>Close</button>
          </div>
        </div>
      )}
    </div>
  );
}
