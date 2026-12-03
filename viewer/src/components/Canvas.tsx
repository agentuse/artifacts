import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from "react";
import { ExternalLink, Focus, Layers, Minus, Plus, Scan } from "lucide-react";
import { bundleUrl, fetchText } from "../api";
import {
  boundsOf,
  fitView,
  pageFromHash,
  parseCanvas,
  zoomAt,
  type CanvasDoc,
  type CanvasFrame,
  type Rect,
  type View,
} from "../canvas";
import type { FeedEntry } from "../types";

const FIT_PADDING = 48;
const FRAME_FIT_PADDING = 24;
/** Below this on-screen width a frame is a grey box: a live page that small shows nothing and costs a renderer. */
const MIN_LIVE_WIDTH = 48;
const MIN_LABEL_WIDTH = 56;
const KEY_ZOOM = 1.25;
/** The pages panel's width plus its margins. */
const PANEL_ROOM = 272;
const WIDE_BOARD = 800;
/** Past this a pointer press is a drag, not a click on a frame. */
const CLICK_SLOP = 4;
const FRAME_SANDBOX = "allow-scripts allow-popups allow-popups-to-escape-sandbox";
const PREVIEW_HEIGHT = 200;
const PREVIEW_LIVE_FRAMES = 6;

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
export function CanvasBody(props: { entry: FeedEntry }) {
  const { doc, error } = useCanvasDoc(props.entry);
  if (!doc) return <div className="body body-message">{error ? `could not load: ${error}` : "loading…"}</div>;
  if (doc.pages.length === 0) return <div className="body body-message">This canvas has no pages.</div>;
  return <CanvasBoard entry={props.entry} doc={doc} />;
}

function CanvasBoard(props: { entry: FeedEntry; doc: CanvasDoc }) {
  const { entry, doc } = props;
  const [pageName, setPageName] = useState(() => pageFromHash(window.location.hash));
  const pageIndex = Math.max(0, doc.pages.findIndex((p) => p.name === pageName));
  const page = doc.pages[pageIndex]!;
  const { frames, onImageLoad } = useFrameHeights(page.frames);

  const viewportRef = useRef<HTMLDivElement>(null);
  const size = useSize(viewportRef);
  const [view, setView] = useState<View>({ x: 0, y: 0, scale: 1 });
  const [selected, setSelected] = useState<number | null>(null);
  const [panelOpen, setPanelOpen] = useState(() => window.matchMedia("(min-width: 800px)").matches);
  const mounted = useRef(new Set<string>());
  const fittedPage = useRef<string | null>(null);

  const viewRef = useRef(view);
  viewRef.current = view;
  const sizeRef = useRef(size);
  sizeRef.current = size;
  const selectedRef = useRef(selected);
  selectedRef.current = selected;
  const framesRef = useRef(frames);
  framesRef.current = frames;

  const panelOpenRef = useRef(panelOpen);
  panelOpenRef.current = panelOpen;
  const fitTo = useCallback((rect: Rect | null, padding: number) => {
    const viewport = sizeRef.current;
    if (!rect || !viewport) return;
    // An open panel covers the board's left edge; fit beside it when there's room to.
    const left = panelOpenRef.current && viewport.width >= WIDE_BOARD ? PANEL_ROOM : 0;
    setView(fitView(rect, { ...viewport, left }, padding));
  }, []);
  const fitPage = useCallback(() => fitTo(boundsOf(framesRef.current), FIT_PADDING), [fitTo]);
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
    setSelected(null);
    fitPage();
  }, [size, page.name, fitPage]);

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

  useBoardGestures(viewportRef, setView, (index) => setSelected(index));

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (isTyping(e.target) || e.ctrlKey || e.metaKey || e.altKey || document.querySelector("dialog[open]")) return;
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

  const visible = size && {
    x: -view.x / view.scale - size.width / view.scale / 2,
    y: -view.y / view.scale - size.height / view.scale / 2,
    width: (size.width / view.scale) * 2,
    height: (size.height / view.scale) * 2,
  };
  const isLive = (frame: CanvasFrame) => {
    const key = `${page.name}\0${frame.file}`;
    if (mounted.current.has(key)) return true;
    if (!visible || frame.width * view.scale < MIN_LIVE_WIDTH || !intersects(frame, visible)) return false;
    mounted.current.add(key);
    return true;
  };

  let grid = 24 * view.scale;
  while (grid < 14) grid *= 4;
  const selectedFrame = selected == null ? undefined : frames[selected];

  return (
    <div
      className="body canvas"
      ref={viewportRef}
      style={{ backgroundSize: `${grid}px ${grid}px`, backgroundPosition: `${view.x}px ${view.y}px` }}
    >
      <div
        className="canvas-world"
        style={{ transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})`, ["--canvas-scale" as string]: view.scale }}
      >
        {frames.map((frame, index) => (
          <div
            key={`${index}:${frame.file}`}
            className={"canvas-frame" + (index === selected ? " selected" : "")}
            data-frame={index}
            style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height }}
          >
            {isLive(frame) ? <FrameContent entry={entry} frame={frame} interactive onImageLoad={onImageLoad} /> : null}
          </div>
        ))}
      </div>

      <div className="canvas-overlay" aria-hidden="true">
        {frames.map((frame, index) =>
          frame.width * view.scale < MIN_LABEL_WIDTH ? null : (
            <div
              key={`${index}:${frame.file}`}
              className={"canvas-label" + (index === selected ? " selected" : "")}
              data-frame={index}
              style={{
                left: view.x + frame.x * view.scale,
                top: view.y + frame.y * view.scale,
                maxWidth: frame.width * view.scale,
              }}
            >
              {frame.title}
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
    </div>
  );
}

function intersects(a: Rect, b: Rect): boolean {
  return a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y;
}

function FrameContent(props: {
  entry: FeedEntry;
  frame: CanvasFrame;
  /** Off in feed previews: a thumbnail never runs scripts. */
  interactive: boolean;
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
    />
  );
}

/**
 * Drag pans, pinch and ctrl-wheel zoom at the pointer, plain wheel pans (a
 * trackpad's two-finger scroll), Safari's trackpad pinch arrives as gesture
 * events. A press that doesn't move selects the frame under it.
 */
function useBoardGestures(
  ref: RefObject<HTMLDivElement>,
  setView: (update: (view: View) => View) => void,
  onSelect: (index: number | null) => void,
) {
  const onSelectRef = useRef(onSelect);
  onSelectRef.current = onSelect;

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const local = (e: { clientX: number; clientY: number }) => {
      const rect = el.getBoundingClientRect();
      return { x: e.clientX - rect.left, y: e.clientY - rect.top };
    };
    const onControls = (target: EventTarget | null) => target instanceof Element && !!target.closest(".canvas-ui");

    const pointers = new Map<number, { x: number; y: number }>();
    let press: { index: number | null; startX: number; startY: number; moved: boolean } | null = null;
    let pinch: { distance: number; mid: { x: number; y: number } } | null = null;

    const pinchState = () => {
      const [a, b] = [...pointers.values()];
      return { distance: Math.hypot(a!.x - b!.x, a!.y - b!.y), mid: { x: (a!.x + b!.x) / 2, y: (a!.y + b!.y) / 2 } };
    };

    const down = (e: PointerEvent) => {
      if (onControls(e.target) || (e.pointerType === "mouse" && e.button !== 0 && e.button !== 1)) return;
      el.setPointerCapture(e.pointerId);
      pointers.set(e.pointerId, local(e));
      if (pointers.size === 1) {
        const at = local(e);
        press = { index: frameIndexAt(e.target), startX: at.x, startY: at.y, moved: false };
      } else if (pointers.size === 2) {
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
      const dx = at.x - last.x;
      const dy = at.y - last.y;
      setView((v) => ({ ...v, x: v.x + dx, y: v.y + dy }));
    };
    const up = (e: PointerEvent) => {
      if (!pointers.delete(e.pointerId)) return;
      if (pointers.size < 2) pinch = null;
      if (pointers.size > 0) return;
      if (press && !press.moved && e.type === "pointerup") onSelectRef.current(press.index);
      press = null;
    };
    const wheel = (e: WheelEvent) => {
      if (onControls(e.target)) return;
      e.preventDefault();
      const at = local(e);
      const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? el.clientHeight : 1;
      if (e.ctrlKey || e.metaKey) {
        setView((v) => zoomAt(v, Math.exp(-e.deltaY * unit * 0.01), at.x, at.y));
      } else {
        setView((v) => ({ ...v, x: v.x - e.deltaX * unit, y: v.y - e.deltaY * unit }));
      }
    };
    let gestureScale = 1;
    const gestureStart = (e: Event) => {
      e.preventDefault();
      gestureScale = 1;
    };
    const gestureChange = (e: Event) => {
      e.preventDefault();
      const g = e as Event & { scale: number; clientX: number; clientY: number };
      const factor = g.scale / gestureScale;
      gestureScale = g.scale;
      const at = local(g);
      setView((v) => zoomAt(v, factor, at.x, at.y));
    };

    el.addEventListener("pointerdown", down);
    el.addEventListener("pointermove", move);
    el.addEventListener("pointerup", up);
    el.addEventListener("pointercancel", up);
    el.addEventListener("wheel", wheel, { passive: false });
    el.addEventListener("gesturestart", gestureStart);
    el.addEventListener("gesturechange", gestureChange);
    return () => {
      el.removeEventListener("pointerdown", down);
      el.removeEventListener("pointermove", move);
      el.removeEventListener("pointerup", up);
      el.removeEventListener("pointercancel", up);
      el.removeEventListener("wheel", wheel);
      el.removeEventListener("gesturestart", gestureStart);
      el.removeEventListener("gesturechange", gestureChange);
    };
  }, [ref, setView]);
}

/** Feed card: the first page in miniature. Only the first few frames load, with scripts off. */
export function CanvasPreview(props: { entry: FeedEntry }) {
  const { doc } = useCanvasDoc(props.entry);
  const ref = useRef<HTMLDivElement>(null);
  const size = useSize(ref);
  const page = doc?.pages[0];
  const { frames } = useFrameHeights(page?.frames ?? NO_FRAMES);
  const bounds = boundsOf(frames);
  const view = bounds && size ? fitView(bounds, { width: size.width, height: PREVIEW_HEIGHT }, 16) : null;
  return (
    <div className="card-preview-canvas" ref={ref}>
      {view ? (
        <div className="canvas-world" style={{ transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})` }}>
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
