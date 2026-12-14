/**
 * A word-level, paragraph-aware diff for the handback `diff` block. It runs
 * once, when the handback is posted, so the web viewer and the iPhone app
 * draw the same result and neither needs a diff algorithm of its own.
 *
 * Paragraphs (split on blank lines) are matched first. Between matched ones,
 * a removed paragraph is paired with the added paragraph it most resembles
 * and diffed word by word; one with no close match is shown whole as removed
 * or added, because word confetti over a rewrite is unreadable.
 */

export type DiffPart = { op: "eq" | "del" | "ins"; text: string };

export type DiffParagraph =
  | { kind: "same"; text: string }
  | { kind: "edit"; parts: DiffPart[] }
  | { kind: "del"; text: string }
  | { kind: "ins"; text: string };

export interface TextDiff {
  paragraphs: DiffParagraph[];
  /** Words removed and added, counting whole paragraphs. */
  removed: number;
  added: number;
}

/** Below this share of matching words, two paragraphs are a rewrite, not an edit. */
const PAIR_SIMILARITY = 0.5;
/** A matching run this short between two changes reads better folded into them. */
const MIN_KEPT_WORDS = 2;

const TOKEN = /\s+|[\p{L}\p{N}\p{M}'’_-]+|[^\s\p{L}\p{N}]/gu;
const WORD = /[\p{L}\p{N}]/u;

function tokens(text: string): string[] {
  return text.match(TOKEN) ?? [];
}

function wordCount(text: string): number {
  return tokens(text).filter((t) => WORD.test(t)).length;
}

export function paragraphs(text: string): string[] {
  return text
    .replace(/\r\n?/g, "\n")
    .split(/\n[ \t]*\n/)
    .map((p) => p.replace(/[ \t]+\n/g, "\n").trim())
    .filter(Boolean);
}

/** Longest common subsequence as aligned index pairs. Inputs are capped by the block's limits. */
function lcs<T>(a: T[], b: T[], same: (x: T, y: T) => boolean): [number, number][] {
  const n = a.length;
  const m = b.length;
  const w = m + 1;
  const table = new Uint32Array((n + 1) * w);
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      table[i * w + j] = same(a[i]!, b[j]!)
        ? table[(i + 1) * w + j + 1]! + 1
        : Math.max(table[(i + 1) * w + j]!, table[i * w + j + 1]!);
    }
  }
  const pairs: [number, number][] = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    if (same(a[i]!, b[j]!)) {
      pairs.push([i++, j++]);
    } else if (table[(i + 1) * w + j]! >= table[i * w + j + 1]!) {
      i++;
    } else {
      j++;
    }
  }
  return pairs;
}

function similarity(a: string, b: string): number {
  const x = tokens(a.toLowerCase()).filter((t) => WORD.test(t));
  const y = tokens(b.toLowerCase()).filter((t) => WORD.test(t));
  if (!x.length || !y.length) return 0;
  return (2 * lcs(x, y, (p, q) => p === q).length) / (x.length + y.length);
}

function pushPart(parts: DiffPart[], op: DiffPart["op"], text: string): void {
  if (!text) return;
  const last = parts.at(-1);
  if (last && last.op === op) last.text += text;
  else parts.push({ op, text });
}

/** One changed region: its removed then its added text, so each reads as a phrase. */
function emitChange(parts: DiffPart[], del: string, ins: string): void {
  pushPart(parts, "del", del);
  pushPart(parts, "ins", ins);
}

export function wordDiff(before: string, after: string): DiffPart[] {
  const a = tokens(before);
  const b = tokens(after);
  const pairs = lcs(a, b, (x, y) => x === y);
  type Run = { eq: boolean; del: string; ins: string };
  const runs: Run[] = [];
  const add = (eq: boolean, del: string, ins: string) => {
    if (!del && !ins) return;
    const last = runs.at(-1);
    if (last && last.eq === eq) {
      last.del += del;
      last.ins += ins;
    } else {
      runs.push({ eq, del, ins });
    }
  };
  let i = 0;
  let j = 0;
  for (const [pi, pj] of [...pairs, [a.length, b.length] as [number, number]]) {
    add(false, a.slice(i, pi).join(""), b.slice(j, pj).join(""));
    if (pi < a.length) add(true, a[pi]!, b[pj]!);
    i = pi + 1;
    j = pj + 1;
  }
  // Fold short matches between two changes into the change ("the", a comma),
  // so an edited phrase reads as one strike and one insert.
  for (let k = 1; k < runs.length - 1; k++) {
    const r = runs[k]!;
    if (r.eq && wordCount(r.del) < MIN_KEPT_WORDS && !runs[k - 1]!.eq && !runs[k + 1]!.eq) {
      const prev = runs[k - 1]!;
      const next = runs[k + 1]!;
      prev.del += r.del + next.del;
      prev.ins += r.ins + next.ins;
      runs.splice(k, 2);
      k--;
    }
  }
  const parts: DiffPart[] = [];
  for (const r of runs) {
    if (r.eq) pushPart(parts, "eq", r.del);
    else {
      // Whitespace at a change's edges belongs to the unchanged text around it.
      const lead = /^\s*/.exec(r.del)![0] === /^\s*/.exec(r.ins)![0] ? /^\s*/.exec(r.del)![0] : "";
      pushPart(parts, "eq", lead);
      emitChange(parts, r.del.slice(lead.length), r.ins.slice(lead.length));
    }
  }
  return parts;
}

/** Pair the removed and added paragraphs of one gap by resemblance, keeping their order. */
function alignGap(removed: string[], added: string[]): DiffParagraph[] {
  const n = removed.length;
  const m = added.length;
  const w = m + 1;
  const sim = removed.map((r) => added.map((a) => similarity(r, a)));
  const score = new Float64Array((n + 1) * w);
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      const s = sim[i]![j]!;
      const pair = s >= PAIR_SIMILARITY ? s + score[(i + 1) * w + j + 1]! : -1;
      score[i * w + j] = Math.max(pair, score[(i + 1) * w + j]!, score[i * w + j + 1]!);
    }
  }
  const out: DiffParagraph[] = [];
  let i = 0;
  let j = 0;
  while (i < n || j < m) {
    if (i < n && j < m) {
      const s = sim[i]![j]!;
      if (s >= PAIR_SIMILARITY && score[i * w + j] === s + score[(i + 1) * w + j + 1]!) {
        out.push({ kind: "edit", parts: wordDiff(removed[i++]!, added[j++]!) });
        continue;
      }
      if (score[i * w + j] === score[(i + 1) * w + j]) out.push({ kind: "del", text: removed[i++]! });
      else out.push({ kind: "ins", text: added[j++]! });
    } else if (i < n) {
      out.push({ kind: "del", text: removed[i++]! });
    } else {
      out.push({ kind: "ins", text: added[j++]! });
    }
  }
  return out;
}

export function diffText(before: string, after: string): TextDiff {
  const a = paragraphs(before);
  const b = paragraphs(after);
  const out: DiffParagraph[] = [];
  let i = 0;
  let j = 0;
  for (const [pi, pj] of [...lcs(a, b, (x, y) => x === y), [a.length, b.length] as [number, number]]) {
    out.push(...alignGap(a.slice(i, pi), b.slice(j, pj)));
    if (pi < a.length) out.push({ kind: "same", text: a[pi]! });
    i = pi + 1;
    j = pj + 1;
  }
  let removed = 0;
  let added = 0;
  for (const p of out) {
    if (p.kind === "del") removed += wordCount(p.text);
    else if (p.kind === "ins") added += wordCount(p.text);
    else if (p.kind === "edit") {
      for (const part of p.parts) {
        if (part.op === "del") removed += wordCount(part.text);
        else if (part.op === "ins") added += wordCount(part.text);
      }
    }
  }
  return { paragraphs: out, removed, added };
}
