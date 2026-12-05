import AppKit

/// Things that can be cleared without losing anything of the user's:
/// caches and build leftovers that are made again when needed, logs, and
/// installers already used. A fixed list of well-known places; nothing
/// is guessed. Clearing means moving to the Trash, after a look.
enum Cleanup {
    struct Item: Equatable {
        let id: String
        let title: String
        /// What it is and what clearing it costs, in one line.
        let detail: String
        /// What would go to the Trash.
        let paths: [String]
        let bytes: Int64
    }

    private static func children(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 != ".DS_Store" }.map { dir + "/" + $0 }
    }

    private static func size(_ path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return Int64(Storage.onDisk(path) ?? 0) }
        return Int64(IndexService.shared.store.folderSize(path: path)?.disk ?? 0)
    }

    /// What could be cleared now, biggest first. Reads the index and the
    /// disk: off the main thread. Items under `minBytes` are left out.
    static func items(home: String, minBytes: Int64 = 1_000_000, now: Date = Date()) -> [Item] {
        let library = home + "/Library"
        var out: [Item] = []
        func add(_ id: String, _ title: String, _ detail: String, _ paths: [String]) {
            let present = paths.filter { FileManager.default.fileExists(atPath: $0) }
            let bytes = present.reduce(Int64(0)) { $0 + size($1) }
            if !present.isEmpty, bytes >= minBytes { out.append(Item(id: id, title: title, detail: detail, paths: present, bytes: bytes)) }
        }
        add("caches", "App caches", "Apps make these again as they need them", children(library + "/Caches"))
        add("derived", "Xcode build files", "Rebuilt the next time a project is built", children(library + "/Developer/Xcode/DerivedData"))
        add("devicesupport", "Xcode device support", "Downloaded again when a device is connected", children(library + "/Developer/Xcode/iOS DeviceSupport"))
        add("simcaches", "Simulator caches", "Made again when a simulator runs", children(library + "/Developer/CoreSimulator/Caches"))
        add("npm", "npm cache", "Packages are downloaded again when needed", [home + "/.npm/_cacache"])
        add("cargo", "Cargo downloads", "Crates are downloaded again when needed", [home + "/.cargo/registry/cache", home + "/.cargo/registry/src"])
        add("gradle", "Gradle caches", "Downloaded again on the next build", [home + "/.gradle/caches"])
        add("logs", "Logs", "Records apps keep of what they did", children(library + "/Logs"))
        // Disk images and installer packages that have sat in Downloads for a month.
        let month = now.addingTimeInterval(-30 * 86_400)
        let installers = children(home + "/Downloads").filter { path in
            guard ["dmg", "pkg"].contains((path as NSString).pathExtension.lowercased()) else { return false }
            let added = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey]))
            return (added?.addedToDirectoryDate ?? added?.contentModificationDate ?? now) < month
        }
        add("installers", "Old installers in Downloads", "Disk images and packages downloaded over a month ago", installers)
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Moves the items' files to the Trash. Returns the bytes that went
    /// (what emptying the Trash will then free) and what could not be moved.
    static func clear(_ items: [Item]) -> (bytes: Int64, trashed: [String], errors: [String]) {
        var bytes: Int64 = 0
        var trashed: [String] = []
        var errors: [String] = []
        for item in items {
            for path in item.paths {
                let before = size(path)
                do {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
                    if let to = out?.path {
                        TrashBook.record(trashed: to, original: path)
                        trashed.append(to)
                    }
                    bytes += before
                } catch {
                    errors.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        return (bytes, trashed, errors)
    }
}
