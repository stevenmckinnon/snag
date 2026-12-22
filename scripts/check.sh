#!/bin/bash
# Everything that has to pass before a pull request. CI runs this same script.
#   - the tests
#   - the site type-checks and builds
#   - the site's snail matches the app's
# Makes no Claude Code calls and touches nobody's jobs. Needs Node 22.12 or later for the site.
# The tests and the site build run side by side; a log is printed only if its check fails.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
export SNAG_SUPPORT_DIR="$WORK/support"
FAILED=()

report() { # name, exit status, log
  if [[ "$2" == 0 ]]; then echo "ok      $1"; return; fi
  echo "FAILED  $1"; tail -n 80 "$3"; FAILED+=("$1")
}

site() {
  cd site || return 1
  # Install only when there is nothing installed, or the lock file has changed since.
  if [[ ! -e node_modules/.package-lock.json || package-lock.json -nt node_modules/.package-lock.json ]]; then
    npm ci --no-audit --no-fund || return 1
  fi
  npm run build
}

SNAIL_DUMP="$WORK/snail.json" swift test --parallel > "$WORK/tests.log" 2>&1 & TESTS=$!
(site) > "$WORK/site.log" 2>&1 & SITE=$!
wait "$TESTS"; report "tests" $? "$WORK/tests.log"
wait "$SITE"; report "site build" $? "$WORK/site.log"

node --experimental-strip-types site/scripts/check-snail.mjs "$WORK/snail.json" > "$WORK/snail.log" 2>&1
report "site snail matches the app's" $? "$WORK/snail.log"

if (( ${#FAILED[@]} )); then echo "${#FAILED[@]} failed"; exit 1; fi
echo "All checks passed"
