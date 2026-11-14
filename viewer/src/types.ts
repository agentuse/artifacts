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
  | "file";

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
  recommended?: boolean;
}

export type HandbackAsk =
  | { kind: "choice"; id: string; question: string; options: HandbackOption[] }
  | { kind: "steps"; id: string; question: string; steps: string[]; options: HandbackOption[] }
  | { kind: "access"; id: string; question: string; need: string; options: HandbackOption[] }
  | { kind: "text"; id: string; question: string };

export interface HandbackReply {
  id: string;
  askId: string;
  optionId?: string;
  text?: string;
  createdAt: string;
  deliveredAt?: string;
  readAt?: string;
}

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
  visual?: { entryId: string; slug: string };
  /** Screenshots and recordings, served from /api/handbacks/:id/media/:index. */
  media?: Array<{ name: string; type: "image" | "video"; bytes: number }>;
  /** The card carries its own HTML, fetched from /api/handbacks/:id/html. */
  hasHtml?: boolean;
  /** The visual's feed entry, so the card can preview it. Missing once it's deleted. */
  visualEntry?: FeedEntry;
  replies: HandbackReply[];
  /** Put aside by the user without an answer. */
  dismissedAt?: string;
  state: "open" | "answered" | "superseded" | "dismissed";
}
