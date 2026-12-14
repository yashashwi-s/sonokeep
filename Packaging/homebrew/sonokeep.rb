cask "sonokeep" do
  version "1.1.0"
  sha256 :no_check

  url "https://github.com/yashashwi-s/sonokeep/releases/download/v#{version}/SonoKeep-#{version}-Universal.dmg",
      verified: "github.com/yashashwi-s/sonokeep/"
  name "SonoKeep"
  desc "Native macOS local music library manager and bit-perfect audiophile player"
  homepage "https://sonokeep.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "SonoKeep.app"

  zap trash: [
    "~/Library/Application Support/SonoKeep",
    "~/Library/Caches/audio.sonokeep.mac",
    "~/Library/Preferences/audio.sonokeep.mac.plist",
    "~/Library/Saved Application State/audio.sonokeep.mac.savedState",
  ]
end
