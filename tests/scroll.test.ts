import { describe, expect, it } from "vitest";
import { ARTIFACT_SCROLL_SHIM } from "../src/sanitize.js";
import { parseScrollMessage, withScrollPosition } from "../viewer/src/scroll";

describe("parseScrollMessage", () => {
  it("reads the injected script's message", () => {
    expect(parseScrollMessage({ type: "agentuse:scroll", x: 4, y: 1200 })).toEqual({ x: 4, y: 1200 });
  });

  it("rounds and floors what an artifact could send", () => {
    expect(parseScrollMessage({ type: "agentuse:scroll", x: -5, y: 10.6 })).toEqual({ x: 0, y: 11 });
  });

  it("ignores anything else", () => {
    for (const data of [
      null,
      "agentuse:scroll",
      { type: "other", x: 1, y: 1 },
      { type: "agentuse:scroll", x: "1", y: 1 },
      { type: "agentuse:scroll", x: 1 },
      { type: "agentuse:scroll", x: 1, y: Number.POSITIVE_INFINITY },
    ]) {
      expect(parseScrollMessage(data)).toBeNull();
    }
  });
});

describe("withScrollPosition", () => {
  it("leaves the URL alone at the top of the page", () => {
    expect(withScrollPosition("/api/store/a/index.html", { x: 0, y: 0 })).toBe("/api/store/a/index.html");
  });

  it("carries a vertical or a horizontal-only position", () => {
    expect(withScrollPosition("/a", { x: 0, y: 900 })).toBe("/a#sy=900&sx=0");
    expect(withScrollPosition("/a", { x: 300, y: 0 })).toBe("/a#sy=0&sx=300");
  });
});

describe("the injected script", () => {
  // Runs the real script's restore step against a fake window.
  function restore(hash: string): Array<{ left: number; top: number }> {
    const calls: Array<{ left: number; top: number }> = [];
    const fakeWindow = {
      location: { hash },
      scrollTo: (to: { left: number; top: number }) => calls.push(to),
      addEventListener: () => {},
    };
    const source = ARTIFACT_SCROLL_SHIM.replace(/^<script>/, "").replace(/<\/script>$/, "");
    new Function("window", "document", "requestAnimationFrame", source)(
      fakeWindow,
      { readyState: "loading" },
      () => {},
    );
    return calls;
  }

  it("restores a horizontal-only position, as a wide table needs", () => {
    expect(restore("#sy=0&sx=300")[0]).toMatchObject({ left: 300, top: 0 });
  });

  it("restores a vertical position", () => {
    expect(restore("#sy=900&sx=0")[0]).toMatchObject({ left: 0, top: 900 });
  });

  it("does nothing without a position", () => {
    expect(restore("")).toEqual([]);
    expect(restore("#section-2")).toEqual([]);
  });
});
