<h1 align="center">@agentuse/artifacts</h1>

<p align="center">
  <strong>One place to read what your AI agents made, and to answer what they ask.</strong><br/>
  Agents submit reports, dashboards, designs and screenshots. You open them on your laptop or your phone.
</p>

<p align="center">
  <a href="https://www.npmjs.com/package/@agentuse/artifacts"><img src="https://img.shields.io/npm/v/@agentuse/artifacts.svg?color=cb3837&label=npm" alt="npm version"></a>
  <a href="https://nodejs.org"><img src="https://img.shields.io/node/v/@agentuse/artifacts.svg?color=43853d" alt="node"></a>
  <a href="LICENSE"><img src="https://img.shields.io/npm/l/@agentuse/artifacts.svg?color=blue" alt="license"></a>
</p>

<p align="center">
  <img src="docs/images/feed.png" alt="The artifact feed: cards for a dashboard, a design canvas, reports and a data file, with projects and tags in a sidebar" width="900">
</p>

AI agents produce useful files, but those files end up buried in a transcript or scattered across a project. `@agentuse/artifacts` gives agents one command to publish a deliverable and gives you one local page to read it on.

- **A feed of everything they made**, newest first, filtered by project and tag, with search and pins.
- **An Inbox for their questions.** An agent says what it did and what it needs, and you answer with a tap.
- **Canvases** that put several live screens side by side on one board.
- **Comments** on an artifact, a passage or an element, which the agent reads and resolves.
- **Snapshots and revisions.** Each submit is a copy, so it still opens after the source file is edited or deleted, and its link always shows the newest version.
- **Local first.** Files stay on your computer unless you press Share.

## Install

Install the Skill for your coding agent:

```bash
npx skills add agentuse/artifacts      # this project
npx skills add agentuse/artifacts -g   # every project
```

Optionally install the CLI globally so the viewer starts instantly:

```bash
npm install -g @agentuse/artifacts
```

Requires Node.js 20.9+. Upgrading from 0.3.x? Read [the migration guide](docs/migrating-from-0.3.md).

## Use

Ask your agent to save something as an artifact:

```text
save this report as an artifact
render this plan as a viewable HTML artifact
/agentuse-artifacts drop this to artifacts
```

The agent writes the file, then submits it and gives you the link:

```bash
npx @agentuse/artifacts submit tmp/customer-report --tag client-acme
```

Open the feed:

```bash
npx @agentuse/artifacts open
```

### What you can submit

- **A single file of any kind**, up to 2GB. Markdown, AgentUse `.agentuse`, HTML, PNG/JPG/WebP and PDF are rendered; video and audio play inline; text and code show as they are; anything else gets a download card.
- **A directory**, sent as one bundle of up to 2GB and 200 files: `index.html` or a Markdown page plus its CSS, images, fonts, audio, video and `.vtt` captions, so relative paths keep working.

Submitting the same file again adds a revision. When a project already has artifacts and the new one matches none of them, `submit` stops, lists the likely matches and asks for `--update <link>` or `--new`, so a rebuilt report doesn't become a second card.

### Answer your agents in the Inbox

An agent that finishes, or needs a decision, posts a **handback**: a short card with what it did and what it needs. You answer at `/inbox`, and the agent reads the answer.

<p align="center">
  <img src="docs/images/inbox.png" alt="The Inbox: a list of handbacks, and one open with two checkout designs to choose between" width="900">
</p>

```bash
echo '{"status":"decide","title":"Drop the old key?","summary":"Migration done, tests pass.",
  "asks":[{"kind":"choice","question":"Drop it now?","options":[
    {"label":"Drop it","recommended":true},{"label":"Keep one release"}]}]}' \
  | npx @agentuse/artifacts handback --media shot.png

npx @agentuse/artifacts replies
```

`status` is `decide`, `test`, `access`, `failed`, `fyi` or `done`. `--media` attaches up to 8 screenshots or recordings, and `--attach` adds a full report. The same two commands are MCP tools (`handback`, `handback_replies`) for agents that prefer them:

```bash
claude mcp add artifacts -- npx -y @agentuse/artifacts mcp
```

An agent running in a Herdr pane or a Rex terminal gets a short message when you answer. Elsewhere it sees the answer the next time it runs `replies`.

### Put several screens on one canvas

Submit a directory with a `canvas.json` that lists HTML pages and images, and the viewer shows them on a pan-and-zoom board. Frames are live pages: click into one, open it full screen, or follow a link from one frame to the next.

<p align="center">
  <img src="docs/images/canvas.png" alt="A canvas with three live checkout screens side by side and two sticky notes" width="900">
</p>

```json
{
  "title": "Checkout redesign",
  "pages": [
    { "name": "Mobile flow", "frames": [
      { "file": "cart.html", "title": "Cart", "width": 390, "height": 844 },
      { "file": "pay.html", "title": "Pay", "width": 390, "height": 844 }
    ] }
  ]
}
```

The [Skill](skills/agentuse-artifacts/SKILL.md) documents the whole format.

### Comment on an artifact

Press the comment button on an artifact, select a passage, or choose an element on an HTML page. Comments stay with the artifact across revisions. The agent sees open ones each time it submits, or with `artifacts comments`, and closes them with `artifacts resolve <id>`.

### Read it on your phone

<p align="center">
  <img src="docs/images/phone-feed.png" alt="The artifact feed on a phone" width="270">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/images/phone-inbox.png" alt="A handback open on a phone" width="270">
</p>

The viewer runs in any browser and needs no app. It listens only on `127.0.0.1`, so reach it from another device through a private tunnel such as [Tailscale Serve](https://tailscale.com/kb/1312/serve) or SSH port forwarding. Set `ARTIFACTS_VIEWER_URL` to that address to make printed links open there too.

`ios/` holds the source of an optional iPhone, iPad and Mac app, which adds push notifications and drawing on artifacts. There is no prebuilt download; you build and sign it yourself with Xcode.

## Use with different agents

| Agent type | Recommended setup |
| --- | --- |
| Claude Code, Cursor, Codex, Windsurf, Cline, and other interactive coding agents | Install the Skill with `npx skills add agentuse/artifacts`, then ask the agent to save reports or dashboards as artifacts. |
| AgentUse and other async/scheduled agents | Install the same Skill globally with `npx skills add agentuse/artifacts -g`, then let the agent submit its output when a run finishes. |
| Custom runners, CI jobs, and shell scripts | Call `npx @agentuse/artifacts submit <path> --tag <tag>` at the end of the job. No setup step is needed. A script that publishes a new artifact each run passes `--new`, since nobody is there to answer "update or new?". |
| Remote VMs or chat-based agents | Run the viewer on the machine where artifacts are written. It binds to `127.0.0.1:7878`; use SSH port forwarding, Tailscale Serve, or another private tunnel to view it from your laptop. |

If the `skills` CLI does not know your agent yet, copy `skills/agentuse-artifacts/SKILL.md` into that agent's skill or instruction directory. The underlying contract is just files on disk plus the local viewer.

## Share an artifact

Sharing is optional and off until you connect an Artifacts Cloud service. The cloud backend is kept in a separate private repository. Set these on the local server, then restart it:

```bash
export ARTIFACTS_CLOUD_URL=https://api.example.com
export ARTIFACTS_CLOUD_API_KEY='<your-upload-key>'
npx @agentuse/artifacts serve
```

Open an artifact and press **Share**. The server uploads that revision with its bundled files, and the viewer copies a link to your clipboard.

- **Anyone with the link can view it** without signing in.
- **A shared artifact updates itself.** While the viewer runs, each new revision is published to the same link. To keep a shared snapshot as it is, submit later versions with `--new` and a different `--slug`.
- **A link is never created automatically.** The button shows **Share**, **Shared** once published, or **Update** when a newer revision hasn't been published yet.
- **The upload key stays on the local server.** The viewer never receives it.
- **Limits:** 25 MiB and 200 files, with HTML and Markdown files up to 2 MiB. Shared pages are static: scripts and external CDN resources are blocked, so a JavaScript dashboard may look different from the local viewer. Canvases can't be shared yet.

To include supporting files such as CSV, Office documents, ZIP or PDF, submit a directory and link to them relatively (`./supplements/data.csv`). Files outside that directory are not uploaded.

The cloud icon in the feed header opens **Shared artifacts**, which lists each link with its published revision and lets you open, copy or remove it. Removing a share disables its link immediately and leaves the local artifact alone. Uploads include the project ID, artifact slug and revision number. The cloud keeps only the latest published revision; replaced ones are cleaned up after a one-hour grace period.

## CLI

Every command supports `--json`.

| Command | Description |
| --- | --- |
| `artifacts submit <path> [--title T] [--tag T...] [--slug S] [--update LINK] [--new] [--open]` | Copy a file or directory into the store and add it to the feed. Prints the URL. `--update` revises the artifact at that link or id. A new name in a project that already has artifacts stops with the likely matches (exit 3) until you pass `--update` or `--new`. |
| `artifacts feed [--search WORDS] [--project ID] [--tag T] [--limit N] [--all-revisions]` | List submitted artifacts, newest first. |
| `artifacts comments [slug] [--project ID] [--all]` | List open comments the user left in the viewer. `--all` includes resolved ones. |
| `artifacts resolve <id...>` | Mark comments as dealt with. |
| `artifacts handback [file] [--media FILE...] [--attach PATH] [--html FILE]` | Post a handback to the Inbox from JSON (a file or stdin). |
| `artifacts replies [id]` | Read the user's answers to your handbacks and mark them read. |
| `artifacts mcp` | Run the handback tools as a stdio MCP server. |
| `artifacts import [dir]` | Submit everything already in the project-local `<dir>/.agentuse/artifacts/`. |
| `artifacts delete <slug> [--project <id>]` | Delete one artifact: every revision, its comments and pin, and any cloud share. |
| `artifacts prune [--keep N]` | Delete superseded revisions from the store (default: keep 3). |
| `artifacts purge [--larger-than SIZE] [--older-than AGE] [--dry-run]` | Free disk: delete stored revisions and handback media by size and age, largest first. The feed and Inbox show them as deleted. Skips pinned artifacts and handbacks waiting for an answer. |
| `artifacts open [--port N] [--detach] [--no-browser]` | Start or reuse the viewer and open this project's feed. |
| `artifacts url [--all]` | Print the feed URL, filtered to the current project unless `--all`. |
| `artifacts serve [--port N] [--detach] [--stop] [--fail-if-running]` | Manage only the local viewer server. |
| `artifacts where` | Print the global storage path. |
| `artifacts project list` | List projects that have submitted artifacts, with counts. |
| `artifacts project forget <projectId>` | Revoke the project's cloud shares and delete every artifact from it, feed lines and stored bundles. |

## Storage

```text
~/.agentuse/artifacts/
  feed.jsonl                              append-only submission log
  handbacks.jsonl                         append-only handback and reply log
  store/<projectId>/<slug>/<rev>/         copied bundles
  handback-media/                         screenshots and recordings on handbacks
  preview-cache/                          thumbnails
```

Set `AGENTUSE_ARTIFACTS_HOME` to use a different storage root.

Every submit that changes something writes a new revision, so the store grows. `artifacts prune` keeps the newest 3 revisions per artifact, and `artifacts purge` frees space by size and age. To remove one artifact entirely, use `artifacts delete <slug>` or **Delete artifact** in the viewer's actions menu; that also revokes its cloud share.

## Security

Stored HTML artifacts are treated as untrusted:

- HTML is parsed and sanitized at render time, so sanitizer fixes apply to artifacts already in the store.
- Rendered HTML gets a strict CSP with `connect-src 'none'`.
- HTML runs inside an iframe sandbox without `allow-same-origin`.
- Bundle paths are resolved inside the bundle root; `..` and encoded variants are rejected.

Do not relax these defaults casually. Artifacts are often generated from untrusted web pages, PRs, scraped docs, and model output.

The server binds to `127.0.0.1`. To read the feed from a phone, put a private tunnel in front of it (Tailscale Serve, SSH forwarding) rather than changing the bind address.

## Development

```bash
npm install
npm install --prefix viewer
npm run build
npm test
npm run typecheck
```

For local development, run these in two terminals:

```bash
npm run dev:server
npm run dev:viewer
```

The screenshots above show a fictional shop. `node docs/demo/seed.mjs <new-folder>` builds the same demo store after `npm run build`.

## License

[MIT](LICENSE) (c) 2026 Leon Ho.
