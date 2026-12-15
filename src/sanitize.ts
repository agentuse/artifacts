import { parse, HTMLElement, Node, NodeType } from "node-html-parser";

// CSP applied to the iframe document that renders an HTML artifact.
//
// Threat model: the agent that wrote the artifact is the developer's own, but
// its inputs (web pages, PRs, docs the agent reads) are not. The realistic
// risk is prompt-injection routing through the agent into artifact markup.
//
// The iframe is loaded with sandbox="allow-scripts" (no allow-same-origin), so
// scripts run in an opaque origin and cannot reach the parent viewer DOM,
// localStorage, or cookies. What scripts CAN still do without further limits
// is fetch arbitrary URLs (data exfil + localhost/LAN scan). We block that
// with connect-src 'none'. External https for script/style/font/img is
// allowed so designs that pull from CDNs (Tailwind Play, Google Fonts) and
// inline their config render correctly.
export function artifactCsp(localMediaPath?: string): string {
  return (
    "default-src 'none'; " +
    "script-src 'unsafe-inline' 'unsafe-eval' https:; " +
    "style-src 'self' 'unsafe-inline' https:; " +
    "font-src 'self' https: data:; " +
    "img-src 'self' https: data: blob:; " +
    `media-src 'self' https: data: blob:${localMediaPath ? " " + localMediaPath : ""}; ` +
    "connect-src 'none'; " +
    "frame-src 'none'; " +
    "object-src 'none'; " +
    "base-uri 'none'"
  );
}

export const META_CSP = artifactCsp();

// HTML artifacts run in a sandboxed iframe without allow-same-origin. That is
// the security boundary, but it also means browser APIs tied to origin/storage
// can be missing or throw SecurityError. Install small same-document shims
// before artifact scripts run:
// - localStorage/sessionStorage become in-memory stores when the browser denies
//   real storage for the sandbox's opaque origin. This prevents one storage read
//   from aborting the whole artifact script before event handlers are attached.
// - navigator.clipboard.writeText uses the legacy copy command synchronously, so
//   artifact buttons keep working during the user's click.
export const ARTIFACT_RUNTIME_SHIM = `<script>
(() => {
  const createMemoryStorage = () => {
    const store = new Map();
    return {
      get length() { return store.size; },
      clear() { store.clear(); },
      getItem(key) {
        key = String(key);
        return store.has(key) ? store.get(key) : null;
      },
      key(index) { return Array.from(store.keys())[Number(index)] ?? null; },
      removeItem(key) { store.delete(String(key)); },
      setItem(key, value) { store.set(String(key), String(value)); },
    };
  };

  const installStorageShim = (name) => {
    try {
      const storage = window[name];
      const testKey = "__agentuse_artifacts_storage_test__";
      storage.setItem(testKey, testKey);
      storage.removeItem(testKey);
    } catch {
      const memoryStorage = createMemoryStorage();
      try {
        Object.defineProperty(window, name, {
          configurable: true,
          enumerable: true,
          get: () => memoryStorage,
        });
      } catch {}
    }
  };

  installStorageShim("localStorage");
  installStorageShim("sessionStorage");

  const copyViaExecCommand = (text) => new Promise((resolve, reject) => {
    const doc = document;
    const root = doc.body || doc.documentElement;
    if (!root || typeof doc.execCommand !== "function") {
      reject(new Error("clipboard copy is not available"));
      return;
    }

    const active = doc.activeElement;
    const selection = typeof doc.getSelection === "function" ? doc.getSelection() : null;
    const ranges = [];
    if (selection) {
      for (let i = 0; i < selection.rangeCount; i += 1) ranges.push(selection.getRangeAt(i));
    }

    const textarea = doc.createElement("textarea");
    textarea.value = String(text ?? "");
    textarea.setAttribute("readonly", "");
    textarea.setAttribute("aria-hidden", "true");
    textarea.style.position = "fixed";
    textarea.style.top = "0";
    textarea.style.left = "-9999px";
    textarea.style.width = "1px";
    textarea.style.height = "1px";
    textarea.style.opacity = "0";

    const cleanup = () => {
      textarea.remove();
      if (selection) {
        selection.removeAllRanges();
        for (const range of ranges) selection.addRange(range);
      }
      if (active && typeof active.focus === "function") {
        try { active.focus({ preventScroll: true }); } catch { active.focus(); }
      }
    };

    root.appendChild(textarea);
    textarea.focus();
    textarea.select();
    textarea.setSelectionRange(0, textarea.value.length);

    let ok = false;
    try {
      ok = doc.execCommand("copy");
    } catch (error) {
      cleanup();
      reject(error);
      return;
    }
    cleanup();
    if (ok) {
      resolve();
    } else {
      reject(new Error("clipboard copy was denied"));
    }
  });

  const nativeClipboard = navigator.clipboard;
  const clipboard = nativeClipboard
    ? new Proxy(nativeClipboard, {
        get(target, prop) {
          if (prop === "writeText") return copyViaExecCommand;
          const value = target[prop];
          return typeof value === "function" ? value.bind(target) : value;
        },
      })
    : { writeText: copyViaExecCommand };

  try {
    Object.defineProperty(navigator, "clipboard", {
      configurable: true,
      enumerable: true,
      get: () => clipboard,
    });
  } catch {
    try { navigator.clipboard.writeText = copyViaExecCommand; } catch {}
  }

  // Agents write video.mp4#t=0.6 so the paused video shows a frame instead of
  // black, which also makes the first play skip the opening. A lone start time
  // is a poster frame, so the first play rewinds; a #t=10,20 clip is left alone.
  const playedMedia = new WeakSet();
  document.addEventListener("play", (event) => {
    const media = event.target;
    if (!(media instanceof HTMLMediaElement) || playedMedia.has(media)) return;
    playedMedia.add(media);
    const start = /#t=(?:npt:)?([0-9.]+)$/.exec(media.currentSrc || "");
    if (start && Math.abs(media.currentTime - Number(start[1])) < 0.1) media.currentTime = 0;
  }, true);
})();
</script>`;

// Scroll-preservation shim. The artifact iframe is an opaque origin, so the
// parent viewer cannot read contentWindow.scrollY directly. Instead the iframe
// posts its scroll position to the parent on scroll (rAF-throttled), and on
// load it reads `#sy=NNN` from location.hash (set by the parent before src
// change) and scrolls to it. Without this, every hot reload jumps the user
// back to the top of the document.
export const ARTIFACT_SCROLL_SHIM = `<script>
(() => {
  const restoreFromHash = () => {
    try {
      const h = window.location.hash || "";
      if (!h.startsWith("#")) return;
      const params = new URLSearchParams(h.slice(1));
      const sy = Number(params.get("sy"));
      const sx = Number(params.get("sx"));
      const top = Number.isFinite(sy) && sy > 0 ? sy : 0;
      const left = Number.isFinite(sx) && sx > 0 ? sx : 0;
      if (top > 0 || left > 0) {
        window.scrollTo({ left, top, behavior: "instant" });
      }
    } catch {}
  };

  // Restore as early as possible. Run once now (in case content is already
  // laid out), and again after load (when fonts/images may have shifted layout).
  restoreFromHash();
  if (document.readyState === "complete") {
    restoreFromHash();
  } else {
    window.addEventListener("load", restoreFromHash, { once: true });
  }

  let pending = false;
  const post = () => {
    pending = false;
    try {
      const y = window.scrollY || (document.scrollingElement && document.scrollingElement.scrollTop) || 0;
      const x = window.scrollX || (document.scrollingElement && document.scrollingElement.scrollLeft) || 0;
      window.parent.postMessage(
        { type: "agentuse:scroll", y: Math.round(y), x: Math.round(x) },
        "*",
      );
    } catch {}
  };
  window.addEventListener(
    "scroll",
    () => {
      if (pending) return;
      pending = true;
      requestAnimationFrame(post);
    },
    { passive: true },
  );

  // Forward Shift+wheel to the parent canvas. Browser/iframe boundaries keep
  // wheel events from bubbling to the viewer, so without this the artifact
  // document can consume native horizontal scrolling until Shift is released.
  window.addEventListener(
    "wheel",
    (event) => {
      if (!event.shiftKey || event.ctrlKey) return;
      try {
        if (event.cancelable) event.preventDefault();
        event.stopPropagation();
        window.parent.postMessage(
          {
            type: "agentuse:wheel",
            deltaX: event.deltaX,
            deltaY: event.deltaY,
            deltaMode: event.deltaMode,
            shiftKey: event.shiftKey,
            ctrlKey: event.ctrlKey,
          },
          "*",
        );
      } catch {}
    },
    { capture: true, passive: false },
  );

  // On a canvas board, a pinch (ctrl-wheel, or Safari's gesture events) over a
  // frame would zoom the whole viewer, toolbars and all. The board asks for it,
  // so ordinary HTML artifacts keep the browser's own zoom.
  let forwardZoom = false;
  let forwardEscape = false;
  let readerKeys = new Set();
  const postZoom = (factor, x, y) => {
    try { window.parent.postMessage({ type: "agentuse:zoom", factor, x, y }, "*"); } catch {}
  };
  // Touch browsers without Safari gesture events need both contacts from inside the iframe.
  // Screen coordinates keep measuring the same distance as the reader scales this document.
  let touchDistance = 0;
  const readerTouch = (event) => {
    if (event.touches.length !== 2) { touchDistance = 0; return; }
    const [a, b] = event.touches;
    const distance = Math.hypot(a.screenX - b.screenX, a.screenY - b.screenY);
    if (event.cancelable) event.preventDefault();
    if (event.type === "touchmove" && touchDistance > 0 && distance > 0) {
      postZoom(distance / touchDistance, (a.clientX + b.clientX) / 2, (a.clientY + b.clientY) / 2);
    }
    touchDistance = distance;
  };
  // The board also lists its frames' addresses: a link to one of them shows
  // that frame on the board instead of loading it inside this one.
  let boardFrames = new Set();
  const address = (href) => {
    const url = new URL(href, document.baseURI);
    try { return url.origin + decodeURI(url.pathname); } catch { return url.origin + url.pathname; }
  };
  window.addEventListener("message", (event) => {
    if (event.source !== window.parent || !event.data || event.data.type !== "agentuse:forward-zoom") return;
    forwardZoom = event.data.forwardZoom !== false;
    forwardEscape = event.data.forwardEscape === true;
    readerKeys = new Set(Array.isArray(event.data.readerKeys) ? event.data.readerKeys : []);
    if (readerKeys.size && !("GestureEvent" in window)) {
      window.addEventListener("touchstart", readerTouch, { passive: false });
      window.addEventListener("touchmove", readerTouch, { passive: false });
    }
    if (Array.isArray(event.data.frames)) boardFrames = new Set(event.data.frames.filter((f) => typeof f === "string"));
  });
  // Own available frame-navigation arrows before the artifact's controls can consume them.
  window.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    if (!readerKeys.has(event.key) || event.isComposing || event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    window.parent.postMessage({ type: "agentuse:frame-key", key: event.key }, "*");
  }, true);
  // Other reader shortcuts yield to the artifact's keyboard handlers and text entry.
  window.addEventListener("keydown", (event) => {
    if (event.defaultPrevented || event.isComposing || event.ctrlKey || event.metaKey || event.altKey) return;
    if (forwardEscape && event.key === "Escape" && !event.shiftKey) {
      event.preventDefault();
      window.parent.postMessage({ type: "agentuse:close-frame" }, "*");
      return;
    }
    if (!readerKeys.has(event.key) || event.key === "ArrowLeft" || event.key === "ArrowRight") return;
    if (event.target instanceof HTMLElement &&
        (event.target.isContentEditable || event.target.matches("input, textarea, select"))) return;
    event.preventDefault();
    window.parent.postMessage({ type: "agentuse:frame-key", key: event.key }, "*");
  });
  window.addEventListener("click", (event) => {
    if (!boardFrames.size || event.defaultPrevented || event.button !== 0) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    const link = event.target instanceof Element ? event.target.closest("a[href]") : null;
    if (!link || (link.getAttribute("target") || "_self") !== "_self") return;
    let url;
    try { url = address(link.getAttribute("href")); } catch { return; }
    if (!boardFrames.has(url)) return;
    event.preventDefault();
    try { window.parent.postMessage({ type: "agentuse:open-frame", url }, "*"); } catch {}
  });
  window.addEventListener(
    "wheel",
    (event) => {
      if (!forwardZoom || !(event.ctrlKey || event.metaKey)) return;
      if (event.cancelable) event.preventDefault();
      event.stopPropagation();
      postZoom(Math.exp(-event.deltaY * (event.deltaMode === 1 ? 16 : 1) * 0.01), event.clientX, event.clientY);
    },
    { capture: true, passive: false },
  );
  let gestureScale = 1;
  window.addEventListener("gesturestart", (event) => {
    if (!forwardZoom) return;
    event.preventDefault();
    gestureScale = 1;
  }, true);
  window.addEventListener("gesturechange", (event) => {
    if (!forwardZoom) return;
    event.preventDefault();
    const factor = event.scale / gestureScale;
    gestureScale = event.scale;
    postZoom(factor, event.clientX, event.clientY);
  }, true);
})();
</script>`;

// Lets the viewer comment on HTML. The parent can't see into this opaque-origin
// document, so this script reports two things: selected text, and in pick mode
// the element the user pressed. Artifact scripts share this document and can
// forge any of it, so the viewer treats these messages as untrusted suggestions:
// nothing is sent to the agent until the user has seen it and pressed Send.
// Listeners go on window in the capture phase from <head>, ahead of the
// artifact's own, so that pressing a button in pick mode doesn't also press it.
export const ARTIFACT_COMMENT_SHIM = `<script>
(() => {
  if (window.parent === window) return;
  const MOVE_LIMIT_PX = 10;
  const GUARD_MS = 500;
  const MAX_SELECTOR_CHARS = 240;
  const post = (message) => {
    try { window.parent.postMessage(message, "*"); } catch {}
  };

  // Nearest ancestors win: past the limit it stops at a shorter selector that
  // is still valid, rather than one cut in half.
  const selectorOf = (start) => {
    const parts = [];
    let length = 0;
    for (let el = start; el && el.nodeType === 1 && el !== document.documentElement; el = el.parentElement) {
      let part;
      if (el === document.body) {
        part = "body";
      } else if (el.id && document.querySelectorAll("#" + CSS.escape(el.id)).length === 1) {
        part = "#" + CSS.escape(el.id);
      } else {
        const name = CSS.escape(el.localName);
        const same = el.parentElement ? Array.from(el.parentElement.children).filter((c) => c.localName === el.localName) : [];
        part = same.length > 1 ? name + ":nth-of-type(" + (same.indexOf(el) + 1) + ")" : name;
      }
      length += part.length + 3;
      if (length > MAX_SELECTOR_CHARS && parts.length) break;
      parts.unshift(part);
      if (part === "body" || part.startsWith("#")) break;
    }
    return parts.join(" > ");
  };

  let picking = false;
  let guardUntil = 0;
  let pressedAt = null;
  let hadSelection = false;
  let selectionTimer;

  const reportSelection = () => {
    if (picking) return;
    const selection = document.getSelection();
    const text = selection && !selection.isCollapsed && selection.rangeCount ? selection.toString() : "";
    if (!text.trim()) {
      if (hadSelection) post({ type: "agentuse:selection" });
      hadSelection = false;
      return;
    }
    hadSelection = true;
    const range = selection.getRangeAt(0);
    const node = range.commonAncestorContainer;
    const lines = Array.from(range.getClientRects()).filter((r) => r.width > 0 && r.height > 0);
    const end = lines[lines.length - 1] || range.getBoundingClientRect();
    post({
      type: "agentuse:selection",
      text: text.slice(0, 5000),
      selector: selectorOf(node.nodeType === 1 ? node : node.parentElement),
      rect: { left: end.left, top: end.top, right: end.right, bottom: end.bottom },
    });
  };
  document.addEventListener("selectionchange", () => {
    clearTimeout(selectionTimer);
    selectionTimer = setTimeout(reportSelection, 100);
  });

  let pickStyle = null;
  let outline = null;
  const showOutline = (el) => {
    if (!outline) return;
    const rect = el ? el.getBoundingClientRect() : null;
    outline.style.display = rect ? "block" : "none";
    if (!rect) return;
    outline.style.left = rect.left + "px";
    outline.style.top = rect.top + "px";
    outline.style.width = rect.width + "px";
    outline.style.height = rect.height + "px";
  };
  const startPicking = () => {
    if (picking) return;
    picking = true;
    pickStyle = document.createElement("style");
    pickStyle.textContent = "*{cursor:crosshair!important;-webkit-user-select:none!important;user-select:none!important;-webkit-touch-callout:none!important}";
    outline = document.createElement("div");
    outline.setAttribute("aria-hidden", "true");
    outline.style.cssText = "position:fixed;display:none;box-sizing:border-box;z-index:2147483647;pointer-events:none;border:2px solid #2563eb;background:rgba(37,99,235,.12);border-radius:2px";
    document.documentElement.append(pickStyle, outline);
  };
  const stopPicking = () => {
    if (!picking) return;
    picking = false;
    pressedAt = null;
    // The rest of the press (mouseup, click) is still on its way to the page.
    guardUntil = Date.now() + GUARD_MS;
    if (pickStyle) pickStyle.remove();
    if (outline) outline.remove();
    pickStyle = null;
    outline = null;
  };

  const pickable = (target) =>
    target && target.nodeType === 1 && target !== document.documentElement && target !== document.body ? target : null;
  const describe = (el) => {
    const text = (el.innerText || el.textContent || "").trim();
    return text || el.getAttribute("alt") || el.getAttribute("aria-label") || el.getAttribute("title") || el.getAttribute("placeholder") || "<" + el.localName + ">";
  };

  const swallow = (event) => {
    if (!picking && Date.now() > guardUntil) return false;
    event.stopImmediatePropagation();
    // Leaving touchstart and pointerdown alone is what keeps the page scrollable.
    if (event.type !== "touchstart" && event.type !== "pointerdown" && event.cancelable) event.preventDefault();
    return picking;
  };
  for (const type of ["mousedown", "mouseup", "click", "dblclick", "auxclick", "contextmenu", "touchend"]) {
    window.addEventListener(type, swallow, true);
  }
  window.addEventListener("touchstart", swallow, { capture: true, passive: true });
  window.addEventListener("pointerdown", (event) => {
    if (!swallow(event)) return;
    pressedAt = { x: event.clientX, y: event.clientY };
    showOutline(pickable(event.target));
  }, true);
  window.addEventListener("pointercancel", () => {
    pressedAt = null;
    showOutline(null);
  }, true);
  window.addEventListener("pointermove", (event) => {
    if (picking && event.pointerType === "mouse") showOutline(pickable(event.target));
  }, { capture: true, passive: true });
  // The viewer places its Comment button by the selection, so it has to follow along.
  let selectionMoved = false;
  window.addEventListener("scroll", () => {
    showOutline(null);
    if (!hadSelection || selectionMoved) return;
    selectionMoved = true;
    requestAnimationFrame(() => {
      selectionMoved = false;
      reportSelection();
    });
  }, { capture: true, passive: true });
  window.addEventListener("pointerup", (event) => {
    if (!swallow(event) || !pressedAt) return;
    const moved = Math.hypot(event.clientX - pressedAt.x, event.clientY - pressedAt.y);
    pressedAt = null;
    const el = pickable(event.target);
    if (moved > MOVE_LIMIT_PX || !el) return;
    const message = { type: "agentuse:picked", text: describe(el).slice(0, 5000), selector: selectorOf(el) };
    stopPicking();
    post(message);
  }, true);
  window.addEventListener("keydown", (event) => {
    if (!picking || event.key !== "Escape") return;
    event.stopImmediatePropagation();
    stopPicking();
    post({ type: "agentuse:pick-cancelled" });
  }, true);

  window.addEventListener("message", (event) => {
    if (event.source !== window.parent || !event.data) return;
    if (event.data.type === "agentuse:pick") {
      if (event.data.on) startPicking();
      else stopPicking();
    } else if (event.data.type === "agentuse:clear-selection") {
      const selection = document.getSelection();
      if (selection) selection.removeAllRanges();
    }
  });
})();
</script>`;

// HTML artifacts often omit a page background because browsers normally paint
// documents white. In the viewer they live inside dark-mode tiles, so a
// transparent iframe document can look incorrectly dark. Inject this before
// authored styles: it restores the browser-like white page default, while
// still letting explicit artifact CSS override it.
export const ARTIFACT_DEFAULT_STYLE =
  `<style id="agentuse-artifact-defaults">html{background:#fff;color-scheme:light;}body{background:#fff;}</style>`;

const PRELOAD_REL = new Set(["preload", "prefetch", "dns-prefetch", "preconnect", "modulepreload"]);

/**
 * Remove the inert exfiltration vectors that survive even with no scripts:
 * <meta http-equiv="refresh">, <base>, and <link rel> in the preload family.
 *
 * Implementation uses an HTML parser, not regex, so attribute-quoting tricks
 * (`<meta http-equiv = "refresh">`, mixed case, missing quotes) cannot bypass.
 */
export function scrubHtml(input: string): string {
  const root = parse(input, {
    lowerCaseTagName: false,
    comment: true,
  });

  const walk = (node: Node): void => {
    // Iterate over a copy because we mutate.
    const children = [...node.childNodes];
    for (const child of children) {
      if (child.nodeType !== NodeType.ELEMENT_NODE) continue;
      const el = child as HTMLElement;
      const tag = el.tagName?.toLowerCase();
      if (!tag) continue;
      if (shouldRemove(tag, el)) {
        el.remove();
        continue;
      }
      if (tag === "a") retargetExternalAnchor(el);
      walk(el);
    }
  };
  walk(root);
  return root.toString();
}

function retargetExternalAnchor(el: HTMLElement): void {
  const href = el.getAttribute("href");
  if (!href) return;
  if (!/^(?:https?:|mailto:|tel:)/i.test(href) && !href.startsWith("//")) return;
  el.setAttribute("target", "_blank");
  const rel = (el.getAttribute("rel") ?? "").trim();
  const tokens = new Set(rel ? rel.split(/\s+/) : []);
  tokens.add("noopener");
  tokens.add("noreferrer");
  el.setAttribute("rel", [...tokens].join(" "));
}

function shouldRemove(tag: string, el: HTMLElement): boolean {
  if (tag === "base") return true;
  if (tag === "meta") {
    const httpEquiv = (el.getAttribute("http-equiv") ?? "").toLowerCase().trim();
    return httpEquiv === "refresh";
  }
  if (tag === "link") {
    const rel = (el.getAttribute("rel") ?? "").toLowerCase().trim();
    if (!rel) return false;
    // rel can be a space-separated list.
    return rel.split(/\s+/).some((r) => PRELOAD_REL.has(r));
  }
  return false;
}

/**
 * Wrap arbitrary HTML for safe rendering inside an iframe.
 *
 *  1. Scrub: strip meta-refresh, <base>, and preload-family <link>.
 *  2. Inject a <meta http-equiv="Content-Security-Policy">. The server also
 *     sends the same policy as a response header — the meta tag is defense
 *     in depth (it survives if the file is saved, opened directly, etc.).
 */
export function buildSafeSrcdoc(input: string, policy = META_CSP): string {
  const scrubbed = scrubHtml(input);
  const cspMeta = `<meta http-equiv="Content-Security-Policy" content="${policy}">`;
  const headInjection = cspMeta + ARTIFACT_DEFAULT_STYLE + ARTIFACT_RUNTIME_SHIM + ARTIFACT_SCROLL_SHIM + ARTIFACT_COMMENT_SHIM;

  // If the document has a <head>, inject as the first child of head; otherwise
  // prepend a synthetic <head>.
  const lower = scrubbed.toLowerCase();
  const headIdx = lower.indexOf("<head>");
  if (headIdx >= 0) {
    const insertAt = headIdx + "<head>".length;
    return scrubbed.slice(0, insertAt) + headInjection + scrubbed.slice(insertAt);
  }
  const htmlIdx = lower.indexOf("<html");
  if (htmlIdx >= 0) {
    const closeBracket = scrubbed.indexOf(">", htmlIdx);
    if (closeBracket > 0) {
      return (
        scrubbed.slice(0, closeBracket + 1) +
        `<head>${headInjection}</head>` +
        scrubbed.slice(closeBracket + 1)
      );
    }
  }
  return `<!DOCTYPE html><html><head>${headInjection}</head><body>${scrubbed}</body></html>`;
}
