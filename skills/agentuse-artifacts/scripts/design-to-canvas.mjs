#!/usr/bin/env node
// Turn a Claude Design canvas into an Artifacts canvas bundle.
//
//   node design-to-canvas.mjs <design-dir> <out-dir> [--title T]
//   node design-to-canvas.mjs <design-dir> --list-blobs
//
// <design-dir> holds the canvas's files as Design keeps them: project/canvas.json,
// the project/**/*.dc.html artboards and their support files, plus every
// uploaded picture or font the artboards point at (/_blob/<id>) saved as
// _blob/<id> or _blob/<id>.<ext>. --list-blobs names the ones it needs.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const RUNTIME = fs.readFileSync(path.join(here, "design-runtime.js"), "utf8");
const BLOB = /\/_blob\/([A-Za-z0-9_-]+)/g;
const NOTE_COLOR = { gray: "gray", red: "pink", orange: "orange", green: "green", teal: "green", blue: "blue", purple: "purple", pink: "pink" };

function fail(message) {
  console.error("design-to-canvas: " + message);
  process.exit(1);
}

function walk(dir, base = dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => {
    const abs = path.join(dir, d.name);
    if (d.isDirectory()) return walk(abs, base);
    return [path.relative(base, abs).split(path.sep).join("/")];
  });
}

const args = process.argv.slice(2);
const flag = (name) => {
  const i = args.indexOf(name);
  if (i < 0) return undefined;
  const value = args[i + 1];
  args.splice(i, 2);
  return value;
};
const listBlobs = args.includes("--list-blobs");
if (listBlobs) args.splice(args.indexOf("--list-blobs"), 1);
const title = flag("--title");
const [designDir, outDir] = args;
if (!designDir || (!outDir && !listBlobs)) fail("usage: design-to-canvas.mjs <design-dir> <out-dir> [--title T] | <design-dir> --list-blobs");

const projectDir = path.join(designDir, "project");
const indexPath = path.join(projectDir, "canvas.json");
if (!fs.existsSync(indexPath)) fail(indexPath + " is missing");
const index = JSON.parse(fs.readFileSync(indexPath, "utf8"));
const files = walk(projectDir).filter((f) => f !== "canvas.json");
const artboards = files.filter((f) => f.endsWith(".dc.html"));

const needed = new Set();
for (const f of artboards) for (const m of fs.readFileSync(path.join(projectDir, f), "utf8").matchAll(BLOB)) needed.add(m[1]);
if (listBlobs) {
  console.log([...needed].join("\n"));
  process.exit(0);
}

const blobDir = path.join(designDir, "_blob");
const blobFiles = fs.existsSync(blobDir) ? fs.readdirSync(blobDir) : [];
const blobPath = new Map();
for (const id of needed) {
  const name = blobFiles.find((n) => n === id || n.startsWith(id + "."));
  if (!name) continue;
  blobPath.set(id, "_blob/" + name);
}
const missing = [...needed].filter((id) => !blobPath.has(id));
if (missing.length) fail("these uploads are not saved under " + blobDir + ":\n" + missing.join("\n"));

const MARKER = ".design-to-canvas";
if (fs.existsSync(outDir) && fs.readdirSync(outDir).length && !fs.existsSync(path.join(outDir, MARKER))) {
  fail(outDir + " has files in it and is not an earlier conversion; give an empty or new directory");
}
fs.rmSync(outDir, { recursive: true, force: true });
fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(path.join(outDir, MARKER), "");
const copy = (from, to) => {
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.copyFileSync(from, to);
};
for (const [id, rel] of blobPath) {
  const name = path.basename(rel);
  if (name.includes(".")) copy(path.join(blobDir, name), path.join(outDir, rel));
  else fail("upload " + id + " has no file extension; save it as _blob/" + id + ".<ext> (png, jpg, ttf, woff2…)");
}

for (const f of files) {
  const from = path.join(projectDir, f);
  const to = path.join(outDir, f);
  if (!f.endsWith(".dc.html")) {
    copy(from, to);
    continue;
  }
  let html = fs.readFileSync(from, "utf8");
  if (/<dc-import\b/.test(html)) fail(f + " uses <dc-import>, which this converter does not render yet");
  const up = path.posix.relative(path.posix.dirname(f), ".") || ".";
  const support = /<script\s+src="\.\/support\.js"\s*><\/script>/;
  if (!support.test(html)) fail(f + " has no <script src=\"./support.js\"> line to replace");
  html = html
    .replace(/<sc-for\b/g, "<template data-dc-for")
    .replace(/<\/sc-for>/g, "</template>")
    .replace(/<sc-if\b/g, "<template data-dc-if")
    .replace(/<\/sc-if>/g, "</template>")
    .replace(BLOB, (_, id) => up + "/" + blobPath.get(id))
    .replace(support, () => "<script>\n" + RUNTIME + "</script>");
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.writeFileSync(to, html);
}

const designPages = Array.isArray(index.pages) && index.pages.length ? index.pages : [{ id: "", name: index.title || "Page 1" }];
const firstPage = designPages[0].id;
const order = [...(index.order || []), ...Object.keys(index.boards || {}).filter((k) => !(index.order || []).includes(k))];
const skipped = [];
const pages = designPages.map((p) => {
  const onPage = (entry) => (entry.page || firstPage) === p.id;
  const frames = order
    .filter((file) => index.boards[file] && onPage(index.boards[file]))
    .map((file) => {
      const b = index.boards[file];
      return { file, ...(b.title ? { title: b.title } : {}), x: b.x, y: b.y, width: b.w, height: b.h };
    });
  const notes = Object.entries(index.notes || {})
    .filter(([, n]) => onPage(n))
    .flatMap(([id, n]) => {
      if (n.kind === "title1") return [{ text: n.text, x: n.x, y: n.y, kind: "title" }];
      if (!n.kind) return [{ text: n.text, x: n.x, y: n.y, kind: "sticky", ...(n.w ? { width: n.w } : {}), ...(NOTE_COLOR[n.fill] ? { color: NOTE_COLOR[n.fill] } : {}) }];
      skipped.push(id + " (" + n.kind + ")");
      return [];
    })
    .filter((n) => typeof n.text === "string" && n.text.trim());
  return { name: p.name, frames, ...(notes.length ? { notes } : {}) };
});

fs.writeFileSync(path.join(outDir, "canvas.json"), JSON.stringify({ title: title || index.title || "Design", pages }, null, 2) + "\n");
console.log("wrote " + outDir + ": " + pages.length + " pages, " + pages.reduce((s, p) => s + p.frames.length, 0) + " frames, " + blobPath.size + " uploads");
if (skipped.length) console.log("not converted (shapes drawn on the canvas): " + skipped.join(", "));
