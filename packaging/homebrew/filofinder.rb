# Homebrew cask. Lives in the tap repo github.com/bipul0525/homebrew-tap as Casks/filofinder.rb.
# On each release, update `version` and `sha256` (the DMG line in SHA256SUMS).
cask "filofinder" do
  version "0.1.3"
  sha256 "78559883989c0543ea08995e8a462061a7304141b4faffc617c333ae8119a5a6"

  url "https://github.com/bipul0525/FiloFinder/releases/download/v#{version}/Filofinder-#{version}.dmg"
  name "FiloFinder"
  desc "Fast, free, open-source Finder alternative with cut & paste and split view"
  homepage "https://github.com/bipul0525/FiloFinder"

  auto_updates true
  depends_on macos: ">= :ventura"

  app "Filofinder.app"

  # Not notarised (no paid Apple account): remove the download quarantine.
  postflight do
    system_command "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "#{appdir}/Filofinder.app"]
  end

  zap trash: [
    "~/Library/Preferences/app.filofinder.plist",
    "~/Library/Caches/app.filofinder",
    "~/Library/Application Support/Filofinder",
  ]
end
