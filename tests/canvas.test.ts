import { afterEach, beforeEach, describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers";
import { submitArtifact } from "../src/store";

function write(dir: string, rel: string, content: string): void {
  const abs = path.join(dir, rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  fs.writeFileSync(abs, content);
}

describe("canvas submit", () => {
  let root: string;
  let project: string;
  let board: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
    board = path.join(project, "onboarding-board");
    write(board, "screens/welcome.html", "<title>Welcome</title><h1>Hi</h1>");
    write(board, "screens/plan.html", "<h1>Plan</h1>");
    write(board, "shots/before.png", "png");
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  const canvas = (doc: unknown) => write(board, "canvas.json", JSON.stringify(doc));

  it("stores a directory with canvas.json as a canvas titled from it", async () => {
    canvas({
      title: "Onboarding redesign",
      pages: [
        { name: "Flow", frames: [{ file: "screens/welcome.html", width: 390, height: 844 }, { file: "./screens/plan.html" }] },
        { name: "Before", frames: [{ file: "shots/before.png", x: 0, y: 0 }] },
      ],
    });
    const { entry } = await submitArtifact({ target: board });
    expect(entry.type).toBe("canvas");
    expect(entry.entry).toBe("canvas.json");
    expect(entry.title).toBe("Onboarding redesign");
    expect(entry.files).toBe(4);
  });

  it("prefers canvas.json over an index.html in the same directory", async () => {
    write(board, "index.html", "<h1>Index</h1>");
    canvas({ pages: [{ name: "Page 1", frames: [] }] });
    const { entry } = await submitArtifact({ target: board });
    expect(entry.type).toBe("canvas");
    expect(entry.title).toBe("Onboarding board");
  });

  it("names a frame whose file isn't in the directory", async () => {
    canvas({ pages: [{ name: "Flow", frames: [{ file: "screens/missing.html" }] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/pages\.0\.frames\.0\.file: "screens\/missing\.html" is not in the directory/);
  });

  it("refuses frames that aren't pages or images", async () => {
    write(board, "notes.md", "# Notes");
    canvas({ pages: [{ name: "Flow", frames: [{ file: "notes.md" }] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/must be an HTML page or an image/);
  });

  it("points at the field that is wrong, including unknown ones", async () => {
    canvas({ pages: [{ name: "Flow", frames: [{ file: "screens/plan.html", w: 390 }] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/canvas\.json pages\.0\.frames\.0/);
    canvas({ pages: [] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/canvas\.json pages/);
  });

  it("keeps titles and stickies on a page, and names a bad one", async () => {
    canvas({
      pages: [
        {
          name: "Flow",
          frames: [{ file: "screens/plan.html", x: 0, y: 0 }],
          notes: [
            { text: "Coach", x: 0, y: -300, kind: "title" },
            { text: "Long-press shows the reply box", x: 1400, y: 0, width: 360, color: "blue" },
          ],
        },
      ],
    });
    const { entry } = await submitArtifact({ target: board });
    expect(entry.type).toBe("canvas");
    canvas({ pages: [{ name: "Flow", frames: [], notes: [{ text: "Coach", x: 0 }] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/pages\.0\.notes\.0\.y/);
    canvas({ pages: [{ name: "Flow", frames: [], notes: [{ text: "Coach", x: 0, y: 0, color: "red" }] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/pages\.0\.notes\.0\.color/);
  });

  it("refuses two pages with one name, since the viewer links to a page by name", async () => {
    canvas({ pages: [{ name: "Flow", frames: [] }, { name: "Flow", frames: [] }] });
    await expect(submitArtifact({ target: board })).rejects.toThrow(/"Flow" is used by another page/);
  });

  it("reports broken JSON as JSON", async () => {
    write(board, "canvas.json", "{ pages: ");
    await expect(submitArtifact({ target: board })).rejects.toThrow(/canvas\.json is not valid JSON/);
  });
});
