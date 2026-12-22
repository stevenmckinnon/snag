---
name: verify
description: Check a change to Snag by running it and looking at the result. Use before committing a change to the app, the MCP server or the site, or when asked to verify one.
---

# Verify a change to Snag

Done means `scripts/check.sh` passes, you have looked at the part that changed, and you have tried one
thing that should fail. Show the owner the picture or output, not just a statement that it works.

Keep the owner's data and money out of it. Point both variables at throwaway paths for every command
below: the first keeps their jobs and sign-ins out, the second stands in for a Claude Code that isn't
installed, so nothing can make a paid call. Shell variables don't last between separate tool calls, so
set them in the same call as the commands that use them.

```sh
export SNAG_SUPPORT_DIR="$(mktemp -d)" SNAG_CLAUDE=/nonexistent
swift build && SNAG=.build/debug/Snag
$SNAG --sample-render "$SNAG_SUPPORT_DIR/shot.png"    # a screenshot to work with
```

## Pick what shows the change

| Changed | Run, then open the PNG |
| - | - |
| Main window | `$SNAG --render out.png "$SNAG_SUPPORT_DIR/shot.png"`, with `--state` and `--size` as in the README |
| Perch | `$SNAG --perch-render out.png` |
| Window picker | `$SNAG --picker-render out.png` |
| Web page sheet | `$SNAG --web-sheet out.png` |
| House rules sheet | `$SNAG --house-sheet out.png` |
| Settings, Agents | `$SNAG --agents-render out.png` |
| Web capture | `$SNAG --web https://example.com --sizes phone,desktop --out <folder>` |
| MCP server | pipe JSON-RPC lines into `$SNAG --mcp` and read the replies |
| Site | `cd site && npm run dev`, then look at phone and desktop widths |

Write PNGs to that scratch folder (`"$SNAG_SUPPORT_DIR/out.png"`), not the repository. Render the states next to the one you changed too.

For behaviour a render can't show, launch the app. It opens a window on the owner's screen, so quit it
when you're done:

```sh
SNAG_ADD_SCREENS="$SNAG_SUPPORT_DIR/shot.png" $SNAG
```

For the signed-out state, make `SNAG_CLAUDE` a script that prints `{"loggedIn": false}`.

## What needs the owner's yes

Checking real inspections (`--inspect`, `--recheck`) means unsetting `SNAG_CLAUDE`, and each screen is a
paid call. `--scorecard` and `--rulings --run` are many calls. If the change is to the prompt or the
default taste, say that it hasn't been measured and ask.
