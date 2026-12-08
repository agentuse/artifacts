import path from "node:path";
import { CliError } from "./errors.js";
import { feedEntryRevisions, latestPerSlug, searchText, type ArtifactRef, type FeedEntry } from "./feed.js";
import type { ProjectInfo } from "./project.js";

/**
 * What to do when a submission doesn't clearly belong to an existing artifact:
 * `ask` stops and lists likely matches, `new` was told it is separate, and
 * `separate` (Inbox reports, where nobody can be asked) files it on its own.
 * Without one, the name alone decides.
 */
export type UnmatchedPolicy = "ask" | "new" | "separate";

export interface IdentityRequest {
  entries: FeedEntry[];
  sourcePath: string;
  project: ProjectInfo;
  slug: string;
  /** The slug came from --slug, not from the file's name. */
  named: boolean;
  title: string;
  tags: string[];
  sessionId?: string;
  policy?: UnmatchedPolicy;
}

export interface Identity extends ArtifactRef {
  projectName: string;
}

const MAX_SUGGESTIONS = 5;
const MIN_WORD = 4;

/** The artifact a submission belongs to: an existing one, or a free name for a new one. */
export function identifyArtifact(req: IdentityRequest): Identity {
  const { entries, project, slug, policy } = req;
  const byName = feedEntryRevisions(entries, project.projectId, slug)[0];
  const fresh: Identity = { projectId: project.projectId, projectName: project.name, slug };
  if (!policy) return byName ? identityOf(byName) : fresh;

  if (policy === "new") {
    if (byName && req.named) {
      throw new CliError("INVALID_INPUT", `"${slug}" is already taken in ${project.name}. Use --update to revise it, or pick another --slug.`);
    }
    return { ...fresh, slug: freeSlug(entries, project.projectId, slug) };
  }

  const sameFile = publishedFromSameFile(req);
  if (sameFile) return identityOf(sameFile);
  if (byName && (req.named || !looksUnrelated(byName, req))) return identityOf(byName);
  if (policy === "separate") return { ...fresh, slug: freeSlug(entries, project.projectId, slug) };

  const suggestions = suggestMatches(req);
  if (suggestions.length === 0) return fresh;
  throw new CliError("NEEDS_CHOICE", "is this a new version of something already published?", { suggestions });
}

/** The artifact named by a viewer link (`/p/…` or `/a/…`) or an entry id. */
export function artifactFromLink(entries: FeedEntry[], link: string): FeedEntry {
  const id = /(?:^|\/a\/)(art_[0-9a-f]+)(?:[/?#]|$)/.exec(link.trim())?.[1];
  const permalink = /(?:^|\/p\/)(proj_[0-9a-f]+)\/([^/?#]+)/.exec(link.trim());
  const named = id ? entries.find((e) => e.id === id) : undefined;
  const ref = named ?? (permalink ? { projectId: permalink[1]!, slug: permalink[2]! } : undefined);
  const newest = ref ? feedEntryRevisions(entries, ref.projectId, ref.slug)[0] : undefined;
  if (!newest) {
    throw new CliError("INVALID_INPUT", `no artifact at "${link}". Find its link with: artifacts feed --search "words from its title"`);
  }
  return newest;
}

function identityOf(entry: FeedEntry): Identity {
  return { projectId: entry.projectId, projectName: entry.projectName, slug: entry.slug };
}

/**
 * The same file under the same name is the same artifact in any project: another
 * agent may revise it from a different directory, and a temp folder used to be
 * its own project, where older artifacts are still filed.
 */
function publishedFromSameFile(req: IdentityRequest): FeedEntry | undefined {
  const fromFile = latestPerSlug(req.entries)
    .filter((e) => e.sourcePath === req.sourcePath)
    .sort((a, b) => b.submittedAt.localeCompare(a.submittedAt));
  const exact = fromFile.find((e) => e.slug === req.slug);
  if (exact || req.named) return exact;
  return fromFile.find((e) => isNumbered(e.slug, req.slug));
}

/** A file-derived name like "report" proves nothing when both the agent and the folder differ. */
function looksUnrelated(existing: FeedEntry, req: IdentityRequest): boolean {
  const sameFolder = path.dirname(existing.sourcePath) === path.dirname(req.sourcePath);
  const sameSession = !!req.sessionId && existing.origin?.sessionId === req.sessionId;
  return !sameFolder && !sameSession;
}

function isNumbered(slug: string, base: string): boolean {
  return slug.startsWith(`${base}-`) && /^\d+$/.test(slug.slice(base.length + 1));
}

function freeSlug(entries: FeedEntry[], projectId: string, base: string): string {
  const taken = new Set(entries.filter((e) => e.projectId === projectId).map((e) => e.slug));
  let slug = base;
  for (let n = 2; taken.has(slug); n += 1) slug = `${base}-${n}`;
  return slug;
}

/** Likely matches, best first: this repo's artifacts, this agent's, and any with the name it asked for. */
function suggestMatches(req: IdentityRequest): FeedEntry[] {
  const words = `${req.title} ${req.slug} ${req.tags.join(" ")}`
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((word) => word.length >= MIN_WORD);
  const score = (e: FeedEntry) => {
    const text = searchText(e);
    return (
      (e.sourcePath === req.sourcePath ? 100 : 0) +
      (e.slug === req.slug ? 50 : 0) +
      (req.sessionId && e.origin?.sessionId === req.sessionId ? 20 : 0) +
      10 * new Set(words.filter((w) => text.includes(w))).size
    );
  };
  return latestPerSlug(req.entries)
    .filter(
      (e) =>
        e.projectId === req.project.projectId ||
        (!!req.sessionId && e.origin?.sessionId === req.sessionId) ||
        (req.named && e.slug === req.slug),
    )
    .map((entry) => ({ entry, score: score(entry) }))
    .sort((a, b) => b.score - a.score || b.entry.submittedAt.localeCompare(a.entry.submittedAt))
    .slice(0, MAX_SUGGESTIONS)
    .map((s) => s.entry);
}
