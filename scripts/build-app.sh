#!/bin/bash
# Builds build/Snag.app: a release build in a bundle with its icon.
# Signed with your Developer ID if you have one, so macOS keeps the Screen Recording permission from
# one build to the next; otherwise signed ad hoc. Set SNAG_SIGN_IDENTITY to choose an identity.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN=".build/release/Snag"
APP="build/Snag.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Snag"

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

VERSION="$(cat VERSION 2>/dev/null || echo 0.2.0)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Snag</string>
  <key>CFBundleDisplayName</key><string>Snag</string>
  <key>CFBundleIdentifier</key><string>com.stevemckinnon.snag</string>
  <key>CFBundleExecutable</key><string>Snag</string>
  <key>CFBundleIconFile</key><string>Snag</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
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

IDENTITY="${SNAG_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [ -n "$IDENTITY" ]; then
  # Hardened runtime and a timestamp: Apple won't notarise a build without them (scripts/release.sh).
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP" >/dev/null 2>&1 && echo "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 && echo "Signed ad hoc (no Developer ID found)"
fi
echo "Built $APP"
