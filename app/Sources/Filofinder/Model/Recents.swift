import Foundation

/// Folders the user opened lately. Search ranks them first.
enum Recents {
    private static let key = "recentFolders"
    private static var paths: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []

    static var all: [String] { paths }

    static func note(_ path: String) {
        guard path.hasPrefix("/"), path != "/", Packed.place(path) == nil else { return }
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > 60 { paths.removeLast(paths.count - 60) }
        UserDefaults.standard.set(paths, forKey: key)
    }
}
