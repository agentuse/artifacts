import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { fetchFeed, fetchHandbacks, feedQuery, latestTarget, targetPath, type EntryTarget, type FeedFilter } from "./api";
import { Feed, type FeedFilterState } from "./components/Feed";
import { Detail } from "./components/Detail";
import { Inbox, needsYou } from "./components/Inbox";
import { SharesSheet } from "./components/SharesSheet";
import type { FeedEntry, FeedPage, Handback } from "./types";

const POLL_MS = 5_000;

interface Route {
  detail?: EntryTarget;
  filter: FeedFilterState;
  /** The inbox page, or (with `detail`) a report opened from it, so Back returns there. */
  inbox?: boolean;
  /** `/inbox/:id`: the card an agent linked to, scrolled to and marked. */
  handbackId?: string;
  /** The project open in the Inbox's Project view, by name. */
  inboxProject?: string;
}

function parseRoute(href: string): Route {
  const url = new URL(href);
  const parts = url.pathname.split("/").filter(Boolean);
  let detail: EntryTarget | undefined;
  let linkedProject: string | undefined;
  try {
    if (parts[0] === "a" && parts[1]) detail = { kind: "entry", id: decodeURIComponent(parts[1]) };
    if (parts[0] === "p" && parts[1] && parts[2]) {
      detail = { kind: "latest", projectId: decodeURIComponent(parts[1]), slug: decodeURIComponent(parts[2]) };
    }
    // `/p/:projectId` alone is the project's feed: agents link to it for "everything I made here".
    if (parts[0] === "p" && parts[1] && !parts[2]) linkedProject = decodeURIComponent(parts[1]);
  } catch { /* A malformed link falls back to the feed. */ }
  return {
    detail,
    inbox: (!detail && parts[0] === "inbox") || (!!detail && url.searchParams.get("from") === "inbox"),
    // A report opened from a handback keeps its id, so Back reopens that handback.
    handbackId: !detail && parts[0] === "inbox" && parts[1]
      ? safeDecode(parts[1])
      : detail && url.searchParams.get("from") === "inbox" ? url.searchParams.get("hb") ?? undefined : undefined,
    inboxProject: url.searchParams.get("group") ?? undefined,
    filter: {
      projectId: linkedProject ?? url.searchParams.get("project") ?? undefined,
      tag: url.searchParams.get("tag") ?? undefined,
      q: url.searchParams.get("q") ?? undefined,
    },
  };
}

function safeDecode(value: string): string | undefined {
  try {
    return decodeURIComponent(value);
  } catch {
    return undefined;
  }
}

function routePath(route: Route): string {
  if (route.inbox && !route.detail) {
    const group = route.inboxProject ? `?${new URLSearchParams({ group: route.inboxProject })}` : "";
    return (route.handbackId ? `/inbox/${encodeURIComponent(route.handbackId)}` : "/inbox") + group;
  }
  const base = route.detail ? targetPath(route.detail) : "/";
  const params = new URLSearchParams();
  if (route.inbox) params.set("from", "inbox");
  if (route.inbox && route.handbackId) params.set("hb", route.handbackId);
  if (route.inbox && route.inboxProject) params.set("group", route.inboxProject);
  if (route.filter.projectId) params.set("project", route.filter.projectId);
  if (route.filter.tag) params.set("tag", route.filter.tag);
  if (route.filter.q) params.set("q", route.filter.q);
  const query = params.toString();
  return base + (query ? `?${query}` : "");
}

export function App() {
  const [route, setRoute] = useState<Route>(() => parseRoute(window.location.href));
  const [pages, setPages] = useState<FeedPage[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [sharesOpen, setSharesOpen] = useState(false);
  const [sharingEnabled, setSharingEnabled] = useState(false);
  useEffect(() => {
    fetch("/api/sharing", { cache: "no-store" }).then(r => r.json()).then(value => setSharingEnabled(value.enabled === true)).catch(() => {});
  }, []);
  const [handbacks, setHandbacks] = useState<Handback[] | null>(null);
  const [macApp, setMacApp] = useState(false);
  const [handbackError, setHandbackError] = useState<string | null>(null);
  const handbackEtagRef = useRef<string | null>(null);
  const refreshHandbacksRef = useRef<() => void>(() => {});
  const etagRef = useRef<string | null>(null);
  const refreshFeedRef = useRef<() => void>(() => {});

  const navigate = useCallback((next: Route, replace = false) => {
    setRoute(next);
    const path = routePath(next);
    if (path === window.location.pathname + window.location.search) return;
    if (replace) window.history.replaceState({}, "", path);
    else window.history.pushState({}, "", path);
  }, []);

  useEffect(() => {
    if (/^\/p\/[^/]+\/?$/.test(window.location.pathname)) window.history.replaceState({}, "", routePath(route));
    // Only the first route: a project link becomes the feed filter it stands for.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    const onPop = () => setRoute(parseRoute(window.location.href));
    window.addEventListener("popstate", onPop);
    return () => window.removeEventListener("popstate", onPop);
  }, []);


  // Handbacks are polled everywhere: the feed's Inbox button shows how many need you.
  useEffect(() => {
    let alive = true;
    const tick = async () => {
      try {
        const result = await fetchHandbacks(handbackEtagRef.current);
        if (!alive) return;
        handbackEtagRef.current = result.etag;
        if (result.handbacks) {
          setHandbacks(result.handbacks);
          setMacApp(result.macApp ?? false);
        }
        setHandbackError(null);
      } catch (e) {
        if (alive) setHandbackError((e as Error).message);
      }
    };
    refreshHandbacksRef.current = () => void tick();
    void tick();
    const id = window.setInterval(tick, POLL_MS);
    return () => {
      alive = false;
      window.clearInterval(id);
    };
  }, []);

  const filterKey = feedQuery(route.filter as FeedFilter);

  // Poll the first page for the active filter. A 304 means nothing changed, so
  // the common case costs one conditional request and no re-render. When the
  // log does change, pagination resets to page one — new artifacts belong at
  // the top, and silently splicing them into a scrolled list reads as a jump.
  useEffect(() => {
    let alive = true;
    etagRef.current = null;
    setLoading(true);

    const tick = async () => {
      try {
        const result = await fetchFeed(route.filter as FeedFilter, etagRef.current);
        if (!alive) return;
        etagRef.current = result.etag;
        if (!result.notModified && result.page) setPages([result.page]);
        setError(null);
      } catch (e) {
        if (alive) setError((e as Error).message);
      } finally {
        if (alive) setLoading(false);
      }
    };

    refreshFeedRef.current = () => void tick();
    void tick();
    const id = window.setInterval(tick, POLL_MS);
    return () => {
      alive = false;
      window.clearInterval(id);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [filterKey]);

  const onLoadMore = useCallback(async () => {
    const last = pages[pages.length - 1];
    if (!last || last.nextCursor == null || loadingMore) return;
    setLoadingMore(true);
    try {
      const result = await fetchFeed({ ...(route.filter as FeedFilter), cursor: last.nextCursor });
      if (result.page) setPages((prev) => [...prev, result.page!]);
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setLoadingMore(false);
    }
  }, [pages, loadingMore, route.filter]);

  const entries = useMemo<FeedEntry[]>(() => {
    const seen = new Set<string>();
    const out: FeedEntry[] = [];
    for (const page of pages) {
      for (const entry of page.entries) {
        if (seen.has(entry.id)) continue;
        seen.add(entry.id);
        out.push(entry);
      }
    }
    return out;
  }, [pages]);

  // Facets and total come from page one; nextCursor from the last page loaded.
  const page = useMemo<FeedPage | null>(() => {
    const first = pages[0];
    if (!first) return null;
    return { ...first, nextCursor: pages[pages.length - 1]!.nextCursor };
  }, [pages]);

  if (route.detail) {
    return (
      <div className="app">
        <Detail
          target={route.detail}
          onBack={() => navigate(route.inbox ? { filter: route.filter, inbox: true, handbackId: route.handbackId, inboxProject: route.inboxProject } : { filter: route.filter })}
          onOpenTarget={(detail) => navigate({ detail, filter: route.filter }, true)}
          onFilter={(filter) => navigate({ filter })}
          onPinnedChange={() => refreshFeedRef.current()}
          onDeleted={() => {
            refreshFeedRef.current();
            navigate({ filter: route.filter }, true);
          }}
        />
      </div>
    );
  }

  if (route.inbox) {
    return (
      <div className="app">
        <Inbox
          handbacks={handbacks}
          macApp={macApp}
          focusId={route.handbackId}
          error={handbackError}
          onBack={() => navigate({ filter: route.filter })}
          onSelect={(id, replace) => navigate({ filter: route.filter, inbox: true, handbackId: id, inboxProject: route.inboxProject }, replace)}
          project={route.inboxProject}
          onOpenProject={(name) => navigate({ filter: route.filter, inbox: true, handbackId: route.handbackId, inboxProject: name })}
          onOpenReport={(h) => h.visual && navigate({
            detail: { kind: "latest", projectId: h.visual.projectId ?? h.projectId, slug: h.visual.slug },
            filter: route.filter,
            inbox: true,
            handbackId: h.id,
            inboxProject: route.inboxProject,
          })}
          onReplied={() => refreshHandbacksRef.current()}
        />
      </div>
    );
  }

  return (
    <div className="app">
      <Feed
        page={page}
        entries={entries}
        filter={route.filter}
        loading={loading}
        loadingMore={loadingMore}
        error={error}
        onFilterChange={(filter) => navigate({ filter })}
        onOpen={(entry) => navigate({ detail: latestTarget(entry), filter: route.filter })}
        onLoadMore={onLoadMore}
        onOpenShares={sharingEnabled ? () => setSharesOpen(true) : undefined}
        inboxCount={handbacks ? handbacks.filter(needsYou).length : undefined}
        onOpenInbox={() => navigate({ filter: route.filter, inbox: true })}
      />
      {sharesOpen && <SharesSheet onClose={() => setSharesOpen(false)} />}
    </div>
  );
}

