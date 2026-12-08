import fs from "node:fs";
import { Command } from "commander";
import { postHandback, takeReplies, type StepResult } from "./handbacks.js";
import { runMcpServer } from "./mcp.js";
import { captureOrigin } from "./notify.js";
import { commentsFor, openCommentsFor, resolveComments, type Comment } from "./comments.js";
import { sketchFile } from "./sketches.js";
import { CliError, ErrorEnvelope, envelope, exitCodeFor } from "./errors.js";
import { viewerEntryUrl, viewerFeedUrl, viewerHandbackUrl, viewerLatestUrl } from "./artifacts.js";
import { feedEntryRevisions, queryFeed, readFeedEntries, type FeedEntry } from "./feed.js";
import { rootDir } from "./paths.js";
import { resolveProject } from "./project.js";
import { openBrowser } from "./browser.js";
import { deleteArtifactAndShare, forgetProjectAndShares } from "./share.js";
import { DEFAULT_KEEP_REVISIONS, importLocalArtifacts, pruneStore, submitArtifact } from "./store.js";
import { parseAge, parseSize, purge, type PurgeItem } from "./purge.js";
import {
  DEFAULT_PORT,
  isServerRunning,
  startServer,
  stopServer,
} from "./server.js";

interface GlobalOpts {
  json: boolean;
}

function emit(json: boolean, value: unknown, human: () => void): void {
  if (json) {
    process.stdout.write(JSON.stringify(value, null, 2) + "\n");
  } else {
    human();
  }
}

function human(line: string): void {
  process.stdout.write(line + "\n");
}

function fail(json: boolean, err: unknown): never {
  const env: ErrorEnvelope = envelope(err);
  if (json) {
    process.stdout.write(JSON.stringify(env, null, 2) + "\n");
  } else {
    const code = env.error.code;
    process.stderr.write(`error[${code}]: ${env.error.message}\n`);
    if (env.error.detail && code !== "NEEDS_CHOICE") {
      process.stderr.write(JSON.stringify(env.error.detail, null, 2) + "\n");
    }
  }
  process.exit(exitCodeFor(env.error.code));
}

function stepMark(result: StepResult, checklist?: "todo"): string {
  if (checklist === "todo") return result === "works" ? "Done  " : "STUCK ";
  return result === "works" ? "Works " : "BROKEN";
}

function fmtSize(n: number): string {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / 1024 / 1024).toFixed(2)} MB`;
}

function fmtPurgeItem(item: PurgeItem): string {
  const what = item.kind === "artifact"
    ? `artifact  ${item.title} (rev ${item.rev})`
    : `media     ${item.name}, in handback "${item.title}"`;
  return `  ${fmtSize(item.bytes).padStart(10)}  ${item.createdAt.slice(0, 10)}  ${what}`;
}

function fmtEntry(entry: FeedEntry): string {
  const tags = entry.tags.length ? `  [${entry.tags.join(" ")}]` : "";
  return `  ${entry.submittedAt}  ${entry.projectName}  ${entry.title}${tags}  (${entry.id})`;
}

/** For --json: the absolute path an agent opens, next to the stored name. */
function withSketchFile(c: Comment): Comment & { sketchFile?: string } {
  const sketch = c.sketch ? sketchFile(c.sketch) : undefined;
  return sketch ? { ...c, sketchFile: sketch } : c;
}

function printComments(comments: Comment[]): void {
  for (const c of comments) {
    const state = c.resolvedAt ? ", resolved" : "";
    human(`  ${c.id} on ${c.slug} (rev ${c.rev}${state}):`);
    if (c.quote) {
      const passage = `${c.quote.before ? `…${c.quote.before}` : ""}[[${c.quote.text}]]${c.quote.after ? `${c.quote.after}…` : ""}`;
      human(`    About this passage: ${passage.replace(/\s*\n\s*/g, " ")}`);
      if (c.quote.selector) human(`    Reported location: ${c.quote.selector}`);
    }
    if (c.body) for (const line of c.body.split("\n")) human(`    ${line}`);
    const sketch = c.sketch ? sketchFile(c.sketch) : undefined;
    if (sketch) human(`    The user drew on it. Open the image: ${sketch}`);
  }
  if (comments.some((c) => !c.resolvedAt)) human(`  When you have dealt with one, run: artifacts resolve <id>`);
}

function currentPort(): number {
  return isServerRunning()?.port ?? DEFAULT_PORT;
}

/** An agent can only choose between artifacts it can see, so the matches go in the message itself. */
function withChoiceHelp(err: unknown): unknown {
  if (!(err instanceof CliError) || err.code !== "NEEDS_CHOICE") return err;
  const port = currentPort();
  const suggestions = (err.detail?.suggestions as FeedEntry[]).map((e) => ({
    title: e.title,
    project: e.projectName,
    updated: e.submittedAt.slice(0, 10),
    url: viewerLatestUrl({ port }, e.projectId, e.slug),
  }));
  const message = [
    `Not published yet: ${err.message}`,
    ...suggestions.map((s) => `  ${s.title} (${s.project}, ${s.updated})\n    ${s.url}`),
    "A new version of one of these: run it again with --update <link>",
    "Separate, and the user would want both: run it again with --new",
    'Not listed? artifacts feed --search "words from its title"',
  ].join("\n");
  return new CliError(err.code, message, { suggestions });
}

function positiveInt(raw: string | undefined, label: string): number | undefined {
  if (raw == null) return undefined;
  const n = Number.parseInt(raw, 10);
  if (!Number.isFinite(n) || n <= 0) {
    throw new CliError("INVALID_INPUT", `${label} must be a positive integer`);
  }
  return n;
}

/** The running viewer does the delete when there is one: only it holds the cloud key. */
async function deleteThroughViewer<T>(port: number, route: string): Promise<T> {
  const res = await fetch(`http://127.0.0.1:${port}${route}`, {
    method: "DELETE",
    headers: { "content-type": "application/json", "x-artifacts-share": "1" },
  });
  if (!res.ok) throw new CliError(res.status === 404 ? "INVALID_INPUT" : "GENERIC", await res.text());
  // An older server answers an unknown route with the viewer's index.html and a 200.
  if (!res.headers.get("content-type")?.includes("application/json")) {
    throw new CliError("GENERIC", "The running viewer is out of date and deleted nothing. Restart it and retry.");
  }
  return (await res.json()) as T;
}

export async function runCli(argv: string[]): Promise<void> {
  const program = new Command();
  program
    .name("artifacts")
    .description("Submit artifacts from AI agents and browse them in a local feed")
    .option("--json", "emit machine-readable JSON")
    .allowExcessArguments(false);

  program
    .command("submit")
    .description(
      "Copy a file or directory into the artifact store and add it to the feed. " +
        "A directory becomes one bundle (index.html/index.md plus its assets).",
    )
    .argument("<path>", "file or directory to submit")
    .option("--title <title>", "feed title (default: derived from the file)")
    .option("--tag <tag...>", "tag for filtering; repeatable or comma-separated")
    .option("--slug <slug>", "stable key for this artifact (default: derived from the path)")
    .option("--update <link>", "add a revision to this artifact: its link or id, from any folder or project")
    .option("--new", "publish as a separate artifact when asked whether it updates an existing one")
    .option("--open", "open the artifact in the browser after submitting")
    .action(async (target: string, opts: Record<string, string | string[] | boolean>) => {
      const global = program.opts<GlobalOpts>();
      try {
        const update = typeof opts.update === "string" ? opts.update : undefined;
        if (update !== undefined && (opts.new || opts.slug !== undefined)) {
          throw new CliError("INVALID_INPUT", "--update already says which artifact this is; drop --new and --slug");
        }
        const result = await submitArtifact({
          target,
          title: typeof opts.title === "string" ? opts.title : undefined,
          tags: Array.isArray(opts.tag) ? opts.tag : typeof opts.tag === "string" ? [opts.tag] : [],
          slug: typeof opts.slug === "string" ? opts.slug : undefined,
          workingDir: process.cwd(),
          update,
          unmatched: opts.new ? "new" : "ask",
        });
        // The permalink, not the revision link: it is what someone bookmarks,
        // and it keeps working as the artifact is re-submitted.
        const url = viewerLatestUrl({ port: currentPort() }, result.entry.projectId, result.entry.slug);
        const revisionUrl = viewerEntryUrl({ port: currentPort() }, result.entry.id);
        if (opts.open && !global.json) openBrowser(url);
        // Resubmitting is when an agent is working on this artifact, so this is
        // the one place every agent is guaranteed to see what the user asked for.
        const openComments = openCommentsFor(result.entry.projectId, result.entry.slug);
        emit(global.json, { ...result, url, revisionUrl, openComments: openComments.map(withSketchFile) }, () => {
          const what = result.deduped ? "unchanged" : `rev ${result.entry.rev}`;
          human(`✓ ${result.entry.title} (${what})`);
          human(`  ${url}`);
          if (openComments.length) {
            human(`  Open comments from the user:`);
            printComments(openComments);
          }
        });
      } catch (e) {
        fail(global.json, withChoiceHelp(e));
      }
    });

  program
    .command("feed")
    .description("List submitted artifacts, newest first")
    .option("--project <projectId>", "only this project")
    .option("--tag <tag>", "only this tag")
    .option("--search <words>", "only artifacts whose title, name, project or tags contain every word")
    .option("--limit <n>", "maximum entries (default 30)")
    .option("--all-revisions", "include superseded revisions")
    .action((opts: Record<string, string | boolean>) => {
      const global = program.opts<GlobalOpts>();
      try {
        const page = queryFeed({
          projectId: typeof opts.project === "string" ? opts.project : undefined,
          tag: typeof opts.tag === "string" ? opts.tag : undefined,
          q: typeof opts.search === "string" ? opts.search : undefined,
          limit: positiveInt(typeof opts.limit === "string" ? opts.limit : undefined, "--limit"),
          allRevisions: !!opts.allRevisions,
        });
        const port = currentPort();
        const entries = page.entries.map((e) => ({ ...e, url: viewerLatestUrl({ port }, e.projectId, e.slug) }));
        emit(global.json, { ...page, entries }, () => {
          if (!page.entries.length && page.all > 0) {
            human("(no artifacts match)");
            return;
          }
          if (!page.entries.length) {
            human("(no artifacts submitted yet)");
            human("Submit one with: artifacts submit <path>");
            return;
          }
          for (const entry of entries) {
            human(fmtEntry(entry));
            human(`    ${entry.slug}  ${entry.url}`);
          }
          human(`  — ${page.entries.length} of ${page.total}`);
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("comments")
    .description("List open comments the user left on an artifact, or on every artifact in this project")
    .argument("[slug]", "only this artifact")
    .option("--project <projectId>", "project (default: the current directory's)")
    .option("--all", "include resolved comments")
    .action((slug: string | undefined, opts: { project?: string; all?: boolean }) => {
      const global = program.opts<GlobalOpts>();
      try {
        const projectId = opts.project ?? resolveProject().projectId;
        const comments = opts.all ? commentsFor(projectId, slug) : openCommentsFor(projectId, slug);
        emit(global.json, { projectId, comments: comments.map(withSketchFile) }, () => {
          if (!comments.length) {
            human(opts.all ? "(no comments)" : "(no open comments)");
            return;
          }
          printComments(comments);
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("handback")
    .description(
      "Hand the thread back to the user: what you did and what you need from them, as JSON " +
        "(status, title ≤60, summary ≤140, did[], asks[], html). html is static HTML shown in the card under the " +
        "question, with built-in styles; --attach adds a full report for anything longer or scripted.",
    )
    .argument("[file]", "JSON file with the handback; omit or use - to read stdin")
    .option("--html <file>", "static HTML for the card (≤50KB), instead of an html field in the JSON")
    .option("--media <paths...>", "screenshots or recordings the work produced (png, jpg, webp, gif, mp4, mov, webm; up to 8), shown first on the card")
    .option("--attach <path>", "HTML/markdown file or directory to attach as a full report")
    .option("--visual <path>", "old name for --attach")
    .action(async (file: string | undefined, opts: { html?: string; media?: string[]; attach?: string; visual?: string }) => {
      const global = program.opts<GlobalOpts>();
      try {
        const raw = file && file !== "-" ? fs.readFileSync(file, "utf8") : fs.readFileSync(0, "utf8");
        let input: unknown;
        try {
          input = JSON.parse(raw);
        } catch {
          throw new CliError("INVALID_INPUT", "handback: the input isn't valid JSON");
        }
        if (opts.html) {
          if (!input || typeof input !== "object" || Array.isArray(input)) {
            throw new CliError("INVALID_INPUT", "handback: the input must be a JSON object");
          }
          if ((input as { html?: unknown }).html) {
            throw new CliError("INVALID_INPUT", "handback: pass the card HTML either as --html or as the html field, not both");
          }
          input = { ...input, html: fs.readFileSync(opts.html, "utf8") };
        }
        const handback = await postHandback(input, { visual: opts.attach ?? opts.visual, media: opts.media });
        const url = handback.visual
          ? viewerLatestUrl({ port: currentPort() }, handback.visual.projectId ?? handback.projectId, handback.visual.slug)
          : undefined;
        const inboxUrl = viewerHandbackUrl({ port: currentPort() }, handback.id);
        emit(global.json, { handback, url, inboxUrl }, () => {
          human(`✓ handback ${handback.id} (${handback.status}): ${handback.title}`);
          human(`  Inbox: ${inboxUrl}`);
          if (url) human(`  Report: ${url}`);
          if (handback.media?.length) human(`  Media: ${handback.media.length} file${handback.media.length === 1 ? "" : "s"} on the card`);
          human(`  End your reply to the user with the Inbox link.`);
          if (handback.asks.length) human(`  When the user answers you'll be told; read it with: artifacts replies ${handback.id}`);
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("mcp")
    .description("Run the handback tools as a stdio MCP server, for Claude Code, Codex and pi")
    .action(async () => {
      const global = program.opts<GlobalOpts>();
      try {
        // src/ and dist/ both sit one level under the package root.
        const pkg = JSON.parse(fs.readFileSync(new URL("../package.json", import.meta.url), "utf8")) as { version: string };
        await runMcpServer(pkg.version);
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("replies")
    .description("Read the user's answers to your handbacks (this agent session's, or this project's) and mark them read")
    .argument("[handbackId]", "only this handback")
    .action((handbackId: string | undefined) => {
      const global = program.opts<GlobalOpts>();
      try {
        const scope = handbackId
          ? { handbackId }
          : { sessionId: captureOrigin()?.sessionId, projectId: resolveProject().projectId };
        const replies = takeReplies(scope);
        emit(global.json, { replies }, () => {
          if (!replies.length) {
            human("(no new replies)");
            return;
          }
          for (const r of replies) {
            human(`  ${r.handbackId} · ${r.question}`);
            if (r.option) human(`    Chose: ${r.option}`);
            for (const c of r.checked ?? []) human(`    ${stepMark(c.result, r.checklist)}  ${c.step}`);
            if (r.text) for (const line of r.text.split("\n")) human(`    ${line}`);
            if (r.sketchFile) human(`    The user drew on it. Open the image: ${r.sketchFile}`);
          }
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("resolve")
    .description("Mark comments as dealt with")
    .argument("<id...>", "comment ids from `artifacts comments`")
    .action((ids: string[]) => {
      const global = program.opts<GlobalOpts>();
      try {
        const comments = resolveComments(ids);
        emit(global.json, { comments }, () => human(`✓ resolved ${comments.length} comment(s)`));
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("import")
    .description("Submit everything already in this project's .agentuse/artifacts directory")
    .argument("[dir]", "project directory", ".")
    .action(async (dir: string) => {
      const global = program.opts<GlobalOpts>();
      try {
        const results = await importLocalArtifacts(dir);
        const added = results.filter((r) => !r.deduped).length;
        emit(global.json, { imported: results.length, added, results }, () => {
          human(`✓ imported ${results.length} artifact(s), ${added} new`);
          for (const r of results) human(fmtEntry(r.entry));
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("delete")
    .description("Delete an artifact: every revision, its comments and pin, and any cloud share")
    .argument("<slug>", "the artifact, as shown by `artifacts feed --json`")
    .option("--project <projectId>", "project (default: the current directory's)")
    .action(async (slug: string, opts: { project?: string }) => {
      const global = program.opts<GlobalOpts>();
      try {
        const projectId = opts.project ?? resolveProject().projectId;
        const newest = feedEntryRevisions(readFeedEntries(), projectId, slug)[0];
        if (!newest) throw new CliError("INVALID_INPUT", `no artifact "${slug}" in project ${projectId}`);
        const server = isServerRunning();
        const out = server
          ? await deleteThroughViewer<Awaited<ReturnType<typeof deleteArtifactAndShare>>>(server.port, `/api/entry/${encodeURIComponent(newest.id)}`)
          : await deleteArtifactAndShare(newest);
        emit(global.json, { projectId, slug, ...out }, () =>
          human(
            `✓ deleted ${slug}: ${out.removed.length} revision(s), freed ${fmtSize(out.freedBytes)}` +
              (out.shareRevoked ? ", shared link revoked" : ""),
          ),
        );
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("prune")
    .description("Delete superseded revisions from the store, keeping the newest few")
    .option("--keep <n>", `revisions to keep per artifact (default ${DEFAULT_KEEP_REVISIONS})`)
    .action(async (opts: Record<string, string>) => {
      const global = program.opts<GlobalOpts>();
      try {
        const keep = positiveInt(opts.keep, "--keep") ?? DEFAULT_KEEP_REVISIONS;
        const out = await pruneStore(keep);
        emit(global.json, out, () =>
          human(`✓ removed ${out.removed.length} revision(s), freed ${fmtSize(out.freedBytes)}`),
        );
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("purge")
    .description("Free disk: delete stored artifact revisions and handback media by size and age; the feed and Inbox show them as deleted")
    .option("--larger-than <size>", "only items bigger than this, e.g. 20MB, 500KB, 1GB")
    .option("--older-than <age>", "only items older than this, e.g. 12h, 30d, 2w")
    .option("--dry-run", "list what would be deleted, delete nothing")
    .action(async (opts: { largerThan?: string; olderThan?: string; dryRun?: boolean }) => {
      const global = program.opts<GlobalOpts>();
      try {
        const out = await purge({
          largerThan: opts.largerThan === undefined ? undefined : parseSize(opts.largerThan),
          olderThanMs: opts.olderThan === undefined ? undefined : parseAge(opts.olderThan),
          dryRun: opts.dryRun,
        });
        emit(global.json, out, () => {
          const n = `${out.items.length} item(s), ${fmtSize(out.freedBytes)}`;
          human(out.dryRun ? `Would delete ${n}. Nothing was deleted (--dry-run).` : `✓ deleted ${n}`);
          for (const item of out.items) human(fmtPurgeItem(item));
          if (out.items.length) human("Skipped: pinned artifacts, and handbacks still waiting for an answer with their reports.");
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("open")
    .description("Ensure the viewer is running, then print/open this project's feed URL")
    .option("--port <n>", `preferred port when starting the server (default ${DEFAULT_PORT})`)
    .option("--detach", "run server in background when starting it")
    .option("--no-browser", "do not open the browser")
    .action(async (opts: Record<string, string | boolean>) => {
      const global = program.opts<GlobalOpts>();
      try {
        const project = resolveProject();
        const existing = isServerRunning();
        const status = existing ?? await startServer({
          preferredPort: opts.port ? parseInt(String(opts.port), 10) : DEFAULT_PORT,
          detach: !!opts.detach,
        });
        const url = viewerFeedUrl({ port: status.port }, { projectId: project.projectId });
        if (opts.browser !== false && !global.json) openBrowser(url);
        emit(global.json, { project, server: status, url }, () => human(`viewer: ${url}`));
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("url")
    .description("Print the viewer feed URL, filtered to the current project")
    .option("--all", "link to the unfiltered feed")
    .action((opts: { all?: boolean }) => {
      const global = program.opts<GlobalOpts>();
      try {
        const projectId = opts.all ? undefined : resolveProject().projectId;
        const url = viewerFeedUrl({ port: currentPort() }, { projectId });
        emit(global.json, { url, projectId }, () => human(url));
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("where")
    .description("Print storage path")
    .action(() => {
      const global = program.opts<GlobalOpts>();
      emit(global.json, { path: rootDir() }, () => human(rootDir()));
    });

  // Projects are not registered anywhere: they are whatever the feed reports.
  // `resolveProject()` derives the id from the git root at submit time.
  const project = program
    .command("project")
    .description("Inspect and delete artifacts by project");

  project
    .command("list")
    .description("List projects that have submitted artifacts")
    .action(() => {
      const global = program.opts<GlobalOpts>();
      try {
        const { projects } = queryFeed({ limit: 1 });
        emit(global.json, { projects }, () => {
          if (projects.length === 0) {
            human("(no artifacts submitted yet)");
            return;
          }
          for (const p of projects) human(`  ${p.projectId}  ${p.projectName}  ${p.count}`);
        });
      } catch (e) {
        fail(global.json, e);
      }
    });

  project
    .command("forget")
    .description("Delete every artifact submitted from a project, from the feed and from disk, and revoke their cloud shares")
    .argument("<projectId>")
    .action(async (projectId: string) => {
      const global = program.opts<GlobalOpts>();
      try {
        const server = isServerRunning();
        const out = server
          ? await deleteThroughViewer<Awaited<ReturnType<typeof forgetProjectAndShares>>>(server.port, `/api/projects/${encodeURIComponent(projectId)}`)
          : await forgetProjectAndShares(projectId);
        emit(global.json, { projectId, ...out }, () =>
          human(
            `✓ dropped ${out.droppedArtifacts} artifact(s) from ${projectId}` +
              (out.sharesRevoked ? `, ${out.sharesRevoked} shared link(s) revoked` : ""),
          ),
        );
      } catch (e) {
        fail(global.json, e);
      }
    });

  program
    .command("serve")
    .description("Start local viewer server")
    .option("--port <n>", `preferred port (default ${DEFAULT_PORT})`)
    .option("--detach", "run in background")
    .option("--stop", "stop a running detached server")
    .option("--fail-if-running", "exit non-zero if a server is already running")
    .action(async (opts: Record<string, string | boolean>) => {
      const global = program.opts<GlobalOpts>();
      try {
        if (opts.stop) {
          const stopped = await stopServer();
          emit(global.json, stopped, () =>
            human(stopped.stopped ? `✓ stopped pid ${stopped.pid}` : "no server running"),
          );
          return;
        }
        const existing = isServerRunning();
        if (existing) {
          if (opts["fail-if-running"]) {
            throw new CliError(
              "INVALID_INPUT",
              `server already running (pid ${existing.pid}, port ${existing.port})`,
            );
          }
          const url = viewerFeedUrl({ port: existing.port });
          emit(global.json, { ...existing, url }, () => human(`already running: ${url}`));
          return;
        }
        const preferredPort = opts.port ? parseInt(String(opts.port), 10) : DEFAULT_PORT;
        const detach = !!opts.detach;
        const out = await startServer({ preferredPort, detach });
        const url = viewerFeedUrl({ port: out.port });
        emit(global.json, { ...out, url }, () => human(`viewer: ${url}`));
      } catch (e) {
        fail(global.json, e);
      }
    });

  await program.parseAsync(argv, { from: "user" });
}
