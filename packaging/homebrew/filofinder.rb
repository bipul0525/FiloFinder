# Homebrew cask. Lives in the tap repo github.com/bipul0525/homebrew-tap as Casks/filofinder.rb.
# On each release, update `version` and `sha256` (the DMG line in SHA256SUMS).
cask "filofinder" do
  version "0.5.0"
  sha256 "7f7f8c44a54934e1771abfce5c3f93ac924728f513cfc8df090eb9ed14a015ab"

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
