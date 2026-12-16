import crypto from "node:crypto";
import fs from "node:fs";
import { execFile } from "node:child_process";
import http2 from "node:http2";
import path from "node:path";
import { CliError } from "./errors.js";
import { readHandbacks, type Handback } from "./handbacks.js";
import { devicesPath, pushStatePath, rootDir } from "./paths.js";

/**
 * Push notifications for handbacks, sent from this Mac straight to Apple
 * (APNs), so there is no relay. The iPhone app registers its device token over
 * Tailscale; Apple delivers the push over the internet, so it arrives even with
 * Tailscale off. Only the server holds the signing key (env, like the cloud
 * key): without it, nothing is sent and nothing else changes.
 *
 * What gets pushed: a new handback that needs the user (time-sensitive) or
 * failed. Done and FYI stay quiet in the Inbox.
 */

export type ApnsEnvironment = "development" | "production";

export interface Device {
  token: string;
  name?: string;
  /** Debug builds get development tokens, which only Apple's sandbox accepts. */
  environment: ApnsEnvironment;
  /** The Mac app (Mac Catalyst). Missing means a phone or an iPad. */
  platform?: "mac";
  addedAt: string;
  removed?: boolean;
}

const TOKEN = /^[0-9a-f]{64,200}$/;
const NEEDS_YOU = new Set(["decide", "test", "access"]);
/** A handback older than this when first seen is history, not news. */
const MAX_AGE_MS = 60 * 60 * 1000;

// ---------------------------------------------------------------- devices

export function readDevices(): Device[] {
  let raw = "";
  try {
    raw = fs.readFileSync(devicesPath(), "utf8");
  } catch {
    return [];
  }
  const byToken = new Map<string, Device>();
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    try {
      const device = JSON.parse(line) as Device;
      if (typeof device.token === "string") byToken.set(device.token, device);
    } catch { /* a bad line is skipped, as in the other logs */ }
  }
  return [...byToken.values()].filter((d) => !d.removed);
}

export function parseDeviceInput(input: unknown): Pick<Device, "token" | "name" | "environment" | "platform"> {
  const body = (input ?? {}) as Record<string, unknown>;
  const token = typeof body.token === "string" ? body.token.trim().toLowerCase() : "";
  if (!TOKEN.test(token)) throw new CliError("INVALID_INPUT", "`token` must be the device token in hex.");
  const environment = body.environment;
  if (environment !== "development" && environment !== "production") {
    throw new CliError("INVALID_INPUT", "`environment` must be development or production.");
  }
  const name = typeof body.name === "string" ? body.name.replace(/[\x00-\x1f\x7f]/g, "").slice(0, 80) : undefined;
  return { token, environment, ...(name ? { name } : {}), ...(body.platform === "mac" ? { platform: "mac" as const } : {}) };
}

function appendDevice(device: Device): void {
  fs.mkdirSync(rootDir(), { recursive: true });
  fs.appendFileSync(devicesPath(), JSON.stringify(device) + "\n");
}

/** The app registers on every launch, so an unchanged registration writes nothing. */
export function addDevice(input: unknown): Device {
  const parsed = parseDeviceInput(input);
  const known = readDevices().find((d) => d.token === parsed.token);
  if (known && known.environment === parsed.environment && known.name === parsed.name && known.platform === parsed.platform) return known;
  const device: Device = { ...parsed, addedAt: new Date().toISOString() };
  appendDevice(device);
  return device;
}

export function removeDevice(token: string): void {
  const known = readDevices().find((d) => d.token === token);
  if (known) appendDevice({ ...known, removed: true, addedAt: new Date().toISOString() });
}

// ---------------------------------------------------------------- APNs

const DEFAULT_BUNDLE_ID = "io.agentuse.artifacts";

function readApnsFile(): Record<string, string> | undefined {
  try {
    return JSON.parse(fs.readFileSync(path.join(rootDir(), "apns", "config.json"), "utf8")) as Record<string, string>;
  } catch {
    return undefined;
  }
}

/**
 * The iPhone app's `<team>.<bundle id>`, from the same settings as push. Links
 * to this viewer open in the app only when the viewer names it in
 * /.well-known/apple-app-site-association, and the team id is per signer, so it
 * can't be written into this public repo.
 */
export function iosAppId(env: NodeJS.ProcessEnv = process.env): string | undefined {
  const file = env.ARTIFACTS_APNS_TEAM_ID ? undefined : readApnsFile();
  const teamId = env.ARTIFACTS_APNS_TEAM_ID ?? file?.teamId;
  if (!teamId) return undefined;
  return `${teamId}.${env.ARTIFACTS_APNS_TOPIC || file?.topic || DEFAULT_BUNDLE_ID}`;
}

/** The viewer pages the app can show: an artifact, a revision, a handback. */
export function appSiteAssociation(appId: string) {
  return {
    applinks: {
      details: [{
        appIDs: [appId],
        components: [{ "/": "/p/*" }, { "/": "/a/*" }, { "/": "/inbox/*" }],
      }],
    },
  };
}

export interface ApnsConfig {
  key: crypto.KeyObject;
  keyId: string;
  teamId: string;
  /** The app's bundle id. */
  topic: string;
  hosts: Record<ApnsEnvironment, string>;
}

/**
 * Where the key comes from, first match wins:
 * - the environment: ARTIFACTS_APNS_KEY (the .p8 text, literal "\n" accepted)
 *   or ARTIFACTS_APNS_KEY_PATH, plus ARTIFACTS_APNS_KEY_ID and ARTIFACTS_APNS_TEAM_ID;
 * - `apns/config.json` in the store ({ "keyId", "teamId", "topic"? }) with the
 *   key beside it as `apns/AuthKey.p8`. This one survives pm2 restarts without
 *   touching pm2's environment, which also holds the cloud key.
 */
export function apnsConfig(env: NodeJS.ProcessEnv = process.env): ApnsConfig | undefined {
  let keyId = env.ARTIFACTS_APNS_KEY_ID;
  let teamId = env.ARTIFACTS_APNS_TEAM_ID;
  let topic = env.ARTIFACTS_APNS_TOPIC;
  let pem = env.ARTIFACTS_APNS_KEY?.replace(/\\n/g, "\n");
  if (!pem && env.ARTIFACTS_APNS_KEY_PATH) pem = fs.readFileSync(env.ARTIFACTS_APNS_KEY_PATH, "utf8");
  if (!pem) {
    const file = readApnsFile();
    try { pem = file && fs.readFileSync(path.join(rootDir(), "apns", "AuthKey.p8"), "utf8"); }
    catch { /* no key on disk: push stays off */ }
    keyId = file?.keyId;
    teamId = file?.teamId;
    topic = file?.topic ?? topic;
  }
  if (!keyId || !teamId || !pem) return undefined;
  const override = env.ARTIFACTS_APNS_HOST;
  return {
    key: crypto.createPrivateKey(pem),
    keyId,
    teamId,
    topic: topic || DEFAULT_BUNDLE_ID,
    hosts: {
      development: override || "https://api.sandbox.push.apple.com",
      production: override || "https://api.push.apple.com",
    },
  };
}

function base64url(data: Buffer | string): string {
  return Buffer.from(data).toString("base64url");
}

let cachedJwt: { keyId: string; token: string; at: number } | undefined;

/** Apple wants a fresh token at least hourly and refuses one renewed too often. */
export function providerToken(config: ApnsConfig, now = Date.now()): string {
  if (cachedJwt && cachedJwt.keyId === config.keyId && now - cachedJwt.at < 50 * 60 * 1000) return cachedJwt.token;
  const header = base64url(JSON.stringify({ alg: "ES256", kid: config.keyId }));
  const claims = base64url(JSON.stringify({ iss: config.teamId, iat: Math.floor(now / 1000) }));
  const signature = crypto.sign("sha256", Buffer.from(`${header}.${claims}`), { key: config.key, dsaEncoding: "ieee-p1363" });
  const token = `${header}.${claims}.${base64url(signature)}`;
  cachedJwt = { keyId: config.keyId, token, at: now };
  return token;
}

export function shouldPush(h: Handback): boolean {
  return h.state === "open" && (NEEDS_YOU.has(h.status) || h.status === "failed");
}

function waitingCount(all: Handback[]): number {
  return all.filter((h) => h.state === "open" && NEEDS_YOU.has(h.status)).length;
}

export function pushPayload(h: Handback, waiting: number): Record<string, unknown> {
  const label = h.status === "failed" ? "Failed" : h.status === "access" ? "Needs access" : h.status[0]!.toUpperCase() + h.status.slice(1);
  return {
    aps: {
      alert: { title: h.title, subtitle: `${label} · ${h.projectName}`, body: h.summary },
      sound: "default",
      badge: waiting,
      // Needs-you alerts break through Focus; a failure is a normal alert.
      "interruption-level": NEEDS_YOU.has(h.status) ? "time-sensitive" : "active",
      "thread-id": h.projectId,
      category: "handback",
      "mutable-content": 1,
    },
    hb: h.id,
  };
}

export interface PushResult { status: number; reason?: string }

export async function sendPush(config: ApnsConfig, device: Device, payload: Record<string, unknown>, id?: string, timeoutMs = 15_000): Promise<PushResult> {
  const session = http2.connect(config.hosts[device.environment]);
  try {
    return await new Promise<PushResult>((resolve, reject) => {
      session.on("error", reject);
      const req = session.request({
        ":method": "POST",
        ":path": `/3/device/${device.token}`,
        authorization: `bearer ${providerToken(config)}`,
        "apns-topic": config.topic,
        "apns-push-type": "alert",
        "apns-priority": "10",
        ...(id ? { "apns-collapse-id": id } : {}),
      });
      req.setTimeout(timeoutMs, () => req.close(http2.constants.NGHTTP2_CANCEL));
      let status = 0;
      let body = "";
      req.on("response", (headers) => { status = Number(headers[":status"]); });
      req.setEncoding("utf8");
      req.on("data", (chunk: string) => { body += chunk; });
      req.on("end", () => {
        // A cancelled request also ends, without a response. Rejecting is what gets it retried.
        if (!status) {
          reject(new Error("no answer from Apple's push service"));
          return;
        }
        let reason: string | undefined;
        try { reason = body ? (JSON.parse(body) as { reason?: string }).reason : undefined; } catch { reason = body; }
        resolve({ status, ...(reason ? { reason } : {}) });
      });
      req.on("error", reject);
      req.end(JSON.stringify(payload));
    });
  } finally {
    session.close();
  }
}

// ---------------------------------------------------------------- delivery

/** Active at this Mac within this long counts as being at it. */
const AT_MAC_IDLE_MS = 2 * 60 * 1000;

/** Whether someone used this Mac's keyboard or mouse lately; undefined when it can't tell. */
export function userIsAtMac(): Promise<boolean | undefined> {
  return new Promise((resolve) => {
    execFile("ioreg", ["-c", "IOHIDSystem", "-d", "4"], { timeout: 5_000 }, (error, stdout) => {
      const idleNs = /"HIDIdleTime" = (\d+)/.exec(stdout ?? "")?.[1];
      resolve(error || !idleNs ? undefined : Number(idleNs) / 1e6 < AT_MAC_IDLE_MS);
    });
  });
}

/**
 * The server runs on the user's Mac, so it knows where they are: at the Mac,
 * only the Mac app rings; away, only the phones do. Ringing both was every
 * handback arriving twice. Unknown presence, or only one kind registered,
 * sends to all.
 */
export function pushTargets(devices: Device[], atMac: boolean | undefined): Device[] {
  const macs = devices.filter((d) => d.platform === "mac");
  const others = devices.filter((d) => d.platform !== "mac");
  if (!macs.length || !others.length || atMac === undefined) return devices;
  return atMac ? macs : others;
}

interface PushState { pushed: string[] }

function readState(): PushState | undefined {
  try {
    return JSON.parse(fs.readFileSync(pushStatePath(), "utf8")) as PushState;
  } catch {
    return undefined;
  }
}

function writeState(state: PushState): void {
  fs.mkdirSync(rootDir(), { recursive: true });
  const tmp = `${pushStatePath()}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, JSON.stringify(state));
  fs.renameSync(tmp, pushStatePath());
}

/** Drops a deleted handback from the record of what was pushed. */
export function forgetPushed(handbackId: string): void {
  const state = readState();
  if (state?.pushed.includes(handbackId)) writeState({ pushed: state.pushed.filter((id) => id !== handbackId) });
}

/** Apple says this token will never work again. */
function tokenIsDead(result: PushResult): boolean {
  return result.status === 410 || result.reason === "BadDeviceToken" || result.reason === "Unregistered" || result.reason === "DeviceTokenNotForTopic";
}

/**
 * Pushes each handback once, to every registered iPhone. The first run only
 * records what exists, so turning push on doesn't replay the Inbox. A send that
 * fails on the network is retried on the next run, for up to an hour.
 */
export async function deliverPendingPushes(now = Date.now(), atMac: () => Promise<boolean | undefined> = userIsAtMac): Promise<number> {
  const config = apnsConfig();
  if (!config) return 0;
  // Anything older than MAX_AGE_MS is never pushed, so the record only has to
  // cover recent handbacks. Capping it by count instead dropped recent ids once
  // the log passed the cap, and they were pushed again on every run.
  const recent = readHandbacks().filter((h) => now - Date.parse(h.createdAt) <= MAX_AGE_MS);
  const state = readState();
  if (!state) {
    writeState({ pushed: recent.map((h) => h.id) });
    return 0;
  }
  const done = new Set(state.pushed);
  const fresh = recent.filter((h) => !done.has(h.id)).reverse(); // oldest first
  if (!fresh.length) return 0;
  const registered = readDevices();
  const devices = registered.some((d) => d.platform === "mac") ? pushTargets(registered, await atMac()) : registered;
  const waiting = waitingCount(readHandbacks());
  let sent = 0;
  for (const h of fresh) {
    if (!shouldPush(h) || !devices.length) {
      done.add(h.id);
      continue;
    }
    let retry = false;
    for (const device of devices) {
      try {
        const result = await sendPush(config, device, pushPayload(h, waiting), h.id);
        if (result.status === 200) sent++;
        else if (tokenIsDead(result)) removeDevice(device.token);
        else console.error(`Push for ${h.id} refused: ${result.status} ${result.reason ?? ""}`.trim());
      } catch (e) {
        retry = true;
        console.error(`Push for ${h.id} failed: ${(e as Error).message}`);
      }
    }
    if (!retry) done.add(h.id);
  }
  writeState({ pushed: recent.filter((h) => done.has(h.id)).map((h) => h.id) });
  return sent;
}
