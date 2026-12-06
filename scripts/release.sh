#!/bin/bash
# Makes dist/Snag-<version>.dmg: a Developer ID signed, notarised, stapled disk image that opens
# cleanly on another Mac. It uploads the image to Apple to be notarised and publishes nothing.
#
# Needs a notary profile in your keychain, made once with:
#   xcrun notarytool store-credentials snag-notary --apple-id YOU@EXAMPLE.COM --team-id TEAMID
# Any profile for the same team works: NOTARY_PROFILE=name scripts/release.sh
# The version comes from a VERSION file (0.2.0 without one).
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-snag-notary}"
VERSION="$(cat VERSION 2>/dev/null || echo 0.2.0)"
APP="build/Snag.app"
DMG="dist/Snag-$VERSION.dmg"

swift test 2>&1 | tail -1
./scripts/build-app.sh

codesign --verify --deep --strict "$APP"
DETAILS="$(codesign -dv "$APP" 2>&1)"
[[ "$DETAILS" == *"Developer ID Application"* || "$(codesign -dvv "$APP" 2>&1)" == *"Developer ID Application"* ]] \
  || { echo "Not signed with a Developer ID, so it can't be notarised." >&2; exit 1; }
[[ "$DETAILS" == *"(runtime)"* ]] || { echo "Hardened runtime is missing." >&2; exit 1; }
IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -1)"

# A plain image: the app beside a shortcut to Applications.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/Snag.app"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
rm -f "$DMG"
hdiutil create -volname "Snag" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --sign "$IDENTITY" --timestamp "$DMG"

echo "Sending $DMG to Apple to be notarised (profile: $PROFILE)…"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"
echo "Made $DMG"
