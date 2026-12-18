# Snag and your privacy

Snag is a Mac app that looks at screenshots of your app or site and lists visual faults. It works on your Mac, and it is careful about what leaves it. This page says what it captures, what it keeps, and what it sends anywhere.

## The short version

- Snag has no accounts, no analytics and no crash reporting. Nothing is sent to its developer.
- An inspection sends **one screenshot and Snag's instructions to Claude**, through the **Claude Code command you installed and signed in to yourself**, under your own Claude account. That is the only place a screenshot goes.
- Nothing is captured until you ask: you click him, add a file, give him a page, or let a connected agent ask on your behalf (which you can switch off).
- Released copies make one network connection of their own: a **daily update check** against a public list on GitHub. You can turn it off.
- Snag never edits your code.

## What Snag captures

- **A window you chose to watch** (a simulator, one of your Mac apps, a browser window). macOS asks for the Screen Recording permission first. He captures that window only, when you click him. If you turn on "Inspect every new screen by himself" in Settings, he looks at that window twice a second to tell when the screen changes, and keeps and sends only the new screens, up to your limit.
- **Screenshots you give him**: files or folders you choose or drop on the window.
- **Web pages you give him**: he loads the address in a web view of his own (WebKit), at the sizes you pick, and photographs the page. Those are ordinary web requests to that site. If you ask for the sitemap he fetches that too. If you signed in to a site through File › Sign In to a Site, its cookies are kept in Snag's own web storage (not your browser's) and used for captures of that site; File › Sign Out of All Sites removes them.
- **Running simulators**: one screenshot of each, taken with Xcode's `simctl`. He never launches, taps or navigates one.

A screenshot shows whatever was on that screen, including any personal data in it. Don't inspect a screen you wouldn't send to Claude.

## What is sent to Claude, and when

Each of these runs your installed `claude` command once, in a restricted mode: it may read the one image and nothing else (no shell, no file edits, no web, no MCP servers), your Claude Code settings and hooks are ignored, and the session isn't saved to your history. The exact flags are at the top of `Sources/SnagCore/ClaudeCLI.swift`.

- **An inspection** (one per screen): the screenshot; Snag's instructions and your "What's a snag" list; that job's house rules, if you wrote any; that job's most recent "Not a snag" rulings (at most 15), so he doesn't raise them again.
- **Look again** (one per screen): a new capture of the screen, and the titles and details of the snags being checked.
- **Sum these up** (Settings › Not a snag, only when you press it): the text of what you dismissed. No images.
- **Import from a design document** (house rules, only when you press it, and only for a long document): the text of that file, up to 60,000 characters. No images.
- **Marking him against your decisions** (`Snag --rulings --run` and `--scorecard`, developer commands you run yourself): the kept screenshots again, and your own words about each fault.

At launch Snag also runs `claude auth status` to see whether Claude Code is signed in. It reads the answer; nothing of yours is sent. If Claude Code isn't in any of the usual folders, Snag asks your own shell where it is (it runs your login shell once with `command -v claude`, which reads your shell's startup files as opening Terminal does) and keeps only the path.

Anthropic's handling of what is sent is covered by the terms and privacy policy of your Claude account, the same as when you use Claude Code in Terminal. Each call is paid for by that account.

## Coding agents

If you connect a coding agent (Settings › Agents), it starts Snag as a local tool server (`Snag --mcp`) on your Mac. Through it the agent can read your jobs, their open snags and their screenshots, report what it fixed, question a snag, and ask him to inspect a page or a running simulator and to check its fixes. Those inspections are the same paid Claude calls, counted against a cap you set, and Settings › Agents can turn them off. The agent can't dismiss a snag, change your house rules or settings, or make Snag write anywhere but its own inbox and requests folders. What the agent itself sends to its own provider (it can see those snags and screenshots) is that agent's business, under its terms.

## Update checks

Released copies of Snag use [Sparkle](https://sparkle-project.org) to keep themselves up to date.

- **What happens:** about once a day (and when you choose Check for Updates…), Snag downloads `https://raw.githubusercontent.com/stevenmckinnon/snag/main/appcast.xml`, a short public list of releases. If there's a newer version and you agree, it downloads that release's disk image from GitHub.
- **What's sent:** an ordinary web request. Like any download, GitHub sees your IP address and a user agent naming the app and its version. Sparkle's optional system profile (Mac model, macOS version and so on) is switched **off**. Nothing about your jobs, screenshots or settings is sent.
- **What's kept:** whether automatic checks are on and when it last checked, in the app's preferences, and a downloaded update in `~/Library/Caches/uk.co.stevenmckinnon.snag` until it's installed.
- **Safety:** every update is signed with the project's own EdDSA key, and Snag refuses one whose signature doesn't match the key built into it. The new version must also be signed with the same Developer ID.
- **Turning it off:** Settings › General › "Check for updates automatically". Copies you build yourself never check.

## What Snag keeps, and where

All of it stays on your Mac, in your user account:

| What | Where |
| --- | --- |
| Jobs: their screens, snags (his and any you raise yourself), your rulings on them, house rules, project folder, each sign-off (its date and counts), and for each screen a fingerprint (SHA-256) of its screenshot as he last saw it | `~/Library/Application Support/Snag/jobs.json` |
| A copy of a jobs, "Not a snag" or rulings file as it was, kept before Snag saves over one it couldn't fully read | beside that file, named like `jobs unreadable <date>.json` |
| A lock file, so two copies of Snag don't write the same jobs (empty) | `~/Library/Application Support/Snag/Snag.lock` |
| Screens he captured himself (watched windows, web pages, simulators) | `~/Library/Application Support/Snag/captures/` |
| "Not a snag" rulings | `~/Library/Application Support/Snag/not-snags.json` |
| Every Fixed, Not a snag and snag you added yourself, each with a copy of the screenshot it was decided on (a screen captured again after a fix is a second copy) | `~/Library/Application Support/Snag/rulings/` |
| What agents reported and asked for (a report Snag couldn't read is moved to `inbox/unreadable/`) | `~/Library/Application Support/Snag/inbox/` and `requests/` |
| Empty working folders for Claude calls, the last job sheet, the hand-over script | the same folder (`work/`, `job-sheet.md`, `Hand to Claude Code.command`) |
| Your "What's a snag" list, once you change it | `~/Library/Application Support/Snag/taste.md` |
| Settings, and Sparkle's update settings | the app's preferences (`~/Library/Preferences/uk.co.stevenmckinnon.snag.plist`) |
| Site sign-ins | Snag's own WebKit storage (`~/Library/WebKit/uk.co.stevenmckinnon.snag`, `~/Library/HTTPStorages/uk.co.stevenmckinnon.snag`) |

**Reports.** File › Export Report… writes one HTML file where you choose and nowhere else. It holds downscaled copies of the job's screenshots, every snag's text, and any web address or simulator name kept with a screen. It loads nothing from the web when opened. Who sees it after that is up to you.

Screenshots you added from your own files stay where they are; Snag keeps their paths. Deleting a job removes it from `jobs.json`. To remove everything Snag has kept, delete the `Snag` folder, the preferences file and the two WebKit folders.
