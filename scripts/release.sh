#!/bin/bash
# Makes a release ready to publish, and publishes nothing:
#   dist/Snag-<version>.dmg   universal, Developer ID signed, notarised and stapled (app and image)
#   appcast.xml               a new entry for it, signed with the Sparkle key, release notes included
#   CHANGELOG.md              "Unreleased" becomes this version
#   packaging/homebrew/snag.rb  the Homebrew cask, with this version and the image's checksum
# The last three are left as changes in your working tree. What to run to publish is printed at the
# end; nothing is committed, tagged, pushed or uploaded to GitHub here. (The app and the image are
# uploaded to Apple, to be notarised.)
#
# Needs, once:
#   - a notary profile in your keychain:
#       xcrun notarytool store-credentials snag-notary --apple-id YOU@EXAMPLE.COM --team-id TEAMID
#     Any profile for the same team works: NOTARY_PROFILE=name scripts/release.sh
#   - the Sparkle signing key (Keychain account "snag") and its public half in the repository:
#       swift package resolve
#       .build/artifacts/sparkle/Sparkle/bin/generate_keys --account snag
#       .build/artifacts/sparkle/Sparkle/bin/generate_keys --account snag -p > Resources/sparkle-public-key.txt
#     Back the private key up somewhere safe and offline (generate_keys --account snag -x <file>):
#     without it, no copy already out there can ever be updated.
# Needs each time: VERSION raised, and release-notes/<version>.md (what people read in the update window).
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-snag-notary}"
VERSION="$(tr -d '[:space:]' < VERSION)"
REPO="stevenmckinnon/snag"
ACCOUNT="snag"
APP="build/Snag.app"
DMG="dist/Snag-$VERSION.dmg"
NOTES="release-notes/$VERSION.md"
KEY_FILE="Resources/sparkle-public-key.txt"
CASK="packaging/homebrew/snag.rb"
TAP_REPO="stevenmckinnon/homebrew-tap"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
fail() { echo "release: $*" >&2; exit 1; }

# Checks, before anything slow.
[[ -s "$NOTES" ]] || fail "$NOTES is missing"
[[ -s "$KEY_FILE" ]] || fail "$KEY_FILE is missing: a release without it could never update itself (see the top of this script)"
grep -qF "<sparkle:shortVersionString>$VERSION<" appcast.xml && fail "appcast.xml already has $VERSION; raise VERSION"
python3 -c "import dmgbuild" 2>/dev/null || fail "dmgbuild is missing (pip3 install --user dmgbuild); it lays out the disk image"
[[ -s "$CASK" ]] || fail "$CASK is missing"
swift package resolve >/dev/null
[[ -x "$SPARKLE_BIN/sign_update" && -x "$SPARKLE_BIN/generate_keys" ]] || fail "Sparkle's tools aren't in $SPARKLE_BIN"
[[ "$("$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -p 2>/dev/null || true)" == "$(tr -d '[:space:]' < "$KEY_FILE")" ]] \
  || fail "the Sparkle key in the Keychain (account '$ACCOUNT') doesn't match $KEY_FILE"

swift test 2>&1 | tail -1
./scripts/build-app.sh --release

pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
codesign --verify --deep --strict "$APP"
SIGNED="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIGNED" == *"Developer ID Application"* ]] || fail "not signed with a Developer ID, so it can't be notarised"
[[ "$SIGNED" == *"(runtime)"* ]] || fail "hardened runtime is missing"
[[ "$(pb CFBundleShortVersionString)" == "$VERSION" && "$(pb CFBundleVersion)" == "$VERSION" ]] || fail "the bundle's version isn't $VERSION"
[[ "$(pb SUPublicEDKey)" == "$(tr -d '[:space:]' < "$KEY_FILE")" ]] || fail "SUPublicEDKey doesn't match $KEY_FILE"
[[ "$(otool -L "$APP/Contents/MacOS/Snag")" != *Sparkle* ]] || fail "the app binary links Sparkle (it must only load it at run time)"
[[ "$(lipo -archs "$APP/Contents/MacOS/Snag")" == *x86_64* && "$(lipo -archs "$APP/Contents/MacOS/Snag")" == *arm64* ]] || fail "not a universal build"
IDENTITY="$(sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' <<<"$SIGNED" | head -1)"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# The app first, so its own ticket is stapled to it: a copy dragged out of the image then opens
# on a Mac that's offline.
echo "Sending the app to Apple to be notarised (profile: $PROFILE)…"
ditto -c -k --keepParent "$APP" "$STAGE/Snag.zip"
xcrun notarytool submit "$STAGE/Snag.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"

# The image: a blueprint window, the app beside a shortcut to Applications (scripts/make-dmg.sh).
scripts/make-dmg.sh "$APP" "$DMG"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
echo "Sending $DMG to Apple to be notarised…"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

# Signed for Sparkle (sign_update is the only tool that touches the private key; macOS may ask for
# your login password the first time), then the appcast entry, newest first.
EDSIG="$("$SPARKLE_BIN/sign_update" --account "$ACCOUNT" -p "$DMG")"
"$SPARKLE_BIN/sign_update" --account "$ACCOUNT" --verify "$DMG" "$EDSIG" >/dev/null || fail "the Sparkle signature didn't verify"
python3 - appcast.xml "$VERSION" "$(pb LSMinimumSystemVersion)" "$(stat -f %z "$DMG")" "$EDSIG" "$NOTES" "$REPO" CHANGELOG.md <<'PY'
import sys, datetime, xml.etree.ElementTree as ET
path, version, minos, size, sig, notes, repo, changelog = sys.argv[1:9]
notes_text = open(notes).read().strip()
assert "]]>" not in notes_text, "release notes can't contain ]]>"
date = datetime.datetime.now(datetime.timezone.utc)
item = f"""        <item>
            <title>{version}</title>
            <pubDate>{date.strftime('%a, %d %b %Y %H:%M:%S GMT')}</pubDate>
            <link>https://github.com/{repo}/releases/tag/v{version}</link>
            <sparkle:version>{version}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{minos}</sparkle:minimumSystemVersion>
            <description sparkle:format="markdown"><![CDATA[{notes_text}
]]></description>
            <enclosure url="https://github.com/{repo}/releases/download/v{version}/Snag-{version}.dmg" length="{size}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
        </item>
"""
text = open(path).read()
marker = "        <title>Snag</title>\n"
assert marker in text, "appcast.xml has no <title>Snag</title> line"
text = text.replace(marker, marker + item, 1)
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
first = ET.fromstring(text).find("channel/item")
assert first.findtext("sparkle:shortVersionString", namespaces=ns) == version
open(path, "w").write(text)

log = open(changelog).read()
heading = "## Unreleased\n"
if heading in log:
    log = log.replace(heading, f"{heading}\n## {version} ({date.strftime('%Y-%m-%d')})\n", 1)
    open(changelog, "w").write(log)
PY

# The Homebrew cask: this version and this image's checksum.
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
sed -i '' -E "s/^  version \"[^\"]*\"/  version \"$VERSION\"/; s/^  sha256 \"[^\"]*\"/  sha256 \"$SHA\"/" "$CASK"
grep -q "sha256 \"$SHA\"" "$CASK" && grep -q "version \"$VERSION\"" "$CASK" || fail "couldn't update $CASK"

# A copy under a name that doesn't change, so the site's button (…/releases/latest/download/Snag.dmg)
# always downloads the newest image. The appcast and the cask name the versioned one.
LATEST="dist/Snag.dmg"
cp "$DMG" "$LATEST"

cat <<DONE

Made $DMG (and $LATEST, the same image for the site's download button), and added $VERSION to appcast.xml, CHANGELOG.md and $CASK. Nothing is published.
To publish, one step at a time. The appcast goes live when the pull request is merged, so the checks
must have passed and the image must be up first.
1. Put the changes on a branch and open a pull request:
  git switch -c release-$VERSION
  git add VERSION appcast.xml CHANGELOG.md $CASK $NOTES && git commit -m "Release $VERSION"
  git push -u origin release-$VERSION
  gh pr create --repo $REPO --base main --head release-$VERSION --title "Release $VERSION" --body-file $NOTES
2. Wait for its checks to pass (if it says there are none yet, run it again in a moment):
  gh pr checks release-$VERSION --repo $REPO --watch
3. Tag that commit and put the image up:
  git tag -a v$VERSION -m "Snag $VERSION" && git push origin v$VERSION
  gh release create v$VERSION "$DMG" "$LATEST" --repo $REPO --title "Snag $VERSION" --notes-file $NOTES --verify-tag
4. Merge, which offers the update to everyone. A merge commit, not a squash, so the tag stays in main's history:
  gh pr merge release-$VERSION --repo $REPO --merge
  git switch main && git pull --ff-only
Then the Homebrew tap ($TAP_REPO), so \`brew upgrade\` offers it: Casks/snag.rb there becomes
$CASK without its header comment:
  scripts/publish-cask.sh
Then the site, which shows the version beside its download button:
  (cd site && npm run deploy)
DONE
