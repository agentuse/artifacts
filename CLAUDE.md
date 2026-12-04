# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`@agentuse/artifacts`: a Node CLI plus a local web viewer for artifacts emitted by AI agents. Agents call `artifacts submit <path>`; the CLI copies that file (or directory bundle) into a central store and appends one line to an append-only feed log. The viewer is a mobile-first React SPA showing that feed newest-first, filterable by project and tag.

**Submit, not discovery.** Before 0.4.0 the viewer scanned registered projects for supported files. That is gone: nothing reaches the feed unless it was submitted. Don't reintroduce a scanner, it made "what's new" unanswerable (mtime lies) and cost a full filesystem walk per manifest poll.

**No project registry either.** Registering a project only ever existed to tell the scanner where to look, so it went with the scanner. `resolveProject()` derives a `projectId` from the git root on the fly, and everything downstream (feed chips, `project list`) reads the projects out of the feed entries themselves. Don't add a registry back: an "add project" button that makes nothing appear is worse than no button.

## Commands

- `npm run dev -- <args>` runs the CLI via `tsx` against `src/bin.ts`. Example: `npm run dev -- feed`.
- `npm install && npm install --prefix viewer` sets up both packages. Run them directly and don't put an install back inside an npm script: npm passes a user-level `allow-scripts` setting to child scripts, and a nested `npm install` then fails with `EALLOWSCRIPTS`. Rerun the second command when `viewer/package-lock.json` changes, since the build no longer installs.
- `npm run build` builds the viewer first (`viewer/` -> `viewer-dist/`) then compiles the CLI (`src/` -> `dist/`). The viewer must exist before `serve` will start.
- **The always-on viewer is the pm2 process `agentuse-artifacts`** (`dist/bin.js serve --port 7878`, no watch). It reads `viewer-dist/` per request, so a viewer-only rebuild goes live on reload, but it holds `dist/` in memory: after any `src/` change, `npm run build:cli && pm2 restart agentuse-artifacts`. Otherwise a rebuilt viewer can call routes the old server lacks and artifacts fail to open. Restart through pm2 (no `--update-env`), never `serve --stop`/`--detach` from an agent shell: pm2 holds `ARTIFACTS_CLOUD_URL`/`ARTIFACTS_CLOUD_API_KEY`, agent shells don't.
- `npm run build:cli` and `npm run build:viewer` run the two halves independently. Touching only `src/` -> rebuild CLI; touching only `viewer/src/` -> rebuild viewer.
- `npm run watch` runs both watchers in one shell: `tsx watch` for the server (auto-restart on `src/` changes) and `vite build --watch` for the viewer (incremental rebuild into `viewer-dist/`). Stop any detached server first (`npm run dev -- serve --stop`); otherwise the watcher's server falls back to port 7879 silently. Refresh the browser to pick up viewer rebuilds.
- `npm run dev:viewer` runs the Vite dev server with HMR (port 5173), `/api/*` is proxied to `127.0.0.1:7878`, so a separate server (`npm run dev:server` or a detached `serve`) must be running. Use this for fast iteration on `viewer/src/`; use `npm run watch` when you also need the production-build output in `viewer-dist/`.
- `npm run typecheck` does a no-emit `tsc` over `src/` only. The viewer has its own `tsconfig.json` and is typechecked as part of `build:viewer`.
- `npm test` runs vitest once. `npm run test:watch` for watch mode. Run a single file: `npx vitest run tests/store.test.ts`. Run a single test: `npx vitest run -t "name fragment"`. Tests use `pool: forks` with `singleFork: true` because they touch a shared on-disk store.
- Tests must isolate state by setting `AGENTUSE_ARTIFACTS_HOME` to a temp dir (see `tests/helpers.ts`). Otherwise they will read/write the user's real `~/.agentuse/artifacts/`.

## Architecture

### Two packages, one repo

- Root package = the CLI (`src/`, ESM, Node 20+, output to `dist/`). Bin entry is `dist/bin.js` -> `runCli()` in `src/cli.ts`.
- `viewer/` = a separate Vite + React 18 SPA with its own `package.json` and `node_modules`. It builds into `viewer-dist/` at the repo root (note: `--outDir ../viewer-dist`), which is what gets shipped in the npm package alongside `dist/`.
- Both `dist/` and `viewer-dist/` are gitignored but listed under `package.json#files` for publish.

### Storage layout

Everything lives under `rootDir()` (default `~/.agentuse/artifacts/`, overridable via `AGENTUSE_ARTIFACTS_HOME`):

- `feed.jsonl`, the append-only submission log. One `FeedEntry` per line, oldest first. This is the source of truth for what exists.
- `store/<projectId>/<slug>/<rev>/…`, the copied bundles. Immutable once written; a re-submit writes a new `<rev>`.
- `comments.jsonl`, the append-only comment log (`src/comments.ts`). A comment's later state (`notified`, `resolved`) is another line, folded on read.
- `devices.jsonl`, iPhones registered for push (last line per token wins), and `push-state.json`, which handbacks were pushed.
- `apns/`, the APNs key and its settings, owner-only.
- `pins.jsonl`, the append-only pin log (`src/pins.ts`). The last line per project + slug wins.
- `handbacks.jsonl`, the append-only handback log (`src/handbacks.ts`). Replies, their delivery and a superseded handback are later lines, folded on read.
- `purges.jsonl`, what `artifacts purge` deleted to free space (`src/purge.ts`): an entry id, or a handback id + media index. The feed line and the handback stay.
- `preview-cache/`, generated WebP thumbnails, keyed by entry id + contentHash + width.
- `.lock`, advisory lock for whole-file feed rewrites.
- `.serve.pid`, JSON record of the running viewer server (pid + port + startedAt).

**Why the store copies instead of pointing at the project file.** Three reasons, all load-bearing:
1. A feed entry is a snapshot of a moment. Pointing at a mutable file makes the feed lie about what was submitted.
2. Agent output lives in gitignored scratch dirs. A branch switch, `git clean`, or a deleted worktree would 404 half the feed.
3. Revisions come free, the old bundle is still on disk under its own `<rev>`.

The cost is disk. `pruneStore()` (CLI: `artifacts prune`) keeps the newest N revisions per slug (default 3) and deletes the rest, from both the log and disk. `deleteArtifact()` removes one artifact entirely, see "Deleting an artifact".

### Feed log semantics (`src/feed.ts`)

- **Appends do not take the lock.** A single `O_APPEND` write under the pipe-buffer size is atomic, so concurrent agents can submit without contending. `appendFeedEntry()` rejects lines over 8KB to keep that guarantee. Only `writeFeedAtomic()` (prune / forget / delete) needs `withLock`.
- **Readers fold the log.** `queryFeed()` keeps the newest `rev` per `(projectId, slug)` unless `allRevisions` is set. Facet counts (`projects`, `tags`) are faceted search: each counts the entries matching every *other* filter plus the search, never its own, so choosing a project narrows the tags to that project's while the other projects stay listed (switching is one tap). A selected value that no longer matches is kept at count 0 so it can be cleared. `all` is the unfiltered count and `facetTotals` what each facet counted (the "All projects" / "Any tag" figures).
- **Malformed lines are skipped, not fatal.** A hand-edited log should degrade, not brick the viewer.
- `readFeedEntries()` caches on `feedStamp()` (`path:mtimeMs:size`). The path is in the stamp because `AGENTUSE_ARTIFACTS_HOME` changes within a process in tests.
- Pagination is an integer offset into the sorted, filtered list. Fine because the whole log is read anyway; revisit only if a log gets large enough that parsing it dominates.

### Bundle semantics (`src/store.ts`)

- `submitArtifact()` takes a file or a directory. A directory's entry file is the first of `index.html/htm/md/markdown/agentuse`; failing that, the single renderable file; failing that it throws rather than guessing.
- **A single file can be anything; a directory cannot.** `inferFileType()` types a lone file (video, audio, text, or the `file` download fallback) and allows up to `MAX_SINGLE_FILE_BYTES` (2GB). Directories use the strict `inferType()` for entry picking, so media and data files never compete with the page. Supported assets are copied separately and count toward the bundle's byte cap. Keep the two paths separate.
- Bundle files stream through `sendFile()` with HTTP byte ranges (Safari won't play video without 206s); never go back to `readFileSync` for `/api/store` or `/api/raw`.
- Support files (css, svg, ico, json, fonts, gif, audio, video, and .vtt captions) are copied alongside renderable types so relative URLs resolve. `node_modules`, `.git`, `dist`, `build`, `coverage`, `__pycache__`, dotfiles, and symlinks are skipped.
- Caps are checked **during the walk, before any copy**: `MAX_BUNDLE_FILES` (200) and `MAX_BUNDLE_BYTES` (2GB, the same as a single file, since bundles are copied and hashed by streaming too). Cloud sharing keeps its own 25MB cap (`MAX_SHARE_BYTES` in `src/share.ts`), because it reads every file into memory and the cloud refuses more. A too-large bundle fails loudly and leaves nothing behind.
- The copy goes to a `.tmp.<pid>` sibling and is renamed into place, so a crash mid-copy can't leave a half-written bundle behind a feed line that points at it.
- **Dedupe requires content *and* metadata to match.** Same `contentHash` + same title + same tags → return the existing entry, `deduped: true`, no new line. A changed title or tag is a real edit and becomes a revision. This is what keeps agent re-runs from spamming the feed while still letting a re-tag land.
- `deriveTitle()` precedence: `--title`, frontmatter `title:`, first `#` heading (fenced code blocks skipped, READMEs are full of `# comment` lines), HTML `<title>` then `<h1>`, humanized slug.

### Canvas (`src/canvas.ts`, `viewer/src/canvas.ts`, `viewer/src/components/Canvas.tsx`)

A directory with a `canvas.json` is a `canvas` entry: pages of frames, each an HTML page or image from the same bundle, drawn as a pan-and-zoom board. `canvas.json` is the first entry candidate, so it wins over an `index.html` beside it. `readCanvas()` checks it at submit (strict keys, frame files must be in the bundle, unique page names) and its `title` becomes the entry title; the server never rewrites it, so the viewer lays out frames without `x`/`y` itself, in a row right of the placed ones. Adding frames is a resubmit, like any other edit: a canvas is a snapshot, and an append API would be a second way to change an immutable revision.

- Each HTML frame is its own iframe with the HTML artifact's sandbox (`allow-scripts`, never `allow-same-origin`), served by `/api/store/:id/<file>` and sanitized like any bundle page. Frames are inert (`pointer-events: none`) until selected, so a drag over them pans; the selected one takes clicks and scrolling. Ctrl-wheel over a selected frame goes to the frame, not the board: its events never reach the viewer.
- The board owns zoom, never the page: ctrl-wheel and Safari gesture events anywhere on the page zoom the board, and the viewport meta gets `user-scalable=no` while a board is mounted (the app's web view would otherwise scale the header and toolbars). A pinch over a live frame never reaches the viewer, so the board posts `agentuse:forward-zoom` to each frame on load and the frame's injected script (`ARTIFACT_SCROLL_SHIM`) answers pinches with `agentuse:zoom`; plain HTML artifacts never ask, so they keep the browser's own zoom. The message can only zoom the board, and each step is capped, so a forged one is harmless.
- Full screen (the button by a frame's label, or the toolbar once selected) shows one frame at its own proportions fitted to the window, live, with ←/→ through the page's frames; it's portalled to `<body>` above the detail page. It zooms and pans with the same hook as the board (`useZoomPan`); zoomed past fit the frame goes inert so scrolling and dragging pan it, and the zoom figure returns to fit.
- In the Mac app the web view takes trackpad pinches (and may take two-finger scrolls) itself, so `ArtifactWebView` with `bridgesTrackpad` re-sends them as `agentuse:native-zoom` / `agentuse:native-pan` window events. The page drops them while it is getting real gesture or wheel events, so input never counts twice, and a pan over a live frame is left to the frame.
- A frame mounts when it's near the viewport and at least 48px wide on screen, then stays mounted. Feed cards draw the first page with the first 6 frames live and `sandbox=""`.
- The page lives in the hash (`#page=<name>`), so a copied link opens that page; a new revision keeps the page and the view.
- `/c/:entryId` renders only the board (`viewer/src/components/CanvasPage.tsx`, routed in `main.tsx`). The iPhone app opens canvases there, and `ArtifactWebView` lets subframes on the viewer's host load, since a canvas's frames are iframes.
- Sharing refuses a canvas (`shareArtifact`), because the cloud page draws one entry file and would publish the bare JSON; the share button is hidden for it.

### Purging to free space (`src/purge.ts`)

`artifacts purge --larger-than 20MB --older-than 14d [--dry-run]` deletes the stored files of artifact revisions and single handback screenshots or videos, largest first; given both filters, an item must match both, and it refuses to run with neither. Unlike `prune` and `delete` it keeps the feed line and the handback, so both clients can say "Deleted to free space" where the file was instead of a broken page or a silent gap. It writes a `purges.jsonl` line before removing the files. The server adds `purgedAt` to entries and media, answers 410 for their files, and folds `purgesStamp()` into the feed, entry and handback ETags. It skips pinned artifacts and handbacks still in Needs you, with their reports, because those are what the user still needs. Resubmitting identical content after a purge makes a new revision (dedupe needs the bundle on disk), and share sync skips a purged revision. Run by hand for now; nothing schedules it.

### Feed-rewrite concurrency

Whole-file rewrites of `feed.jsonl` go through `withLock()` in `src/lock.ts`:
1. Atomic `open(..., "wx")` on `.lock` with a JSON body (`pid`, `host`, `acquiredAt`).
2. Stale lock detection: locks older than 60s OR same-host with a dead pid get reclaimed.
3. Acquisition timeout is 5s; failure throws `LOCK_TIMEOUT` and includes the holder.
4. SIGINT/SIGTERM release the lock before exit.
5. Writes use a `tmp` + `rename` pattern with `fsync`.

Reads outside `withLock` are tolerated (the rewrite is a `tmp` + `rename`). There are exactly three writers: `pruneStore()`, `forgetProjectArtifacts()` and `deleteArtifact()`. Appending to the feed deliberately does **not** take the lock, see "Feed log semantics".

### Project identity

`resolveProject()` in `src/project.ts` derives a stable `projectId`:
- If the cwd is in a git repo: `proj_` + `sha12("git:" + first-commit-sha)`. This survives moves, rebases, and clones because the root commit is fixed.
- Empty git repo or non-git: `proj_` + `sha12("path:" + realpath)`.

This is why moving a project directory keeps its artifacts; rewriting git history (changing the root commit) creates a new project.

Note the ordering consequence: `submit` derives the project from the **target's** directory (or `opts.cwd`), not the process cwd, so submitting a path in another repo files the artifact under that repo.

### Identity of an artifact

- `slug`, the artifact's identity within a project, derived from the path basename unless `--slug` is given. **Same slug = same artifact**, so two unrelated files that reduce to the same slug become revisions of each other. That is the intended trade-off; `--slug` is the escape hatch.
- `rev`, 1-based ordinal, zero-padded to 4 digits in the store path. Not a hash: hashing a whole directory per lookup is slow and the paths should stay human-readable.
- `id`, `art_` + `sha16(projectId \0 slug \0 rev \0 contentHash)`, stored on the feed line and never recomputed, so older entries keep ids hashed without the content. Stable, so a deep link keeps working; and because it folds in `rev` and the content, an entry id always names one immutable bundle, even after a delete restarts `rev` at 1. That is what lets `/api/store/:id/*` be `immutable`-cacheable.

### Deleting an artifact (`deleteArtifactAndShare()` in `src/share.ts`)

Removes every revision and the artifact's comments, pin and thumbnails. It revokes the cloud share first, so a failed revoke deletes nothing and a public link can never outlive the artifact. Only the server holds the cloud key, so `artifacts delete` goes through the running viewer (`DELETE /api/entry/:id`, gated like sharing), and without a viewer it refuses if this machine has ever shared anything. The viewer's Delete sits in the actions menu behind a confirm panel, because a one-tap delete on a phone is the footgun that removed the old delete-a-project button. A later submit under the same slug starts again at rev 1 as a new artifact. `artifacts project forget` follows the same rules through `forgetProjectAndShares()`: every link is revoked before anything is deleted.

### Comments and telling the agent (`src/comments.ts`, `src/notify.ts`)

A comment belongs to the artifact (project + slug), not a revision, so it carries over on resubmit; `rev` records what the user was viewing. It lives in its own log because a feed entry is an immutable snapshot.

Agents find out three ways, none needing setup beyond the skill: `submit` prints open comments (the only channel every agent is guaranteed to hit), `artifacts comments` reads them on demand, and a Herdr or Rex notification wakes an idle agent. **Don't add agent hooks to this: installing them is a second setup step, and they still can't wake an idle agent.**

`submit` records `origin` on the feed line when it runs inside Herdr (pane + agent session id) or Rex (`REX_BLOCK` + the block's foreground process, the agent, as `rex:<pid>:<name>`). `deliverPendingComments()` runs after each new comment and every 30s, and sends one fixed line per artifact to the newest revision's origin:
- It re-reads the pane first. A closed pane or exited agent returns `agent_not_found`, and a new agent in the same pane has a different session id; either way nothing is sent. Pane ids alone are not proof.
- A blocked agent refuses the message with `agent_blocked` and the timer retries. Comments older than 24h stop being retried.
- In Rex the server types the line with `rex send` then `rex send-key enter`, but first reads `program_status` (what the agent itself reports) and holds off while it is `blocked`, because Enter on a permission prompt would answer it. Auto-settle reads the same states. The server finds the `rex` binary inside the Rex app, since pm2's PATH doesn't have it.
- **The comment body never goes into the terminal**, only a pointer to read it. Keep it that way: the agent should receive it as data it read, not as a prompt typed for it.
- `origin` is stripped from every API response by `publicEntry()`. The viewer has no use for it and the tailnet shouldn't see it.

A comment can carry a `quote` (text plus up to 80 characters either side), from selecting text in a markdown or plain text body. It stores the words rather than a position, so it stays meaningful after a resubmit, and the viewer shows it on the comment but doesn't highlight the passage in the document. On an HTML artifact the same quote comes from `ARTIFACT_COMMENT_SHIM` by `postMessage`, for selected text or for an element chosen in pick mode, with a `selector` and no before/after.

**That channel is untrusted.** Artifact scripts share the document with the injected script and can forge its messages, and this must never need `allow-same-origin`. So a message can only suggest: a selection offers the Comment button, a pick is ignored unless the user is picking (`parseFrameCommentMessage`, `HtmlBody`), and nothing is saved until the user presses Send. The quoted text is on screen before sending, and the pending quote scrolls rather than clips. The selector is the one thing the user doesn't see, so HTML quotes carry no before/after and the viewer drops any selector that isn't selector-shaped. Don't add other unseen fields to this channel.

Bodies and quotes have control characters stripped because agents print them to a terminal.

Known gap: `herdr agent prompt` submits with Enter, so text someone has half-typed into that agent's input box goes along with the notification.

Comment writes go through `allowShareRequest()`, because a forged comment could wake an agent and prompt-inject it.

**Sketches** (`src/sketches.ts`): the app's Draw button freezes what's on screen (an artifact, a handback, or one of its images), lets the user mark it up with Apple Pencil (PencilKit, `ios/App/Sources/Sketch.swift`) and sends one flattened JPEG as base64 with a comment (`sketch` on `POST /api/entry/:id/comments`, body optional) or with the first answer of a handback reply. Only the file name (`sketches/sk_<hex>.png|jpg`) goes on the log line; `artifacts comments`, `submit` and `artifacts replies` print the absolute path (`sketchFile` in `--json` and the MCP reply), because the agent runs on this Mac and opens the image itself, so nothing is pasted. The server accepts only PNG or JPEG magic bytes up to 10MB, `GET /api/sketches/:name` serves only names it could have written, and dropping a comment deletes its sketch. Drawing lives in the app, not the web viewer: the viewer can't capture inside an artifact's sandboxed iframe without `allow-same-origin`, which the threat model forbids.

### Handbacks (`src/handbacks.ts`)

A handback is what an agent leaves when it hands the thread back to the user: a fixed header (status, title, summary, what it did, up to 3 asks with 2 to 4 options) plus an optional visual report submitted as an ordinary artifact tagged `handback`. It exists because the user reads a visual faster than an agent's wall of terminal text, and a phone notification cuts off anything that doesn't fit. So the header has hard limits (title 60, summary 140, option label 24) and `parseHandbackInput()` rejects, never truncates: the agent reads the error and shortens it.

- Agents post with `artifacts handback <json>` (`--visual <path>`), and read answers with `artifacts replies [id]`, which marks them read.
- **One Send per handback.** Both clients answer every question in one `POST /api/handbacks/:id/replies` `{ answers: [...] }` (all checked before any is written), so the agent is woken once with everything. A Send per question woke it after the first answer, and it started work before the second arrived. The single-answer body still works for older clients.
- A newer handback from the same agent session supersedes the open one, and a reply to a superseded handback is refused.
- **Media** (`--media`, MCP `media`): up to 8 screenshots or recordings (png, jpg, webp, gif, mp4, mov, webm; 500MB in all), copied to `handback-media/<id>/<n>.<ext>` before the log line and served from `GET /api/handbacks/:id/media/:n` with byte ranges, so videos seek. They lead the handback, full width above the question, on the web and in the app, because the output itself is what the user judges: a card of specs about screenshots was useless. The handback rule in `~/.agents/AGENTS.md` asks agents to attach them.
- **Dismiss** (`POST /api/handbacks/:id/dismiss`, gated like a reply) moves a waiting handback out of Needs you without an answer, for one handled in the terminal or needing none. It is a `dismissed`/`restored` line in the log; the agent is never told, an answer still works afterwards, and Undo is a restore. Don't add a read/unread state instead: Needs you is a to-do list, and reading something doesn't do it.
- **Auto-settle** (`settleHandledHandbacks()` in `src/notify.ts`, on the 30s delivery timer) writes the same `dismissed` line with a `reason` when Herdr shows the user dealt with a handback in the terminal: `agent_closed` (pane gone or another session in it) or `agent_resumed` (the agent rested at its prompt after posting, then went back to work). Most of Needs you was questions already answered in the terminal (21 waiting, 13 of them from closed agents). Only `agent_not_found` counts as closed; a Herdr failure proves nothing. A handback the user restored is never settled again (`restoredAt`). The chip reads "Answered in terminal" or "Agent closed" instead of "Dismissed".
- **Delete** (`DELETE /api/handbacks/:id`, gated like deleting an artifact; `deleteHandbackAndReport()` in `src/share.ts`) removes a handback as if it was never posted: a locked rewrite of `handbacks.jsonl` drops every line about it (handback, replies, their delivery and reads, dismiss and supersede lines), then its media, card HTML, blocks, reply drawings and push record go, and its attached report is deleted like any artifact unless another handback still shows it. It is behind a confirm in both clients and has no Undo, because the user asked for it gone, not hidden; Dismiss stays the everyday way out. The agent's own transcript is out of reach and keeps its copy.
- Replies reach the agent the way comments do: `deliverPendingReplies()` types a fixed pointer into the origin pane after checking the session, never the reply text.
- **Blocks** (`blocks`, `src/handbackBlocks.ts`) are how a handback is composed: components the client draws, after GPT-6's Intelligent UI (text, gallery, compare slider, stats, bars, items, facts, timeline, callout). Leon chose them over agent-written HTML, which read as weak, and over HTML class names because native drawing makes them consistent on web and iPhone and lets them be interactive. Images are never URLs: a block points at the handback's own media by index, checked at post time, and media no block or option shows leads the handback as a mosaic. Blocks are stored in `handback-blocks/<id>.json` (a log line must stay under 8KB) and ride along on `GET /api/handbacks`. Web: `viewer/src/components/HandbackParts.tsx`; app: `ios/App/Sources/HandbackBlocks.swift`. A type a client doesn't know is skipped, so new types can ship server-first. The question is still `asks`, drawn as cards: an option can carry `detail`, `pros`, `cons` and a `media` thumbnail, which replaced compare boxes that repeated the buttons. A `steps` ask is a checklist marked Works or Broken per step, or Done or Stuck with `checklist: "todo"` for actions the user must take (merge, deploy, send) rather than steps to try; the reply carries `steps` either way, Passed/Failed is derived from it, and `artifacts replies` prints which step broke. The open handback is one plain reading column with your answer as your own bubble, on web and in the app.
- **Card HTML** (`html`, ≤50KB, `src/cardHtml.ts`) is the older way to give a card a visual, still rendered for old handbacks and agents that send it; rendered straight into the Inbox page in a shadow root, not in an iframe, so it is the one place agent HTML shares the viewer's origin. It is safe only because of four layers; keep all of them: `sanitizeCardHtml()` is an allowlist that rebuilds the markup from the parse tree (no scripts, handlers, forms, frames, remote urls, `popover`; `position: fixed` becomes static), it runs when served from `GET /api/handbacks/:id/html` as `text/plain`, the SPA CSP blocks inline scripts and remote images, and the host has `contain: paint` so nothing can draw over the answer buttons. Built-in styles and the named classes (`compare`, `before`/`after`, `ok`/`warn`/`bad`, `steps`, `kv`, `diagram`) live in `viewer/src/components/CardHtml.tsx` and use the viewer's colour tokens. The HTML is stored in `handback-html/<id>.html`, not the log, because a log line must stay under 8KB. Anything scripted goes in `--attach` (old name `--visual`), an ordinary artifact.
- **The Inbox is a list plus one open handback** (`viewer/src/components/Inbox.tsx`), because full cards stacked in one column made 11 handbacks 5,000px tall on a phone and impossible to skim. The list groups by what the user must do (Needs you, You answered, Done, the last folded after 5); a row is the title (wraps, never cut), the question in one line and project · agent. On a phone `/inbox` is the list and `/inbox/:id` the handback, with up/down to the next; from 800px they sit side by side, each pane scrolls on its own, the first waiting item opens by default, and j/k, 1–4 and Enter work. Only the open handback mounts its card HTML and report preview (`visualEntry` from `GET /api/handbacks`), so a long list mounts no iframes. A report opened from a handback carries `?hb=` so Back reopens it. Design: the "Web Inbox · B2" boards on https://claude.ai/artifact/XiVx5i3nQFewLrbqg3UBud.
- Design and the planned cloud + iPhone app: https://claude.ai/artifact/B5pGxmNQ9qK4vqvcW3E1v7. The brand decision is `governance/decisions/2026-11-12-agentuse-artifacts-under-agentuse.md`: Artifacts keeps its own infrastructure and does not go through AgentUse Cloud's relay.

### iPhone app (`ios/`)

A SwiftUI app that talks straight to the viewer over Tailscale, the same API the browser uses: no relay, no login, because Tailscale already decides who reaches the Mac. Writes send the headers `allowShareRequest()` expects from the viewer's own page (`Origin` of the viewer, `x-artifacts-share`, JSON). The card visual loads `GET /api/handbacks/:id/card` in a web view with scripts off; its styles are `src/cardStyles.ts`, shared with the viewer's shadow root, so change them there. The Artifacts tab polls `/api/feed` like the web feed, sends its project and tag filters to the server (so they reach past the 60 loaded entries and use its facet counts; search stays local), and shows either rows or preview cards (`FeedCards.swift`, the header toggle, kept in `artifacts.feedLayout`); HTML and PDF card previews are snapshots from one offscreen web view with scripts off, matching the web's bare-sandbox card iframes, images use `/api/preview`, video a frame at 0.5s, markdown an excerpt. Markdown artifacts are drawn natively by `ios/App/Sources/MarkdownView.swift` (Apple's parser, no package): frontmatter panel, headings, nested lists, quotes, code, tables, bundle images and videos, and single newlines kept as line breaks like the viewer's remark-breaks; handback text stays plain on both clients. Generate the project with `cd ios && xcodegen` (the `.xcodeproj` is not committed). The Mac app is the same target under Mac Catalyst, with the same bundle id so the server's APNs push reaches it unchanged: `xcodebuild -scheme Artifacts -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath build-mac -allowProvisioningUpdates build` from `ios/`, output in `ios/build-mac/Build/Products/Debug-maccatalyst/Artifacts.app`. Fonts go through `.font(.ui(.body))` (`Font.ui` in `Theme.swift`), never a bare `.body`: Mac Catalyst maps text styles to AppKit sizes (body 13, footnote 10), which read tiny, so the Mac gets its own scale while iOS keeps Dynamic Type. Mac-only layout lives behind `Platform.isMac` (the app draws its own header, `MacHeader`, in place of the system title bar and tab pill, with no navigation bars under it; a plain Inbox list; reading-width Artifacts and Settings). To look at it without touching the screen: relaunch with `open -g`, pick the tab with `defaults write io.agentuse.artifacts artifacts.tab inbox|artifacts|settings`, find the window id with `CGWindowListCopyWindowInfo` (a few lines of Swift), and `screencapture -x -o -l <id>`. Only with Leon's OK while he's at the Mac. The signing team lives in `ios/Local.xcconfig` (gitignored, `DEVELOPMENT_TEAM = …`), included by `Signing.xcconfig`; never put a team ID in `project.yml`, this repo is public, then build or test the `Artifacts` scheme on a simulator. Designs: https://claude.ai/artifact/3pxbKemt4ShTKStCCPVkiK. Push notifications (`src/push.ts`) go from this Mac straight to Apple: the app posts its device token to `POST /api/devices` (gated like a reply), the server watches `handbacks.jsonl` and pushes each new needs-you or failed handback once (Done and FYI stay quiet), and Apple delivers it without Tailscale. It rings one place, not every device: the Mac app registers with `platform: "mac"`, and while this Mac's keyboard or mouse was used in the last 2 minutes (`ioreg` HIDIdleTime) only the Mac app gets the push, otherwise only the phones; ringing both made every handback arrive twice. The first run only records what exists, so turning push on never replays the Inbox. The key is `apns/AuthKey.p8` plus `apns/config.json` in the store (or `ARTIFACTS_APNS_*` env), owner-only; without it push is off and nothing else changes. Kept out of pm2's env on purpose: adding env means `--update-env`, which can drop the cloud key.

Viewer links (`/p/…`, `/a/…`, `/inbox/…`) open in the app as universal links. The server answers `/.well-known/apple-app-site-association` with `<teamId>.<topic>` from the same APNs settings (404 without them), and the app's Associated Domains entitlement names `ARTIFACTS_LINK_HOST` from `ios/Local.xcconfig` with `?mode=developer`: Apple's CDN can't reach a tailnet name, so the phone fetches the file itself, which needs a development-signed build and Settings → Developer → Associated Domains Development on. `AppLink` maps the path to a handback, to `/api/entry` / `/api/latest`, or (`/p/:projectId`) to the Artifacts list filtered to that project; a viewer link it can't map opens in the browser rather than doing nothing, and before the app is connected the link's host becomes its address. A link the app opens itself ("Open in the viewer") still goes to Safari. On a Mac, Chromium browsers (Chrome, Aside) never hand an https link to an app, so the web Inbox shows "Open in app" on desktop Macs, an `artifacts://inbox/:id` link the app registers as a URL scheme; it maps to the same `AppLink` paths. The Mac also needs `sudo swcutil developer-mode -e true` before it honours the developer-mode universal links.

### Pins (`src/pins.ts`)

A pin gives an artifact that keeps being resubmitted, like a dashboard, a fixed place above the feed. It belongs to the artifact (project + slug), so it survives new revisions, and it lives in its own log because a feed entry is an immutable snapshot. Pins are set from the viewer only: what counts as a dashboard is the reader's call, and a submit flag would let any agent claim the top of the feed.

`queryFeed({ pins })` moves matching artifacts from `entries` to `pinned`, in the order they were pinned. They ignore the cursor, follow the filters, and still count in `total` and the facets. The CLI passes no pins, so `artifacts feed` stays a plain newest-first list.

### Viewer server (`src/server.ts`)

Routes:
- `GET /api/feed?project&tag&q&limit&cursor` -> a `FeedPage`: entries, pinned, `nextCursor`, `total`, and the project/tag facets. ETag is `sha(feedStamp + pinsStamp + query)`, so the viewer's 5s poll is a conditional request that normally 304s.
- `POST /api/entry/:id/comments` `{ body }` and `POST /api/comments/:id/resolve`, both gated like sharing.
- `POST /api/entry/:id/pin` `{ pinned }`, gated like sharing.
- `GET /api/handbacks?all=1` -> `{ handbacks }`, newest first, superseded ones only with `all`. `origin` is stripped. `POST /api/handbacks/:id/replies` `{ askId, optionId?, text? }`, gated like sharing, because a reply wakes an agent.
- `DELETE /api/entry/:id`, gated like sharing. Deletes the whole artifact, whichever revision the id names.
- `GET /api/entry/:id` -> `{ entry, revisions, comments, pinned }` for the detail page. Same ETag scheme as the feed (`feedStamp` + `commentsStamp` + `pinsStamp` + id): the detail view polls this every 5s so a new revision shows up while you're on the page, and it 304s while nothing changes. The viewer auto-follows the newest revision only when the latest one is on screen; an explicitly opened older revision stays put.
- `GET /api/store/:entryId/:path...` -> one file out of the stored bundle. An empty path serves the entry file. HTML is sanitized on every read and served `no-cache`, so sanitizer and injected-script changes reach old artifacts; other types get a type-appropriate CSP and `cache-control: immutable`, which is safe **only** because an entry id names one immutable revision.
- `GET /api/preview/:entryId?w=` -> cached WebP thumbnail for image entries. 400 for non-images.
- `GET /api/raw/:entryId` -> the entry file exactly as submitted, `application/octet-stream` + `Content-Disposition: attachment` (powers Download / Copy content; never rendered inline).
- `GET /api/latest/:projectId/:slug` -> the same payload and ETag scheme as `/api/entry/:id`, for whichever revision is newest. Backs the viewer's `/p/:projectId/:slug` permalink route.
- Everything else falls back to `viewer-dist/index.html` for SPA routes (`/`, `/p/:projectId/:slug`, `/a/:entryId`).

There is no `/api/manifest`, `/api/artifact/:id`, `/api/render/:id`, `/api/project-files/…`, `/api/project-artifacts/…`, `/api/settings`, or `GET /api/projects` any more. Most belonged to the scanner and the registry it needed. The viewer's Projects sheet and its delete button are gone too, because the chips already show the projects and a one-tap delete-a-whole-project was a phone-sized footgun. `artifacts project forget` is the way to drop a project, and `DELETE /api/projects/:id` (gated like sharing) exists only so it can reach the cloud key. Don't put a button on it.

Cloud share sync: a share link names the artifact (project + slug), not a revision. While `serve` runs, `startShareSync()` checks `feedStamp()` every 5s and calls `syncSharedArtifacts()`, which pushes the newest revision of every already-shared slug to its existing URL (`PUT`). It never creates a share (`existingOnly`): a link revoked in the cloud is marked revoked locally and left alone. Failed pushes keep the card in "update" and retry every 60s. This lives in the server, not `submit`, because only the server holds `ARTIFACTS_CLOUD_API_KEY`. To freeze a shared snapshot, submit later versions under a different `--slug`.

Share routes (`/api/entry/:id/share`, `/api/shares*`) are gated by `allowShareRequest()`: they publish private artifacts, so a cross-site page or a DNS-rebinding host must never reach them. Accepted: a loopback `Host` with a loopback or absent `Origin`, or a `*.ts.net` `Host` (the viewer through `tailscale serve` / a Tailscale Service) whose `Origin` is exactly `https://<host>`, or, on same-origin GETs where browsers omit `Origin`, `Sec-Fetch-Site: same-origin`. Every case also needs `x-artifacts-share: 1` and a JSON content type. `ts.net` names are safe to trust because only Tailscale can point one at this machine; this does mean any device on the tailnet can share. Never widen this to arbitrary hosts.

Server lifecycle:
- `serve` writes `.serve.pid`. `serve --detach` re-spawns `dist/bin.js serve --port N` with `detached: true` and `stdio: "ignore"`, then polls `.serve.pid` for up to 5s. `serve --stop` SIGTERMs and cleans up.
- Default port `7878`, with sequential fallback up to `+50` on `EADDRINUSE`.
- `viewerDistDir()` probes three candidate paths so it works in compiled (`dist/server.js -> ../viewer-dist`), tsx-dev (`src/server.ts -> ../viewer-dist`), and `viewer/dist` layouts. Edit this if you change the build output location.

### HTML sanitization (security-critical)

`src/sanitize.ts` is the trust boundary for ingested HTML artifacts. It runs at **serve time**, not ingest time, so changes to the sanitizer take effect for already-stored artifacts. Two layers:

1. `scrubHtml()` parses with `node-html-parser` (no regex on tags) and removes: `<base>`, `<meta http-equiv="refresh">`, `<link rel>` with `preload|prefetch|dns-prefetch|preconnect|modulepreload`.
2. `buildSafeSrcdoc()` injects `META_CSP` as a `<meta http-equiv="Content-Security-Policy">` as the first child of `<head>` (creating one if missing). The same policy is also sent as a response header from `/api/store/:id/…`, the meta tag is defense in depth (survives if the file is saved or opened directly).

**Threat model:** the agent producing artifacts is developer-controlled, but its inputs (web pages, PRs, docs) aren't. The realistic risk is prompt-injection routing through the agent into artifact markup. So `META_CSP` permits external `https:` for script/style/font/img (designs use Tailwind Play CDN, Google Fonts) but locks `connect-src 'none'` to deny `fetch`/`XHR`/`WebSocket`, kills exfil + LAN scan. `frame-src 'none'`, `object-src 'none'`, `base-uri 'none'` close the rest.

**Origin isolation comes from the iframe, not the CSP.** `viewer/src/components/Render.tsx` sets `sandbox="allow-scripts"` on the detail view *without* `allow-same-origin`, so the iframe lives in an opaque origin. Scripts in the artifact cannot read the parent viewer DOM, localStorage, or cookies regardless of what the CSP allows. Do not add `allow-same-origin` to the sandbox attribute, it would defeat the isolation and the threat model assumes scripts run. Feed card thumbnails go further with a bare `sandbox=""` (no scripts at all), a preview should never execute anything, and a feed can show dozens at once.

Path containment for `/api/store/:id/*` lives in `resolveBundleFile()`: it decodes once, normalizes backslashes, rejects `..`/`.`/empty segments, then re-checks that the resolved absolute path is still under the bundle root. Bundles contain no symlinks because `collectBundleFiles()` skips them at copy time.

`SPA_CSP` (the viewer SPA's own CSP) is independent because the artifact is loaded via `src=`, not `srcdoc`. No inheritance. Keep `SPA_CSP` tight.

When modifying sanitization: do not switch to regex; do not relax `connect-src` (that's the lever holding back exfil); do not add `allow-same-origin` to the iframe sandbox.

### CLI conventions

- Every command supports a global `--json` that swaps the human output for a structured envelope. Errors use `{ error: { code, message, detail? } }` with stable `ErrorCode` values mapping to fixed exit codes (see `src/errors.ts`). Don't add a new error class without adding it to both `ErrorCode` and `EXIT`.
- `runCli` takes `argv` and uses `commander`'s `from: "user"` parser, which means callers pass post-`process.argv.slice(2)` arguments. `bin.ts` does this slicing.
- Human output goes to stdout for success, stderr for errors. JSON envelopes always go to stdout (including errors).

### Viewer SPA (`viewer/src/`)

- React 18 + Vite, no router library. Routing is a hand-rolled `parseRoute` / `routePath` over `window.location` in `App.tsx`. Routes: `/` (feed), `/p/:projectId/:slug` (the artifact: always its newest revision), and `/a/:entryId` (one specific older revision). `/p/:projectId` alone opens the feed filtered to that project (rewritten to `/?project=`), because agents link to it for "everything I made here". The newest revision is always shown at `/p/...`, so the address bar holds the permalink and "Copy link" (which copies `location.href`) hands out a link that keeps working as the artifact is re-submitted: feed cards and the newest revision chip open it, and an `/a/:id` that turns out to be the newest is swapped for it on load. A `/p` page follows new revisions on its own because the server resolves it on every poll. `submit` prints the permalink as `url` (`revisionUrl` in `--json` is the `/a/:id` one). Filter state lives in the query string (`?project=&tag=&q=`) so a filtered feed is linkable and survives reload.
- Files: `App.tsx` (routing + polling + pagination), `components/Feed.tsx` (header, filter bar, sidebar, cards), `components/FilterSheet.tsx` (phone project/tag picker), `components/Detail.tsx` (one-row header, actions menu, old-revision bar, full screen), `components/DetailsSheet.tsx` (revisions, project, tags, size), `components/CommentsSheet.tsx` (comment list and composer; it follows `visualViewport` because iOS keeps the page full height under the keyboard, which otherwise hides the composer), `components/SelectionComment.tsx` (the Comment button, placed under the end of the selection, and the band under the header shown while picking an element), `components/Render.tsx` (all artifact bodies and card previews), `components/RelativeTime.tsx`, `frontmatter.ts`.
- The feed polls `/api/feed` every 5s with an `if-none-match`; a 304 costs one request and no re-render. When the log *does* change, pagination resets to page one, new artifacts belong at the top, and splicing them into a scrolled list reads as a jump.
- **Card previews are lazy and mount once.** `useSeen` (IntersectionObserver, 400px rootMargin) gates them, and the flag never flips back, so scrolling away doesn't tear down a rendered preview. Without this a long feed mounts one iframe per HTML card at once. Note when screenshotting: `Page.captureScreenshot` with `captureBeyondViewport` does not paint off-screen iframes, so a blank card in a full-page capture is usually the capture, not a bug, scroll it into the viewport and take a normal shot.
- **Pinning is in the detail page's actions menu**, because the phone header has no room for another button and a pin icon on a card would be the mis-tap the filter rules avoid. The feed shows a Pinned section above a Latest list; the headings only appear when there are pins.
- **An HTML artifact keeps its scroll position across revisions.** `HtmlBody` remembers what the injected script reports (`agentuse:scroll`) and puts it in the next revision's URL fragment (`#sy=&sx=`), which the script restores on load. It only covers the page's own scroll: an inner scrolling element, and tabs or filters inside the artifact, still reset. HTML and PDF iframes are keyed per revision, because changing a live iframe's `src` adds a browser history entry and Back would step through old revisions.
- Card layout differs by type: images and HTML get a thumbnail above the title; markdown gets a three-line text excerpt below it (a title under three lines of prose reads backwards).
- **Filters are one responsive layout, broken at 800px.** On a phone: two buttons (project, tag) that each open `FilterSheet`, a bottom-sheet radio list that applies on tap and closes. From 800px: `SideFilters` keeps projects (top 6) and tags (top 12) in view, each with "Show all", and the cards become an auto-fill grid (min 280px columns). Card metadata is one non-interactive mono line plus at most two tags: filtering only happens through the filter controls, because tappable chips inside a card were a mis-tap magnet on a phone. Don't bring back the horizontally scrolling chip row: with ~60 tags it was unusable. "N of M" uses `page.all` as M. `/` focuses search.
- **The feed header hides on scroll down and returns on scroll up, at phone widths only** (`useAutoHide`, CSS under `max-width: 799px`); an open filter sheet pins it.
- **The detail page uses an explicit Full screen toggle instead** (title-bar button; a floating exit button and Esc bring the header back). Hide-on-scroll was tried there and dropped: HTML artifacts scroll inside their iframe in every direction (wide tables, dashboards), so the `agentuse:scroll` signal kept hiding the header at the wrong moment. Full screen keeps `ArtifactBody` in the same child slot so the iframe never remounts and keeps its scroll position.
- **The detail header is one row** (back, title block, share, comments, full screen, more; on HTML the comments button starts element picking instead, and the pick bar links to the list). The two-line title block (title; `rev N · age`, plus project and tags from 800px) is a button that opens `DetailsSheet`, which holds what used to be two always-visible chip rows: revisions (Latest / Shared markers) and project, tags, type, size. An older revision gets an amber `rev N of M` and an "Older revision. It won't update." bar with Go to latest, since links follow the newest revision everywhere else. On a phone the share control shrinks to its icon and the actions menu becomes a bottom sheet.
- Markdown is fetched from the bundle route; leading YAML-style frontmatter is parsed client-side into a metadata panel, then the body renders with `react-markdown` + `remark-gfm` + `remark-breaks` + `rehype-highlight`. `remark-breaks` makes single newlines render as `<br>` (GitHub-comment style) because agent-emitted markdown often uses single newlines instead of blank-line paragraph breaks. Relative image `src`s are rewritten against the entry file's directory inside the bundle.
- Mobile is the primary target: single column, 44px minimum touch targets, 16px inputs (smaller makes iOS Safari zoom on focus), safe-area insets, and pinch-zoom left enabled in `index.html` (the old pan/zoom canvas is why it used to be disabled).

## Conventions specific to this repo

- TypeScript: `strict` + `noUncheckedIndexedAccess`. Indexed access returns `T | undefined`; respect this rather than `!`-asserting blindly.
- ESM throughout. Imports use `.js` extensions even for `.ts` source (NodeNext-style for `Bundler` resolution).
- Never call `process.exit` outside `cli.ts`'s `fail()` / commander callbacks. Library code throws `CliError`.
- Feed rewrites go `tmp + fsync + rename` through `writeFeedAtomic`. Bundle copies use the same pattern at directory level. The CLI never writes to the user's own project files, it only reads them at submit time.
- When adding a CLI flag, also add a JSON-output shape to the corresponding `emit()` call so `--json` consumers see it.
