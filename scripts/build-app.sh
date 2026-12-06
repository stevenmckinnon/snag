#!/bin/bash
# Builds build/Snag.app: a release build in a bundle with its icon.
#
#   scripts/build-app.sh [--release] [--no-sign]
#
# A plain run is for this Mac: native architecture, no update feed (so Sparkle is never loaded and
# the copy never offers to replace itself), build number = commit count. Signed with your Developer
# ID if you have one, so macOS keeps the Screen Recording permission from one build to the next;
# otherwise ad hoc. Set SNAG_SIGN_IDENTITY to choose an identity.
#
#   --release   what scripts/release.sh builds: universal (arm64 + x86_64), with the update feed and
#               the public half of the Sparkle key in Info.plist (Resources/sparkle-public-key.txt),
#               build number = the version (Sparkle compares it).
#   --no-sign   leave it unsigned.
set -euo pipefail
cd "$(dirname "$0")/.."

RELEASE=0
SIGN=1
for arg in "$@"; do
  case "$arg" in
    --release) RELEASE=1 ;;
    --no-sign) SIGN=0 ;;
    *) echo "unknown option: $arg" >&2; exit 64 ;;
  esac
done

VERSION="$(tr -d '[:space:]' < VERSION)"
BUNDLE_ID="uk.co.stevenmckinnon.snag"
FEED_URL="https://raw.githubusercontent.com/stevenmckinnon/snag/main/appcast.xml"
PUBLIC_KEY_FILE="Resources/sparkle-public-key.txt"
if [[ $RELEASE == 1 ]]; then
  BUILD="$VERSION"
  ARCHS=(--arch arm64 --arch x86_64)
else
  BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
  ARCHS=()
fi

# Builds the app and SnagUpdates (Sparkle's wrapper), which the app loads only when updates apply.
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | grep -v "x86_64 architecture is deprecated" || true
BINDIR="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"
BIN="$BINDIR/Snag"
[[ -x "$BIN" && -f "$BINDIR/libSnagUpdates.dylib" && -d "$BINDIR/Sparkle.framework" ]] \
  || { echo "build failed: missing Snag, libSnagUpdates.dylib or Sparkle.framework in $BINDIR" >&2; exit 1; }

APP="build/Snag.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Snag"
# Sparkle and its wrapper. The wrapper finds Sparkle through its own @loader_path rpath (both sit in
# Frameworks); the app finds the wrapper by path, so the binary itself never links Sparkle.
cp -R "$BINDIR/Sparkle.framework" "$APP/Contents/Frameworks/"
cp "$BINDIR/libSnagUpdates.dylib" "$APP/Contents/Frameworks/"
otool -l "$APP/Contents/Frameworks/libSnagUpdates.dylib" | grep "path @loader_path " >/dev/null \
  || install_name_tool -add_rpath @loader_path "$APP/Contents/Frameworks/libSnagUpdates.dylib"
# Drop rpaths that point into the build machine (they'd name its folders and mean nothing elsewhere).
for image in "$APP/Contents/MacOS/Snag" "$APP/Contents/Frameworks/libSnagUpdates.dylib"; do
  otool -l "$image" | awk '/LC_RPATH/{getline; getline; print $2}' | sort -u | while read -r rpath; do
    case "$rpath" in /Users/*|/private/*|/tmp/*|*/.build/*|/Applications/Xcode*) install_name_tool -delete_rpath "$rpath" "$image" 2>/dev/null || true ;; esac
  done
done

# Icon: draw the master, cut the sizes, pack them.
ICONSET="build/Snag.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
"$BIN" --icon-render build/icon-1024.png
for size in 16 32 128 256 512; do
  sips -z $size $size build/icon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double build/icon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Snag.icns"
rm -rf "$ICONSET"

PLIST="$APP/Contents/Info.plist"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Snag</string>
  <key>CFBundleDisplayName</key><string>Snag</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Snag</string>
  <key>CFBundleIconFile</key><string>Snag</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Steve McKinnon</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# Updates: the feed and the public half of the Sparkle signing key, for release builds only.
# Checks once a day by default (Settings › General turns that off); no system profile is sent.
if [[ $RELEASE == 1 && -s "$PUBLIC_KEY_FILE" ]]; then
  plutil -insert SUFeedURL -string "$FEED_URL" "$PLIST"
  plutil -insert SUPublicEDKey -string "$(tr -d '[:space:]' < "$PUBLIC_KEY_FILE")" "$PLIST"
  plutil -insert SUEnableAutomaticChecks -bool YES "$PLIST"
  plutil -insert SUScheduledCheckInterval -integer 86400 "$PLIST"
  plutil -insert SUEnableSystemProfiling -bool NO "$PLIST"
  plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$PLIST"
elif [[ $RELEASE == 1 ]]; then
  echo "warning: no $PUBLIC_KEY_FILE, so this build can't update itself" >&2
fi
plutil -lint "$PLIST" >/dev/null

if [[ $SIGN == 0 ]]; then
  echo "Built $APP (version $VERSION, build $BUILD), unsigned"
  exit 0
fi
IDENTITY="${SNAG_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [[ -n "$IDENTITY" ]]; then
  # Hardened runtime and a timestamp: Apple won't notarise a build without them (scripts/release.sh).
  scripts/sign-app.sh "$APP" "$IDENTITY" --timestamp
  echo "Signed with: $IDENTITY"
else
  scripts/sign-app.sh "$APP" -
  echo "Signed ad hoc (no Developer ID found)"
fi
echo "Built $APP (version $VERSION, build $BUILD)"
