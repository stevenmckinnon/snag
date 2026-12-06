# Security

Snag captures screens, sends them to Claude through your own Claude Code, and lets a coding agent you connected read the results. A bug that makes it capture, send or expose more than it says is a security problem.

## Reporting a problem

Report it privately through GitHub: [Report a vulnerability](https://github.com/stevenmckinnon/snag/security/advisories/new) (the repository's Security tab). Please don't open a public issue for it.

Report it this way if Snag:

- captured a window or screen you didn't ask it to, or kept capturing after you stopped;
- sent a screenshot, or anything else, somewhere [PRIVACY.md](PRIVACY.md) says it doesn't;
- let Claude do more during an inspection than read the one screenshot;
- let a connected agent do more than PRIVACY.md says: dismiss a snag, change house rules or settings, write outside Snag's inbox and requests folders, or run inspections past your cap or with them switched off;
- changed a file in your project;
- used a site sign-in for anything but capturing that site;
- accepted an update that wasn't properly signed, or could be made to.

Say which version (Settings › General), what you did, what happened, and how to make it happen again if you can. **Please don't attach screenshots that show anything private**; a made-up screen that shows the problem is better.

This is a one-person open-source project, so replies are best-effort, but every report is read.

## How it's kept safe

- An inspection runs your own `claude` command with one tool, reading the image, and nothing else: no shell, no edits, no web, no MCP servers, and your Claude Code settings and hooks ignored. It runs in an empty folder with only the screenshot's folder added. The tests guard those flags.
- Whatever Claude replies can only become entries in a snag list. Text in a screenshot could try to steer what he says about that screen, but there is nothing else for it to reach: no tools, no files, no network.
- The tool server for agents (`Snag --mcp`) only reads `jobs.json`. What an agent reports or asks for is written to an inbox and a requests folder, and the running app decides what to do with it. An agent can question a snag; only you can dismiss one.
- House rules are only ever written by you, in the app. A design document in your project is copied in when you ask and never read again, because an agent that can edit your project could otherwise excuse its own faults.
- Inspections an agent asks for are counted against a cap, and a page with open snags is never inspected over.
- Snag only photographs a simulator. It never launches, taps or navigates one.
- Releases are signed with a Developer ID, run with the hardened runtime and are notarised by Apple. Updates are EdDSA-signed, and the app refuses any update whose signature doesn't match the key built into it.
