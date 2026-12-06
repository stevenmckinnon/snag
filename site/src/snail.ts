// The inspector, drawn from a grid of characters, one per pixel, and stepped like an old game
// sprite. This is the site's copy of Sources/SnagCore/SnailSprite.swift: keep the two in step
// (scripts/check-snail.mjs compares them).

export type Mood = "idle" | "walking" | "looking" | "found" | "pleased" | "dozing" | "hiding";

export const COLUMNS = 22;
export const ROWS = 14;
export const FRAMES_PER_SECOND = 8;
/** The frame to show when he can't move. */
export const STILL_TICK = 12;

const BASE = [
  "..............WWWW....",
  ".............WWWWWW...",
  "............wwwwwwww..",
  ".....SSSSS....BBBB....",
  "...SSSSSSSSS..BKBK....",
  "..SSSssssSSSS.BBBB....",
  ".SSSsSSSSsSSS.BBBB....",
  ".SSsSSssSSsSS.BBB..CCC",
  ".SSsSsSSsSsSSBBBB.cCCC",
  ".SSsSSssSSsSSBBBB..CRC",
  ".SSSsSSSSsSSBBBBB..CCC",
  "..SSSssssSSBBBBBB.....",
  "bBBBBBBBBBBBBBBBb.....",
  ".bbbbbbbbbbbbbbb......",
];

const PALETTE: Record<string, string> = {
  S: "#cc803d", s: "#8c4f24", B: "#f2d199", b: "#cca873", W: "#ffffff", w: "#ccd6e6",
  K: "#1a1a24", C: "#f7f2e6", c: "#999ead", R: "#db332e", G: "#73d999", Z: "#dbebff",
};

type Grid = string[][];
const shell = (c: string) => c === "S" || c === "s";

function eyes(grid: Grid, how: "shut" | "back" | "down") {
  grid[4][15] = "B"; grid[4][17] = "B";
  if (how === "shut") { grid[4][15] = "b"; grid[4][17] = "b"; }
  else if (how === "back") { grid[4][14] = "K"; grid[4][16] = "K"; }
  else { grid[5][15] = "K"; grid[5][17] = "K"; }
}

/** The shell rides up a pixel, showing the body under it. */
function liftShell(grid: Grid) {
  for (let row = 1; row < ROWS - 2; row++) {
    for (let column = 0; column < 13; column++) {
      if (!shell(grid[row + 1][column])) continue;
      grid[row][column] = grid[row + 1][column];
      if (!shell(grid[row + 2][column])) grid[row + 1][column] = grid[row + 2][column] === "." ? "." : "B";
    }
  }
}

/** His foot reaches forward a pixel. */
function stretchFoot(grid: Grid) {
  for (const row of [12, 13]) grid[row] = [".", ...grid[row].slice(0, -1)];
}

function raiseClipboard(grid: Grid) {
  for (let row = 6; row <= 9; row++) {
    for (let column = 18; column < COLUMNS; column++) grid[row][column] = grid[row + 1][column];
  }
  for (let column = 18; column < COLUMNS; column++) grid[10][column] = ".";
}

/** Head in, hat down on his shoulders. */
function duck(grid: Grid) {
  const hat = [0, 1, 2].map((row) => [...grid[row]]);
  for (let row = 0; row <= 6; row++) {
    for (let column = row < 3 ? 12 : 13; column < COLUMNS; column++) grid[row][column] = ".";
  }
  hat.forEach((line, offset) => {
    for (let column = 12; column < COLUMNS - 1; column++) {
      if (line[column] !== ".") grid[4 + offset][column + 1] = line[column];
    }
  });
}

/** The grid for a mood, `tick` steps after the mood began. */
export function frame(mood: Mood, tick: number): string[] {
  const grid: Grid = BASE.map((line) => [...line]);
  tick = Math.max(0, Math.floor(tick));
  const every = (n: number) => Math.floor(tick / n);
  switch (mood) {
    case "idle":
      if (tick % 34 === 33) eyes(grid, "shut");
      else if (tick % 61 >= 20 && tick % 61 < 26) eyes(grid, "back");
      break;
    case "walking":
      if (every(3) % 2 === 1) { liftShell(grid); stretchFoot(grid); }
      break;
    case "looking":
      raiseClipboard(grid);
      if (every(2) % 2 === 1) { grid[8][20] = "C"; grid[7][20] = "R"; }
      eyes(grid, tick % 40 === 39 ? "shut" : "down");
      break;
    case "found":
      raiseClipboard(grid);
      if (tick >= 8 || every(2) % 2 === 0) {
        for (const row of [0, 1, 2, 4]) grid[row][1] = "R";
      }
      break;
    case "pleased":
      eyes(grid, "shut");
      for (const [row, column] of [[2, 0], [3, 1], [2, 2], [1, 3], [0, 4]]) grid[row][column] = "G";
      grid[9][20] = "G";
      if (tick < 12 && every(2) % 2 === 1) liftShell(grid);
      break;
    case "dozing": {
      eyes(grid, "shut");
      if (every(8) % 2 === 1) liftShell(grid);
      const z = every(5) % 4;
      if (z === 1 || z === 2) grid[2][10] = "Z";
      if (z === 2 || z === 3) grid[1][9] = "Z";
      if (z === 3) grid[0][8] = "Z";
      break;
    }
    case "hiding":
      if (tick < 1) eyes(grid, "shut"); else duck(grid);
      break;
  }
  return grid.map((line) => line.join(""));
}

function draw(art: string[]): string {
  let rects = "";
  art.forEach((line, y) => {
    let x = 0;
    while (x < line.length) {
      const c = line[x];
      let run = 1;
      while (x + run < line.length && line[x + run] === c) run++;
      if (PALETTE[c]) rects += `<rect x="${x}" y="${y}" width="${run}" height="1" fill="${PALETTE[c]}"/>`;
      x += run;
    }
  });
  return rects;
}

/** A snail on the page. Give him a mood and he acts it out; he keeps still when asked to. */
export class Snail {
  private svg: SVGSVGElement;
  private mood: Mood = "idle";
  private began = performance.now();
  private shown = "";
  private timer = 0;
  private visible = true;
  /** A mood that lasts a moment, then gives way to the one before it. */
  private passing = 0;
  private readonly still = window.matchMedia("(prefers-reduced-motion: reduce)");

  constructor(host: HTMLElement) {
    host.innerHTML = `<svg viewBox="0 0 ${COLUMNS} ${ROWS}" shape-rendering="crispEdges" aria-hidden="true"></svg>`;
    this.svg = host.querySelector("svg")!;
    new IntersectionObserver(([entry]) => { this.visible = entry.isIntersecting; this.pace(); }).observe(host);
    document.addEventListener("visibilitychange", () => this.pace());
    this.still.addEventListener("change", () => this.pace());
    this.pace();
  }

  set(mood: Mood) {
    clearTimeout(this.passing);
    if (mood === this.mood) return;
    this.mood = mood;
    this.began = performance.now();
    this.step();
  }

  /** Acts out `mood` for a moment, then goes back to what he was doing. */
  pass(mood: Mood, ms: number) {
    const before = this.mood;
    this.set(mood);
    this.passing = window.setTimeout(() => this.set(before === mood ? "idle" : before), ms);
  }

  private step() {
    const tick = this.still.matches ? STILL_TICK : ((performance.now() - this.began) / 1000) * FRAMES_PER_SECOND;
    const art = frame(this.mood, tick);
    const key = art.join("");
    if (key === this.shown) return;
    this.shown = key;
    this.svg.innerHTML = draw(art);
  }

  /** Steps only while he can be seen and may move. */
  private pace() {
    clearInterval(this.timer);
    this.step();
    if (this.visible && !document.hidden && !this.still.matches) {
      this.timer = window.setInterval(() => this.step(), 1000 / FRAMES_PER_SECOND);
    }
  }
}
