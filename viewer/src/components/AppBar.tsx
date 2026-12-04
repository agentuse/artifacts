/**
 * The brand and the two sections, shared by the feed and the Inbox header so
 * moving between them reads as switching tabs rather than pages.
 */
export function Brand() {
  return (
    <span className="brand">
      <span className="brand-mark" aria-hidden="true">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
          <path d="M12 3l8.5 17h-4.2L12 11.3 7.7 20H3.5z" />
        </svg>
      </span>
      <span className="brand-name">Artifacts</span>
    </span>
  );
}

export function AppTabs(props: {
  active: "inbox" | "artifacts";
  /** Handbacks waiting on the user; undefined until loaded. */
  inboxCount?: number;
  onInbox: () => void;
  onArtifacts: () => void;
  inboxLabel?: string;
  artifactsLabel?: string;
}) {
  const toTop = () => window.scrollTo({ top: 0, behavior: "smooth" });
  return (
    <nav className="app-tabs" aria-label="Sections">
      <button
        type="button"
        className={props.active === "inbox" ? "on" : undefined}
        aria-current={props.active === "inbox" ? "page" : undefined}
        aria-label={props.inboxLabel}
        onClick={props.active === "inbox" ? toTop : props.onInbox}
      >
        Inbox
        {props.inboxCount ? <span className="app-tab-count"> · {props.inboxCount}</span> : null}
      </button>
      <button
        type="button"
        className={props.active === "artifacts" ? "on" : undefined}
        aria-current={props.active === "artifacts" ? "page" : undefined}
        aria-label={props.artifactsLabel}
        onClick={props.active === "artifacts" ? toTop : props.onArtifacts}
      >
        Artifacts
      </button>
    </nav>
  );
}
