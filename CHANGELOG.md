# Changelog

All notable changes to Snag. Versions follow `VERSION`. Release builds use the version as the build number too (Sparkle compares it); copies built from source use the commit count. What people see in the update window is in `release-notes/`.

## Unreleased

## 0.4.3 (2026-12-18)

- New: each snag names the line of your rules it comes under (Spacing, Alignment, and so on), shown beside its severity in the list. The names come from your own rules in Settings, so a line you add becomes a kind. Rules with no named lines work as before.
- New: the kind is kept with each decision, and `Snag --rulings` counts decisions by kind, so you can see which line of the rules gets dismissed most.
- For developers: `Snag.kind`, `Rubric.kinds(in:)`, `Ruling.kind`, `RulingStore.byKind`.

## 0.4.2 (2026-12-18)

- Fixed: a snag that a look again ticks off is kept, for marking him against later, with the screenshot he raised it on. Before, it was kept with the new capture, which is the fixed screen and no longer shows the fault. Each capture of a screen now keeps its own copy, so a ruling never borrows a picture from a different capture.
- Changed: `Snag --rulings` leaves out the rulings kept that way before this fix, and says how many. They stay on file.
- For developers: `RulingStore.tickedOff`, `Ruling.pictureFromBefore`, `Scorecard.usable`.

## 0.4.1 (2026-12-18)

- New: Settings › Agents › Connect an agent has a way in for each place you might work with one: Claude Code, Claude Desktop, Codex, Cursor, VS Code, Gemini CLI, opencode and Zed, as well as the plain block for anything else. Pick one and it shows the command or settings block, copies it, and says where it goes. The README lists them too.
- For developers: `AgentClient` (SnagCore) holds each client's shape; `--agents-render` draws the section for every client.

## 0.4.0 (2026-12-15)

- New: add a snag yourself. "Add a snag…" under the screen's name (it was "He missed one…") takes a title, more if you like, how bad, and a click on the screenshot to say where, or the whole screen. It is listed and handed over marked as yours ("Added by you" in the app, "Raised by the owner" in the report and to an agent), a fresh inspection keeps it, and he never re-checks it: you close it.
- New: File › Export Report… (⇧⌘E) saves the job as one HTML file with marked screenshots, to send to a client or teammate. It is written only where you choose, loads nothing from the web, and is shown in Finder when it is saved.
- New: Stop Inspecting (⌘., or Stop in the header) halts a job's paid calls without losing anything; Carry On (⇧⌘.) starts the screens you stopped, and they stay stopped across a relaunch. Stop Watching moves to ⌥⌘.
- New: "Not now" on the cost card. Nothing is sent and the screens wait.
- New: Undo and Redo for Fixed, Not a Snag, Reopen, Put Back, Add Snag, Accept All, Agree with All and Remove Screen. The Edit menu names what it will undo.
- New: snags you dismissed are listed under "Dismissed" on each screen's list, each with Put back.
- New: a Snags menu with shortcuts for moving between snags (⌘] and ⌘[) and screens (⌘↓ and ⌘↑) and for ruling on them (Fixed ⌘↩, Not a Snag ⌘⌫, Reopen ⇧⌘⌫, Look Again ⌘R, Add a Snag… ⇧⌘A, Sign Off ⌥⌘S). They only act on the main window, and not while you are typing. The File menu is renamed and reordered to match the buttons (Watch a Window… is ⌃⌘W, Inspect a Web Page… ⌘L, New Job ⌘N), and each item is greyed out when it would do nothing.
- New: sign-off is a record. It keeps the date and how many screens, fixes and dismissals there were, the agent's job list says when you signed off, and a new screen, a fresh inspection or a newly open snag un-signs the job.
- Changed: a snag keeps one number in the app, the copied list and the report: its place among all the snags on its screen, so numbers can skip where one was fixed or dismissed.
- New: the Dock icon shows how many snags are waiting on you (reported fixes and queries).
- Changed: Look Again won't pay to re-read a picture that hasn't changed, and a simulator screen is captured afresh first. "Check them" says how many screens it couldn't check.
- Changed: a web capture stops at your screen limit instead of capturing everything first.
- Changed: an unnamed job takes the name of the screenshots' folder. The copied snag list and the Terminal hand-over include the job's house rules.
- Changed: signing out of all sites asks first.
- Changed: text is easier to read (dimmer text and severity labels now meet 4.5:1), severity is written as "Major" or "Minor" beside the colour, small controls have bigger hit areas, and Increase Contrast is respected. Settings follows the app's dark look.
- Changed: a job with many screens uses far less memory: thumbnails are made at their own size and kept, and long lists are drawn as you scroll.
- Changed: while watching, he checks a still window four times a second and a hidden one once a second, instead of every frame.
- Fixed: a jobs file Snag can't fully read is never saved over. The original is kept beside it first, and whatever could be read is loaded. A file saved by a newer Snag opens without being changed, with a strip under the header saying so, and he won't inspect while nothing can be kept. A damaged "not a snag" list is kept aside the same way, and Snag says where. A failed save is shown until one works.
- Fixed: two copies of Snag can no longer write the same jobs file. The second one brings the first forward and quits.
- Fixed: changes are saved a moment after you make them and once more on quit, instead of on every keystroke.
- Fixed: a simulator capture that hangs gives up after 20 seconds and says so, instead of reading as "no simulator running".
- For agents: answers are honest about unfinished work. A request Snag stopped serving says "Snag stopped before finishing this. Ask again." instead of waiting for ever, screens still being inspected or stopped are never counted as inspected, and a damaged jobs file is an error, not an empty list.
- For agents: `get_screenshot` takes a snag id and returns the screen with that snag outlined, plus a close-up. `get_snags` groups one fault seen at several sizes, says which snags the owner overruled a query on and which reported fixes he still sees, and gives the page, size and pixel size of each screen. `inspect_page` takes `whole_page` and `appearance`. `mark_fixed` needs a note.
- For agents: at most three times the per-job limit across all jobs, so naming new jobs doesn't get round the cap.
- For developers: `--render` takes `--state held|readonly|dismissed|cost|agent|stop|addsnag|ownersnag|signedoff` and `--size WxH`. `JobSaver`, `KeptAside`, `InstanceLock`, `ShortID`, `OwnerSnag`, `SignOff` and `JobReport` are new in SnagCore.

## 0.3.3 (2026-12-15)

- Fixed: he no longer raises things that are only cut off by the top or bottom edge of the screenshot (the top of a lower slice of a long page, or a window scrolled part-way), or a list or carousel that runs off the side. Before, only the bottom edge was excused. A title or control that overflows the side is still a snag, and a look again now clears old snags that were only about the edge.
- For developers: `swift test` runs on GitHub's macOS runners on pull requests and pushes to main (`.github/workflows/test.yml`). The package now says it needs Swift 6.2.

## 0.3.2 (2026-12-06)

- New: a first visit without Claude Code, or with it signed out, gets a card that says so and what to do: copy the install command, open the guide, or open Terminal to sign in. He notices when it's sorted. Screens added meanwhile wait and start by themselves.
- New: before the first inspection you pay for, he says what one costs (about 6 cents a screen in our own use) and waits for your go-ahead. Asked once. A connected agent can't have him inspect until you've done that.
- New: he finds Claude Code installed outside the usual folders (a Node version manager's, a custom prefix) by asking your shell where it is.
- New: "Reopen Snag" beside "Open Settings" when he's paused for Screen Recording, since macOS only lets a newly allowed app record once it's reopened.
- For developers: `FirstRun` (SnagCore); test launches can name a stand-in Claude Code with `SNAG_CLAUDE=<path>` and add screenshots with `SNAG_ADD_SCREENS=<path>:<path>`.

## 0.3.1 (2026-12-06)

- New: install with Homebrew (`brew install --cask stevenmckinnon/tap/snag`).
- Changed: the installer image opens as a blueprint window with him between the app and Applications.
- For developers: `scripts/make-dmg.sh` and `packaging/dmg/` (the image, laid out with dmgbuild; its background is drawn by `Snag --dmg-background-render`), `packaging/homebrew/snag.rb` and `scripts/publish-cask.sh`. The site gained a privacy page, a not-found page, a social card and a touch icon (`site/scripts/make-cards.mjs`).

## 0.3.0 (2026-12-06)

- New: updates. A released copy checks once a day and offers a newer version (Snag › Check for Updates…; Settings › General turns the daily check off). Updates are signed, and one that isn't is refused. A copy built from source never checks.
- New: house rules. A job can say what is deliberate on that app, one line each; he is told on every inspection of that job, and a connected agent sees them with the snags. Import from a design document copies what matters in for you to check.
- New: an agent can have him inspect what a running simulator is showing (`inspect_simulator`) and check a fix on that screen (`look_again` with the screen's id). The agent drives; he only looks.
- New: "Agree with all" rules "Not a snag" on every snag an agent has queried on a job.
- New: the open job in the sidebar folds away.
- New: he moves. He blinks and glances back while he waits, writes on his clipboard while he inspects, flags what he finds, ticks off a clean round, nods off when nothing has happened for a while, and ducks under his hat if you click him. He keeps still when Reduce Motion is on.
- Fixed: Snag opened by a coding agent was closed when that agent's session ended. It now starts outside the session.
- Changed: the bundle identifier is `uk.co.stevenmckinnon.snag` (was `com.stevemckinnon.snag`). Your jobs, screenshots and rulings are untouched and your settings are carried across on first launch. macOS asks for the Screen Recording permission once more, and sites you signed in to need signing in again: both are tied to the identifier.
- Changed: releases are universal (Apple silicon and Intel).
- Added: LICENSE (MIT), PRIVACY.md, SECURITY.md.
- For developers: `SnailSprite` and `SnailMood` (SnagCore) hold his frames; the site keeps its own copy in `site/src/snail.ts`, checked with `site/scripts/check-snail.mjs`.
- For developers: Sparkle 2.10.1 behind `SnagUpdates` (a library loaded at run time), `UpdatePolicy`, `SettingsCarryOver`, `Updater`; `scripts/build-app.sh --release`, `scripts/sign-app.sh`; `scripts/release.sh` now also notarises the app itself, signs the image for Sparkle and writes the appcast entry, and still publishes nothing.

## 0.2.0

- The first version with jobs, the walk-round, web capture, watching a window, the MCP server for agents, rulings and the scorecard. Not released publicly.
