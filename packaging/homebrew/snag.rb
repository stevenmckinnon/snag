# Homebrew cask for Snag. scripts/release.sh keeps version and sha256 current; scripts/publish-cask.sh
# publishes it (without this comment) to stevenmckinnon/homebrew-tap as Casks/snag.rb.
cask "snag" do
  version "0.3.2"
  sha256 "706aa4c8dcbb32cf0eec8cc211b71e358b1b4568b80a756ab02c8c036a0eea05"

  url "https://github.com/stevenmckinnon/snag/releases/download/v#{version}/Snag-#{version}.dmg"
  name "Snag"
  desc "Pixel snail who inspects app screens and lists their visual faults"
  homepage "https://thesnag.app/"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Sparkle updates it in place.
  auto_updates true
  depends_on macos: :sonoma

  app "Snag.app"

  uninstall quit: "uk.co.stevenmckinnon.snag"

  zap trash: [
    "~/Library/Application Support/Snag",
    "~/Library/Caches/uk.co.stevenmckinnon.snag",
    "~/Library/HTTPStorages/uk.co.stevenmckinnon.snag",
    "~/Library/HTTPStorages/uk.co.stevenmckinnon.snag.binarycookies",
    "~/Library/Preferences/uk.co.stevenmckinnon.snag.plist",
    "~/Library/Saved Application State/uk.co.stevenmckinnon.snag.savedState",
    "~/Library/WebKit/uk.co.stevenmckinnon.snag",
  ]
end
