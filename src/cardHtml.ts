import { parse, HTMLElement, NodeType, TextNode, type Node } from "node-html-parser";

/**
 * The HTML an agent puts on a handback card is shown inside the viewer's own
 * page (in a shadow root), not in a sandboxed iframe like an artifact. A script
 * there could post replies that wake agents or share artifacts publicly, and
 * the agent's HTML can be steered by whatever it read. So this is an
 * allowlist, and the output is rebuilt from the parse tree rather than the
 * input with bits cut out: only listed tags, escaped text, escaped attribute
 * values. A difference between how this parser and the browser read the input
 * (the usual mutation-XSS trick) has nothing left to exploit.
 *
 * Defense in depth around it: the viewer's CSP blocks inline scripts, handlers
 * and remote images, and the card host has `contain: paint`, so nothing in it
 * can draw over the answer buttons.
 *
 * Runs when the HTML is served, like the artifact sanitizer, so a fix here
 * reaches cards already posted.
 */

export const MAX_CARD_HTML_BYTES = 50_000;

const HTML_TAGS = new Set([
  "div", "span", "p", "br", "hr", "wbr",
  "h1", "h2", "h3", "h4", "h5", "h6",
  "ul", "ol", "li", "dl", "dt", "dd",
  "table", "thead", "tbody", "tfoot", "tr", "th", "td", "caption", "colgroup", "col",
  "b", "strong", "i", "em", "u", "s", "del", "ins", "small", "sub", "sup", "mark", "q", "cite", "abbr", "time",
  "code", "pre", "kbd", "samp", "blockquote",
  "figure", "figcaption", "section", "article", "header", "footer", "aside", "main",
  "details", "summary", "a", "img", "progress", "meter", "style",
]);

/** SVG for diagrams. No `use`, `image`, `foreignObject` or animation: they fetch, embed HTML, or run. */
const SVG_TAGS = new Set([
  "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan",
  "defs", "marker", "lineargradient", "radialgradient", "stop", "clippath", "mask", "pattern", "title", "desc",
]);

/** Dropped with everything inside: their content is code, a frame, or a form control. */
const DROP_WITH_CONTENT = new Set([
  "script", "noscript", "template", "iframe", "frame", "frameset", "object", "embed", "applet",
  "form", "input", "textarea", "select", "option", "button", "dialog", "head", "title", "meta", "link", "base",
  "audio", "video", "source", "track", "canvas", "foreignobject", "use", "image", "animate", "animatemotion",
  "animatetransform", "set", "xmp", "plaintext", "noembed", "noframes", "math",
]);

const VOID_TAGS = new Set(["br", "hr", "wbr", "img", "col"]);

/** Attributes that load something, act on focus, or escape the card into the top layer. */
const DROP_ATTRS = new Set([
  "src", "srcset", "href", "xlink:href", "action", "formaction", "background", "poster", "ping",
  "autofocus", "contenteditable", "popover", "popovertarget", "popovertargetaction", "is", "nonce",
]);

const SAFE_ATTR_NAME = /^[a-zA-Z_][-a-zA-Z0-9_:.]*$/;
const DATA_IMAGE = /^data:image\/(?:png|jpe?g|gif|webp|svg\+xml)[;,]/i;

function escapeText(value: string): string {
  return value.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function escapeAttr(value: string): string {
  return escapeText(value).replace(/"/g, "&quot;");
}

/** Whitespace and control characters can split `javascript:` past a naive check. */
function looksLikeScriptUrl(value: string): boolean {
  return /^(?:javascript|vbscript|data:text\/html)/i.test(value.replace(/[\s\x00-\x1f]+/g, ""));
}

/**
 * Remote resources are what CSS can still leak through: `url()` and `@import`.
 * Only fragment and inline-image urls stay. `<` is escaped so a stylesheet can't
 * close its own `<style>` element.
 */
export function cleanCss(css: string): string {
  return css
    .replace(/@import[^;]*;?/gi, "")
    .replace(/expression\s*\(/gi, "(")
    .replace(/-moz-binding|behavior\s*:/gi, "")
    // contain: paint already keeps a fixed box inside the card; this keeps it from
    // covering the card's own content too.
    .replace(/position\s*:\s*(?:fixed|sticky)/gi, "position:static")
    .replace(/url\(\s*(['"]?)(.*?)\1\s*\)/gi, (match, _q: string, target: string) =>
      target.startsWith("#") || DATA_IMAGE.test(target) ? match : "none",
    )
    .replace(/</g, "\\3c ");
}

function attributesOf(el: HTMLElement, tag: string): string {
  let out = "";
  for (const [rawName, value] of Object.entries(el.attributes)) {
    const name = rawName.toLowerCase();
    if (!SAFE_ATTR_NAME.test(rawName) || name.startsWith("on") || looksLikeScriptUrl(value)) continue;
    if (name === "style") {
      out += ` style="${escapeAttr(cleanCss(value))}"`;
      continue;
    }
    if (DROP_ATTRS.has(name)) {
      if (tag === "a" && name === "href" && /^(?:https?:|mailto:)/i.test(value.trim())) {
        out += ` href="${escapeAttr(value.trim())}" target="_blank" rel="noopener noreferrer"`;
      } else if (tag === "img" && name === "src" && DATA_IMAGE.test(value.trim())) {
        out += ` src="${escapeAttr(value.trim())}"`;
      }
      continue;
    }
    // Presentation attributes can carry url(#id) for markers and gradients.
    out += ` ${rawName}="${escapeAttr(value.includes("url(") ? cleanCss(value) : value)}"`;
  }
  return out;
}

function render(node: Node): string {
  if (node.nodeType === NodeType.TEXT_NODE) return escapeText((node as TextNode).text);
  if (node.nodeType !== NodeType.ELEMENT_NODE) return "";
  const el = node as HTMLElement;
  const rawTag = el.rawTagName ?? "";
  const tag = rawTag.toLowerCase();
  if (!tag || DROP_WITH_CONTENT.has(tag)) return "";
  if (tag === "style") return `<style>${cleanCss(el.rawText)}</style>`;
  const inner = el.childNodes.map(render).join("");
  // Anything not on a list keeps its text and loses its element: content survives, behaviour doesn't.
  if (!HTML_TAGS.has(tag) && !SVG_TAGS.has(tag)) return inner;
  const attrs = attributesOf(el, tag);
  if (VOID_TAGS.has(tag)) return `<${rawTag}${attrs}>`;
  return `<${rawTag}${attrs}>${inner}</${rawTag}>`;
}

export function sanitizeCardHtml(input: string): string {
  const root = parse(input, {
    lowerCaseTagName: false,
    comment: false,
    // Only style keeps raw text. pre and the rest are parsed as markup, so their
    // contents go through the same allowlist instead of being passed through.
    blockTextElements: { style: true },
  });
  return root.childNodes.map(render).join("");
}
