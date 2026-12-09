import { useEffect, useState } from "react";
import { fetchEntry } from "../api";
import type { FeedEntry } from "../types";
import { CanvasBody } from "./Canvas";

/** /c/:entryId — one canvas filling the window, for Open standalone and the iPhone app. */
export function CanvasPage(props: { entryId: string }) {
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
      <CanvasBody entry={entry} restoreKey={`agentuse:canvas-view:${encodeURIComponent(entry.projectId)}:${encodeURIComponent(entry.slug)}`} />
    </div>
  );
}
