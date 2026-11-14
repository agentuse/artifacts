import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { addHandbackReply, findHandback, postHandback, setHandbackDismissed } from "../src/handbacks.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const decide = {
  status: "decide",
  title: "Ship it?",
  summary: "Built and tested.",
  asks: [{ kind: "choice", id: "q", question: "Ship?", options: [{ id: "y", label: "Yes" }, { id: "n", label: "No" }] }],
};

describe("dismissing a handback", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => rmStorageRoot(root));

  it("puts a waiting handback aside and brings it back", async () => {
    const h = await postHandback(decide, { cwd: project });
    expect(setHandbackDismissed(h.id, true).state).toBe("dismissed");
    expect(findHandback(h.id)).toMatchObject({ state: "dismissed" });
    expect(setHandbackDismissed(h.id, false).state).toBe("open");
    expect(findHandback(h.id)?.dismissedAt).toBeUndefined();
  });

  it("still takes an answer after a dismiss, and then counts as answered", async () => {
    const h = await postHandback(decide, { cwd: project });
    setHandbackDismissed(h.id, true);
    addHandbackReply(h.id, { askId: "q", optionId: "y" });
    expect(findHandback(h.id)?.state).toBe("answered");
  });

  it("refuses what isn't waiting, and a restore of what isn't dismissed", async () => {
    const h = await postHandback(decide, { cwd: project });
    expect(() => setHandbackDismissed(h.id, false)).toThrow(/isn't dismissed/);
    addHandbackReply(h.id, { askId: "q", optionId: "n" });
    expect(() => setHandbackDismissed(h.id, true)).toThrow(/still waiting/);
    expect(() => setHandbackDismissed("hb_0000000000000000", true)).toThrow(/doesn't exist/);
  });
});
