import { useEffect, useState } from "react";
import { fetchEntry } from "../api";
import type { FeedEntry } from "../types";
import { CanvasBody, CanvasPreview, SNAPSHOT_LIVE_FRAMES } from "./Canvas";

/** The app waits for this attribute before it takes a card's picture. */
function markPreviewReady() {
  document.documentElement.setAttribute("data-preview-ready", "");
}

/**
 * /c/:entryId — one canvas filling the window, for Open standalone and the iPhone app.
 * With ?preview it is the feed card's thumbnail instead, which the app takes a picture of.
 */
export function CanvasPage(props: { entryId: string; preview: boolean }) {
  const [entry, setEntry] = useState<FeedEntry | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    fetchEntry({ kind: "entry", id: props.entryId })
      .then((result) => {
        if (!result.detail) throw new Error("not found");
        if (result.detail.entry.type !== "canvas") throw new Error("this artifact is not a canvas");
        setEntry(result.detail.entry);
        document.title = result.detail.entry.title;
      })
      .catch((e) => setError(String(e instanceof Error ? e.message : e)));
  }, [props.entryId]);
  if (error) return <div className="body-message">could not load: {error}</div>;
  if (!entry) return <div className="body-message">loading…</div>;
  return (
    <div className="canvas-page">
      {props.preview ? (
        <CanvasPreview entry={entry} maxLiveFrames={SNAPSHOT_LIVE_FRAMES} onReady={markPreviewReady} />
      ) : (
        <CanvasBody entry={entry} restoreKey={`agentuse:canvas-view:${encodeURIComponent(entry.projectId)}:${encodeURIComponent(entry.slug)}`} />
      )}
    </div>
  );
}
