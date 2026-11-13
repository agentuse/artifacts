import { describe, expect, it } from "vitest";
import { cleanCss, sanitizeCardHtml } from "../src/cardHtml.js";

describe("sanitizeCardHtml", () => {
  it("keeps layout, tables and the named classes", () => {
    const html = '<div class="compare"><div class="pick"><h3>A</h3><p>Fast</p></div><div><h3>B</h3></div></div>' +
      "<table><tr><th>x</th><td>1</td></tr></table>";
    expect(sanitizeCardHtml(html)).toBe(html.replace("<table><tr>", "<table><tr>"));
  });

  it("drops scripts, frames and forms with their content", () => {
    const out = sanitizeCardHtml('<p>ok</p><script>alert(1)</script><iframe src="x"></iframe><form><input value="pw"><button>Go</button></form>');
    expect(out).toBe("<p>ok</p>");
  });

  it("drops event handlers and script urls, whatever their case or spacing", () => {
    const out = sanitizeCardHtml('<div onclick="x()" OnMouseOver="y()" title="t">a</div><a href=" java\tscript:alert(1)">b</a>');
    expect(out).toBe('<div title="t">a</div><a>b</a>');
  });

  it("opens web links in a new tab and drops every other href", () => {
    expect(sanitizeCardHtml('<a href="https://example.com/x">x</a><a href="/api/shares">y</a>')).toBe(
      '<a href="https://example.com/x" target="_blank" rel="noopener noreferrer">x</a><a>y</a>',
    );
  });

  it("keeps inline images and drops remote ones", () => {
    const out = sanitizeCardHtml('<img src="data:image/png;base64,AAAA" alt="a"><img src="https://evil.test/p.png" alt="b">');
    expect(out).toBe('<img src="data:image/png;base64,AAAA" alt="a"><img alt="b">');
  });

  it("keeps SVG diagrams with their case, and drops the parts that fetch or embed", () => {
    const out = sanitizeCardHtml(
      '<svg viewBox="0 0 10 10"><defs><marker id="m"><path d="M0 0"/></marker></defs>' +
        '<line x1="0" marker-end="url(#m)"/><use href="https://evil.test/x.svg#a"/>' +
        "<foreignObject><div>html</div></foreignObject><animate attributeName=\"x\"/></svg>",
    );
    expect(out).toContain('viewBox="0 0 10 10"');
    expect(out).toContain('marker-end="url(#m)"');
    expect(out).not.toMatch(/use|foreignObject|animate|evil/i);
  });

  it("unwraps unknown elements but keeps their text", () => {
    expect(sanitizeCardHtml("<custom-thing><b>bold</b></custom-thing>")).toBe("<b>bold</b>");
  });

  it("escapes text, so markup hidden in pre or entities can't come back to life", () => {
    const out = sanitizeCardHtml("<pre>&lt;img src=x onerror=alert(1)&gt;</pre><p>a &amp; b</p>");
    expect(out).toBe("<pre>&lt;img src=x onerror=alert(1)&gt;</pre><p>a &amp; b</p>");
  });

  it("drops attributes that escape the card or grab focus", () => {
    expect(sanitizeCardHtml('<div popover="manual" autofocus contenteditable>x</div>')).toBe("<div>x</div>");
  });
});

describe("cleanCss", () => {
  it("removes remote urls and imports but keeps fragments and inline images", () => {
    const css = '@import "https://evil.test/a.css"; .a{background:url(https://evil.test/b.png)} .b{fill:url(#g)} .c{background:url("data:image/png;base64,AA")}';
    const out = cleanCss(css);
    expect(out).not.toMatch(/evil|@import/);
    expect(out).toContain("url(#g)");
    expect(out).toContain('url("data:image/png;base64,AA")');
  });

  it("turns fixed and sticky positioning into static", () => {
    expect(cleanCss("div{position: fixed;inset:0}")).toBe("div{position:static;inset:0}");
  });

  it("can't close its own style element", () => {
    expect(sanitizeCardHtml("<style>p{color:red}</style><img src=x onerror=alert(1)></style>")).not.toContain("onerror");
    expect(cleanCss("a{}</style><script>")).not.toContain("<");
  });
});
