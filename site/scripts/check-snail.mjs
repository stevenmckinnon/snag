// Checks the site's snail frames against the app's.
//   SNAIL_DUMP=/tmp/snail.json swift test --filter SnailSpriteTests   (from the repository root)
//   node --experimental-strip-types site/scripts/check-snail.mjs /tmp/snail.json
import { readFileSync } from "node:fs";

globalThis.window ??= { matchMedia: () => ({ matches: false, addEventListener() {} }) };
const { frame } = await import("../src/snail.ts");
const app = JSON.parse(readFileSync(process.argv[2], "utf8"));
let wrong = 0;
for (const [mood, frames] of Object.entries(app)) {
  frames.forEach((art, tick) => {
    if (art.join("\n") !== frame(mood, tick).join("\n")) {
      if (wrong++ < 5) console.error(`${mood} at tick ${tick} differs`);
    }
  });
}
console.log(wrong ? `${wrong} frames differ` : "The site's snail matches the app's.");
process.exit(wrong ? 1 : 0);
