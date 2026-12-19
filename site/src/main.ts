import "@fontsource-variable/bricolage-grotesque/standard.css";
import "@fontsource-variable/martian-mono/standard.css";
import "./style.css";
import { Snail } from "./snail";

// Every snail on the page blinks and looks about. Poke one and he ducks under his hat.
const snails = new Map<HTMLElement, Snail>();
for (const el of document.querySelectorAll<HTMLElement>("[data-snail]")) {
  const snail = new Snail(el);
  snails.set(el, snail);
  el.addEventListener("click", () => snail.pass("hiding", 1400));
}

// ---------- The round: the hero is inspected, stickered, fixed and signed off.

type Snag = {
  n: number;
  severity: "major" | "minor";
  title: string;
  detail: string;
  /** What the agent reports when it fixes it. */
  fix: string;
};

const SNAGS: Snag[] = [
  { n: 1, severity: "major", title: "Paragraph off the heading's margin",
    detail: "The heading starts at the page margin. The paragraph under it starts further in.",
    fix: "Lined the paragraph up with the heading" },
  { n: 2, severity: "major", title: "Download label off-centre",
    detail: "Far more room before the label than after it. It sits against the button's right edge.",
    fix: "Evened the padding either side of the label" },
  { n: 3, severity: "minor", title: "One chip has square corners",
    detail: "The middle chip is square. The chips either side of it are rounded.",
    fix: "Rounded the chip like its neighbours" },
  { n: 4, severity: "minor", title: "Leftover label in the corner",
    detail: "\"hero-v2-final\" is showing at the top right. It looks like a debug label.",
    fix: "Removed a leftover debug label" },
];
const QUERIED = 3;
const QUERY_REASON = "tokens.css sets this chip square on purpose";

const hero = document.querySelector<HTMLElement>("#round")!;
const frame = hero.querySelector<HTMLElement>("[data-frame]")!;
const marks = hero.querySelector<HTMLElement>("[data-marks]")!;
const list = hero.querySelector<HTMLElement>("[data-list]")!;
const footer = hero.querySelector<HTMLElement>("[data-footer]")!;
const says = hero.querySelector<HTMLElement>("[data-says]")!;
const stamp = hero.querySelector<HTMLElement>("[data-stamp]")!;
const agentline = hero.querySelector<HTMLElement>("[data-agentline]")!;
const scan = hero.querySelector<HTMLElement>(".scan")!;
const walker = hero.querySelector<HTMLElement>(".walker")!;
/** The inspector on the hero's top edge: he acts out each stage of the round. */
const inspector = snails.get(walker.querySelector<HTMLElement>("[data-snail]")!)!;

const still = window.matchMedia("(prefers-reduced-motion: reduce)");
// He arrives without a word: the bubble stays shut until he has stopped walking.
if (!still.matches) walker.classList.add("arriving");
/** Each run has a number; a step from an earlier run stops when it sees a newer one. */
let run = 0;

class Stopped extends Error {}
const pause = (ms: number, mine: number) =>
  new Promise<void>((resolve, reject) => {
    if (still.matches) ms = 0;
    setTimeout(() => (mine === run ? resolve() : reject(new Stopped())), ms);
  });

const say = (text: string) => { says.textContent = text; };
const target = (n: number) => frame.querySelector<HTMLElement>(`[data-fault="${n}"]`)!;
const row = (n: number) => list.querySelector<HTMLElement>(`[data-row="${n}"]`)!;
const mark = (n: number) => marks.querySelector<HTMLElement>(`[data-mark="${n}"]`);

/** Puts every sticker's region over the element it is about. */
function place() {
  const base = frame.getBoundingClientRect();
  for (const el of marks.querySelectorAll<HTMLElement>("[data-mark]")) {
    const box = target(Number(el.dataset.mark)).getBoundingClientRect();
    const pad = 7;
    el.style.left = `${box.left - base.left - pad}px`;
    el.style.top = `${box.top - base.top - pad}px`;
    el.style.width = `${box.width + pad * 2}px`;
    el.style.height = `${box.height + pad * 2}px`;
  }
}
new ResizeObserver(place).observe(frame);
/** Faults move as they're fixed, so the regions follow for the length of the transition. */
function follow(ms = 700) {
  const until = performance.now() + ms;
  const tick = () => { place(); if (performance.now() < until) requestAnimationFrame(tick); };
  tick();
}

function light(n: number, on: boolean) { mark(n)?.classList.toggle("lit", on); }

function sticker(snag: Snag) {
  const el = document.createElement("div");
  el.className = "mark";
  el.dataset.mark = String(snag.n);
  el.innerHTML = `<span class="dot ${snag.severity}">${snag.n}</span>`;
  el.querySelector(".dot")!.addEventListener("pointerenter", () => light(snag.n, true));
  el.querySelector(".dot")!.addEventListener("pointerleave", () => light(snag.n, false));
  marks.append(el);

  const li = document.createElement("li");
  li.dataset.row = String(snag.n);
  li.innerHTML = `<span class="dot ${snag.severity}">${snag.n}</span><h3></h3><p></p>`;
  li.querySelector("h3")!.textContent = snag.title;
  li.querySelector("p")!.textContent = snag.detail;
  li.addEventListener("pointerenter", () => light(snag.n, true));
  li.addEventListener("pointerleave", () => light(snag.n, false));
  list.append(li);
  place();
}

function state(n: number, text: string, kind = "") {
  const li = row(n);
  li.querySelector(".state")?.remove();
  li.querySelector(".ruling")?.remove();
  li.classList.remove("done", "struck");
  if (kind) li.classList.add(kind);
  const line = document.createElement("span");
  line.className = "state";
  line.textContent = text;
  li.append(line);
}

function button(label: string, act: () => void, prominent = false) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = prominent ? "pbtn go" : "pbtn";
  b.textContent = label;
  b.addEventListener("click", act);
  return b;
}

function offer(note: string, ...buttons: HTMLButtonElement[]) {
  footer.replaceChildren(...buttons);
  if (note) {
    const small = document.createElement("small");
    small.textContent = note;
    footer.append(small);
  }
}

function agent(tool: string, rest: string) {
  agentline.classList.add("on");
  agentline.innerHTML = "";
  const b = document.createElement("b");
  b.textContent = tool;
  agentline.append(b, `  ${rest}`);
}

async function sweep(mine: number) {
  if (still.matches) return;
  const distance = frame.clientHeight;
  await scan.animate(
    [{ opacity: 1, translate: "0 -72px" }, { opacity: 1, translate: `0 ${distance - 72}px` }, { opacity: 0, translate: `0 ${distance - 72}px` }],
    { duration: 1300, easing: "cubic-bezier(0.4, 0, 0.6, 1)" },
  ).finished;
  if (mine !== run) throw new Stopped();
}

function fixOnPage(n: number) {
  frame.classList.remove(`f${n}`);
  follow();
}

function reset() {
  walker.classList.remove("arriving");
  inspector.set("idle");
  frame.classList.add("f1", "f2", "f3", "f4");
  marks.replaceChildren();
  list.replaceChildren();
  footer.replaceChildren();
  stamp.classList.remove("on");
  agentline.classList.remove("on");
  hero.dataset.state = "inspecting";
}

async function inspect() {
  const mine = ++run;
  reset();
  try {
    if (!still.matches) {
      // He walks in along the top edge, a pixel at a time.
      walker.classList.add("arriving");
      inspector.set("walking");
      const to = window.innerWidth < 700 ? 8 : 40;
      walker.style.setProperty("--walk", `${to}px`);
      await walker.animate([{ translate: "-180px 0" }, { translate: `${to}px 0` }], { duration: 1100, easing: "steps(22, end)" }).finished;
      inspector.set("looking");
      say("Having a look. Don't rush me.");
      walker.classList.remove("arriving");
      await sweep(mine);
    }
    for (const snag of SNAGS) {
      sticker(snag);
      await pause(280, mine);
    }
    say(`${SNAGS.length} snags on this screen. Stickers are on.`);
    hero.dataset.state = "found";
    inspector.set("idle");
    inspector.pass("found", 2200);
    offer("It takes the list and the screenshot straight from Snag.", button("Hand to your agent", handOver, true));
  } catch (error) {
    if (!(error instanceof Stopped)) throw error;
  }
}

async function handOver() {
  const mine = run;
  footer.replaceChildren();
  hero.dataset.state = "fixing";
  try {
    agent("snag get_snags", `thesnag.app   ${SNAGS.length} open`);
    await pause(900, mine);
    for (const snag of SNAGS) {
      if (snag.n === QUERIED) continue;
      agent("edit", "site/src/style.css");
      await pause(650, mine);
      fixOnPage(snag.n);
      agent("snag mark_fixed", `#${snag.n}  ${snag.fix}`);
      state(snag.n, "Agent says fixed");
      await pause(900, mine);
    }
    agent("snag query_snag", `#${QUERIED}  ${QUERY_REASON}`);
    state(QUERIED, `Agent queries this: ${QUERY_REASON}.`);
    const ruling = document.createElement("span");
    ruling.className = "ruling";
    ruling.append(button("Not a snag", () => rule(false)), button("Still a snag", () => rule(true)));
    row(QUERIED).append(ruling);
    say("Your agent says 3 are fixed and 1 isn't a snag. I'll look again; the rest is your call.");
    inspector.pass("found", 1600);
    hero.dataset.state = "ruling";
  } catch (error) {
    if (!(error instanceof Stopped)) throw error;
  }
}

async function rule(stillASnag: boolean) {
  const mine = run;
  const queried = SNAGS.find((snag) => snag.n === QUERIED)!;
  try {
    if (stillASnag) {
      state(QUERIED, "Still a snag. Back on the agent's list.");
      say("Thought so. Back on its list.");
      await pause(900, mine);
      agent("edit", "site/src/style.css");
      await pause(650, mine);
      fixOnPage(QUERIED);
      agent("snag mark_fixed", `#${QUERIED}  ${queried.fix}`);
      state(QUERIED, "Agent says fixed");
    } else {
      state(QUERIED, "Not a snag. Remembered for this job.", "struck");
      mark(QUERIED)?.classList.add("gone");
      say("Noted. Won't raise that on this job again.");
    }
    await pause(1300, mine);

    say("Having another look. Hold still.");
    inspector.set("looking");
    agent("snag look_again", "");
    await sweep(mine);
    let gone = 0;
    for (const snag of SNAGS) {
      if (row(snag.n).classList.contains("struck")) continue;
      state(snag.n, "Fixed. He looked again.", "done");
      row(snag.n).querySelector(".dot")!.textContent = "✓";
      const m = mark(snag.n);
      if (m) { m.classList.add("done"); m.querySelector(".dot")!.textContent = "✓"; }
      gone += 1;
      await pause(240, mine);
    }
    agent("snag look_again", `${gone} gone. Nothing still there.`);
    say("All fixed on this one. Good.");
    inspector.set("pleased");
    hero.dataset.state = "clear";
    offer("Every screen inspected, nothing open.", button("Sign off", signOff, true));
  } catch (error) {
    if (!(error instanceof Stopped)) throw error;
  }
}

function signOff() {
  stamp.classList.add("on");
  agentline.classList.remove("on");
  say("Signed off. Lovely job. I'll see myself out.");
  inspector.set("pleased");
  hero.dataset.state = "signed";
  offer("", button("Run it again", () => void inspect()));
}

// Faults go in before the first paint of the round, without their transitions showing.
frame.style.transition = "none";
document.fonts.ready.then(() => {
  void inspect();
  requestAnimationFrame(() => { frame.style.transition = ""; });
});

// ---------- Specimens: press one to see the fault put right, press again to put it back.
for (const specimen of document.querySelectorAll<HTMLButtonElement>(".specimen")) {
  specimen.addEventListener("click", () => {
    const fixed = specimen.getAttribute("aria-pressed") !== "true";
    specimen.setAttribute("aria-pressed", String(fixed));
    specimen.querySelector(".dot")!.textContent = fixed ? "✓" : "1";
  });
}

// ---------- The agent's round: its lines come in one at a time, and the small screen follows them.
type Step = { cls?: "you" | "tool" | "edit"; head?: string; rest?: string; wait?: number; act?: (d: HTMLElement) => void | Promise<void> };
const dot = (d: HTMLElement, n: number) => d.querySelector<HTMLElement>(`[data-d="${n}"]`)!;
const stick = (d: HTMLElement) => { for (const n of [1, 2, 3]) { dot(d, n).className = `dot ${n === 3 ? "major" : "minor"} on`; dot(d, n).textContent = String(n); } };
const fixed = (n: number) => (d: HTMLElement) => { d.classList.remove(`f${n}`); };
const asked = (d: HTMLElement) => { dot(d, 2).classList.replace("on", "ask"); dot(d, 2).textContent = "?"; };
const ticked = (d: HTMLElement) => { for (const n of [1, 3]) { dot(d, n).classList.replace("on", "ok"); dot(d, n).textContent = "✓"; } };
async function look(d: HTMLElement) {
  if (still.matches) return;
  const scan = d.querySelector<HTMLElement>(".d-scan")!;
  await scan.animate([{ opacity: 1, translate: "0 -48px" }, { opacity: 1, translate: "0 152px" }, { opacity: 0, translate: "0 152px" }], { duration: 900 }).finished;
}
const ROUNDS: Record<string, Step[]> = {
  web: [
    { cls: "you", head: "> snag localhost:3000 and fix what's wrong", wait: 900 },
    {},
    { cls: "tool", head: "snag  inspect_page", rest: "  localhost:3000, phone and desktop", act: look },
    { rest: "      2 screens inspected. 3 snags open.", act: stick, wait: 1100 },
    { cls: "tool", head: "snag  get_screenshot", rest: "  Home, phone" },
    { cls: "edit", head: "edit  src/components/Header.tsx" },
    { cls: "tool", head: "snag  mark_fixed", rest: "  #1  One left margin for title and subtitle", act: fixed(1), wait: 900 },
    { cls: "edit", head: "edit  src/components/WaterButton.tsx" },
    { cls: "tool", head: "snag  mark_fixed", rest: "  #3  Green for an everyday action", act: fixed(3), wait: 900 },
    { cls: "tool", head: "snag  query_snag", rest: "  #2  Featured plant, taller on purpose", act: asked, wait: 1100 },
    {},
    { cls: "tool", head: "snag  look_again", act: look },
    { rest: "      2 gone. 1 queried, waiting for the owner.", act: ticked },
  ],
  sim: [
    { cls: "you", head: "> put the plants screen up and snag it", wait: 900 },
    {},
    { cls: "edit", head: "run   xcrun simctl launch booted app.greenhouse" },
    { cls: "tool", head: "snag  inspect_simulator", rest: "  job Greenhouse", act: look },
    { rest: "      1 screen inspected. 3 snags open.", act: stick, wait: 1100 },
    { cls: "tool", head: "snag  get_screenshot", rest: "  Your plants" },
    { cls: "edit", head: "edit  Greenhouse/PlantsView.swift" },
    { cls: "tool", head: "snag  mark_fixed", rest: "  #1  One left margin for title and subtitle", act: fixed(1), wait: 900 },
    { cls: "edit", head: "edit  Greenhouse/WaterButton.swift" },
    { cls: "tool", head: "snag  mark_fixed", rest: "  #3  Green for an everyday action", act: fixed(3), wait: 900 },
    { cls: "tool", head: "snag  query_snag", rest: "  #2  Featured plant, taller on purpose", act: asked, wait: 1100 },
    { cls: "edit", head: "run   xcodebuild, then the same screen back up" },
    { cls: "tool", head: "snag  look_again", rest: "  Your plants", act: look },
    { rest: "      2 gone. 1 queried, waiting for the owner.", act: ticked },
  ],
};

const round = document.querySelector<HTMLElement>("[data-round]");
if (round) {
  const stage = round.querySelector<HTMLElement>(".stage")!;
  const device = round.querySelector<HTMLElement>("[data-device]")!;
  const log = round.querySelector<HTMLElement>("[data-round-log]")!;
  const play = round.querySelector<HTMLButtonElement>("[data-round-play]")!;
  const kinds = [...round.querySelectorAll<HTMLButtonElement>("[data-round-kind]")];
  /** As in the hero: a step from an earlier playing stops when it sees a newer one. */
  let playing = 0;

  const line = (step: Step) => {
    const el = document.createElement("span");
    if (step.head) { const head = document.createElement("span"); head.className = step.cls ?? ""; head.textContent = step.head; el.append(head); }
    el.append(step.rest ?? "");
    log.append(el);
  };
  const clear = () => {
    log.replaceChildren();
    device.classList.add("f1", "f2", "f3");
    for (const n of [1, 2, 3]) dot(device, n).className = "dot";
  };
  /** The whole round at once: what the page shows without motion, and what Stop jumps to. */
  const finish = () => {
    playing += 1;
    clear();
    for (const step of ROUNDS[stage.dataset.kind!]) line(step);
    stick(device); fixed(1)(device); fixed(3)(device); asked(device); ticked(device);
    play.textContent = "Play again";
  };
  const start = async () => {
    if (still.matches) return finish();
    const mine = ++playing;
    clear();
    play.textContent = "Stop";
    for (const step of ROUNDS[stage.dataset.kind!]) {
      line(step);
      await step.act?.(device);
      await new Promise((resolve) => setTimeout(resolve, step.wait ?? 520));
      if (mine !== playing) return;
    }
    play.textContent = "Play again";
  };

  play.hidden = still.matches;
  play.addEventListener("click", () => (play.textContent === "Stop" ? finish() : void start()));
  for (const kind of kinds) {
    kind.addEventListener("click", () => {
      for (const other of kinds) other.setAttribute("aria-pressed", String(other === kind));
      stage.dataset.kind = kind.dataset.roundKind;
      void start();
    });
  }
  // It plays once, the first time it is properly in view.
  const seen = new IntersectionObserver((entries) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    seen.disconnect();
    void start();
  }, { threshold: 0.5 });
  seen.observe(round);
}

// ---------- House rules: cross a line out to see what it was doing.
const houseNote = document.querySelector<HTMLElement>("[data-house-note]");
for (const rule of document.querySelectorAll<HTMLButtonElement>("[data-house] .lined")) {
  rule.addEventListener("click", () => {
    const on = rule.getAttribute("aria-pressed") !== "true";
    rule.setAttribute("aria-pressed", String(on));
    if (houseNote) houseNote.textContent = on ? "Back in force. He reads it on every inspection of this job." : rule.dataset.without ?? "";
  });
}

// ---------- Copy the connect command.
const copy = document.querySelector<HTMLButtonElement>("[data-copy]");
copy?.addEventListener("click", async () => {
  const text = document.querySelector("[data-copy-source]")?.textContent ?? "";
  try {
    await navigator.clipboard.writeText(text);
    copy.textContent = "Copied";
  } catch {
    copy.textContent = "Select and copy";
  }
  setTimeout(() => { copy.textContent = "Copy"; }, 2000);
});
