# Working on Snag

Native macOS app, SwiftUI, SwiftPM, macOS 14+. One third-party dependency, Sparkle (in-app updates), kept
out of the app binary: `Sources/SnagUpdates` wraps it in a library that `Updater.swift` loads at run time,
and only when `UpdatePolicy` says this is a released, installed copy. Don't import Sparkle anywhere else,
and don't add another dependency without the owner saying so.

- `Sources/SnagCore`: logic only (models, prompts, the Claude Code call, re-check, scorecard, sitemap,
  change detection, stores, hand-over). No SwiftUI. Everything here is tested; add a test with any change.
- `Sources/Snag`: the window, settings, web capture and dev commands. `Sources/Snag/Watch`: watching a
  window and the perch. `Theme.swift` holds every colour and font; don't add colours elsewhere.

## Check your work

- `scripts/check.sh`: the tests, the site build, and the site's snail against the app's. CI runs the same
  script. `swift test --filter <name>` while you work.
- `.claude/skills/verify/SKILL.md`: which render or launch shows a given change, with exact commands.
- Any run of the app or a dev command: set `SNAG_SUPPORT_DIR` to a scratch folder, so the owner's
  jobs, lists and sign-ins are never touched.
- To see the app as a stranger would, name a stand-in Claude Code: `SNAG_CLAUDE=<path>` (a path with
  nothing at it is "not installed"; a script that answers `auth status --json` with
  `{"loggedIn": false}` is "signed out"). `SNAG_ADD_SCREENS=<path>:<path>` adds screenshots two seconds
  after launch. The cost go-ahead is the `costAgreed` default; don't pass `-costAgreed NO` on the
  command line when testing the go-ahead itself, or the saved answer is never read back.
- Look at what you changed. Every view has an offline render (see the README's developer commands);
  run it and open the PNG. Scroll views are swapped for stacks in these renders (`Scroller`).
- `--inspect`, `--recheck` and `--scorecard` make real Claude Code calls on the owner's account. One
  screen is cheap; a scorecard run is about 40 calls, so ask first.
- Changing `Rubric.defaultTaste` or the prompt? Run the scorecard before and after and report both.
  One run of noise is unmeasured, so a change of one or two cases proves little.

- To drive watching in a test launch without the picker, set `SNAG_WATCH_WINDOW=<window id>` (ids from `--windows`). Each new screen it sees is a paid call, so add `-screenLimit 1`.

## Rules

- Claude only ever reads the screenshot. Each call runs in an empty folder named after the job
  (`work/<job>` in Application Support, so session lists show the job, not a date) with only the
  screenshot's own folder added by `--add-dir`. Don't widen `ClaudeCLI.arguments` (tools, settings, MCP) without
  the owner saying so; the tests guard it. Snag never edits the owner's code. The hand-over is
  a prompt for the owner's own agent, which reaches Snag through its MCP server (`Snag --mcp`,
  `AgentServer.swift`): the server only reads `jobs.json`, and what an agent reports goes through the
  inbox folder for the app to take in. Work an agent asks for (`inspect_page`, `inspect_simulator`, `look_again`) goes through the
  requests folder the same way and is done by the running app (`AgentRequests.swift`, `serveInspect`,
  `serveSimulator` and `serveLookAgain` in `AppModel`), never by the server. Snag only captures a simulator
  (`simctl io screenshot`); it never launches, taps or navigates one, which is the agent's job. Don't give the server a tool that writes anywhere else, or one that lets an agent dismiss a snag or add to the
  "not a snag" list: an agent may only query, and the owner rules. Agent-requested inspections are paid calls
  nobody pressed a button for: keep them counted against the job's cap (`Job.agentScreens`), never show the
  owner a dialog for one, and never let a fresh inspection replace screens that have open snags.
- A dismissal is about one element on one job, so it is only sent back to that job's inspections
  (`NotSnagStore.lines(forJob:)`, newest `Rubric.maxNotSnagsInPrompt`). A lesson for every job is a rule
  in the taste, and only the owner adds one (`Dismissals`, Settings › Not a snag › Sum these up…). A rule
  can hide real faults: after adding any, `Snag --rulings --run` is the check, and it costs money, so ask.
- A job's house rules (`Job.houseRules`, `HouseRules.swift`) are the owner's word on what is deliberate on
  that app, sent with that job's inspections only (first `HouseRules.maxLines`). Only the owner writes
  them, in the app. A design document in the project is copied in when the owner asks and never read
  again unasked: don't make Snag follow a file, and don't give the MCP server a way to set them, since
  an agent that can write them can excuse its own faults. They can hide real faults too:
  `Snag --rulings --run --house` is the check, and it costs money, so ask.
- Snag must never run inside a coding agent's session. An app started with `open` inherits the caller's
  environment, and T3 Code force-kills every process carrying its session's variables when the session
  ends (seen in the system log: "exited due to SIGKILL | sent by T3 Code"). So the server wakes the app
  with an empty environment and the app relaunches itself clean if it finds agent markers
  (`AgentSession`). Keep both. To try the app from an agent's shell, use `SNAG_SUPPORT_DIR`, which
  switches the relaunch off.
- The owner's screenshots, scorecard cases and jobs (`jobs.json`) live in `~/Library/Application Support/Snag`,
  never in the repository.
- Releases: `VERSION`, `release-notes/<version>.md` (what people read in the update window, in his voice),
  `CHANGELOG.md` (add to "Unreleased" with any change someone would notice), `appcast.xml` (written by
  `scripts/release.sh`, never by hand). The Sparkle private key lives in the owner's Keychain (account
  "snag") and nowhere else: never export it, print it or put it in the repository. Anything that changes
  what Snag captures, keeps or sends needs PRIVACY.md changing with it.
- Nothing is committed, pushed or released without the owner's yes. `.claude/settings.json` makes Claude
  Code ask before the commands that publish or spend, and refuses those that lose work. It matches the
  text of a command only, so don't reword one to get past it: say what was blocked.
- The inspector's voice is dry and brief (`SnailLines`). Interface copy is plain: say what happens.
- He is drawn from `SnailSprite` (SnagCore): one grid per mood and step, eight steps a second, still under
  Reduce Motion. The site has its own copy in `site/src/snail.ts`. Change both together, then run
  `SNAIL_DUMP=<file> swift test --filter SnailSpriteTests` and
  `node --experimental-strip-types site/scripts/check-snail.mjs <file>`.
