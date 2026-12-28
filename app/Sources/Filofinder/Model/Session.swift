import Foundation

/// The tabs that were open, so that they are there again after the app is opened the next time.
struct SessionWindow: Codable, Equatable {
    struct Place: Codable, Equatable {
        var path: String
        /// Where Back leads, the last of them.
        var back: [String] = []
    }
    /// The tabs that are not pinned (pinned ones are remembered by themselves).
    var tabs: [Place]
    /// The folder in front, and in the second pane when the window is split.
    var front: Int
    /// Counted with the pinned tabs before the others, like `front`.
    var split: Int?
}

enum Sessions {
    static var reopens: Bool {
        get { UserDefaults.standard.object(forKey: "reopenTabs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "reopenTabs") }
    }

    private static let key = "openWindows"
    private static var written: Data?

    static func load() -> [SessionWindow] {
        guard reopens, let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SessionWindow].self, from: data)) ?? []
    }

    /// Written while the app runs, not only when it quits: a crash or a restart keeps the tabs too.
    static func save(_ windows: [SessionWindow]) {
        guard !windows.isEmpty, let data = try? JSONEncoder().encode(windows), data != written else { return }
        written = data
        UserDefaults.standard.set(data, forKey: key)
    }

    /// Posted when tabs were opened, closed, moved to another folder…
    static let changed = Notification.Name("FilofinderTabsChanged")
}
