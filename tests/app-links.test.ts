import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import type { AddressInfo } from "node:net";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { handle } from "../src/server.js";
import { rmStorageRoot, tempProjectDir, tempStorageRoot } from "./helpers.js";

describe("apple-app-site-association", () => {
  let server: http.Server;
  let base: string;
  let root: string;
  let dist: string;
  const url = () => `${base}/.well-known/apple-app-site-association`;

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
  beforeEach(() => { root = tempStorageRoot(); });
  afterEach(() => rmStorageRoot(root));

  it("is a 404 until push settings name the app's team", async () => {
    expect((await fetch(url())).status).toBe(404);
  });

  it("names the app and the viewer pages it opens", async () => {
    fs.mkdirSync(path.join(root, "apns"), { recursive: true });
    fs.writeFileSync(path.join(root, "apns", "config.json"), JSON.stringify({ keyId: "K", teamId: "TEAM123" }));
    const res = await fetch(url());
    expect(res.headers.get("content-type")).toMatch(/application\/json/);
    expect(await res.json()).toEqual({
      applinks: {
        details: [{
          appIDs: ["TEAM123.io.agentuse.artifacts"],
          components: [{ "/": "/p/*" }, { "/": "/a/*" }, { "/": "/inbox/*" }],
        }],
      },
    });
  });
});
