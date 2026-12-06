#!/bin/bash
# Signs Snag.app inside out, every piece with the hardened runtime:
#   Sparkle's XPC services, Autoupdate, Updater.app, Sparkle.framework, libSnagUpdates.dylib, the app.
#
#   scripts/sign-app.sh <app> <identity | -> [--timestamp]
#
# <identity> is a codesigning identity's name or SHA-1, or - for ad hoc. --timestamp asks Apple for
# a secure timestamp (needed for notarisation).
set -euo pipefail

APP="${1:?usage: scripts/sign-app.sh <app> <identity|-> [--timestamp]}"
ID="${2:?usage: scripts/sign-app.sh <app> <identity|-> [--timestamp]}"
TS="--timestamp=none"
[[ "${3:-}" == "--timestamp" ]] && TS="--timestamp"
[[ -d "$APP/Contents/MacOS" ]] || { echo "sign-app: not an app: $APP" >&2; exit 64; }

sign() {
  local out
  out="$(codesign --force --options runtime "$TS" --sign "$ID" "$@" 2>&1)" || { echo "$out" >&2; return 1; }
}

FW="$APP/Contents/Frameworks"
if [[ -d "$FW/Sparkle.framework" ]]; then
  SPARKLE="$FW/Sparkle.framework/Versions/B"
  # The Downloader keeps its own entitlements (network client); the rest have none.
  for xpc in "$SPARKLE"/XPCServices/*.xpc; do
    [[ -e "$xpc" ]] && sign --preserve-metadata=entitlements "$xpc"
  done
  sign "$SPARKLE/Autoupdate"
  sign "$SPARKLE/Updater.app"
  sign "$FW/Sparkle.framework"
fi
[[ -f "$FW/libSnagUpdates.dylib" ]] && sign "$FW/libSnagUpdates.dylib"
sign "$APP"
codesign --verify --deep --strict "$APP"
