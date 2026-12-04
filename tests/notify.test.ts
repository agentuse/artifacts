import fs from "node:fs";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { addComment, readComments, resolveComments } from "../src/comments.js";
import { appendFeedEntry, type FeedEntry } from "../src/feed.js";
import { addHandbackReply, findHandback, postHandback, readHandbacks, setHandbackDismissed } from "../src/handbacks.js";
import { captureOrigin, deliverPendingComments, deliverPendingReplies, notificationText, replyNotificationText, settleHandledHandbacks, type AgentOrigin } from "../src/notify.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

/**
 * A real executable stands in for herdr, so argument passing, exit codes and
 * stderr parsing run the way they do in the server. It answers from scenario
 * files and logs every call.
 */
function fakeHerdr(dir: string, get: string, promptError?: string): string {
  const log = path.join(dir, "calls.log");
  const bin = path.join(dir, "herdr");
  fs.writeFileSync(path.join(dir, "get.txt"), get);
  fs.writeFileSync(path.join(dir, "prompt-error.txt"), promptError ?? "");
  fs.writeFileSync(bin, `#!/bin/sh
printf '%s\\n' "$*" >> "${log}"
if [ "$2" = get ]; then
  case "$(cat "${dir}/get.txt")" in
    GONE) echo '{"error":{"code":"agent_not_found"}}' >&2; exit 1;;
    *) cat "${dir}/get.txt"; exit 0;;
  esac
fi
if [ -s "${dir}/prompt-error.txt" ]; then cat "${dir}/prompt-error.txt" >&2; exit 1; fi
echo '{"result":{}}'
`, { mode: 0o755 });
  process.env.HERDR_BIN_PATH = bin;
  return log;
}

const agentJson = (session: string) => JSON.stringify({ result: { agent: { agent_session: { value: session } } } });
const origin: AgentOrigin = { kind: "herdr", paneId: "w1:p2", sessionId: "sess-1" };

function feedLine(rev: number, withOrigin?: AgentOrigin): FeedEntry {
  return {
    id: `art_${rev}`, projectId: "proj_a", projectName: "a", slug: "report", rev, title: "T", tags: [],
    type: "markdown", entry: "a.md", files: 1, size: 1, contentHash: "h", sourcePath: "/a.md",
    submittedAt: new Date().toISOString(), ...(withOrigin ? { origin: withOrigin } : {}),
  };
}

const prompts = (log: string) =>
  (fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "").split("\n").filter((l) => l.includes("agent prompt"));

describe("comment delivery", () => {
  let root: string;
  let dir: string;
  beforeEach(() => {
    root = tempStorageRoot();
    dir = tempProjectDir();
  });
  afterEach(() => {
    delete process.env.HERDR_BIN_PATH;
    rmStorageRoot(root);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("sends one pointer per artifact, never the comment text, and only once", async () => {
    const log = fakeHerdr(dir, agentJson("sess-1"));
    appendFeedEntry(feedLine(1, origin));
    addComment(feedLine(1), "SECRET-BODY first");
    addComment(feedLine(1), "SECRET-BODY second");
    expect(await deliverPendingComments()).toBe(2);
    const sent = prompts(log);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toContain("agent prompt w1:p2");
    expect(sent[0]).toContain("comments report --project proj_a");
    expect(sent[0]).not.toContain("SECRET-BODY");
    expect(readComments().every((c) => c.notifiedAt)).toBe(true);
    expect(await deliverPendingComments()).toBe(0);
    expect(prompts(log)).toHaveLength(1);
  });

  it("does not write to a pane now running a different agent", async () => {
    const log = fakeHerdr(dir, agentJson("someone-else"));
    appendFeedEntry(feedLine(1, origin));
    addComment(feedLine(1), "hi");
    expect(await deliverPendingComments()).toBe(0);
    expect(prompts(log)).toEqual([]);
    expect(readComments()[0]?.notifiedAt).toBeUndefined();
  });

  it("leaves the comment pending when the agent is gone", async () => {
    const log = fakeHerdr(dir, "GONE");
    appendFeedEntry(feedLine(1, origin));
    addComment(feedLine(1), "hi");
    expect(await deliverPendingComments()).toBe(0);
    expect(prompts(log)).toEqual([]);
  });

  it("retries a blocked agent until it accepts", async () => {
    const log = fakeHerdr(dir, agentJson("sess-1"), '{"error":{"code":"agent_blocked"}}');
    appendFeedEntry(feedLine(1, origin));
    addComment(feedLine(1), "hi");
    expect(await deliverPendingComments()).toBe(0);
    expect(readComments()[0]?.notifiedAt).toBeUndefined();
    fs.writeFileSync(path.join(dir, "prompt-error.txt"), "");
    expect(await deliverPendingComments()).toBe(1);
    expect(prompts(log)).toHaveLength(2);
  });

  it("targets the newest revision's agent, and nobody if that revision has none", async () => {
    const log = fakeHerdr(dir, agentJson("sess-2"));
    appendFeedEntry(feedLine(1, origin));
    appendFeedEntry(feedLine(2, { ...origin, paneId: "w1:p9", sessionId: "sess-2" }));
    addComment(feedLine(1), "on an old revision");
    await deliverPendingComments();
    expect(prompts(log)[0]).toContain("w1:p9");
    appendFeedEntry(feedLine(3));
    addComment(feedLine(3), "newest has no agent");
    expect(await deliverPendingComments()).toBe(0);
  });

  it("skips resolved comments and stops trying after a day", async () => {
    const log = fakeHerdr(dir, agentJson("sess-1"));
    appendFeedEntry(feedLine(1, origin));
    resolveComments([addComment(feedLine(1), "done already").id]);
    expect(await deliverPendingComments()).toBe(0);
    addComment(feedLine(1), "old");
    expect(await deliverPendingComments(Date.now() + 25 * 60 * 60 * 1000)).toBe(0);
    expect(prompts(log)).toEqual([]);
  });

  it("ignores a hand-edited feed line that could smuggle text or flags", async () => {
    const log = fakeHerdr(dir, agentJson("sess-1"));
    appendFeedEntry({ ...feedLine(1, { ...origin, paneId: "--help" }), slug: "ok" });
    appendFeedEntry({ ...feedLine(1, origin), slug: "x\nrm -rf /" });
    addComment({ projectId: "proj_a", slug: "ok", rev: 1 }, "a");
    addComment({ projectId: "proj_a", slug: "x\nrm -rf /", rev: 1 }, "b");
    expect(await deliverPendingComments()).toBe(0);
    expect(prompts(log)).toEqual([]);
  });

  it("captures the pane and session inside Herdr, and nothing outside it or on failure", () => {
    fakeHerdr(dir, agentJson("sess-1"));
    expect(captureOrigin()).toBeUndefined();
    process.env.HERDR_ENV = "1";
    process.env.HERDR_PANE_ID = "w1:p2";
    try {
      expect(captureOrigin()).toMatchObject({ kind: "herdr", paneId: "w1:p2", sessionId: "sess-1" });
      fs.writeFileSync(path.join(dir, "get.txt"), "GONE");
      expect(captureOrigin()).toBeUndefined();
      process.env.HERDR_BIN_PATH = path.join(dir, "missing");
      expect(captureOrigin()).toBeUndefined();
    } finally {
      delete process.env.HERDR_ENV;
      delete process.env.HERDR_PANE_ID;
    }
  });

  it("names a command that reads the same store from any directory", () => {
    const text = notificationText("proj_a", "report");
    expect(text).toContain("comments report --project proj_a");
    expect(text).toContain(`AGENTUSE_ARTIFACTS_HOME=${root}`);
    process.env.AGENTUSE_ARTIFACTS_HOME = "/tmp/it's a store";
    expect(notificationText("proj_a", "report")).toContain(`AGENTUSE_ARTIFACTS_HOME='/tmp/it'\\''s a store'`);
    process.env.AGENTUSE_ARTIFACTS_HOME = root;
  });
});

describe("handback reply delivery", () => {
  let root: string;
  let dir: string;
  const handback = {
    status: "decide", title: "Pick one", summary: "Two ways to go",
    asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
  };
  beforeEach(() => {
    root = tempStorageRoot();
    dir = tempProjectDir();
  });
  afterEach(() => {
    delete process.env.HERDR_ENV;
    delete process.env.HERDR_PANE_ID;
    delete process.env.HERDR_BIN_PATH;
    rmStorageRoot(root);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  async function postFromPane(session: string) {
    fakeHerdr(dir, agentJson(session));
    process.env.HERDR_ENV = "1";
    process.env.HERDR_PANE_ID = "w1:p2";
    return postHandback(handback, { cwd: dir });
  }

  it("names the artifacts CLI, not whatever launched the server", () => {
    // Under pm2, argv[1] is pm2's ProcessContainerFork.js; an agent was once told to run it.
    const saved = process.argv[1];
    process.argv[1] = "/opt/pm2/lib/ProcessContainerFork.js";
    try {
      const text = replyNotificationText("hb_x");
      expect(text).not.toContain("ProcessContainerFork");
      expect(text).toMatch(/(node \S*bin\.js|npx @agentuse\/artifacts) replies hb_x/);
    } finally {
      process.argv[1] = saved;
    }
  });

  it("keeps an answered handback when the same session posts a newer one", async () => {
    const first = await postFromPane("sess-1");
    addHandbackReply(first.id, { askId: "q", optionId: "a" });
    const second = await postFromPane("sess-1");
    const states = Object.fromEntries(readHandbacks().map((h) => [h.id, h.state]));
    expect(states).toEqual({ [first.id]: "answered", [second.id]: "open" });
  });

  it("replaces the same agent session's open handback with its newer one", async () => {
    const first = await postFromPane("sess-1");
    const second = await postFromPane("sess-1");
    const states = Object.fromEntries(readHandbacks().map((h) => [h.id, h.state]));
    expect(states).toEqual({ [first.id]: "superseded", [second.id]: "open" });
  });

  it("points the agent at the reply once, never typing the reply itself", async () => {
    const posted = await postFromPane("sess-1");
    const log = fakeHerdr(dir, agentJson("sess-1"));
    addHandbackReply(posted.id, { askId: "q", optionId: "a", text: "SECRET-REPLY" });
    expect(await deliverPendingReplies()).toBe(1);
    expect(await deliverPendingReplies()).toBe(0);
    const sent = prompts(log);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toContain(`replies ${posted.id}`);
    expect(sent[0]).not.toContain("SECRET-REPLY");
  });

  it("sends nothing when another agent session now holds the pane", async () => {
    const posted = await postFromPane("sess-1");
    const log = fakeHerdr(dir, agentJson("sess-2"));
    addHandbackReply(posted.id, { askId: "q", optionId: "b" });
    expect(await deliverPendingReplies()).toBe(0);
    expect(prompts(log)).toHaveLength(0);
  });
});

describe("settling handbacks answered in the terminal", () => {
  let root: string;
  let dir: string;
  const handback = {
    status: "decide", title: "Pick one", summary: "Two ways to go",
    asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
  };
  const agentAt = (session: string, status: string) =>
    JSON.stringify({ result: { agent: { agent_session: { value: session }, agent_status: status } } });
  const setAgent = (get: string) => fs.writeFileSync(path.join(dir, "get.txt"), get);
  beforeEach(async () => {
    root = tempStorageRoot();
    dir = tempProjectDir();
    fakeHerdr(dir, agentAt("sess-1", "working"));
    process.env.HERDR_ENV = "1";
    process.env.HERDR_PANE_ID = "w1:p2";
  });
  afterEach(() => {
    delete process.env.HERDR_ENV;
    delete process.env.HERDR_PANE_ID;
    delete process.env.HERDR_BIN_PATH;
    rmStorageRoot(root);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("leaves it while the agent is still finishing, and settles once it rested and went back to work", async () => {
    const posted = await postHandback(handback, { cwd: dir });
    expect(await settleHandledHandbacks()).toBe(0);
    setAgent(agentAt("sess-1", "idle"));
    expect(await settleHandledHandbacks()).toBe(0);
    expect(findHandback(posted.id)?.state).toBe("open");
    setAgent(agentAt("sess-1", "working"));
    expect(await settleHandledHandbacks()).toBe(1);
    expect(findHandback(posted.id)).toMatchObject({ state: "dismissed", handledElsewhere: "agent_resumed" });
  });

  it("settles when the pane is gone or runs another session", async () => {
    const posted = await postHandback(handback, { cwd: dir });
    setAgent("GONE");
    expect(await settleHandledHandbacks()).toBe(1);
    expect(findHandback(posted.id)?.handledElsewhere).toBe("agent_closed");

    process.env.HERDR_PANE_ID = "w1:p3";
    fs.writeFileSync(path.join(dir, "get.txt"), agentAt("sess-2", "idle"));
    const other = await postHandback(handback, { cwd: dir });
    setAgent(agentAt("sess-3", "idle"));
    expect(await settleHandledHandbacks()).toBe(1);
    expect(findHandback(other.id)?.handledElsewhere).toBe("agent_closed");
  });

  it("never settles one the user brought back, and still takes an answer after settling", async () => {
    const posted = await postHandback(handback, { cwd: dir });
    setAgent("GONE");
    await settleHandledHandbacks();
    setHandbackDismissed(posted.id, false);
    expect(await settleHandledHandbacks()).toBe(0);
    expect(findHandback(posted.id)).toMatchObject({ state: "open", handledElsewhere: undefined });

    const again = await postHandback({ ...handback, title: "Another" }, { cwd: dir });
    await settleHandledHandbacks();
    addHandbackReply(again.id, { askId: "q", optionId: "a" });
    expect(findHandback(again.id)?.state).toBe("answered");
  });

  it("does nothing when Herdr itself fails", async () => {
    const posted = await postHandback(handback, { cwd: dir });
    process.env.HERDR_BIN_PATH = path.join(dir, "missing");
    expect(await settleHandledHandbacks()).toBe(0);
    expect(findHandback(posted.id)?.state).toBe("open");
  });
});

/**
 * A stand-in rex CLI: `process` and `program_status` answer from files, and
 * every call is logged, so blocked agents and closed blocks can be staged.
 */
function fakeRex(dir: string, foreground: string, state = "idle"): string {
  const log = path.join(dir, "rex-calls.log");
  const bin = path.join(dir, "rex");
  fs.writeFileSync(path.join(dir, "fg.txt"), foreground);
  fs.writeFileSync(path.join(dir, "state.txt"), state);
  fs.writeFileSync(bin, `#!/bin/sh
printf '%s\\n' "$*" >> "${log}"
fg="$(cat "${dir}/fg.txt")"
if [ "$fg" = GONE ]; then echo 'Error: block target "x" not found' >&2; exit 3; fi
if [ "$fg" = DOWN ]; then echo 'Error: no server' >&2; exit 1; fi
case "$*" in
  *" process") printf '{"foreground":{"pid":%s,"name":"claude"}}' "$fg";;
  *" program_status") printf '{"records":[{"state":"%s","owner":{"pid":%s,"name":"claude"}}]}' "$(cat "${dir}/state.txt")" "$fg";;
esac
exit 0
`, { mode: 0o755 });
  process.env.REX_BIN_PATH = bin;
  return log;
}

describe("Rex", () => {
  let root: string;
  let dir: string;
  const handback = {
    status: "decide", title: "Pick one", summary: "Two ways to go",
    asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
  };
  const BLOCK = "block:01a22496-b272-7933-a0ad-b50aa5bd7b32";
  const set = (name: string, value: string) => fs.writeFileSync(path.join(dir, name), value);
  const calls = (log: string) => (fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "").split("\n").filter(Boolean);
  const typed = (log: string) => calls(log).filter((l) => /(^| )send(-key)? /.test(l));
  beforeEach(() => {
    root = tempStorageRoot();
    dir = tempProjectDir();
    process.env.REX_BLOCK = BLOCK;
  });
  afterEach(() => {
    delete process.env.REX_BLOCK;
    delete process.env.REX_BIN_PATH;
    rmStorageRoot(root);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("captures the block and the agent's process, and nothing for this command's own process", () => {
    fakeRex(dir, "4242");
    expect(captureOrigin()).toEqual({ kind: "rex", blockId: BLOCK, sessionId: "rex:4242:claude", ...(process.env.REX_SERVER ? { server: process.env.REX_SERVER } : {}) });
    set("fg.txt", String(process.pid));
    expect(captureOrigin()).toBeUndefined();
    process.env.REX_BLOCK = "--help";
    expect(captureOrigin()).toBeUndefined();
  });

  it("types the reply pointer and presses Enter, once, never the reply itself", async () => {
    const log = fakeRex(dir, "4242");
    const posted = await postHandback(handback, { cwd: dir });
    addHandbackReply(posted.id, { askId: "q", optionId: "a", text: "SECRET-REPLY" });
    expect(await deliverPendingReplies()).toBe(1);
    expect(await deliverPendingReplies()).toBe(0);
    const sent = typed(log);
    expect(sent).toHaveLength(2);
    expect(sent[0]).toContain(`send -b ${BLOCK} -- The user answered your handback ${posted.id}`);
    expect(sent[0]).not.toContain("SECRET-REPLY");
    expect(sent[1]).toContain(`send-key -b ${BLOCK} enter`);
  });

  it("waits while the agent is blocked, and sends nothing to a new agent in the block", async () => {
    const log = fakeRex(dir, "4242", "working");
    const posted = await postHandback(handback, { cwd: dir });
    addHandbackReply(posted.id, { askId: "q", optionId: "a" });
    set("state.txt", "blocked");
    expect(await deliverPendingReplies()).toBe(0);
    set("fg.txt", "5151");
    set("state.txt", "idle");
    expect(await deliverPendingReplies()).toBe(0);
    expect(typed(log)).toEqual([]);
    set("fg.txt", "4242");
    expect(await deliverPendingReplies()).toBe(1);
  });

  it("settles a handback when the agent rested and went back to work, or the block closed", async () => {
    fakeRex(dir, "4242", "working");
    const posted = await postHandback(handback, { cwd: dir });
    expect(await settleHandledHandbacks()).toBe(0);
    set("state.txt", "idle");
    expect(await settleHandledHandbacks()).toBe(0);
    set("state.txt", "working");
    expect(await settleHandledHandbacks()).toBe(1);
    expect(findHandback(posted.id)?.handledElsewhere).toBe("agent_resumed");

    const other = await postHandback({ ...handback, title: "Another" }, { cwd: dir });
    set("fg.txt", "GONE");
    expect(await settleHandledHandbacks()).toBe(1);
    expect(findHandback(other.id)?.handledElsewhere).toBe("agent_closed");
  });

  it("does nothing when Rex itself fails", async () => {
    fakeRex(dir, "4242");
    const posted = await postHandback(handback, { cwd: dir });
    set("fg.txt", "DOWN");
    expect(await settleHandledHandbacks()).toBe(0);
    expect(findHandback(posted.id)?.state).toBe("open");
  });
});
