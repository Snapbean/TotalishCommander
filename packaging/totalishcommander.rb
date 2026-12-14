# Template for Casks/totalishcommander.rb in Snapbean/homebrew-tap; .github/workflows/release.yml
# fills in @VERSION@ and @SHA256@ and pushes it there.
cask "totalishcommander" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/Snapbean/TotalishCommander/releases/download/v#{version}/TotalishCommander-#{version}.zip"
  name "TotalishCommander"
  desc "Keyboard-first, two-panel file manager"
  homepage "https://github.com/Snapbean/TotalishCommander"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "TotalishCommander.app"

  zap trash: [
    "~/Library/Application Support/TotalishCommander",
    "~/Library/Preferences/dev.totalish.commander.plist",
    "~/Library/Saved Application State/dev.totalish.commander.savedState",
  ]
end
