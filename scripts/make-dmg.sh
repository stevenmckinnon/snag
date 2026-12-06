#!/usr/bin/env bash
# Builds the styled installer disk image:
#
#   scripts/make-dmg.sh <path to Snag.app> <output.dmg>
#
# A blueprint window with the app on the left and an Applications link on the right, volume name
# "Snag", the app's icon as the volume icon. Needs dmgbuild (pip3 install --user dmgbuild), a tool
# for making the image only: nothing of it ships in the app. The layout is packaging/dmg/settings.py;
# the background is drawn by `Snag --dmg-background-render` (Sources/Snag/DMGBackground.swift).
# Signing and notarising the image is release.sh's job.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-}"; OUT="${2:-}"
[[ -d "$APP" && -n "$OUT" ]] || { echo "usage: scripts/make-dmg.sh <Snag.app> <output.dmg>" >&2; exit 64; }
python3 -c "import dmgbuild" 2>/dev/null || { echo "dmgbuild is missing. Install it with: pip3 install --user dmgbuild" >&2; exit 1; }
[[ -f packaging/dmg/background.png && -f "packaging/dmg/background@2x.png" ]] \
  || { echo "packaging/dmg/background.png is missing (see packaging/dmg/settings.py)" >&2; exit 1; }

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
python3 -m dmgbuild -s packaging/dmg/settings.py -D app="$APP" -D root="$PWD" "Snag" "$OUT"
hdiutil verify "$OUT" >/dev/null
