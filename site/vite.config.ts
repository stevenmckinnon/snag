import { defineConfig } from "vite";

// Three pages: the home page, the privacy page (/privacy) and the one served for an address that
// isn't there (404.html, which Cloudflare returns with a 404 status).
export default defineConfig({
  build: { rollupOptions: { input: ["index.html", "privacy.html", "404.html"] } },
});
