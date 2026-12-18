import AppKit

/// Which FiloFinder this is: the released app, or one built from source on this Mac.
enum BuildInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    /// The commit a local build was made from, with "+" for uncommitted changes. Nil in a release.
    static let localBuild = Bundle.main.object(forInfoDictionaryKey: "FFLocalBuild") as? String

    /// "FiloFinder 0.2.5", or "FiloFinder 0.2.5 · Local build" (the commit is in the tooltip: the sidebar is narrow).
    static var label: String {
        "FiloFinder \(version)" + (localBuild == nil ? "" : " · Local build")
    }

    static var tip: String {
        guard let localBuild else { return "FiloFinder \(version)" }
        return "Built from source on this Mac, from commit \(localBuild.replacingOccurrences(of: "+", with: ""))"
            + (localBuild.hasSuffix("+") ? " with changes that are not committed." : ".") + " This is not the installed app."
    }

    /// A local build is marked on its Dock icon too.
    static func markDock() {
        if localBuild != nil { NSApp.dockTile.badgeLabel = "Local" }
    }
}
