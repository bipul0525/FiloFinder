import AppKit

/// One place files live: the Mac's own disk or a drive (connected, or
/// remembered from when it was).
struct StoragePlace: Equatable {
    /// The id of its index (see `IndexService`).
    let id: String
    let name: String
    let symbol: String
    /// Where it is, or was last, mounted.
    let root: String
    let capacity: Int64
    let available: Int64
    let online: Bool
    /// Its files are in the index, so what is on it can be looked through.
    let indexed: Bool
    let isMac: Bool
    /// "last seen 3 days ago" for a drive that is not connected.
    let lastSeen: String

    var used: Int64 { max(0, capacity - available) }
}

/// What the Storage page shows: every place, how full it is, what fills it.
enum Storage {
    struct Segment {
        let title: String
        let bytes: Int64
        let color: NSColor
        /// The folder to look into when it is clicked.
        let path: String?
    }

    struct Area {
        let title: String
        let path: String
        let bytes: Int64
    }

    /// Main thread.
    static func places() -> [StoragePlace] {
        let registry = DriveRegistry.shared
        let service = IndexService.shared
        let indexed = Set(service.store.volumes().map(\.id))
        var out: [StoragePlace] = []
        for drive in registry.drives {
            let online = registry.isConnected(drive.id)
            if drive.kind == .startup {
                guard online else { continue }
                out.insert(StoragePlace(id: service.boot.id, name: drive.name, symbol: "internaldrive", root: service.boot.root,
                                        capacity: drive.capacity, available: drive.available, online: true,
                                        indexed: service.bootState.isUsable, isMac: true, lastSeen: ""), at: 0)
                continue
            }
            guard online || drive.indexed else { continue }
            let symbol = !online ? "externaldrive.badge.xmark" : drive.kind == .network ? "network" : drive.kind == .external ? "externaldrive" : "internaldrive"
            out.append(StoragePlace(id: drive.id, name: drive.name, symbol: symbol, root: drive.root, capacity: drive.capacity,
                                    available: drive.available, online: online, indexed: indexed.contains(drive.id), isMac: false,
                                    lastSeen: online ? "" : service.lastSeenText(drive.id)))
        }
        return out
    }

    /// The Mac's disk split by where things are. Reads the index: any thread.
    /// `used` is what the disk reports as used; what the named folders do
    /// not account for is "Other" (other users, snapshots, swap).
    static func macSegments(root: String, home: String, used: Int64) -> [Segment] {
        let store = IndexService.shared.store
        func size(_ paths: [String]) -> Int64 { paths.reduce(0) { $0 + Int64(store.folderSize(path: $1)?.disk ?? 0) } }
        func at(_ base: String, _ name: String) -> String { base == "/" ? "/" + name : base + "/" + name }
        var parts: [(String, [String], NSColor)] = [
            ("Apps", [at(root, "Applications")] + (home == root ? [] : [at(home, "Applications")]), .systemBlue),
            ("Documents", [at(home, "Documents"), at(home, "Desktop")], .systemOrange),
            ("Downloads", [at(home, "Downloads")], .systemGreen),
            ("Photos & Video", [at(home, "Pictures"), at(home, "Movies")], .systemPink),
            ("Music", [at(home, "Music")], .systemRed),
            ("App Data", [at(home, "Library")], .systemPurple),
        ]
        if root == "/" { parts.append(("System", ["/System", "/Library", "/private", "/usr", "/bin", "/sbin", "/opt"], .systemGray)) }
        var out = parts.map { Segment(title: $0.0, bytes: size($0.1), color: $0.2, path: $0.1.first) }
        if root == "/" {
            // What else is in the home folder (tools and projects kept at its top, dot-folders).
            let named = parts.filter { $0.0 != "Apps" && $0.0 != "System" }.flatMap(\.1)
            let rest = size([home]) - size(named) - size([at(home, "Applications")])
            out.insert(Segment(title: "Rest of Home", bytes: rest, color: .systemYellow, path: home), at: out.count - 1)
            // Everyone else's home folders, and Shared.
            let others = size(["/Users"]) - size([home])
            out.insert(Segment(title: "Other Users", bytes: others, color: .systemTeal, path: "/Users"), at: out.count - 1)
        }
        out = out.filter { $0.bytes > 50_000 || root != "/" }.filter { $0.bytes > 0 }
        let other = used - out.reduce(0) { $0 + $1.bytes }
        if other > 0 { out.append(Segment(title: "Other", bytes: other, color: .tertiaryLabelColor, path: nil)) }
        return out
    }

    /// Big areas most people never see (much of what macOS calls "System
    /// Data"), biggest first. Reads the index and the disk: any thread.
    static func hiddenAreas(home: String) -> [Area] {
        let store = IndexService.shared.store
        let library = home + "/Library"
        let known: [(String, [String])] = [
            ("Caches", [library + "/Caches", "/Library/Caches"]),
            ("Developer files", [library + "/Developer"]),
            ("App containers", [library + "/Containers", library + "/Group Containers"]),
            ("iPhone and iPad backups", [library + "/Application Support/MobileSync/Backup"]),
            ("Mail", [library + "/Mail"]),
            ("Messages", [library + "/Messages"]),
            ("Logs", [library + "/Logs", "/private/var/log", "/Library/Logs"]),
            ("Trash", [home + "/.Trash"]),
        ]
        var out = known.map { title, paths in
            Area(title: title, path: paths[0], bytes: paths.reduce(0) { $0 + Int64(store.folderSize(path: $1)?.disk ?? 0) })
        }
        // Swap and the sleep image are not in the index (they change all the time).
        let vm = "/private/var/vm"
        let swap = (try? FileManager.default.contentsOfDirectory(atPath: vm))?.reduce(Int64(0)) { sum, name in
            var info = stat()
            return lstat(vm + "/" + name, &info) == 0 ? sum + Int64(info.st_blocks) * 512 : sum
        } ?? 0
        out.append(Area(title: "Memory swap and sleep files", path: vm, bytes: swap))
        return out.filter { $0.bytes >= 500_000_000 }.sorted { $0.bytes > $1.bytes }
    }

    /// Space a file really takes on disk (a sparse disk image can be far
    /// smaller than its length); nil if it cannot be looked at.
    static func onDisk(_ path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? UInt64(info.st_blocks) * 512 : nil
    }

    static func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
