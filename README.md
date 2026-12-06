# Snag

A Mac app with a snail in a site hat who inspects your app's screens. Show him round; he puts a sticker
on everything he'd send back and writes you a snag list. You decide what's a real snag, hand the rest to
whoever's fixing, and sign the screen off.

Working name. Version 0.2.

## First visit

The first time Snag opens with nothing on the walk-round, he brings a sample screen of his own (a made-up
plant app with four faults drawn in) and snags it while you watch. No Claude Code call is made. The sample
goes as soon as you add a screen of yours. Help › Show His Sample Screen plays it again;
`swift run Snag --sample-render out.png` draws the sample on its own.

At launch he also asks Claude Code whether it's signed in (`claude auth status`, free, no inspection). If it
isn't, he says so and how to fix it, and the message clears by itself when you come back from signing in.

## Showing him round

- **Watch a window.** Pick a simulator, one of your Mac apps or a browser window, then use it as normal.
  He sits on the top edge of that window and inspects each screen you land on. His badge shows the
  result: a count when he's found something, a tick when it's clean. Click him to see the list.
  Needs the Screen Recording permission; after allowing it in System Settings, quit and reopen Snag.
  He pauses after 40 new screens (change it in Settings).
- **Screenshots.** Choose files or a folder, or drop them on the window. HEIC and TIFF files are
  handed to Claude as PNG copies.
- **A web page.** He loads it at phone, tablet and desktop sizes, light or dark, the first screen or the
  whole page, one page or up to 20 in the sitemap (he gives up reading sitemaps after a minute). Sign in
  to a site first from File › Sign In to a Site; File › Sign Out of All Sites forgets every sign-in.
- **Running simulators.** One screenshot of each, as they are.

The same limit (40 unless you change it) caps one drop, one choice of files and one web capture. He
says what was held back.

## The snag list

1. **Stickers.** Red would hold up a release, amber wouldn't. Click a sticker or a row to see the
   region he means.
2. **Decide.** "Fixed" ticks it off. "Not a snag" dismisses it and is remembered, so he stops raising
   that sort of thing (manage the list in Settings).
3. **Hand to Claude Code** opens Claude Code in your project, in Terminal, with every open snag as its
   first message. The copy button puts the same job sheet on your clipboard.
4. **Look again** after a fix: he looks at the screen once more and ticks off what's gone. If it's the
   screen on the watched window, he takes a new capture of it first.
5. **Sign off** once every screen is inspected and nothing is open.

The walk-round is kept between launches.

## How he looks

Each screenshot is one Claude Code request, headless, on your own account (`claude` must be installed
and signed in). Claude can read the image and nothing else: no shell, no edits, no web, no MCP servers,
and your settings and hooks are ignored. The exact flags are at the top of
`Sources/SnagCore/ClaudeCLI.swift`. Three screens are inspected at a time, and he gives up on one
call after three minutes.

What counts as a snag is in Settings › What's a snag (the built-in list is `Rubric.defaultTaste`).

## Build

```sh
swift test                 # the logic
swift run Snag             # run from source
scripts/build-app.sh       # build/Snag.app, with its icon, signed with your Developer ID if you have one
```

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
swift run Snag --perch-render out.png          # the perch in every state
swift run Snag --picker-render out.png         # the window picker
swift run Snag --web-sheet out.png             # the web page sheet
swift run Snag --icon-render out.png           # the app icon
```

`--scorecard` takes a JSON list of `{ "id", "image", "said", "kind" }`: a screenshot, the owner's own
words about it, and whether it's a `fault`, a `control` (it looked fine) or `vague`. A second Claude Code
call with no tools judges whether any snag raised is the fault described. Change the taste rules, run
it again, compare.
