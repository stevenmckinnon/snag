# Changelog

All notable changes to Snag. Versions follow `VERSION`. Release builds use the version as the build number too (Sparkle compares it); copies built from source use the commit count. What people see in the update window is in `release-notes/`.

## Unreleased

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
