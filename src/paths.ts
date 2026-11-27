import os from "node:os";
import path from "node:path";

export function rootDir(): string {
  return process.env.AGENTUSE_ARTIFACTS_HOME
    ? path.resolve(process.env.AGENTUSE_ARTIFACTS_HOME)
    : path.join(os.homedir(), ".agentuse", "artifacts");
}

/** Append-only submission log. One JSON object per line, oldest first. */
export function feedPath(): string {
  return path.join(rootDir(), "feed.jsonl");
}
/** Append-only comment log, kept apart so a feed entry stays a snapshot. */
export function commentsPath(): string {
  return path.join(rootDir(), "comments.jsonl");
}
/** Append-only handback log: what agents need from the user, and the user's replies. */
export function handbacksPath(): string {
  return path.join(rootDir(), "handbacks.jsonl");
}
/** One file per handback that carries card HTML; kept out of the log because it can be 50KB. */
export function handbackHtmlPath(id: string): string {
  return path.join(rootDir(), "handback-html", `${id}.html`);
}
/** One file per handback that carries components (blocks); kept out of the log for size, like the HTML. */
export function handbackBlocksPath(id: string): string {
  return path.join(rootDir(), "handback-blocks", `${id}.json`);
}
/** Append-only log of iPhones that asked for push notifications. The last line per token wins. */
export function devicesPath(): string {
  return path.join(rootDir(), "devices.jsonl");
}
/** Which handbacks have been pushed, so a restart doesn't push them again. */
export function pushStatePath(): string {
  return path.join(rootDir(), "push-state.json");
}
/** Screenshots and recordings attached to one handback, numbered in the order given. */
export function handbackMediaDir(id: string): string {
  return path.join(rootDir(), "handback-media", id);
}
/** Drawings the user sent with a comment or a reply, one image each. */
export function sketchesDir(): string {
  return path.join(rootDir(), "sketches");
}
/** Append-only log of what `artifacts purge` deleted to free space. The feed line and handback stay. */
export function purgesPath(): string {
  return path.join(rootDir(), "purges.jsonl");
}
/** Append-only pin log. A pin outlives any one revision, so it isn't feed state. */
export function pinsPath(): string {
  return path.join(rootDir(), "pins.jsonl");
}
/** Root of the copied artifact bundles: store/<projectId>/<slug>/<rev>/. */
export function storeDir(): string {
  return path.join(rootDir(), "store");
}
export function previewCacheDir(): string {
  return path.join(rootDir(), "preview-cache");
}
export function lockPath(): string {
  return path.join(rootDir(), ".lock");
}
export function servePidPath(): string {
  return path.join(rootDir(), ".serve.pid");
}
