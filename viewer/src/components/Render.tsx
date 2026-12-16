import { memo, useEffect, useMemo, useRef, useState, type ComponentPropsWithoutRef } from "react";
import type { ExtraProps } from "react-markdown";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import remarkBreaks from "remark-breaks";
import rehypeHighlight from "rehype-highlight";
import { bundleUrl, fetchText, previewUrl, rawUrl } from "../api";
import { parseMarkdownFrontmatter, type FrontmatterField, type FrontmatterValue } from "../frontmatter";
import { parseScrollMessage, withScrollPosition, type ScrollPosition } from "../scroll";
import { parseFrameCommentMessage, type SelectionAnchor } from "../quote";
import type { CommentQuote, FeedEntry } from "../types";
import { CanvasBody, CanvasPreview } from "./Canvas";

/** Text selected inside an HTML artifact's frame, with its anchor in the viewer's coordinates. */
export interface FrameSelection {
  quote: CommentQuote;
  anchor?: SelectionAnchor;
}

/** How an HTML body takes part in commenting. Its selection lives in a frame the viewer can't read. */
export interface FrameComments {
  /** The user is choosing an element. A pick that arrives at any other time was forged. */
  picking: boolean;
  /** The comments sheet is up, so a selection left in the frame would only confuse. */
  sheetOpen: boolean;
  onSelection: (selection: FrameSelection | null) => void;
  onPicked: (quote: CommentQuote) => void;
  onPickCancelled: () => void;
}

const PREVIEW_WIDTHS = [320, 480, 720, 960, 1280, 1600, 2048];
const PREVIEW_CHARS = 320;
/** Past this a text file is a download, not something to paint into the page. */
const MAX_INLINE_TEXT_BYTES = 2 * 1024 * 1024;
const textCache = new Map<string, string>();
const textPromises = new Map<string, Promise<string>>();

export function isImageEntry(entry: FeedEntry): boolean {
  return entry.type === "png" || entry.type === "jpg" || entry.type === "webp";
}

export function isTextEntry(entry: FeedEntry): boolean {
  return entry.type === "markdown" || entry.type === "agentuse";
}

/** Plain text, code, and data files: shown verbatim, never parsed as markdown. */
export function isPlainTextEntry(entry: FeedEntry): boolean {
  return entry.type === "text";
}

export function fileName(entry: FeedEntry): string {
  return entry.entry.split("/").pop() || entry.entry;
}

export function fmtSize(n: number): string {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  if (n < 1024 * 1024 * 1024) return `${(n / 1024 / 1024).toFixed(1)} MB`;
  return `${(n / 1024 / 1024 / 1024).toFixed(2)} GB`;
}

/** For text and file entries the extension says more than the kind ("CSV", "ZIP"). */
export function typeLabel(entry: FeedEntry): string {
  if (entry.type === "markdown") return "MD";
  if (entry.type === "agentuse") return "AGENTUSE";
  if (entry.type === "text" || entry.type === "file") {
    const name = fileName(entry);
    const dot = name.lastIndexOf(".");
    return dot > 0 ? name.slice(dot + 1).toUpperCase() : entry.type.toUpperCase();
  }
  return entry.type.toUpperCase();
}

function cachedText(url: string): Promise<string> {
  const cached = textCache.get(url);
  if (cached != null) return Promise.resolve(cached);
  const pending = textPromises.get(url);
  if (pending) return pending;
  const next = fetchText(url).then((text) => {
    textCache.set(url, text);
    textPromises.delete(url);
    return text;
  });
  textPromises.set(url, next);
  return next;
}

/** Snap to a bucket so the server caches one thumbnail per size, not per device. */
function bucketWidth(cssWidth: number): number {
  const dpr = typeof window === "undefined" ? 1 : window.devicePixelRatio || 1;
  const target = Math.ceil(cssWidth * dpr);
  return PREVIEW_WIDTHS.find((w) => w >= target) ?? PREVIEW_WIDTHS[PREVIEW_WIDTHS.length - 1]!;
}

/** Resolve a relative asset in markdown against the entry file's directory. */
function assetUrl(entry: FeedEntry, src: string | undefined): string | undefined {
  if (!src) return src;
  if (/^(?:[a-z][a-z0-9+.-]*:|#|\/)/i.test(src)) return src;
  const dir = entry.entry.split("/").slice(0, -1);
  const parts = [...dir, ...src.split("/")];
  const resolved: string[] = [];
  for (const part of parts) {
    if (!part || part === ".") continue;
    if (part === "..") resolved.pop();
    else resolved.push(part);
  }
  return bundleUrl(entry, resolved.join("/"));
}

const VIDEO_EXT = /\.(?:mp4|m4v|mov|webm)(?:[?#].*)?$/i;
const AUDIO_EXT = /\.(?:mp3|m4a|aac|wav|ogg|oga|flac)(?:[?#].*)?$/i;

function mediaKind(src: string | undefined): "video" | "audio" | undefined {
  if (!src) return undefined;
  if (VIDEO_EXT.test(src)) return "video";
  if (AUDIO_EXT.test(src)) return "audio";
  return undefined;
}

function isExternalHref(href: string | undefined): boolean {
  if (!href) return false;
  return /^(?:https?:|mailto:|tel:)/i.test(href) || href.startsWith("//");
}

function toViewer(quote: CommentQuote, anchor: SelectionAnchor | undefined, frame: HTMLIFrameElement | null): FrameSelection {
  if (!anchor || !frame) return { quote };
  const { left, top } = frame.getBoundingClientRect();
  return {
    quote,
    anchor: { left: anchor.left + left, top: anchor.top + top, right: anchor.right + left, bottom: anchor.bottom + top },
  };
}

/**
 * A new revision is a new URL, so the iframe reloads. It's an opaque origin the
 * viewer can't read, so its injected script reports the scroll position and
 * restores whatever the next URL's fragment says. The URL is only worked out
 * when the revision changes: a fragment change on every render would make the
 * frame jump back to where it was. Keyed by URL because changing a live
 * iframe's src adds a browser history entry, and Back would then step through
 * old revisions instead of leaving the page.
 */
function HtmlBody(props: { entry: FeedEntry; comments?: FrameComments }) {
  const { entry } = props;
  const commentsRef = useRef(props.comments);
  commentsRef.current = props.comments;
  const picking = props.comments?.picking === true;
  const sheetOpen = props.comments?.sheetOpen === true;
  const frameRef = useRef<HTMLIFrameElement>(null);
  const scrollRef = useRef<ScrollPosition>({ x: 0, y: 0 });

  useEffect(() => {
    const onMessage = (event: MessageEvent) => {
      if (event.source !== frameRef.current?.contentWindow) return;
      const position = parseScrollMessage(event.data);
      if (position) scrollRef.current = position;
      const comments = commentsRef.current;
      const message = comments && parseFrameCommentMessage(event.data);
      if (!comments || !message) return;
      if (message.kind === "selection") comments.onSelection(message.quote ? toViewer(message.quote, message.anchor, frameRef.current) : null);
      else if (!comments.picking) return;
      else if (message.kind === "picked") comments.onPicked(message.quote);
      else comments.onPickCancelled();
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, []);

  // HTML used to be cached as immutable, so a browser may hold a copy from before
  // the current injected scripts. The query only moves past those copies.
  const url = `${bundleUrl(entry)}?runtime=2`;
  const src = useMemo(() => withScrollPosition(url, scrollRef.current), [url]);

  const sendPickMode = () => frameRef.current?.contentWindow?.postMessage({ type: "agentuse:pick", on: picking }, "*");
  useEffect(sendPickMode, [picking]);
  useEffect(() => {
    if (sheetOpen) frameRef.current?.contentWindow?.postMessage({ type: "agentuse:clear-selection" }, "*");
  }, [sheetOpen]);
  // A new revision is a new document, so the old selection went with it.
  useEffect(() => () => commentsRef.current?.onSelection(null), [url]);

  return (
    <div className="body html">
      <iframe
        key={url}
        ref={frameRef}
        sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
        allow="clipboard-write"
        allowFullScreen
        src={src}
        title={entry.title}
        onLoad={sendPickMode}
      />
    </div>
  );
}

/**
 * Full-size artifact body. HTML runs in a sandboxed iframe without
 * allow-same-origin, so scripts inside an artifact live in an opaque origin
 * and cannot touch the viewer's DOM, storage, or cookies.
 */
export function ArtifactBody(props: { entry: FeedEntry; comments?: FrameComments }) {
  const { entry } = props;
  if (entry.purgedAt) return <PurgedBody entry={entry} />;
  if (entry.type === "html") return <HtmlBody entry={entry} comments={props.comments} />;
  if (entry.type === "canvas") return <CanvasBody entry={entry} />;
  if (entry.type === "pdf") {
    return (
      <div className="body pdf">
        {/* Keyed so a new revision can't add a browser history entry; see HtmlBody.
            No sandbox: Chrome refuses to run its PDF viewer in a sandboxed frame.
            The response is application/pdf + nosniff, so it can't render as HTML,
            and the PDF viewer runs in its own isolated origin. */}
        <iframe key={entry.id} src={bundleUrl(entry)} title={entry.title} />
      </div>
    );
  }
  if (isImageEntry(entry)) {
    return (
      <div className="body image">
        <img src={bundleUrl(entry)} alt={entry.title} decoding="async" />
      </div>
    );
  }
  if (entry.type === "video") {
    return (
      <div className="body media">
        <video src={bundleUrl(entry)} controls playsInline preload="metadata" />
      </div>
    );
  }
  if (entry.type === "audio") {
    return (
      <div className="body media audio">
        <audio src={bundleUrl(entry)} controls preload="metadata" />
      </div>
    );
  }
  if (isPlainTextEntry(entry)) {
    return entry.size > MAX_INLINE_TEXT_BYTES ? <FileBody entry={entry} /> : <PlainTextBody entry={entry} />;
  }
  if (entry.type === "file") return <FileBody entry={entry} />;
  return <MarkdownBody entry={entry} />;
}

/** `artifacts purge` took the files to free space. Say so plainly, instead of a broken page. */
function PurgedBody(props: { entry: FeedEntry }) {
  const day = new Date(props.entry.purgedAt!).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
  return (
    <div className="body file">
      <div className="file-card purged">
        <span className="file-card-type">Deleted to free space</span>
        <span className="file-card-name">{fileName(props.entry)}</span>
        <span className="file-card-size">{fmtSize(props.entry.size)} · deleted {day}</span>
        <span className="file-card-hint">Submit it again to bring it back.</span>
      </div>
    </div>
  );
}

/** A kind the browser can't show: say what it is and hand it over. */
function FileBody(props: { entry: FeedEntry }) {
  const name = fileName(props.entry);
  return (
    <div className="body file">
      <div className="file-card">
        <span className="file-card-type">{typeLabel(props.entry)}</span>
        <span className="file-card-name">{name}</span>
        <span className="file-card-size">{fmtSize(props.entry.size)}</span>
        <a className="file-card-download" href={rawUrl(props.entry)} download={name}>
          Download
        </a>
      </div>
    </div>
  );
}

function PlainTextBody(props: { entry: FeedEntry }) {
  const { text, error } = useArtifactText(bundleUrl(props.entry));
  if (error) return <div className="body body-message">could not load: {error}</div>;
  if (text == null) return <div className="body body-message">loading…</div>;
  return (
    <div className="body plain-text">
      <pre>{text}</pre>
    </div>
  );
}

/**
 * A table fills the column and wraps its cells. Only one that can't fit even
 * then scrolls, inside its own frame, with a shadow on each side that has more.
 * The table itself can't be the scroller: that needs `display: block`, which
 * sizes the columns to unwrapped text and runs the last one off the edge.
 */
function MarkdownTable({ node: _node, ...tableProps }: ComponentPropsWithoutRef<"table"> & ExtraProps) {
  const scroller = useRef<HTMLDivElement>(null);
  const [more, setMore] = useState({ left: false, right: false });

  useEffect(() => {
    const el = scroller.current;
    if (!el) return;
    const update = () => {
      const left = el.scrollLeft > 1;
      const right = el.scrollLeft + el.clientWidth < el.scrollWidth - 1;
      setMore((m) => (m.left === left && m.right === right ? m : { left, right }));
    };
    update();
    el.addEventListener("scroll", update, { passive: true });
    const resize = new ResizeObserver(update);
    resize.observe(el);
    if (el.firstElementChild) resize.observe(el.firstElementChild);
    return () => {
      el.removeEventListener("scroll", update);
      resize.disconnect();
    };
  }, []);

  const scrolls = more.left || more.right;
  return (
    <div className="table-frame" data-more-left={more.left || undefined} data-more-right={more.right || undefined}>
      <div className="table-scroll" ref={scroller} tabIndex={scrolls ? 0 : undefined}>
        <table {...tableProps} />
      </div>
    </div>
  );
}

function MarkdownBody(props: { entry: FeedEntry }) {
  const url = bundleUrl(props.entry);
  const { text, error } = useArtifactText(url);

  const rendered = useMemo(() => {
    if (text == null) return null;
    const parsed = parseMarkdownFrontmatter(text);
    return (
      <div className="body markdown-body">
        <div className="markdown">
          <Frontmatter fields={parsed.fields} />
          <ReactMarkdown
            remarkPlugins={[remarkGfm, remarkBreaks]}
            rehypePlugins={[rehypeHighlight]}
            components={{
              // Raw <video> HTML is not rendered, so `![caption](clip.mp4)` is the
              // markdown way to embed media from the bundle.
              img: ({ src, alt, ...imgProps }) => {
                const resolved = assetUrl(props.entry, src);
                const kind = mediaKind(src);
                if (kind === "video") {
                  return <video src={resolved} controls playsInline preload="metadata" aria-label={alt} />;
                }
                if (kind === "audio") {
                  return <audio src={resolved} controls preload="metadata" aria-label={alt} />;
                }
                return <img {...imgProps} alt={alt} src={resolved} />;
              },
              table: MarkdownTable,
              a: ({ href, children, ...anchorProps }) =>
                isExternalHref(href) ? (
                  <a {...anchorProps} href={href} target="_blank" rel="noopener noreferrer">
                    {children}
                  </a>
                ) : (
                  <a {...anchorProps} href={href}>
                    {children}
                  </a>
                ),
            }}
          >
            {parsed.body}
          </ReactMarkdown>
        </div>
      </div>
    );
  }, [text, props.entry]);

  if (error) return <div className="body body-message">could not load: {error}</div>;
  if (rendered == null) return <div className="body body-message">loading…</div>;
  return rendered;
}

function useArtifactText(url: string): { text: string | null; error: string | null } {
  const [text, setText] = useState<string | null>(() => textCache.get(url) ?? null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    cachedText(url)
      .then((next) => {
        if (!alive) return;
        setText(next);
        setError(null);
      })
      .catch((e) => {
        if (alive) setError(String(e));
      });
    return () => {
      alive = false;
    };
  }, [url]);

  return { text, error };
}

/**
 * Card thumbnail. Only mounted once the card scrolls into view, because an
 * HTML preview is a real iframe and a markdown preview a fetch and a render — doing
 * either for every card at once is what makes a long feed crawl on a phone.
 */
export const ArtifactPreview = memo(function ArtifactPreview(props: {
  entry: FeedEntry;
  width: number;
}) {
  const { entry } = props;
  if (entry.purgedAt) return <span className="card-preview-purged">Deleted to free space</span>;
  if (isImageEntry(entry)) {
    return (
      <img
        className="card-preview-image"
        src={previewUrl(entry, bucketWidth(props.width))}
        alt=""
        loading="lazy"
        decoding="async"
        style={aspectStyle(entry)}
      />
    );
  }
  if (entry.type === "html") {
    return (
      <div className="card-preview-frame">
        <iframe sandbox="" src={bundleUrl(entry)} title="" tabIndex={-1} />
      </div>
    );
  }
  if (entry.type === "canvas") return <CanvasPreview entry={entry} />;
  if (entry.type === "video") {
    // #t= makes Safari paint a real frame instead of a black box.
    return (
      <div className="card-preview-video">
        <video src={`${bundleUrl(entry)}#t=0.5`} muted playsInline preload="metadata" tabIndex={-1} />
      </div>
    );
  }
  if (isTextEntry(entry)) return <MarkdownPreview entry={entry} />;
  if (isPlainTextEntry(entry) && entry.size <= MAX_INLINE_TEXT_BYTES) return <PlainTextExcerpt entry={entry} />;
  return null;
});

function PlainTextExcerpt(props: { entry: FeedEntry }) {
  const { text } = useArtifactText(bundleUrl(props.entry));
  if (!text) return null;
  return <p className="card-excerpt mono">{text.slice(0, PREVIEW_CHARS)}</p>;
}

function aspectStyle(entry: FeedEntry): { aspectRatio?: string } {
  if (!entry.naturalWidth || !entry.naturalHeight) return {};
  return { aspectRatio: `${entry.naturalWidth} / ${entry.naturalHeight}` };
}

/** A card shows the top of the page, so only the top is parsed. */
const PREVIEW_MARKDOWN_CHARS = 3000;

/**
 * The top of the rendered document, scaled down like the HTML thumbnail. The
 * whole card is one button, so links are plain text and media never loads a player.
 */
function MarkdownPreview(props: { entry: FeedEntry }) {
  const { entry } = props;
  const { text } = useArtifactText(bundleUrl(entry));
  const rendered = useMemo(() => {
    if (text == null) return null;
    return (
      <ReactMarkdown
        remarkPlugins={[remarkGfm, remarkBreaks]}
        rehypePlugins={[rehypeHighlight]}
        components={{
          a: ({ children }) => <span className="link">{children}</span>,
          img: ({ src, alt }) => (mediaKind(src) ? null : <img alt={alt} src={assetUrl(entry, src)} />),
          table: ({ children }) => (
            <div className="table-frame">
              <table>{children}</table>
            </div>
          ),
        }}
      >
        {previewMarkdown(text)}
      </ReactMarkdown>
    );
  }, [text, entry]);

  return (
    <div className="card-preview-doc body" aria-hidden="true">
      <div className="markdown">{rendered}</div>
    </div>
  );
}

/** Drops frontmatter and the opening heading: the card already shows a title. */
function previewMarkdown(raw: string): string {
  const body = parseMarkdownFrontmatter(raw).body.trimStart();
  const source = body.replace(/^#[ \t][^\n]*\n?/, "").trimStart() || body;
  if (source.length <= PREVIEW_MARKDOWN_CHARS) return source;
  const lineEnd = source.lastIndexOf("\n", PREVIEW_MARKDOWN_CHARS);
  return source.slice(0, lineEnd > 0 ? lineEnd : PREVIEW_MARKDOWN_CHARS);
}

function Frontmatter(props: { fields: FrontmatterField[] }) {
  if (props.fields.length === 0) return null;
  return (
    <section className="frontmatter" aria-label="frontmatter">
      {props.fields.map((field) => (
        <FrontmatterTreeNode field={field} key={field.key} />
      ))}
    </section>
  );
}

function FrontmatterTreeNode(props: { field: FrontmatterField }) {
  const nested = getNestedFrontmatterFields(props.field.value);
  if (nested) {
    return (
      <div className="frontmatter-node frontmatter-branch">
        <div className="frontmatter-row frontmatter-branch-row">
          <div className="frontmatter-key">{props.field.key}</div>
        </div>
        <div className="frontmatter-children">
          {nested.map((field) => (
            <FrontmatterTreeNode field={field} key={field.key} />
          ))}
        </div>
      </div>
    );
  }

  return (
    <div className="frontmatter-node">
      <div className="frontmatter-row">
        <div className="frontmatter-key">{props.field.key}</div>
        <div className="frontmatter-value">
          <FrontmatterValueView value={props.field.value} />
        </div>
      </div>
    </div>
  );
}

function FrontmatterValueView(props: { value: FrontmatterValue }) {
  if (Array.isArray(props.value)) {
    const items = props.value.filter((item): item is string => typeof item === "string");
    return items.length ? (
      <div className="frontmatter-tags">
        {items.map((item, index) => (
          <span className="frontmatter-tag" key={`${item}-${index}`}>{item}</span>
        ))}
      </div>
    ) : (
      <span className="frontmatter-empty">empty</span>
    );
  }
  return props.value ? props.value : <span className="frontmatter-empty">empty</span>;
}

function getNestedFrontmatterFields(value: FrontmatterValue): FrontmatterField[] | null {
  if (!Array.isArray(value)) return null;
  return value.every(isFrontmatterField) ? value : null;
}

function isFrontmatterField(value: unknown): value is FrontmatterField {
  return (
    !!value &&
    typeof value === "object" &&
    typeof (value as FrontmatterField).key === "string" &&
    "value" in value
  );
}
