import { describe, expect, it } from "vitest";
import { diffText, wordDiff } from "../src/textDiff.js";

describe("text diff", () => {
  it("keeps untouched paragraphs whole and diffs an edited one word by word", () => {
    const d = diffText("One two.\n\nKeep your CGM worn and available as instructed.\n\nEnd.", "One two.\n\nKeep your CGM on as instructed.\n\nEnd.");
    expect(d.paragraphs).toEqual([
      { kind: "same", text: "One two." },
      { kind: "edit", parts: [
        { op: "eq", text: "Keep your CGM " },
        { op: "del", text: "worn and available" },
        { op: "ins", text: "on" },
        { op: "eq", text: " as instructed." },
      ] },
      { kind: "same", text: "End." },
    ]);
    expect(d).toMatchObject({ removed: 3, added: 1 });
  });

  it("folds a one-word match between two changes into one strike and one insert", () => {
    const parts = wordDiff("Be patient. Don't deliberately change your habits.", "Hold off for now. Keep your habits.");
    expect(parts.filter((p) => p.op !== "eq").map((p) => p.op)).toEqual(["del", "ins"]);
  });

  it("shows a rewritten paragraph whole, removed then added, instead of word confetti", () => {
    const d = diffText("Those two things don't always finish at exactly the same time.", "Graduation comes later, and the app will tell you.");
    expect(d.paragraphs.map((p) => p.kind)).toEqual(["del", "ins"]);
  });

  it("marks added and removed paragraphs and handles an empty side", () => {
    expect(diffText("A.\n\nC.", "A.\n\nB is new here.\n\nC.").paragraphs.map((p) => p.kind)).toEqual(["same", "ins", "same"]);
    expect(diffText("", "Fresh text.")).toMatchObject({ paragraphs: [{ kind: "ins", text: "Fresh text." }], added: 2, removed: 0 });
    expect(diffText("Same.\r\n\r\nText.", "Same.\n\nText.")).toMatchObject({ removed: 0, added: 0 });
  });
});
