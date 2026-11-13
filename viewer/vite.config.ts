import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  build: {
    target: "es2022",
    sourcemap: false,
  },
  server: {
    // The card styles live in the CLI's src/, shared with the server.
    fs: { allow: [".."] },
    proxy: {
      "/api": "http://127.0.0.1:7878",
    },
  },
});
