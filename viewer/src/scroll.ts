export interface ScrollPosition {
  x: number;
  y: number;
}

/** The message comes from artifact code, so nothing about its shape is trusted. */
export function parseScrollMessage(data: unknown): ScrollPosition | null {
  if (!data || typeof data !== "object") return null;
  const { type, x, y } = data as { type?: unknown; x?: unknown; y?: unknown };
  if (type !== "agentuse:scroll" || typeof x !== "number" || typeof y !== "number") return null;
  if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
  return { x: Math.max(0, Math.round(x)), y: Math.max(0, Math.round(y)) };
}

/** The artifact's injected script reads this fragment on load and scrolls there. */
export function withScrollPosition(url: string, position: ScrollPosition): string {
  if (position.x <= 0 && position.y <= 0) return url;
  return `${url}#sy=${position.y}&sx=${position.x}`;
}
