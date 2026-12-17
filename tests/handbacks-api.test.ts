import fs from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import path from "node:path";
import { postHandback } from "../src/handbacks.js";
import { handbacksPath } from "../src/paths.js";
import { handle } from "../src/server.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const allowed = { "content-type": "application/json", "x-artifacts-share": "1" };
const stored = {
  type: "handback", id: "hb_0123456789abcdef", projectId: "proj_a", projectName: "a",
  createdAt: new Date().toISOString(), status: "decide", title: "Pick one", summary: "Two ways",
  did: [], links: [],
  asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
  origin: { kind: "herdr", paneId: "w1:p2", sessionId: "sess-secret" },
};

describe("handback routes", () => {
  let server: http.Server;
  let base: string;
  let root: string;
  let dist: string;

  beforeAll(async () => {
    dist = tempProjectDir();
    server = http.createServer((req, res) => void handle(req, res, { dist }));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });
  afterAll(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(dist, { recursive: true, force: true });
  });
  beforeEach(() => {
    root = tempStorageRoot();
    fs.writeFileSync(handbacksPath(), JSON.stringify(stored) + "\n");
  });
  afterEach(() => rmStorageRoot(root));

  it("lists handbacks without the agent's pane or session, and 304s until something changes", async () => {
    const first = await fetch(`${base}/api/handbacks`);
    const body = await first.json();
    expect(body.handbacks).toHaveLength(1);
    expect(JSON.stringify(body)).not.toContain("sess-secret");
    const again = await fetch(`${base}/api/handbacks`, { headers: { "if-none-match": first.headers.get("etag")! } });
    expect(again.status).toBe(304);
  });

  it("records a reply through the gate and refuses one without it", async () => {
    const url = `${base}/api/handbacks/${stored.id}/replies`;
    const denied = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ askId: "q", optionId: "a" }) });
    expect(denied.status).toBe(403);
    const wrong = await fetch(url, { method: "POST", headers: allowed, body: JSON.stringify({ askId: "q", optionId: "zzz" }) });
    expect(wrong.status).toBe(400);
    const ok = await fetch(url, { method: "POST", headers: allowed, body: JSON.stringify({ askId: "q", optionId: "a" }) });
    expect(ok.status).toBe(200);
    const listed = await (await fetch(`${base}/api/handbacks`)).json();
    expect(listed.handbacks[0]).toMatchObject({ state: "answered" });
  });

  it("records every answer at once, and none when one of them is wrong", async () => {
    const two = { ...stored, asks: [...stored.asks, { kind: "choice", id: "v", question: "Voice?", options: [{ id: "me", label: "Mine" }, { id: "eric", label: "Eric" }] }] };
    fs.writeFileSync(handbacksPath(), JSON.stringify(two) + "\n");
    const url = `${base}/api/handbacks/${stored.id}/replies`;
    const post = (answers: unknown) => fetch(url, { method: "POST", headers: allowed, body: JSON.stringify({ answers }) });
    expect((await post([{ askId: "q", optionId: "a" }, { askId: "v", optionId: "nobody" }])).status).toBe(400);
    expect((await post([{ askId: "q", optionId: "a" }, { askId: "q", optionId: "b" }])).status).toBe(400);
    expect((await (await fetch(`${base}/api/handbacks`)).json()).handbacks[0].replies).toHaveLength(0);
    const ok = await post([{ askId: "q", optionId: "a" }, { askId: "v", optionId: "me", text: "keep it warm" }]);
    expect(ok.status).toBe(200);
    expect((await ok.json()).replies).toHaveLength(2);
    const listed = await (await fetch(`${base}/api/handbacks`)).json();
    expect(listed.handbacks[0]).toMatchObject({ state: "answered" });
  });

  it("serves card HTML sanitized, as text, and 404s when there is none", async () => {
    const posted = await postHandback({
      status: "fyi", title: "Done", summary: "Shipped", did: [], asks: [], links: [],
      html: '<div class="compare"><div class="pick">A</div><div>B</div></div><script>alert(1)</script><img src=x onerror=alert(1)>',
    });
    const res = await fetch(`${base}/api/handbacks/${posted.id}/html`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/plain");
    const body = await res.text();
    expect(body).toContain('<div class="compare"><div class="pick">A</div>');
    expect(body).not.toMatch(/script|onerror/);
    const listed = await (await fetch(`${base}/api/handbacks`)).json();
    expect(listed.handbacks.find((h: { id: string }) => h.id === posted.id)).toMatchObject({ hasHtml: true });
    expect((await fetch(`${base}/api/handbacks/${stored.id}/html`)).status).toBe(404);
  });

  it("dismisses a handback only through the gate", async () => {
    const posted = await postHandback({
      status: "decide", title: "Pick", summary: "s",
      asks: [{ kind: "choice", id: "q", question: "Which?", options: [{ id: "a", label: "A" }, { id: "b", label: "B" }] }],
    });
    const url = `${base}/api/handbacks/${posted.id}/dismiss`;
    expect((await fetch(url, { method: "POST", body: JSON.stringify({ dismissed: true }) })).status).toBe(403);
    const ok = await fetch(url, { method: "POST", headers: allowed, body: JSON.stringify({ dismissed: true }) });
    expect(await ok.json()).toEqual({ state: "dismissed" });
    const listed = await (await fetch(`${base}/api/handbacks`)).json();
    expect(listed.handbacks.find((h: { id: string }) => h.id === posted.id)).toMatchObject({ state: "dismissed" });
    expect((await fetch(url, { method: "POST", headers: allowed, body: JSON.stringify({ dismissed: "yes" }) })).status).toBe(400);
  });

  it("registers an iPhone for push only through the gate", async () => {
    const body = JSON.stringify({ token: "b".repeat(64), environment: "development", name: "Duo" });
    expect((await fetch(`${base}/api/devices`, { method: "POST", body })).status).toBe(403);
    const ok = await fetch(`${base}/api/devices`, { method: "POST", headers: allowed, body });
    expect(ok.status).toBe(200);
    expect(await ok.json()).toMatchObject({ registered: true, environment: "development" });
    const bad = await fetch(`${base}/api/devices`, { method: "POST", headers: allowed, body: JSON.stringify({ token: "x", environment: "development" }) });
    expect(bad.status).toBe(400);
    const removed = await fetch(`${base}/api/devices/remove`, { method: "POST", headers: allowed, body });
    expect(await removed.json()).toEqual({ removed: true });
  });

  it("says a Mac app is there only while one is registered", async () => {
    const before = await fetch(`${base}/api/handbacks`);
    expect(await before.json()).toMatchObject({ macApp: false });
    const post = (route: string, platform?: string) => fetch(`${base}/api/devices${route}`, {
      method: "POST", headers: allowed,
      body: JSON.stringify({ token: (platform ? "c" : "d").repeat(64), environment: "development", platform }),
    });
    await post("");
    expect(await (await fetch(`${base}/api/handbacks`)).json()).toMatchObject({ macApp: false });
    await post("", "mac");
    const after = await fetch(`${base}/api/handbacks`, { headers: { "if-none-match": before.headers.get("etag")! } });
    expect(after.status).toBe(200);
    expect(await after.json()).toMatchObject({ macApp: true });
    await post("/remove", "mac");
    expect(await (await fetch(`${base}/api/handbacks`)).json()).toMatchObject({ macApp: false });
  });

  it("serves the card as a sandboxed page with the built-in styles, for the app", async () => {
    const posted = await postHandback({
      status: "fyi", title: "Done", summary: "Shipped", did: [], asks: [], links: [],
      html: '<p class="ok">fine</p><script>alert(1)</script>',
    });
    const res = await fetch(`${base}/api/handbacks/${posted.id}/card`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/html");
    expect(res.headers.get("content-security-policy")).toMatch(/^sandbox; default-src 'none'/);
    const page = await res.text();
    expect(page).toContain('<div class="root"><p class="ok">fine</p></div>');
    expect(page).toContain(".compare {");
    expect(page).not.toContain("alert(1)");
    expect((await fetch(`${base}/api/handbacks/${stored.id}/card`)).status).toBe(404);
  });

  it("sends the report's feed entry with a handback, without its origin", async () => {
    const dir = tempProjectDir();
    try {
      fs.writeFileSync(path.join(dir, "report.md"), "# Report\n\nA diagram goes here.\n");
      const posted = await postHandback(
        { status: "fyi", title: "Done", summary: "Shipped", did: [], asks: [], links: [] },
        { visual: path.join(dir, "report.md"), cwd: dir },
      );
      const listed = await (await fetch(`${base}/api/handbacks`)).json();
      const card = listed.handbacks.find((h: { id: string }) => h.id === posted.id);
      expect(card.visualEntry).toMatchObject({ id: posted.visual!.entryId, type: "markdown" });
      expect(card.visualEntry).not.toHaveProperty("origin");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
