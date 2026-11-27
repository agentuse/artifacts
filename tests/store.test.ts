import { afterEach, beforeEach, describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers";
import { addComment, readComments } from "../src/comments";
import { readFeedEntries, type FeedEntry } from "../src/feed";
import { readPins, setPinned } from "../src/pins";
import { storeDir } from "../src/paths";
import {
  MAX_BUNDLE_BYTES,
  MAX_BUNDLE_FILES,
  bundleDir,
  deleteArtifact,
  forgetProjectArtifacts,
  importLocalArtifacts,
  makeSlug,
  previewPath,
  pruneStore,
  resolveBundleFile,
  submitArtifact,
} from "../src/store";

function write(dir: string, rel: string, content: string): string {
  const abs = path.join(dir, rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  fs.writeFileSync(abs, content);
  return abs;
}

describe("makeSlug", () => {
  it("lowercases and replaces unsafe characters", () => {
    expect(makeSlug("Weekly Report (Q3)")).toBe("weekly-report-q3");
  });

  it("trims separators from both ends", () => {
    expect(makeSlug("--report--")).toBe("report");
  });

  it("rejects input with nothing usable left", () => {
    expect(() => makeSlug("///")).toThrow(/slug/i);
  });
});

describe("submitArtifact", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("copies a single file into the store and logs one entry", async () => {
    const file = write(project, "report.md", "# Weekly numbers\n\nbody\n");
    const { entry, deduped } = await submitArtifact({ target: file });

    expect(deduped).toBe(false);
    expect(entry.slug).toBe("report");
    expect(entry.rev).toBe(1);
    expect(entry.title).toBe("Weekly numbers");
    expect(entry.entry).toBe("report.md");
    expect(entry.sourcePath).toBe(path.resolve(file));
    expect(fs.existsSync(path.join(bundleDir(entry), "report.md"))).toBe(true);
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("keeps a directory's support files together and picks index.html", async () => {
    write(project, "site/index.html", "<html><head><title>Dash</title></head><body>hi</body></html>");
    write(project, "site/styles.css", "body{}");
    write(project, "site/assets/logo.svg", "<svg/>");

    const { entry } = await submitArtifact({ target: path.join(project, "site") });
    expect(entry.entry).toBe("index.html");
    expect(entry.title).toBe("Dash");
    expect(entry.files).toBe(3);
    expect(fs.existsSync(path.join(bundleDir(entry), "assets", "logo.svg"))).toBe(true);
  });

  it("skips dependency directories and dotfiles", async () => {
    write(project, "site/index.md", "# Hi");
    write(project, "site/node_modules/pkg/readme.md", "# nope");
    write(project, "site/.hidden.md", "# nope");

    const { entry } = await submitArtifact({ target: path.join(project, "site") });
    expect(entry.files).toBe(1);
  });

  it("returns the existing entry when nothing changed", async () => {
    const file = write(project, "report.md", "# Same\n");
    const first = await submitArtifact({ target: file });
    const second = await submitArtifact({ target: file });

    expect(second.deduped).toBe(true);
    expect(second.entry.id).toBe(first.entry.id);
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("adds a revision when the content changes", async () => {
    const file = write(project, "report.md", "# One\n");
    const first = await submitArtifact({ target: file });
    write(project, "report.md", "# Two\n");
    const second = await submitArtifact({ target: file });

    expect(second.deduped).toBe(false);
    expect(second.entry.rev).toBe(2);
    expect(second.entry.slug).toBe(first.entry.slug);
    expect(readFeedEntries()).toHaveLength(2);
  });

  it("adds a revision when only the tags change", async () => {
    const file = write(project, "report.md", "# One\n");
    await submitArtifact({ target: file });
    const second = await submitArtifact({ target: file, tags: ["weekly"] });

    expect(second.deduped).toBe(false);
    expect(second.entry.tags).toEqual(["weekly"]);
  });

  it("honours an explicit title, slug, and tags", async () => {
    const file = write(project, "report.md", "# Ignored\n");
    const { entry } = await submitArtifact({
      target: file,
      title: "Board update",
      slug: "Board Update",
      tags: ["exec, weekly"],
    });
    expect(entry.title).toBe("Board update");
    expect(entry.slug).toBe("board-update");
    expect(entry.tags).toEqual(["exec", "weekly"]);
  });

  it("does not take a heading out of a fenced code block", async () => {
    const file = write(project, "readme.md", "```sh\n# not a title\n```\n\n# Real title\n");
    const { entry } = await submitArtifact({ target: file });
    expect(entry.title).toBe("Real title");
  });

  it("prefers frontmatter title over the first heading", async () => {
    const file = write(project, "doc.md", "---\ntitle: From frontmatter\n---\n\n# Heading\n");
    const { entry } = await submitArtifact({ target: file });
    expect(entry.title).toBe("From frontmatter");
  });

  it("falls back to a humanized slug", async () => {
    const file = write(project, "quarterly-plan.md", "just prose, no heading\n");
    const { entry } = await submitArtifact({ target: file });
    expect(entry.title).toBe("Quarterly plan");
  });

  it("accepts any single file, typed by extension", async () => {
    const cases: Array<[string, string]> = [
      ["notes.txt", "text"],
      ["clip.mp4", "video"],
      ["voice.m4a", "audio"],
      ["data.json", "text"],
      ["deck.key", "file"],
      ["Makefile", "file"],
    ];
    for (const [name, type] of cases) {
      const { entry } = await submitArtifact({ target: write(project, name, "x") });
      expect(entry.type, name).toBe(type);
      expect(fs.existsSync(path.join(bundleDir(entry), name)), name).toBe(true);
    }
  });

  it("keeps media and data out of a directory bundle's entry choice", async () => {
    write(project, "page/chart.html", "<title>Chart</title>");
    write(project, "page/data.json", "{}");
    const media = ["clip.mp4", "clip.m4v", "clip.mov", "clip.webm", "voice.mp3", "voice.m4a",
      "voice.aac", "voice.wav", "voice.ogg", "voice.oga", "voice.flac", "captions.vtt"];
    for (const name of media) write(project, `page/${name}`, "x");
    const { entry } = await submitArtifact({ target: path.join(project, "page") });
    expect(entry.entry).toBe("chart.html");
    expect(entry.type).toBe("html");
    for (const name of media) {
      expect(fs.readFileSync(path.join(bundleDir(entry), name), "utf8"), name).toBe("x");
    }
  });

  it("counts media toward the byte cap and rejects before copying anything", async () => {
    write(project, "big/index.html", "<title>Video</title>");
    const clip = write(project, "big/clip.mp4", "");
    fs.truncateSync(clip, MAX_BUNDLE_BYTES);
    await expect(submitArtifact({ target: path.join(project, "big") })).rejects.toThrow(
      /bundle is larger than 2048MB/i,
    );
    expect(fs.existsSync(storeDir())).toBe(false);
    expect(readFeedEntries()).toHaveLength(0);
  });

  it("rejects a directory with several renderable files and no index", async () => {
    write(project, "mixed/a.md", "# A");
    write(project, "mixed/b.md", "# B");
    await expect(submitArtifact({ target: path.join(project, "mixed") })).rejects.toThrow(
      /index/i,
    );
  });

  it("rejects a directory over the file cap before copying anything", async () => {
    for (let i = 0; i <= MAX_BUNDLE_FILES; i += 1) {
      write(project, `big/f${i}.md`, `# ${i}`);
    }
    await expect(submitArtifact({ target: path.join(project, "big") })).rejects.toThrow(
      /more than/i,
    );
    expect(fs.existsSync(storeDir())).toBe(false);
  });

  it("rejects a missing target", async () => {
    await expect(submitArtifact({ target: path.join(project, "nope.md") })).rejects.toThrow(
      /no such file/i,
    );
  });
});

describe("resolveBundleFile", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("resolves a file inside the bundle and defaults to the entry file", async () => {
    write(project, "site/index.html", "<html><body>hi</body></html>");
    write(project, "site/styles.css", "body{}");
    const { entry } = await submitArtifact({ target: path.join(project, "site") });

    expect(resolveBundleFile(entry, "styles.css")).toBe(
      path.join(bundleDir(entry), "styles.css"),
    );
    expect(resolveBundleFile(entry, "")).toBe(path.join(bundleDir(entry), "index.html"));
  });

  it("refuses to escape the bundle root", async () => {
    const file = write(project, "report.md", "# Hi");
    const { entry } = await submitArtifact({ target: file });

    expect(() => resolveBundleFile(entry, "../../manifest.json")).toThrow(/\.\./);
    expect(() => resolveBundleFile(entry, "..\\..\\manifest.json")).toThrow(/\.\./);
    expect(() => resolveBundleFile(entry, "a/../../b")).toThrow(/\.\./);
  });
});

describe("pruneStore", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("keeps the newest revisions and deletes the rest from disk", async () => {
    const file = path.join(project, "report.md");
    const entries: FeedEntry[] = [];
    for (let i = 1; i <= 4; i += 1) {
      write(project, "report.md", `# Version ${i}\n`);
      entries.push((await submitArtifact({ target: file })).entry);
    }
    expect(readFeedEntries()).toHaveLength(4);

    const out = await pruneStore(2);
    expect(out.removed.map((r) => r.rev).sort()).toEqual([1, 2]);
    expect(readFeedEntries().map((e) => e.rev).sort()).toEqual([3, 4]);
    expect(fs.existsSync(bundleDir(entries[0]!))).toBe(false);
    expect(fs.existsSync(bundleDir(entries[3]!))).toBe(true);
  });
});

describe("forgetProjectArtifacts", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("drops the project's feed lines and its stored bundles", async () => {
    const { entry } = await submitArtifact({ target: write(project, "report.md", "# Hi") });
    await submitArtifact({ target: write(project, "notes.md", "# Notes") });
    expect(readFeedEntries()).toHaveLength(2);

    const dropped = await forgetProjectArtifacts(entry.projectId);
    expect(dropped).toBe(2);
    expect(readFeedEntries()).toHaveLength(0);
    expect(fs.existsSync(path.join(storeDir(), entry.projectId))).toBe(false);
  });

  it("rejects a project id that has no artifacts", async () => {
    await expect(forgetProjectArtifacts("proj_nothing")).rejects.toThrow(/no artifacts/i);
  });
});

describe("importLocalArtifacts", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  it("submits every artifact already in .agentuse/artifacts", async () => {
    write(project, ".agentuse/artifacts/dash/index.html", "<html><body>d</body></html>");
    write(project, ".agentuse/artifacts/notes.md", "# Notes");
    write(project, ".agentuse/artifacts/ignored.txt", "nope");

    const results = await importLocalArtifacts(project);
    expect(results.map((r) => r.entry.slug).sort()).toEqual(["dash", "notes"]);
    expect(readFeedEntries()).toHaveLength(2);
  });

  it("fails clearly when there is nothing to import", async () => {
    await expect(importLocalArtifacts(project)).rejects.toThrow(/no artifacts directory/i);
  });

  it("preserves imported project identity when resubmitting legacy files and bundles outside Git", async () => {
    write(project, ".agentuse/artifacts/notes.md", "# Notes");
    write(project, ".agentuse/artifacts/dash/index.html", "<h1>Dashboard</h1>");
    const imported = await importLocalArtifacts(project);
    write(project, ".agentuse/artifacts/notes.md", "# Updated notes");
    write(project, ".agentuse/artifacts/dash/index.html", "<h1>Updated dashboard</h1>");
    for (const target of ["notes.md", "dash"]) {
      const next = await submitArtifact({ target: path.join(project, ".agentuse/artifacts", target) });
      expect(next.entry.rev).toBe(2);
      expect(next.entry.projectId).toBe(imported.find(r => r.entry.slug === next.entry.slug)!.entry.projectId);
    }
  });
});

describe("deleteArtifact", () => {
  let root: string;
  let project: string;
  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
  });
  afterEach(() => {
    rmStorageRoot(root);
    fs.rmSync(project, { recursive: true, force: true });
  });

  const submit = async (name: string, body: string) =>
    (await submitArtifact({ target: write(project, name, body) })).entry;

  it("removes every revision with its comments, pin and thumbnails, and leaves other artifacts alone", async () => {
    await submit("report.md", "# One\n");
    const newest = await submit("report.md", "# Two\n");
    const other = await submit("other.md", "# Other\n");
    addComment(newest, "gone");
    addComment(other, "stays");
    setPinned(newest, true);
    setPinned(other, true);
    const thumb = previewPath(newest, 320);
    fs.mkdirSync(path.dirname(thumb), { recursive: true });
    fs.writeFileSync(thumb, "webp");

    const out = await deleteArtifact(newest);

    expect(out.removed.map((r) => r.rev).sort()).toEqual([1, 2]);
    expect(readFeedEntries().map((e) => e.slug)).toEqual(["other"]);
    expect(fs.existsSync(path.dirname(bundleDir(newest)))).toBe(false);
    expect(fs.existsSync(thumb)).toBe(false);
    expect(readComments().map((c) => c.body)).toEqual(["stays"]);
    expect(readPins().map((p) => p.slug)).toEqual(["other"]);
    expect(fs.existsSync(bundleDir(other))).toBe(true);
  });

  it("rejects an artifact that doesn't exist", async () => {
    await expect(deleteArtifact({ projectId: "proj_a", slug: "none" })).rejects.toThrow(/no artifact/);
  });

  it("gives a later artifact under the same slug a new id, so no cached file can be reused", async () => {
    const first = await submit("report.md", "# Old\n");
    await deleteArtifact(first);
    const second = await submit("report.md", "# New\n");
    expect(second.rev).toBe(1);
    expect(second.id).not.toBe(first.id);
  });

  it("prunes thumbnails along with the revision", async () => {
    const first = await submit("report.md", "# One\n");
    await submit("report.md", "# Two\n");
    const thumb = previewPath(first, 960);
    fs.mkdirSync(path.dirname(thumb), { recursive: true });
    fs.writeFileSync(thumb, "webp");
    await pruneStore(1);
    expect(fs.existsSync(thumb)).toBe(false);
  });
});
