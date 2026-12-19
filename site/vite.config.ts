import { readFileSync } from "node:fs";
import { defineConfig } from "vite";

// The version shown beside the download button is the app's own (../VERSION, which a release raises),
// so the site says a new version only once it has been deployed again after that release.
process.env.VITE_SNAG_VERSION = readFileSync(new URL("../VERSION", import.meta.url), "utf8").trim();

// Three pages: the home page, the privacy page (/privacy) and the one served for an address that
// isn't there (404.html, which Cloudflare returns with a 404 status).
export default defineConfig({
  build: { rollupOptions: { input: ["index.html", "privacy.html", "404.html"] } },
});
