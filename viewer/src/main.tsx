import React from "react";
import ReactDOM from "react-dom/client";
import { App } from "./App";
import { CanvasPage } from "./components/CanvasPage";
import "./hljs-theme.css";
import "./styles.css";

const canvasRoute = /^\/c\/([^/]+)\/?$/.exec(window.location.pathname);

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    {canvasRoute ? <CanvasPage entryId={decodeURIComponent(canvasRoute[1]!)} /> : <App />}
  </React.StrictMode>,
);
