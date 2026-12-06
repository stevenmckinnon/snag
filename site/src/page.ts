// The plain pages (privacy, not found): the same sheet and the same snail, without the round.
import "@fontsource-variable/bricolage-grotesque/standard.css";
import "@fontsource-variable/martian-mono/standard.css";
import "./style.css";
import { Snail, type Mood } from "./snail";

for (const el of document.querySelectorAll<HTMLElement>("[data-snail]")) {
  const snail = new Snail(el);
  const mood = el.dataset.snail as Mood | "";
  if (mood) snail.set(mood);
  el.addEventListener("click", () => snail.pass("hiding", 1400));
}
