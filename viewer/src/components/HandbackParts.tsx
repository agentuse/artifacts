import { useEffect, useRef, useState, type ReactNode } from "react";
import { AlertTriangle, ArrowUp, Check, ChevronLeft, ChevronRight, CircleCheck, Info, Leaf, MoveHorizontal, OctagonAlert, X } from "lucide-react";
import { postHandbackReplies, type ReplyAnswer } from "../api";
import { SketchImage } from "./SketchImage";
import type { DiffParagraph, Handback, HandbackAsk, HandbackBlock, HandbackOption, HandbackReply, StepResult } from "../types";

/**
 * The parts a handback is drawn from: the agent's components (blocks), its
 * screenshots, and the question as choice cards or a test checklist. Same
 * shapes as the iPhone app's, after GPT-6's Intelligent UI: the agent picks
 * the component, the Inbox draws it.
 */

export function mediaSrc(handbackId: string, index: number): string {
  return `/api/handbacks/${encodeURIComponent(handbackId)}/media/${index}`;
}

/** `artifacts purge` deleted this file to free space; the handback keeps its place for it. */
export function isPurged(h: Handback, index: number): boolean {
  return !!h.media?.[index]?.purgedAt;
}

function PurgedMedia(props: { name: string; type: "image" | "video" }) {
  return (
    <div className="hbx-purged" role="img" aria-label={`${props.name}: deleted to free space`}>
      <b>{props.type === "video" ? "Video" : "Image"} deleted to free space</b>
      <span>{props.name}</span>
    </div>
  );
}

/** Media a block or option shows in its own place, so the top gallery doesn't repeat it. */
export function mediaShownElsewhere(h: Handback): Set<number> {
  const used = new Set<number>();
  for (const b of h.blocks ?? []) {
    if (b.type === "gallery") b.media.forEach((m) => used.add(m));
    else if (b.type === "compare") used.add(b.before).add(b.after);
    else if (b.type === "items") b.items.forEach((it) => it.media !== undefined && used.add(it.media));
  }
  for (const ask of h.asks) {
    // Only images appear on option buttons. Keep video attachments playable above.
    if (ask.kind !== "text") ask.options.forEach((o) => {
      if (o.media !== undefined && h.media?.[o.media]?.type === "image") used.add(o.media);
    });
  }
  return used;
}

/** Full-screen images, paged with the arrow keys or a horizontal swipe. */
export function Lightbox(props: { handback: Handback; images: number[]; open: number; onOpen: (i: number | null) => void }) {
  const { handback, images, open } = props;
  const name = handback.media?.[open]?.name ?? "";
  const step = (by: number) => {
    const at = images.indexOf(open);
    const next = images[(at + by + images.length) % images.length];
    if (next !== undefined) props.onOpen(next);
  };
  const swipeFrom = useRef<{ x: number; y: number } | null>(null);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") props.onOpen(null);
      else if (e.key === "ArrowRight") step(1);
      else if (e.key === "ArrowLeft") step(-1);
      else return;
      e.preventDefault();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });
  return (
    <div
      className="ib-lightbox"
      role="dialog"
      aria-modal="true"
      aria-label={name}
      onClick={() => props.onOpen(null)}
      onTouchStart={(e) => {
        const t = e.touches[0];
        swipeFrom.current = e.touches.length === 1 && t ? { x: t.clientX, y: t.clientY } : null;
      }}
      onTouchEnd={(e) => {
        const from = swipeFrom.current;
        const t = e.changedTouches[0];
        swipeFrom.current = null;
        if (!from || !t || images.length < 2) return;
        const dx = t.clientX - from.x;
        if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(t.clientY - from.y)) step(dx < 0 ? 1 : -1);
      }}
    >
      <img src={mediaSrc(handback.id, open)} alt={name} onClick={(e) => e.stopPropagation()} />
      <div className="ib-lightbox-bar" onClick={(e) => e.stopPropagation()}>
        {images.length > 1 && (
          <button type="button" className="ib-lightbox-btn" onClick={() => step(-1)} aria-label="Previous image">
            <ChevronLeft size={22} aria-hidden="true" />
          </button>
        )}
        <span className="ib-lightbox-name">{name}</span>
        {images.length > 1 && (
          <button type="button" className="ib-lightbox-btn" onClick={() => step(1)} aria-label="Next image">
            <ChevronRight size={22} aria-hidden="true" />
          </button>
        )}
        <button type="button" className="ib-lightbox-btn" onClick={() => props.onOpen(null)}>Close</button>
      </div>
    </div>
  );
}

/** Videos play inline; images sit in a mosaic (one wide, two side by side, three as one big and two stacked). */
export function Mosaic(props: { handback: Handback; media: number[]; onOpen: (i: number) => void; caption?: string }) {
  const all = props.handback.media ?? [];
  const items = props.media.filter((i) => all[i]);
  const gone = items.filter((i) => all[i]!.purgedAt);
  const live = items.filter((i) => !all[i]!.purgedAt);
  const videos = live.filter((i) => all[i]!.type === "video");
  const images = live.filter((i) => all[i]!.type === "image");
  const shown = images.slice(0, 3);
  const more = images.length - shown.length;
  return (
    <figure className="hbx-figure">
      {videos.map((i) => (
        <video key={i} className="hbx-video" src={mediaSrc(props.handback.id, i)} controls playsInline preload="metadata" aria-label={all[i]!.name} />
      ))}
      {shown.length > 0 && (
        <div className={`hbx-mosaic n${shown.length}`}>
          {shown.map((i, k) => (
            <button key={i} type="button" className="hbx-tile" onClick={() => props.onOpen(i)} aria-label={`Open ${all[i]!.name}`}>
              <img src={mediaSrc(props.handback.id, i)} alt={all[i]!.name} loading="lazy" />
              {more > 0 && k === shown.length - 1 && <span className="hbx-more">+{more}</span>}
            </button>
          ))}
        </div>
      )}
      {gone.map((i) => <PurgedMedia key={i} name={all[i]!.name} type={all[i]!.type} />)}
      {props.caption && <figcaption className="hbx-cap">{props.caption}</figcaption>}
    </figure>
  );
}

/**
 * Two images of the same screen: before on the left, after on the right. Only
 * the handle drags, so a touch on the image scrolls or does nothing, never
 * jumps the line.
 */
function CompareSlider(props: { handback: Handback; before: number; after: number; caption?: string }) {
  const [at, setAt] = useState(50);
  const box = useRef<HTMLDivElement>(null);
  const drag = useRef(false);
  const clamp = (v: number) => Math.min(100, Math.max(0, v));
  const move = (x: number) => {
    const r = box.current?.getBoundingClientRect();
    if (r) setAt(clamp(((x - r.left) / r.width) * 100));
  };
  const onKey = (e: React.KeyboardEvent) => {
    const step = { ArrowLeft: -5, ArrowDown: -5, ArrowRight: 5, ArrowUp: 5 }[e.key];
    if (step === undefined) return;
    e.preventDefault();
    setAt((v) => clamp(v + step));
  };
  const name = (i: number) => props.handback.media?.[i]?.name ?? "";
  return (
    <figure className="hbx-figure">
      <div ref={box} className="hbx-compare">
        <img src={mediaSrc(props.handback.id, props.after)} alt={`After: ${name(props.after)}`} draggable={false} />
        <img className="hbx-before" src={mediaSrc(props.handback.id, props.before)} alt={`Before: ${name(props.before)}`} draggable={false} style={{ clipPath: `inset(0 ${100 - at}% 0 0)` }} />
        <span className="hbx-line" style={{ left: `${at}%` }} />
        <span
          className="hbx-knob"
          role="slider"
          tabIndex={0}
          aria-label="Compare before and after"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={Math.round(at)}
          aria-valuetext={`${Math.round(at)}% before`}
          style={{ left: `${at}%` }}
          onKeyDown={onKey}
          onPointerDown={(e) => { drag.current = true; e.currentTarget.setPointerCapture(e.pointerId); }}
          onPointerMove={(e) => drag.current && move(e.clientX)}
          onPointerUp={() => { drag.current = false; }}
          onPointerCancel={() => { drag.current = false; }}
        >
          <MoveHorizontal size={16} strokeWidth={2.25} aria-hidden="true" />
        </span>
        <span className="hbx-tag l">Before</span>
        <span className="hbx-tag r">After</span>
      </div>
      <figcaption className="hbx-cap">{props.caption ? `${props.caption} · ` : ""}Drag the handle to compare.</figcaption>
    </figure>
  );
}

type DiffRow =
  | { kind: "para"; index: number; context: boolean }
  | { kind: "fold"; from: number; count: number }
  | { kind: "removed"; from: number; count: number; words: number };

/** A rewrite removes many paragraphs at once; past this many in a row they fold, so the new text comes first. */
const FOLD_REMOVED = 3;
const wordsIn = (text: string) => text.split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w)).length;

/**
 * Changed paragraphs, each with one unchanged neighbour either side (dimmed)
 * for context; longer unchanged stretches fold into a button, so a long
 * script with two edits reads in a glance. Long runs of removed paragraphs
 * fold too, behind a button that says how much went.
 */
function diffRows(paragraphs: DiffParagraph[], open: Set<number>): DiffRow[] {
  const changed = (k: number) => paragraphs[k] !== undefined && paragraphs[k]!.kind !== "same";
  const near = (i: number) => changed(i - 1) || changed(i + 1);
  const rows: DiffRow[] = [];
  let i = 0;
  while (i < paragraphs.length) {
    let dels = i;
    while (dels < paragraphs.length && paragraphs[dels]!.kind === "del" && !open.has(dels)) dels++;
    if (dels - i >= FOLD_REMOVED) {
      const words = paragraphs.slice(i, dels).reduce((n, p) => n + (p.kind === "del" ? wordsIn(p.text) : 0), 0);
      rows.push({ kind: "removed", from: i, count: dels - i, words });
      i = dels;
      continue;
    }
    if (paragraphs[i]!.kind !== "same" || near(i) || open.has(i)) {
      rows.push({ kind: "para", index: i, context: paragraphs[i]!.kind === "same" });
      i++;
      continue;
    }
    let end = i;
    while (end < paragraphs.length && paragraphs[end]!.kind === "same" && !near(end) && !open.has(end)) end++;
    if (end - i === 1) rows.push({ kind: "para", index: i, context: true });
    else rows.push({ kind: "fold", from: i, count: end - i });
    i = end;
  }
  return rows;
}

function DiffBlock(props: { block: Extract<HandbackBlock, { type: "diff" }> }) {
  const { title, note, removed, added, paragraphs } = props.block;
  const [open, setOpen] = useState<Set<number>>(new Set());
  const unchanged = removed === 0 && added === 0;
  const rows = unchanged ? [] : diffRows(paragraphs, open);
  return (
    <section className="hbx-diff" aria-label={title ? `Changes to ${title}` : "Changes"}>
      <div className="hbx-diff-hd">
        <h3 className="hbx-h">{title ?? "Changes"}</h3>
        {!unchanged && (
          <span className="hbx-diff-n" aria-label={`${removed} words removed, ${added} words added`}>
            <span className="del">−{removed}</span> <span className="ins">+{added}</span> words
          </span>
        )}
      </div>
      {note && <p className="hbx-diff-note">{note}</p>}
      <div className="hbx-diff-body">
        {unchanged && <p className="hbx-diff-same">No changes.</p>}
        {rows.map((row) => {
          if (row.kind === "fold" || row.kind === "removed") {
            return (
              <button
                key={`f${row.from}`}
                type="button"
                className={"hbx-diff-fold" + (row.kind === "removed" ? " removed" : "")}
                onClick={() => setOpen((prev) => new Set([...prev, ...Array.from({ length: row.count }, (_, k) => row.from + k)]))}
              >
                {row.kind === "removed" ? `${row.count} paragraphs removed (${row.words} words)` : `${row.count} unchanged paragraphs`}
              </button>
            );
          }
          const p = paragraphs[row.index]!;
          if (p.kind === "edit") {
            return (
              <p key={row.index} className="hbx-diff-p edit">
                {p.parts.map((part, k) =>
                  part.op === "del" ? <del key={k}>{part.text}</del> : part.op === "ins" ? <ins key={k}>{part.text}</ins> : <span key={k}>{part.text}</span>,
                )}
              </p>
            );
          }
          if (p.kind === "del") return <p key={row.index} className="hbx-diff-p del"><span className="sr-only">Removed: </span><del>{p.text}</del></p>;
          if (p.kind === "ins") return <p key={row.index} className="hbx-diff-p ins"><span className="sr-only">Added: </span><ins>{p.text}</ins></p>;
          return <p key={row.index} className={"hbx-diff-p same" + (row.context ? " ctx" : "")}>{p.text}</p>;
        })}
      </div>
    </section>
  );
}

const CALLOUT_ICON = { info: Info, good: CircleCheck, warn: AlertTriangle, bad: OctagonAlert } as const;

function Block(props: { handback: Handback; block: HandbackBlock; onOpen: (i: number) => void }) {
  const { block: b, handback: h } = props;
  switch (b.type) {
    case "text":
      return (
        <section className="hbx-text">
          {b.title && <h3 className="hbx-h">{b.title}</h3>}
          {b.body.split(/\n{2,}/).map((p, i) => <p key={i}>{p}</p>)}
        </section>
      );
    case "gallery":
      return <Mosaic handback={h} media={b.media} caption={b.caption} onOpen={props.onOpen} />;
    case "compare":
      if ([b.before, b.after].some((i) => isPurged(h, i) || h.media?.[i]?.type === "video")) {
        return <Mosaic handback={h} media={[...new Set([b.before, b.after])]} caption={b.caption} onOpen={props.onOpen} />;
      }
      return <CompareSlider handback={h} before={b.before} after={b.after} caption={b.caption} />;
    case "stats":
      return (
        <div className={`hbx-stats n${b.items.length}`}>
          {b.items.map((s, i) => (
            <div key={i} className="hbx-stat">
              <div className="hbx-stat-n">
                {s.was && <s aria-label={`was ${s.was}`}>{s.was}</s>}
                <span>{s.value}</span>
                {s.change && <em className={s.tone ?? ""}>{s.change}</em>}
              </div>
              <div className="hbx-stat-k">{s.label}</div>
            </div>
          ))}
        </div>
      );
    case "bars": {
      const max = Math.max(...b.items.map((it) => it.value), 0) || 1;
      return (
        <section>
          {b.title && <h3 className="hbx-h">{b.title}</h3>}
          <div className="hbx-bars" role="list">
            {b.items.map((it, i) => (
              <div key={i} className={"hbx-bar" + (it.highlight ? " hl" : "")} role="listitem">
                <span className="hbx-bar-l">{it.label}</span>
                <span className="hbx-track" aria-hidden="true"><span style={{ width: `${Math.max(2, (it.value / max) * 100)}%` }} /></span>
                <span className="hbx-bar-v">{it.display ?? it.value.toLocaleString()}</span>
              </div>
            ))}
          </div>
        </section>
      );
    }
    case "items":
      return (
        <div className="hbx-items" role="list">
          {b.items.map((it, i) => (
            <div key={i} className="hbx-item" role="listitem">
              {it.media !== undefined && h.media?.[it.media] && !isPurged(h, it.media) && (
                h.media[it.media]!.type === "video" ? (
                  <video className="hbx-item-video" src={mediaSrc(h.id, it.media)} controls playsInline preload="metadata" aria-label={it.title} />
                ) : (
                  <button type="button" className="hbx-item-img" onClick={() => props.onOpen(it.media!)} aria-label={`Open ${it.title}`}>
                    <img src={mediaSrc(h.id, it.media)} alt="" loading="lazy" />
                  </button>
                )
              )}
              <b>{it.title}</b>
              {it.text && <span>{it.text}</span>}
              {it.recommended && <Recommended />}
            </div>
          ))}
        </div>
      );
    case "facts":
      return (
        <dl className="hbx-facts">
          {b.items.map((it, i) => <div key={i}><dt>{it.label}</dt><dd>{it.value}</dd></div>)}
        </dl>
      );
    case "timeline":
      return (
        <section>
          {b.title && <h3 className="hbx-h">{b.title}</h3>}
          <ol className="hbx-timeline">
            {b.items.map((it, i) => <li key={i}>{it.text}{it.when && <small>{it.when}</small>}</li>)}
          </ol>
        </section>
      );
    case "diff":
      return <DiffBlock block={b} />;
    case "callout": {
      const Icon = CALLOUT_ICON[b.tone];
      return (
        <div className={`hbx-callout ${b.tone}`} role={b.tone === "bad" || b.tone === "warn" ? "note" : undefined}>
          <Icon size={20} strokeWidth={2} aria-hidden="true" />
          <div><b>{b.title}</b>{b.text && <span>{b.text}</span>}</div>
        </div>
      );
    }
  }
}

export function Blocks(props: { handback: Handback; onOpen: (i: number) => void }) {
  const blocks = props.handback.blocks ?? [];
  if (!blocks.length) return null;
  return <>{blocks.map((b, i) => <Block key={i} handback={props.handback} block={b} onOpen={props.onOpen} />)}</>;
}

/** "Waiting to reach the agent" and so on, under your answer. */
export function replyState(reply: HandbackReply): string {
  if (reply.readAt) return "The agent read it";
  if (reply.deliveredAt) return "Sent to the agent";
  return "Waiting to reach the agent";
}

function Recommended() {
  return (
    <span className="hbx-rec">
      <Leaf size={13} strokeWidth={1.8} aria-hidden="true" />
      Recommended
    </span>
  );
}

function OptionCard(props: { handback: Handback; option: HandbackOption; marked: boolean; disabled: boolean; onPick: () => void; onOpen: (i: number) => void }) {
  const { option: o, handback: h } = props;
  const thumb = o.media !== undefined && h.media?.[o.media]?.type === "image" && !isPurged(h, o.media) ? o.media : undefined;
  return (
    <div className={"hbx-card" + (props.marked ? " chosen" : "")}>
      <button
        type="button"
        className="hb-option hbx-card-btn"
        aria-pressed={props.marked}
        disabled={props.disabled}
        onClick={props.onPick}
      >
        <span className="hbx-card-tx">
          <span className="hbx-card-h">
            <span className="hb-option-label">{o.label}</span>
          </span>
          {o.recommended && <Recommended />}
          {o.detail && <span className="hbx-card-d">{o.detail}</span>}
          {(o.pros?.length || o.cons?.length) ? (
            <span className="hbx-pc">
              {o.pros?.map((p, i) => <span key={`p${i}`} className="p"><i aria-label="For">+</i>{p}</span>)}
              {o.cons?.map((c, i) => <span key={`c${i}`} className="m"><i aria-label="Against">−</i>{c}</span>)}
            </span>
          ) : null}
        </span>
        <span className="hbx-radio" aria-hidden="true">
          {props.marked && <Check size={14} strokeWidth={2.6} />}
        </span>
      </button>
      {thumb !== undefined && (
        <button type="button" className="hbx-card-thumb" onClick={() => props.onOpen(thumb)} aria-label={`Open ${h.media![thumb]!.name}`}>
          <img src={mediaSrc(h.id, thumb)} alt="" loading="lazy" />
        </button>
      )}
    </div>
  );
}

const DEFAULT_STEP_IDS = ["passed", "failed"];

export interface AskDraft {
  selected: string | null;
  text: string;
  marks: (StepResult | null)[];
}

/** A test checklist asks whether each step works; a todo one, whether the user got each action done. */
const TEST_WORDS = {
  works: "Works",
  broken: "Broken",
  note: "What broke? (optional)",
  allWorks: "Everything works",
  someBroken: (steps: string) => `Step ${steps} broken`,
};
const TODO_WORDS: typeof TEST_WORDS = {
  works: "Done",
  broken: "Stuck",
  note: "Where did you get stuck? (optional)",
  allWorks: "All done",
  someBroken: (steps: string) => `Stuck on step ${steps}`,
};

function emptyDraft(ask: HandbackAsk): AskDraft {
  return { selected: null, text: "", marks: ask.kind === "steps" ? ask.steps.map(() => null) : [] };
}

/** The default Passed/Failed are what a checklist itself answers; anything else the agent offered is still a choice to make. */
function derivedChecklist(ask: HandbackAsk): boolean {
  return ask.kind === "steps" && ask.options.every((o) => DEFAULT_STEP_IDS.includes(o.id));
}

function draftReady(ask: HandbackAsk, d: AskDraft): boolean {
  return ask.kind === "steps" ? d.marks.every((m) => m !== null) : d.selected !== null || d.text.trim() !== "";
}

function draftAnswer(ask: HandbackAsk, d: AskDraft): ReplyAnswer {
  const optionId = derivedChecklist(ask) ? (d.marks.includes("broken") ? "failed" : "passed") : d.selected ?? undefined;
  return {
    askId: ask.id,
    ...(optionId && (ask.kind === "text" || ask.options.some((o) => o.id === optionId)) ? { optionId } : {}),
    ...(d.text.trim() ? { text: d.text } : {}),
    ...(ask.kind === "steps" ? { steps: d.marks as StepResult[] } : {}),
  };
}

/**
 * Every question of a handback with one Send. Answers go together, so the
 * agent is woken once with all of them instead of starting on the first
 * while the rest are still being picked. With one question left the Send
 * sits beside its note, as a chat composer would.
 */
export function Answers(props: { handback: Handback; onReplied: () => void; onOpen: (i: number) => void }) {
  const { handback } = props;
  const [drafts, setDrafts] = useState<Record<string, AskDraft>>({});
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const replyFor = (ask: HandbackAsk) => handback.replies.filter((r) => r.askId === ask.id).at(-1);
  const pending = handback.state === "superseded" ? [] : handback.asks.filter((ask) => !replyFor(ask));
  const draftOf = (ask: HandbackAsk) => drafts[ask.id] ?? emptyDraft(ask);
  const ready = pending.filter((ask) => draftReady(ask, draftOf(ask))).length;
  const canSend = !busy && pending.length > 0 && ready === pending.length;
  const checklistOnly = pending.length === 1 && pending[0]!.kind === "steps";

  const send = async () => {
    if (!canSend) return;
    setBusy(true);
    setError(null);
    try {
      await postHandbackReplies(handback.id, pending.map((ask) => draftAnswer(ask, draftOf(ask))));
      setDrafts({});
      props.onReplied();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };

  const sendButton = (
    <button type="submit" className="hb-send hbx-send" disabled={!canSend} aria-label={checklistOnly ? "Send results" : pending.length > 1 ? "Send answers" : "Send"}>
      {checklistOnly ? "Send results" : pending.length > 1 ? "Send answers" : <ArrowUp size={18} strokeWidth={2.5} aria-hidden="true" />}
    </button>
  );

  return (
    <form
      className="hbx-answers"
      onSubmit={(e) => {
        e.preventDefault();
        void send();
      }}
    >
      {handback.asks.map((ask) => (
        <Ask
          key={ask.id}
          handback={handback}
          ask={ask}
          reply={replyFor(ask)}
          draft={draftOf(ask)}
          onDraft={(patch) => setDrafts((prev) => ({ ...prev, [ask.id]: { ...(prev[ask.id] ?? emptyDraft(ask)), ...patch } }))}
          busy={busy}
          sendButton={pending.length === 1 ? sendButton : null}
          onOpen={props.onOpen}
        />
      ))}
      {pending.length > 1 && (
        <div className="hbx-sendall">
          <span>{ready === pending.length ? "Ready to send" : `${ready} of ${pending.length} answered`}</span>
          {sendButton}
        </div>
      )}
      {error && <p className="hb-error">{error}</p>}
    </form>
  );
}

/**
 * One question: options as cards, a steps ask as a checklist marked step by
 * step. Picking only selects, so a note can go with it; Answers sends.
 */
function Ask(props: {
  handback: Handback;
  ask: HandbackAsk;
  reply?: HandbackReply;
  draft: AskDraft;
  onDraft: (patch: Partial<AskDraft>) => void;
  busy: boolean;
  sendButton: ReactNode;
  onOpen: (i: number) => void;
}) {
  const { handback, ask, reply, draft, busy } = props;
  const { text, selected, marks } = draft;
  const answerable = handback.state !== "superseded" && !reply;
  const checklist = ask.kind === "steps";
  const words = ask.kind === "steps" && ask.checklist === "todo" ? TODO_WORDS : TEST_WORDS;
  const derived = derivedChecklist(ask);
  const options = ask.kind === "text" || derived ? [] : ask.options;
  const chosen = reply?.optionId && ask.kind !== "text" ? ask.options.find((o) => o.id === reply.optionId) : undefined;
  const marked = chosen?.id ?? selected;
  const shownMarks: (StepResult | null)[] = reply?.steps ?? marks;
  const done = shownMarks.filter((m) => m !== null).length;
  const broken = shownMarks.map((m, i) => (m === "broken" ? i + 1 : 0)).filter(Boolean);

  return (
    <section className={"hb-ask hbx-ask" + (answerable ? " open" : "")} aria-label={ask.question}>
      {!checklist && <h3 className="hbx-q">{ask.question}</h3>}
      {ask.kind === "access" && <p className="hb-need mono">{ask.need}</p>}
      {checklist && (
        <div className="hbx-check">
          <div className="hbx-check-hd">
            <b>{ask.question}</b>
            <span>{done} of {ask.steps.length}</span>
          </div>
          <div className="hbx-prog" aria-hidden="true"><i style={{ width: `${(done / ask.steps.length) * 100}%` }} /></div>
          <ol>
            {ask.steps.map((step, i) => {
              const m = shownMarks[i];
              return (
                <li key={i} className={m ?? ""}>
                  <span className="hbx-step-n" aria-hidden="true">{i + 1}</span>
                  <span className="hbx-step-s">{step}</span>
                  {answerable && (
                    <span className="hbx-step-acts" role="group" aria-label={`Step ${i + 1}`}>
                      {(["works", "broken"] as const).map((r) => (
                        <button
                          key={r}
                          type="button"
                          className={r + (m === r ? " on" : "")}
                          aria-pressed={m === r}
                          disabled={busy}
                          onClick={() => props.onDraft({ marks: marks.map((x, j) => (j === i ? (x === r ? null : r) : x)) })}
                        >
                          {r === "works" ? <Check size={14} strokeWidth={2.2} aria-hidden="true" /> : <X size={14} strokeWidth={2.2} aria-hidden="true" />}
                          {words[r]}
                        </button>
                      ))}
                    </span>
                  )}
                </li>
              );
            })}
          </ol>
        </div>
      )}
      {options.length > 0 && (
        <div className="hbx-cards">
          {options.map((o) => (
            <OptionCard
              key={o.id}
              handback={handback}
              option={o}
              marked={marked === o.id}
              disabled={!answerable || busy}
              onPick={() => props.onDraft({ selected: selected === o.id ? null : o.id })}
              onOpen={props.onOpen}
            />
          ))}
        </div>
      )}
      {answerable && (
        <div className="hbx-reply">
          <label className="sr-only" htmlFor={`reply-${handback.id}-${ask.id}`}>Note for the agent</label>
          <input
            id={`reply-${handback.id}-${ask.id}`}
            value={text}
            onChange={(e) => props.onDraft({ text: e.target.value })}
            placeholder={checklist ? words.note : options.length ? "Add a note (optional)" : "Reply to the agent"}
            disabled={busy}
          />
          {props.sendButton}
        </div>
      )}
      {reply && (
        <div className="hbx-you">
          <div className="hbx-bubble">
            <i className="hbx-bubble-k">{chosen && (!derived || !reply.steps) ? "You chose" : "Your answer"}</i>
            {chosen && (!derived || !reply.steps) && <b>{chosen.label}</b>}
            {checklist && reply.steps && (
              <b>{broken.length ? words.someBroken(broken.join(", ")) : words.allWorks}</b>
            )}
            {reply.text && <span>{reply.text}</span>}
            {reply.sketch && <SketchImage name={reply.sketch} />}
          </div>
          <span className={"hbx-sent" + (reply.deliveredAt || reply.readAt ? " told" : "")}>
            {(reply.deliveredAt || reply.readAt) && <Check size={13} strokeWidth={2.2} aria-hidden="true" />}
            {replyState(reply)}
          </span>
        </div>
      )}
    </section>
  );
}
