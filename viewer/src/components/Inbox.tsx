import { useEffect, useRef, useState } from "react";
import { ArrowUpRight, Check, ChevronDown, ChevronLeft, ChevronRight, ChevronUp, FileText } from "lucide-react";
import { deleteHandback, setHandbackDismissed } from "../api";
import { ArtifactPreview } from "./Render";
import { CardHtml } from "./CardHtml";
import { Answers, Blocks, Lightbox, Mosaic, mediaShownElsewhere, replyState } from "./HandbackParts";
import { RelativeTime } from "./RelativeTime";
import { AppTabs, Brand } from "./AppBar";
import type { Handback, HandbackStatus } from "../types";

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

type ListView = "status" | "project" | "updated";
const VIEWS: Array<{ id: ListView; label: string }> = [
  { id: "status", label: "Status" },
  { id: "project", label: "Project" },
  { id: "updated", label: "Updated" },
];
const VIEW_KEY = "artifacts.inbox.view";

function useListView(): [ListView, (view: ListView) => void] {
  const [view, setView] = useState<ListView>(() => {
    const saved = window.localStorage.getItem(VIEW_KEY);
    return VIEWS.some((v) => v.id === saved) ? (saved as ListView) : "status";
  });
  const choose = (next: ListView) => {
    window.localStorage.setItem(VIEW_KEY, next);
    setView(next);
  };
  return [view, choose];
}

const COLLAPSED_KEY = "artifacts.inbox.collapsed";

/** Sections folded to their heading, remembered across visits. */
function useCollapsed(): [ReadonlySet<string>, (id: string) => void] {
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(
    () => new Set((window.localStorage.getItem(COLLAPSED_KEY) ?? "").split(",").filter(Boolean)),
  );
  const toggle = (id: string) => {
    const next = new Set(collapsed);
    if (!next.delete(id)) next.add(id);
    window.localStorage.setItem(COLLAPSED_KEY, [...next].join(","));
    setCollapsed(next);
  };
  return [collapsed, toggle];
}

/** The last time anything happened to it: posted, answered, or set aside. */
function updatedAt(h: Handback): string {
  return [h.createdAt, h.dismissedAt, ...h.replies.map((r) => r.createdAt)]
    .filter((t): t is string => !!t)
    .reduce((a, b) => (b > a ? b : a));
}

const byUpdated = (a: Handback, b: Handback) => updatedAt(b).localeCompare(updatedAt(a));

function dayLabel(iso: string, now: Date): string {
  const day = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const days = Math.round((day(now) - day(new Date(iso))) / 86_400_000);
  if (days <= 0) return "Today";
  if (days === 1) return "Yesterday";
  if (days < 7) return "This week";
  return "Earlier";
}

interface Section {
  id: string;
  title: string;
  items: Handback[];
  /** Status view only: Done shows its first few behind "Show more". */
  folds?: boolean;
}

function groupBy(list: Handback[], key: (h: Handback) => string): Array<[string, Handback[]]> {
  const groups = new Map<string, Handback[]>();
  for (const h of list) groups.set(key(h), [...(groups.get(key(h)) ?? []), h]);
  return [...groups];
}

function sectionsFor(view: ListView, visible: Handback[]): Section[] {
  if (view === "project") {
    return groupBy([...visible].sort(byUpdated), (h) => h.projectName || "No project").map(([name, items]) => ({
      id: `project-${name}`,
      title: name,
      items,
    }));
  }
  if (view === "updated") {
    const now = new Date();
    return groupBy([...visible].sort(byUpdated), (h) => dayLabel(updatedAt(h), now)).map(([title, items]) => ({
      id: `day-${title}`,
      title,
      items,
    }));
  }
  return [
    { id: "needs", title: "Needs you", items: visible.filter(needsYou) },
    { id: "answered", title: "You answered", items: visible.filter((h) => h.state === "answered") },
    { id: "done", title: "Done", items: visible.filter((h) => !needsYou(h) && h.state !== "answered"), folds: true },
  ].filter((s) => s.items.length > 0);
}

const SET_ASIDE: Record<NonNullable<Handback["handledElsewhere"]> | "user", { chip: string; note: string }> = {
  user: { chip: "Dismissed", note: "You dismissed this. The agent wasn't told; you can still answer it." },
  agent_resumed: {
    chip: "Answered in terminal",
    note: "The agent went back to work after posting this, so it was answered in the terminal. You can still answer it here.",
  },
  agent_closed: { chip: "Agent closed", note: "The agent that posted this has closed, so an answer here won't reach it." },
};

function setAside(h: Handback) {
  return SET_ASIDE[h.handledElsewhere ?? "user"];
}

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

/** A desktop Mac, where the Mac app may be installed. Offered only once a Mac app has registered with this viewer, since the link does nothing without one. Browsers like Chrome never hand an https link to it, so the handback offers its own artifacts:// link. */
const IS_MAC = /Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints === 0;

function origin(h: Handback): string {
  return [h.projectName, agentName(h.agent)].filter(Boolean).join(" · ");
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
      if (document.fullscreenElement || e.metaKey || e.ctrlKey || e.altKey) return;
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
        const send = root.querySelector<HTMLButtonElement>(".hbx-answers .hb-send:not(:disabled)");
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
  macApp: boolean;
  /** `/inbox/:id`: the handback that is open. */
  focusId?: string;
  /** Project view: the project whose handbacks are listed; without it, the list of projects. */
  project?: string;
  onOpenProject: (name: string | undefined) => void;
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
  const [view, setView] = useListView();
  const sections = sectionsFor(view, visible);
  const [showAllDone, setShowAllDone] = useState(false);
  const shown = (s: Section) => (s.folds && !showAllDone ? s.items.slice(0, DONE_SHOWN) : s.items);
  const [collapsed, toggleCollapsed] = useCollapsed();
  const isCollapsed = (s: Section) => view !== "project" && collapsed.has(s.id);
  const openProject = view === "project" ? sections.find((s) => s.title === props.project) : undefined;
  const listsProjects = view === "project" && !openProject;
  const listed = openProject ? [openProject] : sections;

  const linked = props.focusId ? all.find((h) => h.id === props.focusId) : undefined;
  // On a wide screen something is always open: the first thing that needs you.
  const open = linked ?? (wide && !props.focusId ? listed[0]?.items[0] : undefined);
  // What j/k step through: the list as shown, plus a collapsed section while the open handback is in it.
  const order = listed.filter((s) => !isCollapsed(s) || s.items.some((h) => h.id === open?.id)).flatMap(shown);
  const index = open ? order.findIndex((h) => h.id === open.id) : -1;
  const move = (step: number) => {
    const next = order[index + step] ?? (index === -1 ? order[0] : undefined);
    if (next) props.onSelect(next.id, true);
  };
  const detailRef = useRef<HTMLElement>(null);
  useInboxKeys(wide && !!open, move, detailRef);

  // A project starts at its top; leaving it returns to its row among the projects.
  const listRef = useRef<HTMLElement>(null);
  const shownProject = useRef(openProject?.id);
  useEffect(() => {
    const left = shownProject.current;
    shownProject.current = openProject?.id;
    if (left === openProject?.id) return;
    if (openProject) {
      listRef.current?.scrollTo({ top: 0 });
      if (!wide) window.scrollTo({ top: 0 });
    } else if (left) {
      document.getElementById(`ib-${left}`)?.scrollIntoView({ block: "center" });
    }
  }, [openProject?.id, wide]);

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
      time={view === "status" ? h.createdAt : updatedAt(h)}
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

  // Delete has its own confirm, so a mis-tap costs nothing, and there is no
  // Undo: it is the "gone for good" the user asked for. It moves on like Dismiss.
  const remove = async (h: Handback) => {
    await deleteHandback(h.id);
    if (undo?.id === h.id) setUndo(null);
    const next = order[index + 1] ?? order[index - 1];
    if (wide && next) props.onSelect(next.id, true);
    else props.onSelect(undefined);
    props.onReplied();
  };

  return (
    <div className={"ib" + (props.focusId ? " ib-has-open" : "")}>
      <header className="ib-head">
        <Brand />
        <AppTabs
          active="inbox"
          inboxCount={loaded ? waiting.length : undefined}
          inboxLabel={loaded ? (waiting.length ? `Inbox, ${waiting.length} need you` : "Inbox, nothing waiting") : "Inbox"}
          artifactsLabel="Back to artifacts"
          onInbox={() => {}}
          onArtifacts={props.onBack}
        />
      </header>

      <div className="ib-body">
        <nav className="ib-list" ref={listRef} aria-label="Handbacks">
          <h1 className="ib-h1">Inbox</h1>
          {props.error && <p className="ib-message error">{props.error}</p>}
          {!props.error && loaded && visible.length === 0 && (
            <div className="ib-message">
              <p>No handbacks yet. Agents post one when they finish or need you.</p>
              <p className="mono">artifacts handback hb.json --html card.html</p>
            </div>
          )}
          {visible.length > 0 && (
            <div className="ib-view" role="radiogroup" aria-label="Group handbacks by">
              {VIEWS.map((v) => (
                <button
                  key={v.id}
                  type="button"
                  role="radio"
                  aria-checked={view === v.id}
                  className={view === v.id ? "on" : undefined}
                  onClick={() => {
                    setView(v.id);
                    if (props.project) props.onOpenProject(undefined);
                  }}
                >
                  {v.label}
                </button>
              ))}
            </div>
          )}
          {listsProjects && sections.length > 0 && (
            <div className="ib-group ib-projects">
              {sections.map((s) => (
                <ProjectRow
                  key={s.id}
                  project={s}
                  selected={wide && s.items.some((h) => h.id === open?.id)}
                  onOpen={() => props.onOpenProject(s.title)}
                />
              ))}
            </div>
          )}
          {openProject && (
            <button type="button" className="ib-back ib-back-projects" onClick={() => props.onOpenProject(undefined)}>
              <ChevronLeft size={18} aria-hidden="true" /> Projects
            </button>
          )}
          {!listsProjects && listed.map((s) => (
            <section key={s.id} aria-labelledby={`ib-sec-${s.id}`}>
              <h2 id={`ib-sec-${s.id}`} className={"ib-sec" + (openProject ? " ib-sec-project" : "")}>
                {openProject ? <SectionName section={s} /> : (
                  <button type="button" className="ib-sec-toggle" aria-expanded={!isCollapsed(s)} onClick={() => toggleCollapsed(s.id)}>
                    <SectionName section={s} />
                    <ChevronDown size={15} aria-hidden="true" />
                  </button>
                )}
              </h2>
              <div className="ib-group" hidden={isCollapsed(s)}>
                {!isCollapsed(s) && shown(s).map(row)}
                {s.folds && s.items.length > DONE_SHOWN && (
                  <button type="button" className="ib-more" onClick={() => setShowAllDone(!showAllDone)}>
                    {showAllDone ? "Show fewer" : `Show ${s.items.length - DONE_SHOWN} more`}
                  </button>
                )}
              </div>
            </section>
          ))}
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
              macApp={props.macApp}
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
              onDelete={() => remove(open)}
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

function SectionName({ section }: { section: Section }) {
  return <><span className="ib-sec-t">{section.title}</span> <span className="ib-sec-n">{section.items.length}</span></>;
}

/** One project in the Project view: how much is in it, what waits on the user and its latest handback. */
function ProjectRow(props: { project: Section; selected: boolean; onOpen: () => void }) {
  const { title, items } = props.project;
  const waiting = items.filter(needsYou).length;
  const latest = items[0];
  return (
    <button type="button" id={`ib-${props.project.id}`} className={"ib-row ib-project" + (props.selected ? " selected" : "")} onClick={props.onOpen}>
      <span className={"ib-dot " + (waiting ? "wait" : "done")} aria-hidden="true" />
      <span className="ib-row-body">
        <span className="ib-line1">
          <span className="ib-title">{title} <span className="ib-sec-n">{items.length}</span></span>
          {latest && <RelativeTime iso={updatedAt(latest)} className="ib-age" short />}
        </span>
        <span className="ib-ask">
          {waiting > 0 && <span className="ib-kind">{waiting === 1 ? "1 needs you" : `${waiting} need you`}</span>}
          <span className="ib-ask-text">{latest?.title}</span>
        </span>
      </span>
      <ChevronRight size={16} className="ib-project-go" aria-hidden="true" />
    </button>
  );
}

function InboxRow(props: { handback: Handback; selected: boolean; time: string; onSelect: () => void }) {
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
        <span className={"ib-dot " + (h.status === "failed" ? "bad" : "done")} aria-hidden="true" />
        <span className="ib-row-body">
          <span className="ib-line1">
            <span className="ib-title">{h.title}</span>
            <RelativeTime iso={props.time} className="ib-age" short />
          </span>
          {(h.status === "failed" || h.state === "dismissed") && (
            <span className="ib-meta">
              {h.status === "failed" && <span className="ib-kind ib-kind-bad">Failed</span>}
              {h.state === "dismissed" && setAside(h).chip}
            </span>
          )}
        </span>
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
      <span className={"ib-dot " + (waiting ? "wait" : "answered")} aria-hidden="true" />
      <span className="ib-row-body">
        <span className="ib-line1">
          <span className={"ib-title" + (answered ? " ib-title-quiet" : "")}>{h.title}</span>
          <RelativeTime iso={props.time} className="ib-age" short />
        </span>
        {waiting ? (
          <span className="ib-ask">
            <span className="ib-kind">{STATUS_LABEL[h.status]}</span>
            <span className="ib-ask-text">
              {unanswered[0]?.question ?? h.summary}
              {unanswered.length > 1 ? ` +${unanswered.length - 1}` : ""}
            </span>
          </span>
        ) : lastReply && (
          <span className="ib-ask">
            <span className="ib-ask-text">
              <span className="ib-you">You:</span> {chosen ? <strong>{chosen}</strong> : null}
              {chosen && lastReply.text ? " · " : null}
              {lastReply.text ? `“${lastReply.text}”` : null}
              {lastReply.sketch ? (chosen || lastReply.text ? " + drawing" : "a drawing") : null}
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
  macApp: boolean;
  position?: { index: number; total: number };
  onPrev?: () => void;
  onNext?: () => void;
  onClose: () => void;
  keys: boolean;
  onOpenReport: (h: Handback) => void;
  onReplied: () => void;
  onDismiss: (dismissed: boolean) => void;
  dismissError: string | null;
  onDelete: () => Promise<void>;
}) {
  const h = props.handback;
  const report = h.visualEntry;
  const media = h.media ?? [];
  // Media a component shows in place isn't repeated; the rest leads, because
  // the screenshots are usually the result itself.
  const elsewhere = mediaShownElsewhere(h);
  const loose = media.map((_, i) => i).filter((i) => !elsewhere.has(i));
  const images = media.map((m, i) => (m.type === "image" && !m.purgedAt ? i : -1)).filter((i) => i >= 0);
  const [lightbox, setLightbox] = useState<number | null>(null);
  const waiting = needsYou(h);
  const statusClass = waiting ? "" : h.status === "failed" ? " ib-chip-bad" : " ib-chip-quiet";
  const pager = <Pager position={props.position} onPrev={props.onPrev} onNext={props.onNext} keys={props.keys} />;
  const agent = agentName(h.agent);

  return (
    <article className="ib-hb" aria-labelledby={`hb-title-${h.id}`}>
      <div className="ib-hb-bar">
        <button type="button" className="ib-back" onClick={props.onClose}>
          <ChevronLeft size={20} strokeWidth={2} aria-hidden="true" />
          Inbox
        </button>
        {pager}
      </div>
      <div className="ib-hb-pager-wide">{pager}</div>

      <div className="ib-hb-col">
        <header className="ib-hb-head">
          <div className="ib-hb-meta">
            <span className={"ib-av" + (agent?.startsWith("Codex") ? " codex" : "")} aria-hidden="true">{(agent ?? h.projectName ?? "?").slice(0, 1).toUpperCase()}</span>
            {agent && <b>{agent}</b>}
            <span>{h.projectName} · <RelativeTime iso={h.createdAt} /></span>
            <span className={"ib-chip" + statusClass}>{STATUS_LABEL[h.status]}</span>
            {IS_MAC && props.macApp && <a className="ib-open-app" href={`artifacts://inbox/${encodeURIComponent(h.id)}`}>Open in app</a>}
          </div>
          <h2 id={`hb-title-${h.id}`} className="ib-hb-title">{h.title}</h2>
        </header>

        {h.state === "superseded" && <p className="ib-note">Replaced by a newer handback from this agent.</p>}
        {h.state === "dismissed" && (
          <div className="ib-dismiss">
            <p>{setAside(h).note}</p>
            <button type="button" className="btn" onClick={() => props.onDismiss(false)}>Back to Needs you</button>
          </div>
        )}

        {loose.length > 0 && <Mosaic handback={h} media={loose} onOpen={setLightbox} />}
        <p className="ib-hb-summary">{h.summary}</p>
        <Blocks handback={h} onOpen={setLightbox} />

        {h.hasHtml && <CardHtml handbackId={h.id} />}
        {report && (
          <button type="button" className="hb-visual" onClick={() => props.onOpenReport(h)} aria-label={`Open report: ${report.title}`}>
            <span className={"hb-visual-body " + report.type}>
              <ArtifactPreview entry={report} width={720} />
            </span>
            <span className="hb-visual-foot">
              <FileText size={16} strokeWidth={1.75} aria-hidden="true" />
              <span>{report.purgedAt ? "Report deleted to free space" : "Open report"}</span>
              <ChevronRight size={16} strokeWidth={1.75} aria-hidden="true" />
            </span>
          </button>
        )}

        {h.did.length > 0 && (
          <section className="ib-did">
            <h3 className="hbx-h">What it did</h3>
            <ul className="hb-did">
              {h.did.map((line, i) => <li key={i}><Check size={14} strokeWidth={2.25} aria-hidden="true" />{line}</li>)}
            </ul>
          </section>
        )}

        {h.links.length > 0 && (
          <div className="hbx-links">
            {h.links.map((link) => (
              <a key={link.url} className="hbx-link" href={link.url} target="_blank" rel="noreferrer noopener">
                <span className="hbx-link-i" aria-hidden="true"><ArrowUpRight size={18} strokeWidth={2} /></span>
                <span className="hbx-link-t"><b>{link.label}</b><span>{hostOf(link.url)}</span></span>
                <ChevronRight size={18} strokeWidth={1.75} aria-hidden="true" />
              </a>
            ))}
          </div>
        )}

        {h.asks.length > 0 && <Answers key={h.id} handback={h} onReplied={props.onReplied} onOpen={setLightbox} />}

        {waiting && (
          <div className="ib-dismiss">
            <p>Answered it in the terminal, or nothing to say?</p>
            <button type="button" className="btn" onClick={() => props.onDismiss(true)}>Dismiss</button>
          </div>
        )}
        {props.dismissError && <p className="hb-error">{props.dismissError}</p>}
        <DeleteHandback waiting={waiting} hasReport={!!report} onDelete={props.onDelete} />

        {props.keys && (
          <p className="ib-keys">
            <kbd>j</kbd><kbd>k</kbd> next and previous
            {waiting && <> · <kbd>1</kbd>–<kbd>4</kbd> pick an option · <kbd>Enter</kbd> send</>}
          </p>
        )}
      </div>
      {lightbox !== null && <Lightbox handback={h} images={images} open={lightbox} onOpen={setLightbox} />}
    </article>
  );
}

/** The quiet way out for good, behind a confirm that says what goes. */
function DeleteHandback(props: { waiting: boolean; hasReport: boolean; onDelete: () => Promise<void> }) {
  const [confirming, setConfirming] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  if (!confirming) {
    return (
      <div className="ib-delete">
        <button type="button" className="ib-delete-open" onClick={() => setConfirming(true)}>Delete handback…</button>
      </div>
    );
  }
  const confirm = async () => {
    setDeleting(true);
    setError(null);
    try {
      await props.onDelete();
    } catch (e) {
      setError((e as Error).message || "Delete failed. Try again.");
      setDeleting(false);
    }
  };
  return (
    <div className="ib-delete-confirm" role="alertdialog" aria-labelledby="ib-delete-title" aria-describedby="ib-delete-text">
      <p id="ib-delete-title"><b>Delete this handback for good?</b></p>
      <p id="ib-delete-text">
        Its replies, screenshots{props.hasReport ? ", report" : ""} and drawings are removed from this Mac and can't be brought back.
        {props.waiting && " The agent is still waiting and won't get an answer."}
      </p>
      <div className="ib-delete-actions">
        <button type="button" className="btn" disabled={deleting} onClick={() => setConfirming(false)}>Keep</button>
        <button type="button" className="btn btn-danger" disabled={deleting} onClick={() => void confirm()}>
          {deleting ? "Deleting…" : "Delete"}
        </button>
      </div>
      {error && <p className="hb-error">{error}</p>}
    </div>
  );
}

function hostOf(url: string): string {
  try {
    return new URL(url).host;
  } catch {
    return url;
  }
}
