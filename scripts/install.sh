#!/bin/bash
# Builds Snag and puts it in /Applications, replacing the copy there. Quit Snag first.
# `scripts/install.sh --built` installs build/Snag.app as it is (after scripts/release.sh, the notarised build).
# If Claude Code is installed, points its "snag" MCP entry (every project) at the installed app.
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -f "^/Applications/Snag.app/Contents/MacOS/Snag$" >/dev/null; then
  echo "The Snag in Applications is open. Quit it and run this again." >&2
  exit 1
fi
[ "${1:-}" = "--built" ] && [ -d build/Snag.app ] || ./scripts/build-app.sh
rm -rf /Applications/Snag.app
cp -R build/Snag.app /Applications/Snag.app
echo "Installed /Applications/Snag.app"

if command -v claude >/dev/null; then
  claude mcp remove --scope user snag >/dev/null 2>&1 || true
  claude mcp add --scope user snag -- /Applications/Snag.app/Contents/MacOS/Snag --mcp >/dev/null
  echo "Claude Code's snag entry now runs /Applications/Snag.app"
fi
