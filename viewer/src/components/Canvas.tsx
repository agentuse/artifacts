import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from "react";
import { createPortal } from "react-dom";
import { ChevronLeft, ChevronRight, ExternalLink, Focus, Layers, Maximize2, Minus, Plus, Scan, X } from "lucide-react";
import { bundleUrl, fetchText } from "../api";
import {
  fitView,
  liveFrames,
  noteRect,
  pageBounds,
  pageFromHash,
  parseCanvas,
  restoredFrameIndex,
  zoomAt,
  type CanvasDoc,
  type CanvasFrame,
  type CanvasNote,
  type Rect,
  type SavedFrame,
  type View,
} from "../canvas";
import type { FeedEntry } from "../types";

const FIT_PADDING = 48;
const FRAME_FIT_PADDING = 24;
/** Live pages a board keeps at once (see liveFrames); a phone's web view has far less memory than a Mac's. */
const MAX_LIVE_FRAMES = typeof window !== "undefined" && window.matchMedia("(pointer: coarse)").matches ? 6 : 12;
const MIN_LABEL_WIDTH = 56;
/** Narrower than this, the label keeps its room for the title; the toolbar still offers full screen once selected. */
const MIN_LABEL_BUTTON_WIDTH = 100;
const KEY_ZOOM = 1.25;
/** A frame label's height plus its gap above the frame. */
const LABEL_ROOM = 22;
/** How much of a glide's speed is left after each millisecond: iOS's normal scroll deceleration. */
const GLIDE_DECAY_PER_MS = 0.998;
/** Below this (px per ms) a release is a stop, not a flick, and a glide ends. */
const MIN_GLIDE_SPEED = 0.05;
/** The drag's speed at release is measured over its last moments only. */
const VELOCITY_WINDOW_MS = 100;
/** One wheel or gesture event never zooms more than this, whatever a frame reports. */
const MAX_STEP_ZOOM = 2;
/** The pages panel's width plus its margins. */
const PANEL_ROOM = 272;
const WIDE_BOARD = 800;
/** Past this a pointer press is a drag, not a click on a frame. */
const CLICK_SLOP = 4;
const FRAME_SANDBOX = "allow-scripts allow-popups allow-popups-to-escape-sandbox";
const PREVIEW_HEIGHT = 200;
const PREVIEW_LIVE_FRAMES = 6;
/** A small frame shown full screen may grow, but not into a blur. */
const MAX_FULLSCREEN_SCALE = 2;
/** Matches .canvas-fullscreen-stage's padding. */
const STAGE_PADDING = 16;

type SavedCanvasView = { page: string; view: View; frame?: SavedFrame };

function readSavedView(key?: string): SavedCanvasView | null {
  if (!key) return null;
  try {
    const raw = sessionStorage.getItem(key);
    if (!raw) return null;
    const saved = JSON.parse(raw) as { page?: unknown; view?: Partial<View>; frame?: Partial<SavedFrame> };
    const view = saved.view;
    if (typeof saved.page !== "string" || !view || !Number.isFinite(view.x) || !Number.isFinite(view.y)
        || !Number.isFinite(view.scale) || (view.scale ?? 0) <= 0) return null;
    const frame = saved.frame;
    return {
      page: saved.page, view: view as View,
      frame: typeof frame?.file === "string" && typeof frame.index === "number"
        ? { file: frame.file, index: frame.index } : undefined,
    };
  } catch { return null; }
}

/** The last good canvas.json stays on screen while the next revision's loads, so a resubmit never flashes. */
function useCanvasDoc(entry: FeedEntry): { doc: CanvasDoc | null; error: string | null } {
  const url = bundleUrl(entry);
  const [doc, setDoc] = useState<CanvasDoc | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    let alive = true;
    fetchText(url)
      .then((text) => {
        if (!alive) return;
        setDoc(parseCanvas(text));
        setError(null);
      })
      .catch((e) => alive && setError(String(e)));
    return () => {
      alive = false;
    };
  }, [url]);
  return { doc, error };
}

function useSize(ref: RefObject<HTMLElement>): { width: number; height: number } | null {
  const [size, setSize] = useState<{ width: number; height: number } | null>(null);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const measure = () => {
      const { width, height } = el.getBoundingClientRect();
      setSize((prev) => (prev && prev.width === width && prev.height === height ? prev : { width, height }));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, [ref]);
  return size;
}

/** Image frames without a height take the picture's own proportions once it loads. */
function useFrameHeights(frames: CanvasFrame[]) {
  const [heights, setHeights] = useState<Record<string, number>>({});
  const sized = useMemo(
    () => frames.map((f) => (f.autoHeight && heights[f.file] ? { ...f, height: heights[f.file]! } : f)),
    [frames, heights],
  );
  const onImageLoad = useCallback((frame: CanvasFrame, img: HTMLImageElement) => {
    if (!frame.autoHeight || !img.naturalWidth) return;
    const height = Math.round((frame.width * img.naturalHeight) / img.naturalWidth);
    setHeights((prev) => (prev[frame.file] === height ? prev : { ...prev, [frame.file]: height }));
  }, []);
  return { frames: sized, onImageLoad };
}

function isTyping(target: EventTarget | null): boolean {
  return target instanceof HTMLElement && (target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName));
}

function frameIndexAt(target: EventTarget | null): number | null {
  const hit = target instanceof Element ? target.closest("[data-frame]") : null;
  const index = hit ? Number(hit.getAttribute("data-frame")) : NaN;
  return Number.isInteger(index) ? index : null;
}

/**
 * A Figma-like board: pages of frames on a pan-and-zoom surface. Each HTML
 * frame is its own sandboxed iframe without allow-same-origin, as an HTML
 * artifact is. Frames are inert until selected, so dragging across them pans
 * the board; the selected one takes clicks and scrolls.
 */
export function CanvasBody(props: { entry: FeedEntry; restoreKey?: string }) {
  const { doc, error } = useCanvasDoc(props.entry);
  if (!doc) return <div className="body body-message">{error ? `could not load: ${error}` : "loading…"}</div>;
  if (doc.pages.length === 0) return <div className="body body-message">This canvas has no pages.</div>;
  return <CanvasBoard entry={props.entry} doc={doc} restoreKey={props.restoreKey} />;
}

function CanvasBoard(props: { entry: FeedEntry; doc: CanvasDoc; restoreKey?: string }) {
  const { entry, doc, restoreKey } = props;
  const [savedView] = useState(() => readSavedView(restoreKey));
  const [pageName, setPageName] = useState(() => pageFromHash(window.location.hash) ?? savedView?.page);
  const pageIndex = Math.max(0, doc.pages.findIndex((p) => p.name === pageName));
  const page = doc.pages[pageIndex]!;
  const restored = savedView?.page === page.name ? savedView.view : null;
  const pageNameRef = useRef(page.name);
  pageNameRef.current = page.name;
  const { frames, onImageLoad } = useFrameHeights(page.frames);

  const viewportRef = useRef<HTMLDivElement>(null);
  const size = useSize(viewportRef);
  const [view, setView] = useState<View>(() => restored ?? { x: 0, y: 0, scale: 1 });
  const [fullscreen, setFullscreen] = useState<number | null>(() =>
    restoredFrameIndex(frames, restored ? savedView?.frame : undefined));
  const [selected, setSelected] = useState<number | null>(fullscreen);
  const fullscreenRef = useRef(fullscreen);
  fullscreenRef.current = fullscreen;
  const [panelOpen, setPanelOpen] = useState(() => window.matchMedia("(min-width: 800px)").matches);
  const live = useRef({ page: "", frames: new Set<number>() });
  const fittedPage = useRef<string | null>(restored ? page.name : null);

  const viewRef = useRef(view);
  viewRef.current = view;
  const sizeRef = useRef(size);
  sizeRef.current = size;
  useEffect(() => {
    if (!restoreKey) return;
    try { sessionStorage.removeItem(restoreKey); } catch { /* Storage can be unavailable in a web view. */ }
    const save = () => {
      if (!sizeRef.current || fittedPage.current !== pageNameRef.current) return;
      try {
        const index = fullscreenRef.current;
        const file = index == null ? undefined : framesRef.current[index]?.file;
        sessionStorage.setItem(restoreKey, JSON.stringify({
          page: pageNameRef.current, view: viewRef.current,
          frame: file ? { file, index } : undefined,
        }));
      } catch { /* The board still works when storage is unavailable. */ }
    };
    window.addEventListener("pagehide", save);
    return () => window.removeEventListener("pagehide", save);
  }, [restoreKey]);
  const selectedRef = useRef(selected);
  selectedRef.current = selected;
  const framesRef = useRef(frames);
  framesRef.current = frames;
  const notesRef = useRef(page.notes);
  notesRef.current = page.notes;
  /** A link in another page's frame switches page first, then lands here. */
  const pendingFrame = useRef<number | null>(null);

  const panelOpenRef = useRef(panelOpen);
  panelOpenRef.current = panelOpen;
  const fitTo = useCallback((rect: Rect | null, padding: number) => {
    const viewport = sizeRef.current;
    if (!rect || !viewport) return;
    // An open panel covers the board's left edge; fit beside it when there's room to.
    const left = panelOpenRef.current && viewport.width >= WIDE_BOARD ? PANEL_ROOM : 0;
    setView(fitView(rect, { ...viewport, left }, padding));
  }, []);
  const fitPage = useCallback(() => fitTo(pageBounds(framesRef.current, notesRef.current), FIT_PADDING), [fitTo]);
  const zoomToFrame = useCallback(
    (index: number | null) => {
      const frame = index == null ? undefined : framesRef.current[index];
      if (frame) fitTo(frame, FRAME_FIT_PADDING);
    },
    [fitTo],
  );
  const zoomBy = useCallback((factor: number) => {
    const viewport = sizeRef.current;
    if (viewport) setView((v) => zoomAt(v, factor, viewport.width / 2, viewport.height / 2));
  }, []);

  // A new page, or the first measurement, shows the whole page. A new revision keeps the view.
  useLayoutEffect(() => {
    if (!size || fittedPage.current === page.name) return;
    fittedPage.current = page.name;
    const target = pendingFrame.current;
    pendingFrame.current = null;
    setSelected(target);
    if (target == null) fitPage();
    else zoomToFrame(target);
  }, [size, page.name, fitPage, zoomToFrame]);

  // A frame the next revision dropped can't stay selected.
  useEffect(() => {
    if (selected != null && selected >= frames.length) setSelected(null);
  }, [selected, frames.length]);

  // A pasted link that differs only in its #page= doesn't reload the document.
  useEffect(() => {
    const onHash = () => {
      const name = pageFromHash(window.location.hash);
      if (name) setPageName(name);
    };
    window.addEventListener("hashchange", onHash);
    return () => window.removeEventListener("hashchange", onHash);
  }, []);

  const openPage = (name: string) => {
    setPageName(name);
    const { pathname, search } = window.location;
    window.history.replaceState(window.history.state, "", `${pathname}${search}#page=${encodeURIComponent(name)}`);
  };

  const links = useFrameLinks(entry, doc);
  const openPageRef = useRef(openPage);
  openPageRef.current = openPage;
  // A link in a frame to another frame's file shows that frame instead of loading it inside the first.
  useEffect(() => {
    const onMessage = (e: MessageEvent) => {
      const data = e.data as { type?: unknown; url?: unknown } | null;
      if (!data || data.type !== "agentuse:open-frame" || typeof data.url !== "string") return;
      const fromBoard = [...document.querySelectorAll<HTMLIFrameElement>(".canvas-frame iframe, .canvas-fullscreen-frame iframe")].some(
        (f) => f.contentWindow === e.source,
      );
      const target = links.byUrl.get(data.url);
      if (!fromBoard || !target) return;
      const samePage = target.page === pageNameRef.current;
      if (fullscreenRef.current != null && samePage) {
        setFullscreen(target.index);
        setSelected(target.index);
        return;
      }
      setFullscreen(null);
      if (samePage) {
        setSelected(target.index);
        zoomToFrame(target.index);
      } else {
        pendingFrame.current = target.index;
        openPageRef.current(target.page);
      }
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [links, zoomToFrame]);

  useZoomPan(viewportRef, setView, { frames: ".canvas-frame iframe", active: () => !inFullscreen(), onSelect: setSelected });
  useNoPageZoom();

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (isTyping(e.target) || e.ctrlKey || e.metaKey || e.altKey || document.querySelector("dialog[open]")) return;
      if (fullscreenRef.current != null) return;
      if (e.key === "Escape" && selectedRef.current != null) {
        // Before the detail page's own Escape, which would leave the artifact.
        e.preventDefault();
        e.stopPropagation();
        setSelected(null);
      } else if (e.shiftKey && e.code === "Digit1") fitPage();
      else if (e.shiftKey && e.code === "Digit2") zoomToFrame(selectedRef.current);
      else if (e.key === "+" || e.key === "=") zoomBy(KEY_ZOOM);
      else if (e.key === "-" || e.key === "_") zoomBy(1 / KEY_ZOOM);
      else return;
      e.preventDefault();
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [fitPage, zoomToFrame, zoomBy]);

  const wasLive = live.current.page === page.name ? live.current.frames : new Set<number>();
  const liveNow = size ? liveFrames(frames, view, size, { live: wasLive, selected, max: MAX_LIVE_FRAMES }) : wasLive;
  live.current = { page: page.name, frames: liveNow };

  // A frame's name sits above it at a fixed screen size, so zoomed out it can land on a board title or sticky.
  const noteBoxes = page.notes.map((note) => {
    const r = noteRect(note);
    return { x: view.x + r.x * view.scale, y: view.y + r.y * view.scale, width: r.width * view.scale, height: r.height * view.scale };
  });
  const labelHidden = (frame: CanvasFrame) => {
    const box = { x: view.x + frame.x * view.scale, y: view.y + frame.y * view.scale - LABEL_ROOM, width: frame.width * view.scale, height: LABEL_ROOM };
    return noteBoxes.some((n) => intersects(box, n));
  };

  let grid = 24 * view.scale;
  while (grid < 14) grid *= 4;
  const selectedFrame = selected == null ? undefined : frames[selected];

  return (
    <div
      className="body canvas"
      ref={viewportRef}
    >
      {/* Its own layer, moved by a transform, so panning never repaints the dots. */}
      <div
        className="canvas-grid"
        aria-hidden="true"
        style={{
          inset: -grid,
          backgroundSize: `${grid}px ${grid}px`,
          transform: `translate(${positiveMod(view.x, grid)}px, ${positiveMod(view.y, grid)}px)`,
        }}
      />
      <div
        className="canvas-world"
        style={{ transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})`, ["--canvas-scale" as string]: view.scale }}
      >
        <BoardNotes notes={page.notes} />
        {frames.map((frame, index) => (
          <div
            key={`${index}:${frame.file}`}
            className={"canvas-frame" + (index === selected ? " selected" : "")}
            data-frame={index}
            style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height }}
          >
            {liveNow.has(index) ? <FrameContent entry={entry} frame={frame} interactive links={links.urls} onImageLoad={onImageLoad} /> : null}
          </div>
        ))}
      </div>

      <div className="canvas-overlay">
        {frames.map((frame, index) =>
          frame.width * view.scale < MIN_LABEL_WIDTH || labelHidden(frame) ? null : (
            <div
              key={`${index}:${frame.file}`}
              className={"canvas-label" + (index === selected ? " selected" : "")}
              data-frame={index}
              style={{
                left: view.x + frame.x * view.scale,
                top: view.y + frame.y * view.scale,
                width: frame.width * view.scale,
              }}
            >
              <span className="canvas-label-title">{frame.title}</span>
              {frame.width * view.scale < MIN_LABEL_BUTTON_WIDTH ? null : <button
                type="button"
                className="canvas-label-btn"
                onClick={() => setFullscreen(index)}
                aria-label={`Show ${frame.title} full screen`}
                title="Full screen"
              >
                <Maximize2 size={12} strokeWidth={2} />
              </button>}
            </div>
          ),
        )}
        {selectedFrame ? (
          <div
            className="canvas-selection"
            style={{
              left: view.x + selectedFrame.x * view.scale,
              top: view.y + selectedFrame.y * view.scale,
              width: selectedFrame.width * view.scale,
              height: selectedFrame.height * view.scale,
            }}
          />
        ) : null}
      </div>

      {frames.length === 0 ? <p className="canvas-empty">No frames on this page.</p> : null}

      <nav className="canvas-ui canvas-panel" aria-label="Pages and frames">
        <button
          type="button"
          className="canvas-panel-toggle"
          aria-expanded={panelOpen}
          onClick={() => setPanelOpen((open) => !open)}
        >
          <Layers size={16} strokeWidth={1.75} aria-hidden="true" />
          <span className="canvas-panel-page">{page.name}</span>
          {doc.pages.length > 1 ? (
            <span className="canvas-panel-count">
              {pageIndex + 1}/{doc.pages.length}
            </span>
          ) : null}
        </button>
        {panelOpen ? (
          <div className="canvas-panel-body">
            {doc.pages.length > 1 ? (
              <section>
                <h3>Pages</h3>
                {doc.pages.map((p) => (
                  <button
                    key={p.name}
                    type="button"
                    className="canvas-panel-item"
                    aria-current={p.name === page.name ? "page" : undefined}
                    onClick={() => openPage(p.name)}
                  >
                    <span>{p.name}</span>
                    <span className="canvas-panel-count">{p.frames.length}</span>
                  </button>
                ))}
              </section>
            ) : null}
            <section>
              <h3>Frames</h3>
              {frames.map((frame, index) => (
                <button
                  key={`${index}:${frame.file}`}
                  type="button"
                  className="canvas-panel-item"
                  aria-current={index === selected ? "true" : undefined}
                  onClick={() => {
                    setSelected(index);
                    zoomToFrame(index);
                  }}
                >
                  <span>{frame.title}</span>
                </button>
              ))}
            </section>
          </div>
        ) : null}
      </nav>

      <div className="canvas-ui canvas-toolbar">
        {selectedFrame ? (
          <div className="canvas-toolbar-group">
            <button type="button" className="icon-btn" onClick={() => zoomToFrame(selected)} aria-label="Zoom to frame" title="Zoom to frame (shift 2)">
              <Focus size={18} strokeWidth={1.75} />
            </button>
            <button type="button" className="icon-btn" onClick={() => setFullscreen(selected)} aria-label="Full screen" title="Full screen">
              <Maximize2 size={18} strokeWidth={1.75} />
            </button>
            <a
              className="icon-btn"
              href={bundleUrl(entry, selectedFrame.file)}
              target="_blank"
              rel="noopener noreferrer"
              aria-label={`Open ${selectedFrame.title} on its own`}
              title="Open on its own"
            >
              <ExternalLink size={18} strokeWidth={1.75} />
            </a>
          </div>
        ) : null}
        <div className="canvas-toolbar-group">
          <button type="button" className="icon-btn" onClick={() => zoomBy(1 / KEY_ZOOM)} aria-label="Zoom out" title="Zoom out (-)">
            <Minus size={18} strokeWidth={1.75} />
          </button>
          <button
            type="button"
            className="canvas-zoom"
            onClick={() => zoomBy(1 / view.scale)}
            aria-label={`Zoom ${Math.round(view.scale * 100)}%, set to 100%`}
            title="Zoom to 100%"
          >
            {Math.round(view.scale * 100)}%
          </button>
          <button type="button" className="icon-btn" onClick={() => zoomBy(KEY_ZOOM)} aria-label="Zoom in" title="Zoom in (+)">
            <Plus size={18} strokeWidth={1.75} />
          </button>
          <button type="button" className="icon-btn" onClick={fitPage} aria-label="Fit page" title="Fit page (shift 1)">
            <Scan size={18} strokeWidth={1.75} />
          </button>
        </div>
      </div>
      {fullscreen != null && frames[fullscreen] ? (
        <FrameFullscreen
          entry={entry}
          links={links.urls}
          frames={frames}
          index={fullscreen}
          onIndex={(index) => {
            setFullscreen(index);
            setSelected(index);
          }}
          onClose={() => setFullscreen(null)}
        />
      ) : null}
    </div>
  );
}

/**
 * One frame filling the window at its own proportions, with the page's other
 * frames a step away. At fit size the frame is live; zoomed in past that, it
 * goes inert so scrolling and dragging pan it, as on the board. Rendered into
 * <body> so no transform or header of the board or the detail page sits over it.
 */
function FrameFullscreen(props: {
  entry: FeedEntry;
  links: string[];
  frames: CanvasFrame[];
  index: number;
  onIndex: (index: number) => void;
  onClose: () => void;
}) {
  const { frames, index, onIndex, onClose } = props;
  const frame = frames[index]!;
  const stageRef = useRef<HTMLDivElement>(null);
  const size = useSize(stageRef);
  const fit = useMemo(
    () => (size ? fitView({ x: 0, y: 0, width: frame.width, height: frame.height }, size, STAGE_PADDING, MAX_FULLSCREEN_SCALE) : null),
    [size, frame.width, frame.height],
  );
  const [view, setView] = useState<View | null>(null);
  const fitRef = useRef(fit);
  fitRef.current = fit;
  const resetToFit = useCallback(() => setView(fitRef.current), []);
  // A new frame, or a resized window, starts at fit.
  useLayoutEffect(() => setView(fit), [fit, index]);

  const closeRef = useRef<HTMLButtonElement>(null);
  useEffect(() => closeRef.current?.focus(), []);
  const setViewSafe = useCallback((update: (v: View) => View) => setView((v) => (v ? update(v) : v)), []);
  useZoomPan(stageRef, setViewSafe, { frames: ".canvas-fullscreen-frame iframe", active: () => true });

  const zoomed = !!(view && fit && view.scale > fit.scale * 1.01);
  const zoomBy = (factor: number) => {
    if (size) setViewSafe((v) => zoomAt(v, factor, size.width / 2, size.height / 2));
  };

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (isTyping(e.target) || e.ctrlKey || e.metaKey || e.altKey) return;
      if (e.key === "Escape") onClose();
      else if (e.key === "ArrowLeft" && index > 0) onIndex(index - 1);
      else if (e.key === "ArrowRight" && index < frames.length - 1) onIndex(index + 1);
      else if (e.key === "+" || e.key === "=") zoomBy(KEY_ZOOM);
      else if (e.key === "-" || e.key === "_") zoomBy(1 / KEY_ZOOM);
      else if (e.key === "0") resetToFit();
      else return;
      // Ahead of the board's and the detail page's own keys.
      e.preventDefault();
      e.stopPropagation();
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  });

  return createPortal(
    <div className="canvas-fullscreen" role="dialog" aria-modal="true" aria-label={`${frame.title}, full screen`}>
      <header className="canvas-fullscreen-bar">
        <span className="canvas-fullscreen-title">{frame.title}</span>
        <span className="canvas-panel-count">
          {index + 1}/{frames.length}
        </span>
        <button type="button" className="icon-btn" disabled={index === 0} onClick={() => onIndex(index - 1)} aria-label="Previous frame" title="Previous (←)">
          <ChevronLeft size={18} strokeWidth={1.75} />
        </button>
        <button
          type="button"
          className="icon-btn"
          disabled={index === frames.length - 1}
          onClick={() => onIndex(index + 1)}
          aria-label="Next frame"
          title="Next (→)"
        >
          <ChevronRight size={18} strokeWidth={1.75} />
        </button>
        <button
          type="button"
          className="canvas-zoom"
          onClick={resetToFit}
          aria-label={`Zoom ${Math.round((view?.scale ?? 1) * 100)}%, fit to screen`}
          title="Fit to screen (0)"
        >
          {Math.round((view?.scale ?? 1) * 100)}%
        </button>
        <a
          className="icon-btn"
          href={bundleUrl(props.entry, frame.file)}
          target="_blank"
          rel="noopener noreferrer"
          aria-label={`Open ${frame.title} on its own`}
          title="Open on its own"
        >
          <ExternalLink size={18} strokeWidth={1.75} />
        </a>
        <button type="button" className="icon-btn" ref={closeRef} onClick={onClose} aria-label="Exit full screen" title="Exit full screen (esc)">
          <X size={18} strokeWidth={1.75} />
        </button>
      </header>
      <div className={"canvas-fullscreen-stage" + (zoomed ? " zoomed" : "")} ref={stageRef}>
        {view ? (
          <div
            className="canvas-fullscreen-frame"
            style={{
              width: frame.width,
              height: frame.height,
              transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})`,
            }}
          >
            <FrameContent key={frame.file} entry={props.entry} frame={frame} interactive links={props.links} />
          </div>
        ) : null}
      </div>
    </div>,
    document.body,
  );
}

/**
 * The board owns zooming, so the page itself must not zoom under it: the
 * app's web view and iOS Safari would scale the header and toolbars too.
 */
function useNoPageZoom() {
  useEffect(() => {
    const meta = document.querySelector<HTMLMetaElement>('meta[name="viewport"]');
    if (!meta) return;
    const before = meta.content;
    meta.content = `${before},maximum-scale=1,user-scalable=no`;
    return () => {
      meta.content = before;
    };
  }, []);
}

function intersects(a: Rect, b: Rect): boolean {
  return a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y;
}

function FrameContent(props: {
  entry: FeedEntry;
  frame: CanvasFrame;
  /** Off in feed previews: a thumbnail never runs scripts. */
  interactive: boolean;
  /** Every frame's address on the board, so a link to one opens it on the board. */
  links?: string[];
  onImageLoad?: (frame: CanvasFrame, img: HTMLImageElement) => void;
}) {
  const src = bundleUrl(props.entry, props.frame.file);
  if (props.frame.kind === "image") {
    return (
      <img
        src={src}
        alt={props.frame.title}
        draggable={false}
        decoding="async"
        onLoad={(e) => props.onImageLoad?.(props.frame, e.currentTarget)}
      />
    );
  }
  // Keyed by URL: changing a live iframe's src adds a browser history entry.
  return (
    <iframe
      key={src}
      src={src}
      title={props.frame.title}
      sandbox={props.interactive ? FRAME_SANDBOX : ""}
      tabIndex={props.interactive ? undefined : -1}
      onLoad={(e) => {
        // A pinch over the frame comes back as agentuse:zoom instead of zooming the viewer.
        // A link to another frame's file comes back as agentuse:open-frame.
        if (props.interactive) e.currentTarget.contentWindow?.postMessage({ type: "agentuse:forward-zoom", frames: props.links ?? [] }, "*");
      }}
    />
  );
}

/** When the page last saw a wheel or a gesture event, so the Mac app's bridged copies of the same input don't count twice. */
let lastWheelAt = 0;
let lastGestureAt = 0;
const BRIDGE_QUIET_MS = 300;
if (typeof window !== "undefined") {
  window.addEventListener("wheel", () => (lastWheelAt = Date.now()), { capture: true, passive: true });
}

interface ZoomPanOptions {
  /** Selector for the live frames inside the surface, whose pinches arrive as agentuse:zoom. */
  frames: string;
  /** Page-wide input (pinch, the Mac app's trackpad) goes to whichever surface is active. */
  active: () => boolean;
  onSelect?: (index: number | null) => void;
}

/**
 * Drag pans, pinch and ctrl-wheel zoom at the pointer, plain wheel pans (a
 * trackpad's two-finger scroll), Safari's trackpad pinch arrives as gesture
 * events, and the Mac app hands over its trackpad's pinch and scroll. A press
 * that doesn't move selects the frame under it.
 */
function useZoomPan(ref: RefObject<HTMLDivElement>, applyView: (update: (view: View) => View) => void, options: ZoomPanOptions) {
  const optionsRef = useRef(options);
  optionsRef.current = options;

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    // Pointer and wheel events can outrun the display; apply them once per frame.
    let queued: ((view: View) => View)[] = [];
    let frameRequest = 0;
    const setView = (update: (view: View) => View) => {
      queued.push(update);
      if (frameRequest) return;
      frameRequest = requestAnimationFrame(() => {
        frameRequest = 0;
        const updates = queued;
        queued = [];
        applyView((v) => updates.reduce((next, apply) => apply(next), v));
      });
    };
    const active = () => optionsRef.current.active();
    const local = (e: { clientX: number; clientY: number }) => {
      const rect = el.getBoundingClientRect();
      return { x: e.clientX - rect.left, y: e.clientY - rect.top };
    };
    const onControls = (target: EventTarget | null) =>
      target instanceof Element && !!target.closest(".canvas-ui, button, a");
    const clampedLocal = (e: { clientX: number; clientY: number }) => {
      const rect = el.getBoundingClientRect();
      return {
        x: Math.min(rect.width, Math.max(0, e.clientX - rect.left)),
        y: Math.min(rect.height, Math.max(0, e.clientY - rect.top)),
      };
    };
    const zoomAround = (factor: number, at: { x: number; y: number }) => {
      if (!Number.isFinite(factor) || factor <= 0) return;
      stopGlide();
      const bounded = Math.min(MAX_STEP_ZOOM, Math.max(1 / MAX_STEP_ZOOM, factor));
      setView((v) => zoomAt(v, bounded, at.x, at.y));
    };
    const panBy = (dx: number, dy: number) => setView((v) => ({ ...v, x: v.x + dx, y: v.y + dy }));

    // After a drag or a trackpad swipe ends, the board keeps moving and slows down, like a scroll view.
    let glideFrame = 0;
    const stopGlide = () => {
      cancelAnimationFrame(glideFrame);
      glideFrame = 0;
    };
    const glide = (vx: number, vy: number) => {
      stopGlide();
      if (Math.hypot(vx, vy) < MIN_GLIDE_SPEED) return;
      let last = performance.now();
      const step = (now: number) => {
        const dt = Math.min(now - last, 64);
        last = now;
        const decay = Math.pow(GLIDE_DECAY_PER_MS, dt);
        vx *= decay;
        vy *= decay;
        if (Math.hypot(vx, vy) < MIN_GLIDE_SPEED) {
          glideFrame = 0;
          return;
        }
        applyView((v) => ({ ...v, x: v.x + vx * dt, y: v.y + vy * dt }));
        glideFrame = requestAnimationFrame(step);
      };
      glideFrame = requestAnimationFrame(step);
    };
    let trail: { t: number; x: number; y: number }[] = [];
    const releaseSpeed = () => {
      const now = performance.now();
      const recent = trail.filter((s) => now - s.t <= VELOCITY_WINDOW_MS);
      if (recent.length < 2) return { vx: 0, vy: 0 };
      const first = recent[0]!;
      const lastSample = recent[recent.length - 1]!;
      const dt = Math.max(lastSample.t - first.t, 1);
      return { vx: (lastSample.x - first.x) / dt, vy: (lastSample.y - first.y) / dt };
    };

    const pointers = new Map<number, { x: number; y: number }>();
    let press: { index: number | null; startX: number; startY: number; moved: boolean } | null = null;
    let pinch: { distance: number; mid: { x: number; y: number } } | null = null;
    let hadPinch = false;

    const pinchState = () => {
      const [a, b] = [...pointers.values()];
      return { distance: Math.hypot(a!.x - b!.x, a!.y - b!.y), mid: { x: (a!.x + b!.x) / 2, y: (a!.y + b!.y) / 2 } };
    };

    const down = (e: PointerEvent) => {
      // Any press, a toolbar button's included, stops a glide: Fit page must land where it aims.
      stopGlide();
      if (onControls(e.target) || (e.pointerType === "mouse" && e.button !== 0 && e.button !== 1)) return;
      trail = [];
      el.setPointerCapture(e.pointerId);
      pointers.set(e.pointerId, local(e));
      if (pointers.size === 1) {
        const at = local(e);
        press = { index: frameIndexAt(e.target), startX: at.x, startY: at.y, moved: false };
      } else if (pointers.size === 2) {
        hadPinch = true;
        pinch = pinchState();
        if (press) press.moved = true;
      }
    };
    const move = (e: PointerEvent) => {
      const last = pointers.get(e.pointerId);
      if (!last) return;
      const at = local(e);
      pointers.set(e.pointerId, at);
      if (pinch && pointers.size >= 2) {
        const next = pinchState();
        const factor = next.distance / Math.max(pinch.distance, 1);
        const shift = { x: next.mid.x - pinch.mid.x, y: next.mid.y - pinch.mid.y };
        pinch = next;
        setView((v) => {
          const zoomed = zoomAt(v, factor, next.mid.x, next.mid.y);
          return { ...zoomed, x: zoomed.x + shift.x, y: zoomed.y + shift.y };
        });
        return;
      }
      if (!press) return;
      if (!press.moved && Math.hypot(at.x - press.startX, at.y - press.startY) < CLICK_SLOP) return;
      press.moved = true;
      trail.push({ t: performance.now(), x: at.x, y: at.y });
      if (trail.length > 20) trail.shift();
      panBy(at.x - last.x, at.y - last.y);
    };
    const up = (e: PointerEvent) => {
      if (!pointers.delete(e.pointerId)) return;
      if (pointers.size < 2) pinch = null;
      if (pointers.size > 0) return;
      if (press && !press.moved && e.type === "pointerup") optionsRef.current.onSelect?.(press.index);
      // A pinch that ends with one finger still moving is not a flick.
      if (press?.moved && e.type === "pointerup" && !hadPinch) {
        const { vx, vy } = releaseSpeed();
        glide(vx, vy);
      }
      press = null;
      hadPinch = false;
      trail = [];
    };
    const unitOf = (e: WheelEvent) => (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? el.clientHeight : 1);
    // Plain wheel pans when over the surface. A pinch (ctrl-wheel) anywhere on
    // the page zooms the surface, never the page: over the header or a toolbar
    // the browser would otherwise scale the whole viewer.
    const wheel = (e: WheelEvent) => {
      if (e.ctrlKey || e.metaKey || onControls(e.target)) return;
      e.preventDefault();
      stopGlide();
      const unit = unitOf(e);
      panBy(-e.deltaX * unit, -e.deltaY * unit);
    };
    const pageWheel = (e: WheelEvent) => {
      if (!(e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      if (active()) zoomAround(Math.exp(-e.deltaY * unitOf(e) * 0.01), clampedLocal(e));
    };
    let gestureScale = 1;
    const gestureStart = (e: Event) => {
      e.preventDefault();
      gestureScale = 1;
    };
    const gestureChange = (e: Event) => {
      e.preventDefault();
      lastGestureAt = Date.now();
      const g = e as Event & { scale: number; clientX: number; clientY: number };
      const factor = g.scale / gestureScale;
      gestureScale = g.scale;
      if (active()) zoomAround(factor, clampedLocal(g));
    };
    // The Mac app's trackpad pinch and two-finger scroll, which its web view may
    // not show the page. Ignored while the page gets the same input itself.
    const nativeZoom = (e: Event) => {
      const detail = (e as CustomEvent<{ factor?: unknown; x?: unknown; y?: unknown }>).detail;
      if (!detail || !active() || Date.now() - lastGestureAt < BRIDGE_QUIET_MS) return;
      if (typeof detail.factor !== "number" || typeof detail.x !== "number" || typeof detail.y !== "number") return;
      zoomAround(detail.factor, clampedLocal({ clientX: detail.x, clientY: detail.y }));
    };
    const nativePan = (e: Event) => {
      const detail = (e as CustomEvent<{ dx?: unknown; dy?: unknown; x?: unknown; y?: unknown }>).detail;
      if (!detail || !active() || Date.now() - lastWheelAt < BRIDGE_QUIET_MS) return;
      if (typeof detail.dx !== "number" || typeof detail.dy !== "number" || typeof detail.x !== "number" || typeof detail.y !== "number") return;
      stopGlide();
      const hit = document.elementFromPoint(detail.x, detail.y);
      if (!hit || !el.contains(hit) || onControls(hit)) return;
      // A live frame under the fingers scrolls itself.
      if (hit instanceof HTMLIFrameElement && getComputedStyle(hit).pointerEvents !== "none") return;
      panBy(detail.dx, detail.dy);
    };
    // The Mac app's trackpad swipe ended; it reports the fingers' speed in points per second.
    const nativePanEnd = (e: Event) => {
      const detail = (e as CustomEvent<{ vx?: unknown; vy?: unknown; x?: unknown; y?: unknown }>).detail;
      if (!detail || !active() || Date.now() - lastWheelAt < BRIDGE_QUIET_MS) return;
      if (typeof detail.vx !== "number" || typeof detail.vy !== "number" || typeof detail.x !== "number" || typeof detail.y !== "number") return;
      const hit = document.elementFromPoint(detail.x, detail.y);
      if (!hit || !el.contains(hit) || onControls(hit)) return;
      if (hit instanceof HTMLIFrameElement && getComputedStyle(hit).pointerEvents !== "none") return;
      glide(detail.vx / 1000, detail.vy / 1000);
    };
    // The same pinch made over a live frame, reported by the frame's injected script.
    const frameZoom = (e: MessageEvent) => {
      const data = e.data as { type?: unknown; factor?: unknown; x?: unknown; y?: unknown } | null;
      if (!data || data.type !== "agentuse:zoom" || !active()) return;
      const frame = [...el.querySelectorAll<HTMLIFrameElement>(optionsRef.current.frames)].find(
        (f) => f.contentWindow === e.source,
      );
      if (!frame || typeof data.factor !== "number" || typeof data.x !== "number" || typeof data.y !== "number") return;
      const rect = frame.getBoundingClientRect();
      const ratio = rect.width / Math.max(frame.offsetWidth, 1);
      zoomAround(data.factor, clampedLocal({ clientX: rect.left + data.x * ratio, clientY: rect.top + data.y * ratio }));
    };

    el.addEventListener("pointerdown", down);
    el.addEventListener("pointermove", move);
    el.addEventListener("pointerup", up);
    el.addEventListener("pointercancel", up);
    el.addEventListener("wheel", wheel, { passive: false });
    window.addEventListener("wheel", pageWheel, { passive: false });
    window.addEventListener("gesturestart", gestureStart);
    window.addEventListener("gesturechange", gestureChange);
    window.addEventListener("message", frameZoom);
    window.addEventListener("agentuse:native-zoom", nativeZoom);
    window.addEventListener("agentuse:native-pan", nativePan);
    window.addEventListener("agentuse:native-pan-end", nativePanEnd);
    return () => {
      stopGlide();
      window.removeEventListener("agentuse:native-pan-end", nativePanEnd);
      el.removeEventListener("pointerdown", down);
      el.removeEventListener("pointermove", move);
      el.removeEventListener("pointerup", up);
      el.removeEventListener("pointercancel", up);
      el.removeEventListener("wheel", wheel);
      window.removeEventListener("wheel", pageWheel);
      window.removeEventListener("gesturestart", gestureStart);
      window.removeEventListener("gesturechange", gestureChange);
      window.removeEventListener("message", frameZoom);
      window.removeEventListener("agentuse:native-zoom", nativeZoom);
      window.removeEventListener("agentuse:native-pan", nativePan);
      cancelAnimationFrame(frameRequest);
    };
  }, [ref, applyView]);
}

/** Every frame's absolute address, and where it sits, for links between frames. */
function useFrameLinks(entry: FeedEntry, doc: CanvasDoc) {
  return useMemo(() => {
    const byUrl = new Map<string, { page: string; index: number }>();
    for (const page of doc.pages) {
      page.frames.forEach((frame, index) => {
        if (frame.kind !== "html") return;
        const url = frameAddress(bundleUrl(entry, frame.file));
        if (!byUrl.has(url)) byUrl.set(url, { page: page.name, index });
      });
    }
    return { byUrl, urls: [...byUrl.keys()] };
  }, [entry, doc]);
}

/** Origin and decoded path: how the frame's script compares a link with the board's frames. */
function frameAddress(href: string): string {
  const url = new URL(href, window.location.href);
  return url.origin + decodeURI(url.pathname);
}

function BoardNotes(props: { notes: CanvasNote[] }) {
  return (
    <>
      {props.notes.map((note, index) => (
        <div
          key={index}
          className={`canvas-note canvas-note-${note.kind}` + (note.kind === "sticky" ? ` note-${note.color}` : "")}
          style={{ left: note.x, top: note.y, width: note.width, whiteSpace: note.kind === "title" && note.width == null ? "pre" : undefined }}
        >
          {note.text}
        </div>
      ))}
    </>
  );
}

const positiveMod = (value: number, step: number) => ((value % step) + step) % step;

const inFullscreen = () => !!document.querySelector(".canvas-fullscreen");

/** Feed card: the first page in miniature. Only the first few frames load, with scripts off. */
export function CanvasPreview(props: { entry: FeedEntry }) {
  const { doc } = useCanvasDoc(props.entry);
  const ref = useRef<HTMLDivElement>(null);
  const size = useSize(ref);
  const page = doc?.pages[0];
  const { frames } = useFrameHeights(page?.frames ?? NO_FRAMES);
  const bounds = page ? pageBounds(frames, page.notes) : null;
  const view = bounds && size ? fitView(bounds, { width: size.width, height: PREVIEW_HEIGHT }, 16) : null;
  return (
    <div className="card-preview-canvas" ref={ref}>
      {view ? (
        <div className="canvas-world" style={{ transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})` }}>
          <BoardNotes notes={page?.notes ?? []} />
          {frames.map((frame, index) => (
            <div
              key={`${index}:${frame.file}`}
              className="canvas-frame"
              style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height }}
            >
              {index < PREVIEW_LIVE_FRAMES ? <FrameContent entry={props.entry} frame={frame} interactive={false} /> : null}
            </div>
          ))}
        </div>
      ) : null}
      {doc && doc.pages.length > 1 ? <span className="card-preview-canvas-pages">{doc.pages.length} pages</span> : null}
    </div>
  );
}

const NO_FRAMES: CanvasFrame[] = [];
