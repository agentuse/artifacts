import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { CliError } from "../src/errors";
import { queryFeed, readFeedEntries, type FeedEntry } from "../src/feed";
import { postHandback } from "../src/handbacks";
import { resolveProject } from "../src/project";
import { deleteHandbackAndReport } from "../src/share";
import { submitArtifact, type SubmitOptions } from "../src/store";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers";

let root: string;
let repo: string;
let scratch: string;

beforeEach(() => {
  root = tempStorageRoot();
  repo = tempProjectDir();
  scratch = tempProjectDir();
  const git = (...args: string[]) => execFileSync("git", ["-C", repo, ...args], { stdio: "ignore" });
  git("init", "-q");
  git("-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "root");
});
afterEach(() => {
  rmStorageRoot(root);
  for (const dir of [repo, scratch]) fs.rmSync(dir, { recursive: true, force: true });
});

function page(rel: string, text: string, base = scratch): string {
  const abs = path.join(base, rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  fs.writeFileSync(abs, `# ${text}\n`);
  return abs;
}

/** Submits the way the CLI does, from inside the repo. */
async function submit(target: string, opts: Partial<SubmitOptions> = {}): Promise<FeedEntry> {
  return (await submitArtifact({ target, workingDir: repo, unmatched: "ask", ...opts })).entry;
}

async function asked(run: Promise<unknown>): Promise<string[]> {
  const err = await run.then(() => undefined, (e: unknown) => e);
  expect(err).toBeInstanceOf(CliError);
  expect((err as CliError).code).toBe("NEEDS_CHOICE");
  return ((err as CliError).detail!.suggestions as FeedEntry[]).map((e) => e.slug);
}

const card = { status: "done", title: "Card title", summary: "Done." };

describe("which artifact a submission belongs to", () => {
  it("files a temp file under the repo the agent works in, so a new folder still updates the same name", async () => {
    const first = await submit(page("a/index.md", "Widgets"), { slug: "widgets" });
    const second = await submit(page("b/index.md", "Widgets, redone"), { slug: "widgets" });
    expect(first.projectId).toBe(resolveProject(repo).projectId);
    expect([second.projectId, second.slug, second.rev]).toEqual([first.projectId, "widgets", 2]);
  });

  it("keeps a file that is in a repo under that repo", async () => {
    const entry = await submit(page("docs/plan.md", "Plan", repo), { workingDir: scratch });
    expect(entry.projectId).toBe(resolveProject(repo).projectId);
  });

  it("stops before publishing a new name and puts the likeliest match first", async () => {
    await submit(page("bf/sequence.md", "Black Friday 2026: email sequence"));
    await submit(page("x/other.md", "Pricing research"), { unmatched: "new" });
    const rewrite = page("bf2/bf26-emails.md", "Black Friday emails rewrite");
    expect(await asked(submit(rewrite))).toEqual(["sequence", "other"]);
    expect(readFeedEntries()).toHaveLength(2);
    expect((await submit(rewrite, { unmatched: "new" })).rev).toBe(1);
  });

  it("asks about an explicit name that exists in another project", async () => {
    await submitArtifact({ target: page("old/index.md", "Renewal"), slug: "renewal" });
    expect(await asked(submit(page("new/index.md", "Renewal"), { slug: "renewal" }))).toEqual(["renewal"]);
  });

  it("asks instead of overwriting when only a file name matches from another folder", async () => {
    await submit(page("a/report.md", "Sleep study"));
    const other = page("b/report.md", "Server costs");
    expect(await asked(submit(other))).toEqual(["report"]);
    expect((await submit(other, { unmatched: "new" })).slug).toBe("report-2");
    page("b/report.md", "Server costs, updated");
    const again = await submit(other);
    expect([again.slug, again.rev]).toEqual(["report-2", 2]);
  });

  it("refuses --new for a name that is taken", async () => {
    await submit(page("a/index.md", "Plan"), { slug: "plan" });
    await expect(submit(page("b/index.md", "Plan"), { slug: "plan", unmatched: "new" })).rejects.toThrow(/already taken/);
  });

  it("keeps updating an artifact filed under its temp folder before this rule", async () => {
    const target = page("mortgage/index.md", "Mortgage");
    const old = (await submitArtifact({ target, slug: "mortgage" })).entry;
    page("mortgage/index.md", "Mortgage, new rate");
    const next = await submit(target, { slug: "mortgage" });
    expect([next.projectId, next.rev]).toEqual([old.projectId, 2]);
  });

  it("updates the same file under the same name when another agent works elsewhere", async () => {
    const target = page("guide.md", "Guide");
    const first = await submit(target, { slug: "reshoot-guide" });
    page("guide.md", "Guide, revised");
    const next = await submit(target, { slug: "reshoot-guide", workingDir: scratch });
    expect([next.projectId, next.rev]).toEqual([first.projectId, 2]);
  });

  it("updates the linked artifact from anywhere, keeping its title and tags unless given", async () => {
    const old = (await submitArtifact({ target: page("a/film.md", "x", repo), title: "The film", tags: ["video"] })).entry;
    for (const [i, link] of [`https://host.ts.net/p/${old.projectId}/film#page=1`, `http://127.0.0.1:7878/a/${old.id}`, old.id].entries()) {
      const next = await submit(page("elsewhere/cut.md", `cut ${i}`), { update: link });
      expect([next.projectId, next.slug, next.rev, next.title, next.tags]).toEqual([old.projectId, "film", i + 2, "The film", ["video"]]);
    }
    await expect(submit(page("a.md", "x"), { update: "https://host/p/proj_000000000000/nope" })).rejects.toThrow(/no artifact at/);
  });
});

describe("a report attached to a card", () => {
  it("reuses the published artifact, and deleting the card keeps it", async () => {
    const spec = page("docs/spec.md", "Spec", repo);
    const published = await submit(spec, { slug: "app-spec", title: "The spec" });
    const handback = await postHandback(card, { visual: spec, cwd: scratch });
    expect(handback.visual).toEqual({ entryId: published.id, slug: "app-spec", projectId: published.projectId });
    expect(readFeedEntries()).toHaveLength(1);
    expect((await deleteHandbackAndReport(handback.id)).report).toBe("kept");
    expect(readFeedEntries()).toHaveLength(1);
  });

  it("revises a published artifact from the same file without renaming it after the card", async () => {
    const spec = page("docs/spec.md", "Spec", repo);
    await submit(spec, { title: "The spec", tags: ["spec"] });
    page("docs/spec.md", "Spec, revised", repo);
    await postHandback(card, { visual: spec, cwd: repo });
    expect(readFeedEntries().map((e) => [e.slug, e.rev, e.title, e.tags])).toEqual([
      ["spec", 1, "The spec", ["spec"]],
      ["spec", 2, "The spec", ["spec"]],
    ]);
  });

  it("never asks, and keeps unrelated reports with the same file name apart", async () => {
    await postHandback(card, { visual: page("a/report.md", "One"), cwd: repo });
    await postHandback(card, { visual: page("b/report.md", "Two"), cwd: repo });
    expect(readFeedEntries().map((e) => [e.slug, e.rev])).toEqual([["report", 1], ["report-2", 1]]);
  });
});

describe("search", () => {
  it("finds artifacts containing every word, in any order", async () => {
    await submit(page("a/one.md", "Black Friday 2026: email sequence"));
    await submit(page("a/two.md", "Black Friday page"), { unmatched: "new" });
    expect(queryFeed({ q: "email black" }).entries.map((e) => e.slug)).toEqual(["one"]);
    expect(queryFeed({ q: "black friday" }).total).toBe(2);
  });
});

describe("the submit command", () => {
  const cli = (...args: string[]) =>
    spawnSync(path.resolve("node_modules/.bin/tsx"), [path.resolve("src/bin.ts"), ...args], { cwd: repo, encoding: "utf8", env: { ...process.env, ARTIFACTS_VIEWER_URL: "" } });

  it("shows the matches with links, then publishes with --update", async () => {
    const first = await submit(page("a/index.md", "Widgets"), { slug: "widgets" });
    const target = page("b/gallery.md", "Widget gallery");
    const stopped = cli("submit", target);
    expect(stopped.status).toBe(3);
    const link = `/p/${first.projectId}/widgets`;
    expect(stopped.stderr).toContain("Not published yet");
    expect(stopped.stderr).toContain(link);
    const json = JSON.parse(cli("--json", "submit", target).stdout) as { error: { code: string; detail: { suggestions: object[] } } };
    expect(json.error.code).toBe("NEEDS_CHOICE");
    expect(json.error.detail.suggestions[0]).not.toHaveProperty("origin");
    expect(cli("submit", target, "--update", link).stdout).toContain("(rev 2)");
    expect(cli("submit", target, "--update", link, "--new").status).toBe(2);
    expect(cli("feed", "--search", "widgets").stdout).toContain(link);
  }, 30_000);
});
