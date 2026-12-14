export type ArtifactType =
  | "markdown"
  | "agentuse"
  | "html"
  | "png"
  | "jpg"
  | "webp"
  | "pdf"
  | "video"
  | "audio"
  | "text"
  | "file"
  | "canvas";

/** One submission, as returned by /api/feed and /api/entry/:id. */
export interface FeedEntry {
  id: string;
  projectId: string;
  projectName: string;
  slug: string;
  rev: number;
  title: string;
  tags: string[];
  type: ArtifactType;
  /** Entry file path relative to the bundle root. */
  entry: string;
  files: number;
  size: number;
  contentHash: string;
  sourcePath: string;
  submittedAt: string;
  naturalWidth?: number;
  naturalHeight?: number;
  /** A published cloud copy exists, including when this revision needs an update. */
  cloudShared?: boolean;
  /** `artifacts purge` deleted the stored files to free space; the entry stays so the history reads true. */
  purgedAt?: string;
}

export interface FeedPage {
  entries: FeedEntry[];
  /** Pins matching the filters, kept out of `entries`. Missing from a server older than this viewer. */
  pinned?: FeedEntry[];
  nextCursor: number | null;
  /** Everything matching the filters, pinned included. */
  total: number;
  projects: Array<{ projectId: string; projectName: string; count: number }>;
  tags: Array<{ tag: string; count: number }>;
  all: number;
  facetTotals: { projects: number; tags: number };
}

/** A note the user left for the agent. Belongs to the artifact; `rev` is what they were viewing. */
export interface CommentQuote {
  text: string;
  before?: string;
  after?: string;
  selector?: string;
}

export interface Comment {
  id: string;
  rev: number;
  body: string;
  quote?: CommentQuote;
  /** What the user drew, served from /api/sketches/:name. */
  sketch?: string;
  createdAt: string;
  notifiedAt?: string;
  resolvedAt?: string;
}

export interface EntryDetail {
  sharingEnabled?: boolean;
  sharing?: { state: "share" | "shared" | "update"; url?: string };
  entry: FeedEntry;
  revisions: FeedEntry[];
  comments?: Comment[];
  pinned?: boolean;
}

export interface ManagedShare {
  id: string;
  url: string;
  title: string;
  status: string;
  artifact: { projectId: string; slug: string; revision: number } | null;
  publishedAt: string | null;
  createdAt: string;
  expiresAt: string | null;
  files: number;
  size: number;
}

/** What an agent left when it handed the thread back. See src/handbacks.ts. */
export type HandbackStatus = "decide" | "test" | "access" | "failed" | "fyi" | "done";

export interface HandbackOption {
  id: string;
  label: string;
  detail?: string;
  pros?: string[];
  cons?: string[];
  /** Thumbnail: index into the handback's media. */
  media?: number;
  recommended?: boolean;
}

export type HandbackAsk =
  | { kind: "choice"; id: string; question: string; options: HandbackOption[] }
  | { kind: "steps"; id: string; question: string; steps: string[]; options: HandbackOption[]; checklist?: "todo" }
  | { kind: "access"; id: string; question: string; need: string; options: HandbackOption[] }
  | { kind: "text"; id: string; question: string };

export interface HandbackReply {
  id: string;
  askId: string;
  optionId?: string;
  text?: string;
  /** A checklist answered step by step. */
  steps?: StepResult[];
  /** What the user drew, served from /api/sketches/:name. */
  sketch?: string;
  createdAt: string;
  deliveredAt?: string;
  readAt?: string;
}

export type StepResult = "works" | "broken";

type Tone = "good" | "bad" | "warn";

/** A component the Inbox draws. Media fields index into the handback's media. See src/handbackBlocks.ts. */
export type HandbackBlock =
  | { type: "text"; title?: string; body: string }
  | { type: "gallery"; media: number[]; caption?: string }
  | { type: "compare"; before: number; after: number; caption?: string }
  | { type: "stats"; items: { value: string; label: string; was?: string; change?: string; tone?: Tone }[] }
  | { type: "bars"; title?: string; items: { label: string; value: number; display?: string; highlight?: boolean }[] }
  | { type: "items"; items: { title: string; text?: string; media?: number; recommended?: boolean }[] }
  | { type: "facts"; items: { label: string; value: string }[] }
  | { type: "timeline"; title?: string; items: { text: string; when?: string }[] }
  | { type: "callout"; tone: Tone | "info"; title: string; text?: string }
  | { type: "diff"; title?: string; note?: string; removed: number; added: number; paragraphs: DiffParagraph[] };

/** A paragraph of a diff block, computed by src/textDiff.ts when the handback was posted. */
export type DiffParagraph =
  | { kind: "same"; text: string }
  | { kind: "edit"; parts: { op: "eq" | "del" | "ins"; text: string }[] }
  | { kind: "del"; text: string }
  | { kind: "ins"; text: string };

export interface Handback {
  id: string;
  projectId: string;
  projectName: string;
  createdAt: string;
  status: HandbackStatus;
  title: string;
  summary: string;
  did: string[];
  asks: HandbackAsk[];
  links: Array<{ label: string; url: string }>;
  agent?: string;
  visual?: { entryId: string; slug: string; projectId?: string };
  /** Screenshots and recordings, served from /api/handbacks/:id/media/:index. */
  media?: Array<{ name: string; type: "image" | "video"; bytes: number; purgedAt?: string }>;
  /** The card carries its own HTML, fetched from /api/handbacks/:id/html. */
  hasHtml?: boolean;
  blocks?: HandbackBlock[];
  /** The visual's feed entry, so the card can preview it. Missing once it's deleted. */
  visualEntry?: FeedEntry;
  replies: HandbackReply[];
  /** Put aside without an answer, by the user or, with handledElsewhere, by the server. */
  dismissedAt?: string;
  /** Why the server put it aside: the agent closed, or it went back to work (answered in the terminal). */
  handledElsewhere?: "agent_closed" | "agent_resumed";
  state: "open" | "answered" | "superseded" | "dismissed";
}
