#!/usr/bin/env bash
# Publishes the Homebrew cask: Casks/snag.rb in stevenmckinnon/homebrew-tap becomes
# packaging/homebrew/snag.rb, without its header comment. Run it after a release is out (the cask
# names that release's disk image and its checksum).
#
#   scripts/publish-cask.sh [--dry-run]
#
# Checks first that the image the cask names can be downloaded and matches the checksum, so a cask
# that can't install is never published. Needs gh, signed in with push access to the tap.
set -euo pipefail
cd "$(dirname "$0")/.."

CASK="packaging/homebrew/snag.rb"
TAP_REPO="stevenmckinnon/homebrew-tap"
DRY=0; [[ "${1:-}" == "--dry-run" ]] && DRY=1
fail() { echo "publish-cask: $*" >&2; exit 1; }

VERSION="$(sed -n 's/^  version "\(.*\)"/\1/p' "$CASK")"
SHA="$(sed -n 's/^  sha256 "\(.*\)"/\1/p' "$CASK")"
[[ -n "$VERSION" && ${#SHA} == 64 ]] || fail "couldn't read version and sha256 from $CASK"
URL="https://github.com/stevenmckinnon/snag/releases/download/v$VERSION/Snag-$VERSION.dmg"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
echo "Checking ${URL}"
curl -fsSL -o "$WORK/Snag.dmg" "$URL" || fail "$URL can't be downloaded: is $VERSION released?"
[[ "$(shasum -a 256 "$WORK/Snag.dmg" | cut -d' ' -f1)" == "$SHA" ]] || fail "the released image doesn't match the cask's sha256"

# The cask as published: everything from the `cask` line on.
sed -n '/^cask "snag" do$/,$p' "$CASK" > "$WORK/snag.rb"
[[ -s "$WORK/snag.rb" ]] || fail "no cask block in $CASK"
ruby -c "$WORK/snag.rb" >/dev/null || fail "$CASK isn't valid Ruby"

if [[ $DRY == 1 ]]; then
  echo "Dry run: would publish this as Casks/snag.rb in $TAP_REPO:"; cat "$WORK/snag.rb"; exit 0
fi
gh repo clone "$TAP_REPO" "$WORK/tap" -- --depth 1 --quiet
cp "$WORK/snag.rb" "$WORK/tap/Casks/snag.rb"
cd "$WORK/tap"
if git diff --quiet && [[ -z "$(git status --porcelain)" ]]; then echo "The tap already has Snag $VERSION."; exit 0; fi
git add Casks/snag.rb
git commit --quiet -m "snag $VERSION"
git push --quiet origin HEAD
echo "Published Snag $VERSION to $TAP_REPO. Install with: brew install --cask stevenmckinnon/tap/snag"
