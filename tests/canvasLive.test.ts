import { describe, expect, it } from "vitest";
import { liveFrames, restoredFrameIndex } from "../viewer/src/canvas";

const row = (count: number, width = 400, height = 800, gap = 100) =>
  Array.from({ length: count }, (_, i) => ({ x: i * (width + gap), y: 0, width, height }));
const viewport = { width: 1000, height: 800 };
const none = { live: new Set<number>(), selected: null, max: 12 };

describe("liveFrames", () => {
  it("keeps frames far off screen unloaded", () => {
    const frames = row(20);
    const live = liveFrames(frames, { x: 0, y: 0, scale: 1 }, viewport, none);
    expect([...live].sort((a, b) => a - b)).toEqual([0, 1, 2]);
  });

  it("caps the live frames, keeping the ones filling the screen", () => {
    const frames = row(23, 390, 844, 40);
    const live = liveFrames(frames, { x: 0, y: 0, scale: 0.2 }, viewport, { ...none, max: 6 });
    expect(live.size).toBe(6);
    // 0.2 × 1000px shows frames 0–11 whole; the six nearest the middle win.
    expect([...live].sort((a, b) => a - b)).toEqual([3, 4, 5, 6, 7, 8]);
  });

  it("loads nothing too small to read", () => {
    const live = liveFrames(row(5), { x: 0, y: 0, scale: 0.05 }, viewport, none);
    expect(live.size).toBe(0);
  });

  it("zoomed into one tall frame, only that frame is live", () => {
    const frames = row(7, 1280, 7600, 100);
    const live = liveFrames(frames, { x: -1000, y: -4000, scale: 4 }, viewport, none);
    expect([...live]).toEqual([0]);
  });

  it("lets a live frame stay a little past where a new one would load", () => {
    const frames = [{ x: 1800, y: 0, width: 400, height: 800 }];
    const view = { x: 0, y: 0, scale: 1 };
    expect(liveFrames(frames, view, viewport, none).size).toBe(0);
    expect(liveFrames(frames, view, viewport, { ...none, live: new Set([0]) }).size).toBe(1);
  });

  it("keeps the selected frame live beyond the cap", () => {
    const frames = row(10, 100, 100, 10);
    const live = liveFrames(frames, { x: 0, y: 0, scale: 1 }, viewport, { live: new Set(), selected: 9, max: 2 });
    expect(live.has(9)).toBe(true);
    expect(live.size).toBe(3);
  });
});

describe("restoring a full-screen canvas frame", () => {
  const detail = { file: "detail.html" };
  const overview = { file: "overview.html" };
  const saved = { file: detail.file, index: 1 };

  it("keeps the selected occurrence on reload and follows its file after a reorder", () => {
    expect(restoredFrameIndex([detail, detail], saved)).toBe(1);
    expect(restoredFrameIndex([detail, overview], saved)).toBe(0);
  });

  it("shows the board when the frame was removed or no frame was open", () => {
    expect(restoredFrameIndex([overview], saved)).toBeNull();
    expect(restoredFrameIndex([detail])).toBeNull();
  });
});
