# Snag

A Mac app with a snail in a site hat who inspects your app's screens. Show him round; he puts a sticker
on everything he'd send back and writes you a snag list. You decide what's a real snag, hand the rest to
whoever's fixing, and sign the screen off.

Free and open source (MIT). macOS 14 or later, and [Claude Code](https://claude.com/claude-code) installed and signed in:
every inspection is a Claude Code call on your own account. [PRIVACY.md](PRIVACY.md) says what leaves your Mac.

[![Snag's launch film: it builds, tests pass, it still looks wrong](site/public/snag-film.jpg)](https://thesnag.app/#film)

A whole round in 40 seconds: [watch the film](https://thesnag.app/#film).

## Install

[Download the latest image](https://github.com/stevenmckinnon/snag/releases/latest/download/Snag.dmg) (also
on [thesnag.app](https://thesnag.app)) and drag Snag to Applications. Or,
with [Homebrew](https://brew.sh):

```sh
brew install --cask stevenmckinnon/tap/snag
```

Either way it keeps itself up to date.

## First visit

The first time Snag opens with nothing on the walk-round, he brings a sample screen of his own (a made-up
plant app with four faults drawn in) and snags it while you watch. No Claude Code call is made. The sample
goes as soon as you add a screen of yours. Help › Show His Sample Screen plays it again;
`swift run Snag --sample-render out.png` draws the sample on its own.

At launch he also asks Claude Code whether it's signed in (`claude auth status`, free, no inspection). If it
isn't, he says so and how to fix it, and the message clears by itself when you come back from signing in.

## Showing him round

- **Watch a window.** Pick a simulator, one of your Mac apps or a browser window. He sits on the top
  edge of that window, facing it. Click him to inspect the screen that's up; his badge shows the result:
  a count when he's found something, a tick when it's clean. Right-click him to open Snag or stop.
  Nothing is captured until you click. Needs the Screen Recording permission; after allowing it in
  System Settings, quit and reopen Snag.
  In Settings you can have him inspect every new screen by himself instead: he then looks at the window
  twice a second, which can slow the app you're using, and pauses after 40 new screens.
- **Screenshots.** Choose files or a folder, or drop them on the window. HEIC and TIFF files are
  handed to Claude as PNG copies.
- **A web page.** He loads it at phone, tablet and desktop sizes, light or dark, the whole page (up to 8
  screens down, the default) or only the first screen, one page or up to 20 in the sitemap (he gives up reading sitemaps after a minute). Sign in
  to a site first from File › Sign In to a Site; File › Sign Out of All Sites forgets every sign-in.
- **Running simulators.** One screenshot of each, as they are.

The same limit (40 unless you change it) caps one drop, one choice of files and one web capture. He
says what was held back.

**Stop** in the header (File › Stop Inspecting, ⌘.) halts the job's inspections; nothing is lost, and
**Carry on** (⇧⌘.) starts the screens you stopped.

## The snag list

1. **Stickers.** Red would hold up a release, amber wouldn't. Click a sticker or a row to see the
   region he means.
2. **Decide.** "Fixed" ticks it off. "Not a snag" dismisses it and is remembered for that job, so he
   doesn't raise it there again. He is reminded of a job's own dismissals only, the most recent 15.
   To teach him something for every job, Settings › Not a snag › **Sum these up…** makes one Claude Code
   call (words only) that looks for general rules in what you've dismissed. You tick the ones you agree
   with and they join "What's a snag" as "Leave alone: …" lines; nothing is added without you.
   Dismissals from before they were kept by job sit under "Earlier": he isn't reminded of those, but
   they are summed up with the rest.
3. **Hand to your agent** copies a one-line prompt naming the open job. Paste it wherever your agent is
   working; it fetches the snags from Snag itself (see "Agents" below). The copy button beside it puts
   the whole job sheet on your clipboard, for an agent that isn't connected.
4. **Look again** after a fix: he looks at the screen once more and ticks off what's gone. He takes a
   new capture first: of the watched window, or, for a web page, by loading it again from the job's
   local address (your dev server, asked for once), since a fix shows there before it's live. When an
   agent has reported fixes, **Check them** does this for every screen it touched, and **Accept all**
   ticks them off on its word. A reported fix he still sees goes back on the agent's list.
5. **Add a snag…** under the screen's name raises one he missed: a title, more if you like, how bad,
   and a click on the screenshot to say where (or the whole screen). It is marked "Added by you"
   in the list and "Raised by the owner" in the hand-over and the report. He never re-checks it; you close it.
6. **Dismissed** at the foot of a screen's list holds what you ruled "Not a snag", each with **Put back**.
   Every ruling can be undone (⌘Z).
7. **Sign off** once every screen is inspected and nothing is open. The date and the counts are kept;
   a new screen, a fresh inspection or a newly open snag un-signs the job.
8. **Export Report…** (File menu, ⇧⌘E, or the button beside Copy) saves the job as one HTML file with
   marked screenshots, for a client or teammate.

The Snags menu has shortcuts for all of it: ⌘] and ⌘[ for the next and previous snag, ⌘↓ and ⌘↑ for
screens, ⌘↩ Fixed, ⌘⌫ Not a snag, ⇧⌘⌫ Reopen, ⌘R Look again, ⇧⌘A Add a snag, ⌥⌘S Sign off. They act on the main window only, and not while
you are typing.

## Jobs

Each app or site is its own job, with its own screens, snag list and project folder, so one project's
snags never go to another's. Screens file themselves: watching a Bin Man window puts them on a "Bin Man"
job, and a web capture goes on a job named after the site. A browser or the Simulator can show anything,
so for those he asks once which job the window is for. Screenshots you add by hand go on the job
that's open.

Jobs are listed down the left, with the open job's screens under its name. Web captures at more than
one size are grouped as Phone, Tablet and Desktop, and each group folds away. Click a job to switch to
it, the plus to start a new one, and the dots on a job (or a right-click) to rename it, choose its
project folder or delete it. A job's project folder is told to
your agent, and is where Terminal opens if you hand over that way.

## Marking him against your decisions

Every decision you make is kept with a copy of its screenshot: **Fixed** (or a look again that sees it
gone) is a real fault, **Not a snag** is a false one, and a snag you add yourself (**Add a snag…**)
records a fault he didn't raise. A snag a look again ticks off is kept with the screenshot he raised it
on, not the new capture of the fixed screen. Settings › General shows how many are kept. They are the
test for any change to his rules or model:

```
Snag --rulings                 # what's kept and what a run would cost (free)
Snag --rulings --run           # one inspection a screen, one judge call a ruling
Snag --rulings --run --taste new-rules.md --model sonnet
Snag --rulings --run --reminded   # each inspection reminded of its job's dismissals, as a real one is
Snag --rulings --run --house      # each job's inspections given its saved house rules
Snag --rulings --run --house try.md   # or a file of rules to try before saving them
```

A run reports three numbers: real faults still raised (a drop means the change lost something), faults
you wrote in that are now raised (a rise means it found something), and dismissed things raised again
(lower is better). Only a snag you added can show a change finding more, since the rest are things he
already raised.

Each snag he raises names the line of your rules it comes under (Spacing, Alignment, and so on), shown
beside its severity. The name is kept with your decision, and `Snag --rulings` counts decisions by it, so
you can see which line of the rules gets dismissed most. Decisions made before this have no name.

## Agents

Snag is also an MCP server, so a coding agent can work from it wherever you use one. Connect it once from
Settings › Agents: pick where your agent runs and copy what it gives you (it uses the path of the copy of
Snag you're running). The server is this app run as `Snag --mcp`. With Snag in Applications:

| Where your agent runs | Run once in a terminal, or add to its settings |
| --- | --- |
| Claude Code | `claude mcp add --scope user snag -- /Applications/Snag.app/Contents/MacOS/Snag --mcp` |
| Codex | `codex mcp add snag -- /Applications/Snag.app/Contents/MacOS/Snag --mcp` |
| Gemini CLI | `gemini mcp add --scope user snag /Applications/Snag.app/Contents/MacOS/Snag --mcp` |
| opencode | `opencode mcp add snag --global -- /Applications/Snag.app/Contents/MacOS/Snag --mcp` |
| VS Code (Copilot) | `code --add-mcp '{"name":"snag","type":"stdio","command":"/Applications/Snag.app/Contents/MacOS/Snag","args":["--mcp"]}'` |
| Claude Desktop | The block below, in the file that Claude › Settings… › Developer › Edit Config opens. Quit Claude and open it again. |
| Cursor | The block below with `"type": "stdio"` added to `snag`, in `~/.cursor/mcp.json`. |
| Zed | The block below with `context_servers` in place of `mcpServers`, in the file `zed: open settings file` opens. |
| Another app | The block below, where it lists its MCP servers. |

```json
{
  "mcpServers": {
    "snag": {
      "command": "/Applications/Snag.app/Contents/MacOS/Snag",
      "args": ["--mcp"]
    }
  }
}
```

Whichever agent does the fixing, the looking is still done by Claude Code on your account. Its tools:

- `list_jobs`: every job, its open snags and its project folder.
- `get_snags`: one job's open snags, screen by screen, each with an id.
- `get_screenshot`: a screen as an image, so the agent sees the fault before changing anything.
- `mark_fixed`: the agent reports what it fixed, with a note. The snag shows "Agent says fixed" and stays
  open until you press Fixed or he looks again and agrees.
- `query_snag`: the agent says it doubts a snag is a real fault, and why (the code shows it's deliberate,
  it's test data, the fix would break something). The snag shows "Agent queries this" and stays open. You
  rule: "Not a snag" agrees and is remembered for that job; "Still a snag" puts it back on the agent's list.
  An agent can't dismiss a snag or add to the "not a snag" list itself. When a job has queries waiting,
  its snag list shows "Agent queries N" with "Agree with all", which rules "Not a snag" on every one in
  a single press. Queried snags block a fresh inspection of their page until you rule.

For a website, an agent can run a whole round without you carrying anything back and forth:

- `inspect_page`: he captures a page top to bottom (phone and desktop unless told) and inspects it. The
  screens go on the site's job; a local address goes on the job the agent names, or the one known to run
  there. A page that already has open snags is not inspected again, so an agent can't lose them that way.
- `look_again`: after `mark_fixed`, he loads the job's pages afresh from its local address and checks every
  reported fix. What's gone is ticked off; what's still there goes back on the agent's list.
- `wait_for_snag`: carries on waiting for any of these when it takes longer than one call.

For an app in a simulator the agent drives and he looks:

- `inspect_simulator`: he captures what a running simulator is showing and inspects it. The agent puts
  the screen up first with its own tools and says which job it is for (a simulator can show any app).
  With several simulators running it has to say which. A screen he has already inspected on the job is
  refused, so the same screen isn't paid for twice.
- `look_again` with a screen id: after a fix, the agent rebuilds, puts that screen back up and passes its
  id. He captures the simulator afresh and checks that one screen. If something else is showing, nothing
  is decided and the agent is told to put the screen back.

So "snag localhost:3000 and fix what's wrong" in your agent is enough: it inspects, fixes, checks, and
repeats. You open Snag afterwards to rule on what's left. Each screen is a paid Claude Code call you
didn't press a button for, so there is a cap: 40 screens a job (Settings › Agents), after which he refuses
the agent until you press "Allow more" on the job's snag list. Handing a job over starts the count again.
Settings › Agents can turn this off altogether. Screenshots you gave him yourself can't be taken again by
him, so those still wait for you.

The server only reads your jobs. What an agent reports goes in an inbox folder, and what it asks him to
do goes in a requests folder; the app takes both in. Reports work whether or not Snag is open; a request
needs the app, which the server opens if it isn't. Snag still never edits code.

Prefer the old way? Settings › Agents › Hand over by › Opening Claude Code in Terminal.

Jobs are kept between launches (`jobs.json` in Snag's Application Support folder). A walk-round from
before jobs existed is sorted into jobs by app the first time, and its file kept beside as
`walk-round before jobs.json`.

## How he looks

Each screenshot is one Claude Code request, headless, on your own account (`claude` must be installed
and signed in). Claude can read the image and nothing else: no shell, no edits, no web, no MCP servers,
and your settings and hooks are ignored. The exact flags are at the top of
`Sources/SnagCore/ClaudeCLI.swift`. Three screens are inspected at a time, and he gives up on one
call after three minutes.

What counts as a snag is in Settings › What's a snag (the built-in list is `Rubric.defaultTaste`).

### House rules

He only sees the screen, so he can't tell a deliberate choice from a fault. A job's **house rules** say
what is meant on that app: right-click the job (or its ••• button) › **House rules…**, and write a line
each, for example "The hero heading overlaps the photo on purpose" or "Cards and buttons share one corner
radius". They go with every inspection of that job and no other, at most 20 lines, and a connected agent
is shown them with the job's snags so it doesn't "fix" what you meant.

**Import from DESIGN.md** (offered when the job's project folder has a design document, or choose any
file) copies what matters into the box for you to check and save. A long document is summed up by one
Claude Code call, words only. The file is copied, never followed: he doesn't read it again by himself,
because a fixing agent can edit your project and would be writing its own excuses. Keep the rules few and
specific; a broad one can hide real faults, and `Snag --rulings --run --house` is the check.

## Build

```sh
swift test                 # the logic
scripts/check.sh           # the tests, the site build and the snail comparison: what CI runs
swift run Snag             # run from source
scripts/build-app.sh       # build/Snag.app, with its icon, signed with your Developer ID if you have one
scripts/install.sh         # builds it, puts it in /Applications and points Claude Code's snag entry there
scripts/make-dmg.sh        # the installer image with its blueprint window (needs dmgbuild: pip3 install --user dmgbuild)
scripts/release.sh         # dist/Snag-<version>.dmg (universal, signed, notarised, stapled), its appcast entry and the cask
scripts/publish-cask.sh    # after a release: puts packaging/homebrew/snag.rb in the Homebrew tap
```

`scripts/release.sh` publishes nothing: it leaves the image in `dist/`, the new entry in `appcast.xml`, the
changelog and the cask as changes for you to commit, and prints the commands that publish. The release goes to
`main` through a pull request, and merging it is what offers the update to everyone. What it needs is at the top
of the script.

### Updates

A released copy checks `appcast.xml` on GitHub once a day through [Sparkle](https://sparkle-project.org),
the one third-party dependency, and offers a newer version when there is one (Snag › Check for Updates…,
Settings › General). Updates are signed with the project's EdDSA key; its public half is
`Resources/sparkle-public-key.txt`. Sparkle sits in its own library (`SnagUpdates`) that only a released,
installed copy loads: a copy you build yourself, a test launch, `Snag --mcp` and every developer command
never load it (`UpdatePolicy`).

A test launch that leaves your own walk-round, lists, sign-ins and settings alone: point
`SNAG_SUPPORT_DIR` at a scratch folder and pass settings as arguments, which last for that launch only.
(Window positions are still saved to the app's defaults.)

```sh
SNAG_SUPPORT_DIR=/tmp/snag-test build/Snag.app/Contents/MacOS/Snag -projectFolder /tmp/project -screenLimit 5
```

Developer commands, no window:

```sh
swift run Snag --inspect shot.png …            # real inspection, prints the job sheet
swift run Snag --recheck shot.png "Title: detail" …   # which of these snags are still visible?
swift run Snag --scorecard cases.json          # measure him against faults the owner reported
swift run Snag --web https://example.com --sizes phone,desktop --whole-page --sitemap
swift run Snag --windows                       # windows he could watch
swift run Snag --watch <window id> --seconds 30
swift run Snag --render out.png shot.png …     # draw the main window with sample findings
                                               # --state held|readonly|dismissed|cost|agent|stop|addsnag|ownersnag|signedoff, --size WxH
swift run Snag --perch-render out.png          # the perch in every state
swift run Snag --picker-render out.png         # the window picker
swift run Snag --web-sheet out.png             # the web page sheet
swift run Snag --agents-render out.png         # Settings › Agents › Connect an agent, for every client
swift run Snag --icon-render out.png           # the app icon
```

`--scorecard` takes a JSON list of `{ "id", "image", "said", "kind" }`: a screenshot, the owner's own
words about it, and whether it's a `fault`, a `control` (it looked fine) or `vague`. A second Claude Code
call with no tools judges whether any snag raised is the fault described. Change the taste rules, run
it again, compare.
