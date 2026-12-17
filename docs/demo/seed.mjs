// Fills an empty store with the fictional "Juniper" plant shop, for the README screenshots.
//
//   npm run build
//   node docs/demo/seed.mjs /tmp/juniper
//   AGENTUSE_ARTIFACTS_HOME=/tmp/juniper/store node dist/bin.js serve --port 7990
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const cli = path.join(here, "../../dist/bin.js");
if (!process.argv[2]) throw new Error("Pass a new folder to build the demo in.");
const root = path.resolve(process.argv[2]);
const store = path.join(root, "store");
if (fs.existsSync(root)) throw new Error(`${root} already exists. Pass a new folder.`);

// A clean environment, so the demo never points at the terminal that runs it.
const env = { PATH: process.env.PATH, HOME: process.env.HOME, AGENTUSE_ARTIFACTS_HOME: store };
const run = (cwd, ...args) => JSON.parse(execFileSync(process.execPath, [cli, ...args, "--json"], { cwd, env, encoding: "utf8" }));

for (const project of ["juniper-web", "juniper-api", "juniper-ops"]) {
  const dir = path.join(root, project);
  fs.cpSync(path.join(here, project), dir, { recursive: true });
  const git = (...args) => execFileSync("git", ["-c", "user.name=Demo", "-c", "user.email=demo@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", ...args], { cwd: dir, env });
  git("init", "-q");
  git("add", ".");
  git("commit", "-qm", `Start ${project}`);
}

const ages = new Map();
function submit(project, file, minutesAgo, tags, title) {
  const out = run(path.join(root, project), "submit", file, "--new", "--tag", tags, ...(title ? ["--title", title] : []));
  ages.set(out.entry.id, minutesAgo);
}
function handback(project, card, minutesAgo, media = []) {
  const file = path.join(root, "card.json");
  fs.writeFileSync(file, JSON.stringify(card));
  const out = run(path.join(root, project), "handback", file, ...media.flatMap((m) => ["--media", m]));
  ages.set(out.handback.id, minutesAgo);
}

submit("juniper-web", "shots/one-step.png", 4400, "checkout,screenshot", "One-step checkout on a phone");
submit("juniper-ops", "restock.csv", 2900, "stock", "Restock list for Monday");
submit("juniper-ops", "delivery-delay.html", 1560, "incident");
submit("juniper-api", "search-plan.md", 1500, "plan,search");
submit("juniper-api", "search-latency.md", 95, "search,report");
submit("juniper-web", "checkout-redesign", 24, "checkout,design");
submit("juniper-web", "checkout-funnel.html", 6, "checkout,dashboard");

handback("juniper-ops", {
  status: "done", agent: "claude-code", title: "Delivery texts are on time again",
  summary: "Smaller batches, and the alert fires much sooner.",
}, 1540);
handback("juniper-api", {
  status: "test", agent: "codex", title: "Try the new plant search",
  summary: "Search is 9 times faster at the slow end. Check that it finds what you expect.",
  asks: [{ kind: "steps", question: "Does search feel right?", steps: ["Search for “monstera”", "Misspell it: “monstrea”", "Search for “low light”"] }],
}, 90);
handback("juniper-web", {
  status: "decide", agent: "claude-code", title: "Which checkout should we ship?",
  summary: "Both work end to end. One step was faster in a test with 40 shoppers.",
  blocks: [
    { type: "stats", items: [
      { value: "48s", label: "to pay, one step", was: "79s", tone: "good" },
      { value: "61%", label: "finish checkout", was: "54%", tone: "good" },
    ] },
  ],
  asks: [{ kind: "choice", question: "Which one goes live?", options: [
    { label: "One step", detail: "Wallet first, the form below it", media: 0, pros: ["Fastest to pay"], cons: ["No delivery day picker"], recommended: true },
    { label: "Three steps", detail: "Address, delivery day, then pay", media: 1, pros: ["Room for gift notes"], cons: ["31 seconds slower"] },
  ] }],
}, 3, ["shots/one-step.png", "shots/three-steps.png"]);

// Everything was submitted just now; give it the ages a real feed would have.
for (const [log, field] of [["feed.jsonl", "submittedAt"], ["handbacks.jsonl", "createdAt"]]) {
  const file = path.join(store, log);
  const lines = fs.readFileSync(file, "utf8").trim().split("\n").map((line) => {
    const entry = JSON.parse(line);
    const age = ages.get(entry.id);
    return age === undefined ? line : JSON.stringify({ ...entry, [field]: new Date(Date.now() - age * 60_000).toISOString() });
  });
  fs.writeFileSync(file, lines.join("\n") + "\n");
}
console.log(`Demo store: ${store}`);
