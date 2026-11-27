import fs from "node:fs";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { CliError } from "./errors.js";
import { sketchesDir } from "./paths.js";

/**
 * A sketch is what the user drew over an artifact or a handback with Apple
 * Pencil, flattened to one image by the app and sent with a comment or a reply.
 * Only its file name goes on the log line (a line must stay under 8KB); agents
 * are given the absolute path and open the image themselves.
 */
export const MAX_SKETCH_BYTES = 10 * 1024 * 1024;
/** A base64 sketch plus the rest of the JSON body. */
export const MAX_SKETCH_BODY_BYTES = Math.ceil((MAX_SKETCH_BYTES * 4) / 3) + 64 * 1024;

const NAME = /^sk_[a-f0-9]{16}\.(png|jpg)$/;
const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const JPEG = Buffer.from([0xff, 0xd8, 0xff]);

export interface DecodedSketch {
  data: Buffer;
  ext: ".png" | ".jpg";
}

/** Checks a base64 PNG or JPEG without writing it, so a bad request leaves nothing behind. */
export function decodeSketch(raw: unknown): DecodedSketch | undefined {
  if (raw === undefined || raw === null || raw === "") return undefined;
  if (typeof raw !== "string" || !/^[A-Za-z0-9+/]+={0,2}$/.test(raw)) {
    throw new CliError("INVALID_INPUT", "The sketch must be a base64 PNG or JPEG.");
  }
  const data = Buffer.from(raw, "base64");
  if (data.length > MAX_SKETCH_BYTES) throw new CliError("INVALID_INPUT", "That sketch is too large. The limit is 10 MB.");
  const ext = data.subarray(0, PNG.length).equals(PNG) ? ".png" : data.subarray(0, JPEG.length).equals(JPEG) ? ".jpg" : undefined;
  if (!ext) throw new CliError("INVALID_INPUT", "The sketch must be a PNG or JPEG image.");
  return { data, ext };
}

/** Writes the image and returns its name. Written to a temp file and renamed, so a name never points at half an image. */
export function saveSketch(sketch: DecodedSketch): string {
  const name = `sk_${randomBytes(8).toString("hex")}${sketch.ext}`;
  fs.mkdirSync(sketchesDir(), { recursive: true });
  const target = path.join(sketchesDir(), name);
  const tmp = `${target}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, sketch.data);
  fs.renameSync(tmp, target);
  return name;
}

export function isSketchName(name: unknown): name is string {
  return typeof name === "string" && NAME.test(name);
}

/** Where an agent opens it. Names come from the log, so they are checked before use as a path. */
export function sketchPath(name: string): string | undefined {
  return isSketchName(name) ? path.join(sketchesDir(), name) : undefined;
}

/** The stored image, or undefined when it's gone. */
export function sketchFile(name: string): string | undefined {
  const file = sketchPath(name);
  return file && fs.existsSync(file) ? file : undefined;
}

export function sketchMime(name: string): string {
  return name.endsWith(".png") ? "image/png" : "image/jpeg";
}

export function removeSketches(names: string[]): void {
  for (const name of names) {
    const file = sketchPath(name);
    if (file) fs.rmSync(file, { force: true });
  }
}
