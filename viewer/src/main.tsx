import React from "react";
import ReactDOM from "react-dom/client";
import { App } from "./App";
import { CanvasPage } from "./components/CanvasPage";
import "@fontsource/geist-sans/400.css";
import "@fontsource/geist-sans/500.css";
import "@fontsource/geist-sans/600.css";
import "@fontsource/geist-sans/700.css";
import "@fontsource/geist-sans/800.css";
import "@fontsource/geist-mono/400.css";
import "@fontsource/geist-mono/500.css";
import "./hljs-theme.css";
import "./styles.css";

const canvasRoute = /^\/c\/([^/]+)\/?$/.exec(window.location.pathname);

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    {canvasRoute ? <CanvasPage entryId={decodeURIComponent(canvasRoute[1]!)} /> : <App />}
  </React.StrictMode>,
);
