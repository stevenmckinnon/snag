// Draws public/og.png (1200 x 630) and public/apple-touch-icon.png (180 x 180) from scripts/og.html.
//   PLAYWRIGHT=/path/to/playwright-core/index.mjs node --experimental-strip-types scripts/make-cards.mjs
import { fileURLToPath } from "node:url";

globalThis.window ??= { matchMedia: () => ({ matches: false, addEventListener() {} }) };
const { frame } = await import("../src/snail.ts");
const { chromium } = await import(process.env.PLAYWRIGHT ?? "playwright-core");
const here = (path) => fileURLToPath(new URL(path, import.meta.url));

const palette = { S: "#cc803d", s: "#8c4f24", B: "#f2d199", b: "#cca873", W: "#ffffff", w: "#ccd6e6", K: "#1a1a24", C: "#f7f2e6", c: "#999ead", R: "#db332e" };
let rects = "";
frame("idle", 0).forEach((line, y) => [...line].forEach((c, x) => { if (palette[c]) rects += `<rect x="${x}" y="${y}" width="1.02" height="1.02" fill="${palette[c]}"/>`; }));
const svg = `<svg viewBox="0 0 22 14" shape-rendering="crispEdges">${rects}</svg>`;

const browser = await chromium.launch({ channel: "chrome" });
for (const [file, width, height, icon] of [["og.png", 1200, 630, false], ["apple-touch-icon.png", 180, 180, true]]) {
  const page = await browser.newPage({ viewport: { width, height } });
  await page.goto(`file://${here("./og.html")}`);
  await page.evaluate(([svg, icon]) => { document.getElementById("snail").innerHTML = svg; document.body.classList.toggle("icon", icon); }, [svg, icon]);
  await page.evaluate(() => document.fonts.ready);
  await page.screenshot({ path: here(`../public/${file}`) });
  await page.close();
}
await browser.close();
console.log("Drew public/og.png and public/apple-touch-icon.png");
