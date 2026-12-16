import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import http2 from "node:http2";
import type { AddressInfo } from "node:net";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { postHandback } from "../src/handbacks.js";
import { addDevice, apnsConfig, deliverPendingPushes, parseDeviceInput, pushPayload, readDevices, removeDevice, sendPush } from "../src/push.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

const TOKEN = "a".repeat(64);
const decide = {
  status: "decide",
  title: "Ship it?",
  summary: "Built and tested.",
  asks: [{ kind: "choice", id: "q", question: "Ship?", options: [{ id: "y", label: "Yes" }, { id: "n", label: "No" }] }],
};

interface Received { path: string; headers: http2.IncomingHttpHeaders; body: Record<string, unknown> }

/** A stand-in for Apple's push service, over cleartext HTTP/2. */
async function fakeApns(status = 200, reason?: string): Promise<{ url: string; received: Received[]; close: () => Promise<void> }> {
  const received: Received[] = [];
  const server = http2.createServer();
  server.on("stream", (stream, headers) => {
    let raw = "";
    stream.setEncoding("utf8");
    stream.on("data", (c: string) => { raw += c; });
    stream.on("end", () => {
      received.push({ path: String(headers[":path"]), headers, body: JSON.parse(raw) as Record<string, unknown> });
      stream.respond({ ":status": status });
      stream.end(reason ? JSON.stringify({ reason }) : "");
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  return { url: `http://127.0.0.1:${port}`, received, close: () => new Promise((r) => server.close(() => r())) };
}

describe("push notifications", () => {
  let root: string;
  let project: string;
  const keys = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });

  beforeEach(() => {
    root = tempStorageRoot();
    project = tempProjectDir();
    process.env.ARTIFACTS_APNS_KEY = keys.privateKey.export({ type: "pkcs8", format: "pem" }).toString().replace(/\n/g, "\\n");
    process.env.ARTIFACTS_APNS_KEY_ID = "KEY123";
    process.env.ARTIFACTS_APNS_TEAM_ID = "TEAM123";
  });
  afterEach(() => {
    delete process.env.ARTIFACTS_APNS_KEY;
    delete process.env.ARTIFACTS_APNS_KEY_ID;
    delete process.env.ARTIFACTS_APNS_TEAM_ID;
    delete process.env.ARTIFACTS_APNS_HOST;
    rmStorageRoot(root);
  });

  it("accepts only hex device tokens and a known environment", () => {
    expect(() => parseDeviceInput({ token: "not-hex", environment: "development" })).toThrow(/token/);
    expect(() => parseDeviceInput({ token: TOKEN, environment: "staging" })).toThrow(/environment/);
    addDevice({ token: TOKEN.toUpperCase(), environment: "development", name: "Leon's\u0007 Duo" });
    expect(readDevices()).toMatchObject([{ token: TOKEN, environment: "development", name: "Leon's Duo" }]);
    removeDevice(TOKEN);
    expect(readDevices()).toEqual([]);
  });

  it("makes needs-you alerts time-sensitive and carries the handback id", () => {
    const payload = pushPayload({ id: "hb_1", status: "test", title: "T", summary: "S", projectName: "p", projectId: "proj" } as never, 3);
    expect(payload).toMatchObject({ hb: "hb_1", aps: { badge: 3, "interruption-level": "time-sensitive", alert: { title: "T", body: "S", subtitle: "Test · p" } } });
  });

  it("pushes a new handback once, signed, and never replays what was there first", async () => {
    const apns = await fakeApns();
    process.env.ARTIFACTS_APNS_HOST = apns.url;
    try {
      addDevice({ token: TOKEN, environment: "development" });
      await postHandback(decide, { cwd: project });
      expect(await deliverPendingPushes()).toBe(0); // first run: a baseline, nothing sent
      const fresh = await postHandback({ ...decide, title: "New one" }, { cwd: tempProjectDir() });
      await postHandback({ status: "done", title: "Quiet", summary: "Done." }, { cwd: tempProjectDir() });
      expect(await deliverPendingPushes()).toBe(1);
      expect(await deliverPendingPushes()).toBe(0);
      expect(apns.received).toHaveLength(1);
      const [push] = apns.received;
      expect(push!.path).toBe(`/3/device/${TOKEN}`);
      expect(push!.headers["apns-topic"]).toBe("io.agentuse.artifacts");
      expect(push!.body).toMatchObject({ hb: fresh.id, aps: { alert: { title: "New one" } } });
      // The provider token verifies against the key's public half.
      const [header, claims, signature] = String(push!.headers.authorization).replace("bearer ", "").split(".");
      expect(JSON.parse(Buffer.from(header!, "base64url").toString())).toEqual({ alg: "ES256", kid: "KEY123" });
      expect(JSON.parse(Buffer.from(claims!, "base64url").toString())).toMatchObject({ iss: "TEAM123" });
      const valid = crypto.verify("sha256", Buffer.from(`${header}.${claims}`), { key: keys.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature!, "base64url"));
      expect(valid).toBe(true);
    } finally {
      await apns.close();
    }
  });

  it("rings the Mac app while the user is at the Mac and the phone while away, never both", async () => {
    const apns = await fakeApns();
    process.env.ARTIFACTS_APNS_HOST = apns.url;
    const mac = "b".repeat(64);
    try {
      addDevice({ token: TOKEN, environment: "development", name: "iPhone" });
      addDevice({ token: mac, environment: "development", name: "iPad", platform: "mac" });
      await deliverPendingPushes(); // baseline
      let atMac: boolean | undefined = true;
      const ask = async () => atMac;
      await postHandback(decide, { cwd: project });
      expect(await deliverPendingPushes(Date.now(), ask)).toBe(1);
      atMac = false;
      await postHandback({ ...decide, title: "Away" }, { cwd: tempProjectDir() });
      expect(await deliverPendingPushes(Date.now(), ask)).toBe(1);
      atMac = undefined;
      await postHandback({ ...decide, title: "Unknown" }, { cwd: tempProjectDir() });
      expect(await deliverPendingPushes(Date.now(), ask)).toBe(2);
      expect(apns.received.slice(0, 2).map((r) => r.path)).toEqual([`/3/device/${mac}`, `/3/device/${TOKEN}`]);
      expect(new Set(apns.received.slice(2).map((r) => r.path))).toEqual(new Set([`/3/device/${mac}`, `/3/device/${TOKEN}`]));
    } finally {
      await apns.close();
    }
  });

  it("never pushes a handback twice, however many came after it", async () => {
    const apns = await fakeApns();
    process.env.ARTIFACTS_APNS_HOST = apns.url;
    try {
      addDevice({ token: TOKEN, environment: "development" });
      await deliverPendingPushes(); // baseline
      const first = await postHandback(decide, { cwd: project });
      expect(await deliverPendingPushes()).toBe(1);
      // A long history behind it, as the real log has.
      const statePath = path.join(root, "push-state.json");
      const junk = Array.from({ length: 600 }, (_, i) => `hb_old${i}`);
      fs.writeFileSync(statePath, JSON.stringify({ pushed: [first.id, ...junk] }));
      await postHandback({ ...decide, title: "Second" }, { cwd: tempProjectDir() });
      expect(await deliverPendingPushes()).toBe(1);
      expect(await deliverPendingPushes()).toBe(0);
      expect(apns.received).toHaveLength(2);
      expect(JSON.parse(fs.readFileSync(statePath, "utf8")).pushed).toHaveLength(2);
    } finally {
      await apns.close();
    }
  });

  it("writes nothing when an app registers again unchanged", () => {
    addDevice({ token: TOKEN, environment: "development", name: "iPhone" });
    addDevice({ token: TOKEN, environment: "development", name: "iPhone" });
    expect(fs.readFileSync(path.join(root, "devices.jsonl"), "utf8").trim().split("\n")).toHaveLength(1);
    addDevice({ token: TOKEN, environment: "development", name: "iPhone", platform: "mac" });
    expect(readDevices()).toMatchObject([{ platform: "mac" }]);
  });

  it("reports a request Apple never answers as failed, so it is retried", async () => {
    const server = http2.createServer();
    server.on("stream", () => {});
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    process.env.ARTIFACTS_APNS_HOST = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    try {
      const device = { token: TOKEN, environment: "development" as const, addedAt: "" };
      await expect(sendPush(apnsConfig()!, device, {}, undefined, 50)).rejects.toThrow(/no answer/);
    } finally {
      await new Promise((r) => server.close(r));
    }
  });

  it("drops a device Apple says is gone", async () => {
    const apns = await fakeApns(410, "Unregistered");
    process.env.ARTIFACTS_APNS_HOST = apns.url;
    try {
      addDevice({ token: TOKEN, environment: "production" });
      await deliverPendingPushes(); // baseline
      await postHandback(decide, { cwd: project });
      await deliverPendingPushes();
      expect(readDevices()).toEqual([]);
    } finally {
      await apns.close();
    }
  });

  it("reads the key from the store when the environment has none", () => {
    delete process.env.ARTIFACTS_APNS_KEY;
    fs.mkdirSync(path.join(root, "apns"));
    fs.writeFileSync(path.join(root, "apns", "AuthKey.p8"), keys.privateKey.export({ type: "pkcs8", format: "pem" }));
    fs.writeFileSync(path.join(root, "apns", "config.json"), JSON.stringify({ keyId: "FILEKEY", teamId: "FILETEAM" }));
    delete process.env.ARTIFACTS_APNS_KEY_ID;
    expect(apnsConfig()).toMatchObject({ keyId: "FILEKEY", teamId: "FILETEAM", topic: "io.agentuse.artifacts" });
  });

  it("does nothing without a key", async () => {
    delete process.env.ARTIFACTS_APNS_KEY;
    addDevice({ token: TOKEN, environment: "development" });
    await postHandback(decide, { cwd: project });
    expect(await deliverPendingPushes()).toBe(0);
  });
});
