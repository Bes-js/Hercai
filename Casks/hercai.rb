cask "hercai" do
  version "1.0.0"
  sha256 :no_check # Automatically pinned to the release DMG SHA-256 by .github/workflows/release.yml

  url "https://github.com/Bes-js/Hercai/releases/download/v#{version}/Hercai-#{version}-macOS-arm64.dmg",
      verified: "github.com/Bes-js/Hercai/"
  name "Hercai"
  desc "Open-source native macOS voice & desktop AI assistant"
  homepage "https://github.com/Bes-js/Hercai"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "Hercai.app"

  caveats <<~EOS
    Hercai requires macOS Accessibility, Screen Recording, and Microphone permissions.
    Launch Hercai once from Applications to complete the interactive setup wizard.

    If macOS warns about an unsigned build on local releases, run:
      xattr -dr com.apple.quarantine /Applications/Hercai.app
  EOS

  zap trash: [
    "~/Library/Application Support/Hercai",
    "~/Library/Preferences/com.Bes-js.Hercai.plist",
    "~/.hercai",
  ]
end
