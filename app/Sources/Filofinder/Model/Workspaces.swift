import Foundation

/// A named set of tabs to come back to ("Client work", "Photos").
struct Workspace: Codable, Equatable {
    var name: String
    var tabs: [String]
    /// The tab that was in front.
    var active: Int
    /// The second pane's folder, if the window was split.
    var split: String?
}

enum Workspaces {
    private static let key = "workspaces"

    static var all: [Workspace] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Workspace].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func save(_ workspace: Workspace) {
        var list = all.filter { $0.name != workspace.name }
        list.append(workspace)
        all = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func remove(_ name: String) { all = all.filter { $0.name != name } }
}
