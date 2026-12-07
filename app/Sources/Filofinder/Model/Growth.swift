import Foundation

/// "Where did my space go?": remembers how big the Mac's main folders were,
/// once a day at most, so the Storage page can say which ones grew.
/// Sizes come from the disk index; nothing is walked for this.
enum Growth {
    struct Snapshot: Codable, Equatable {
        var at: Date
        /// Folder path → bytes on disk. A key ending in "/*" is the smallest
        /// size recorded under that folder when its list was cut short:
        /// anything not listed was no bigger than that.
        var sizes: [String: Int64]
    }

    struct Change: Equatable {
        let path: String
        let bytes: Int64
        let grew: Int64
        var name: String { (path as NSString).lastPathComponent }
    }

    private static let limit: UInt32 = 30
    private static var file: URL {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("storage-history.json")
    }
    private static let lock = NSLock()

    /// The folders whose contents are remembered.
    static func parents(root: String, home: String) -> [String] {
        var out = [home, home + "/Library", home + "/Library/Application Support", home + "/Library/Containers",
                   home + "/Library/Group Containers", home + "/Library/Developer"]
        if root == "/" { out += ["/Applications", "/Library", "/private/var"] }
        return out
    }

    /// How big everything tracked is now. Reads the index: off the main thread.
    static func measure(root: String, home: String) -> [String: Int64] {
        let store = IndexService.shared.store
        var sizes: [String: Int64] = [:]
        for parent in parents(root: root, home: home) {
            let listing = store.spaceIn(path: parent, volume: nil, limit: limit)
            guard listing.found else { continue }
            for child in listing.children where child.isFolder { sizes[parent + "/" + child.name] = Int64(child.disk) }
            if listing.children.count >= Int(limit) { sizes[parent + "/*"] = Int64(listing.children.map(\.disk).min() ?? 0) }
        }
        return sizes
    }

    static func history() -> [Snapshot] {
        lock.lock(); defer { lock.unlock() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? decoder.decode([Snapshot].self, from: data)) ?? []
    }

    /// Remembers today's sizes, unless that was done in the last 20 hours.
    /// Keeps 45 days. Returns whether a snapshot was added.
    @discardableResult
    static func record(root: String, home: String, now: Date = Date()) -> Bool {
        var all = history()
        if let last = all.last, now.timeIntervalSince(last.at) < 20 * 3600 { return false }
        let sizes = measure(root: root, home: home)
        guard !sizes.isEmpty else { return false }
        all.append(Snapshot(at: now, sizes: sizes))
        all.removeAll { now.timeIntervalSince($0.at) > 45 * 86_400 }
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(all) { try? data.write(to: file, options: .atomic) }
        return true
    }

    /// Replaces what is remembered (tests).
    static func debugReplace(_ all: [Snapshot]) {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(all) { try? data.write(to: file, options: .atomic) }
    }

    /// What grew the most since about a week ago (or since the first
    /// record, if that is newer but at least an hour old). Nil when there
    /// is nothing to compare with yet.
    static func changes(root: String, home: String, minBytes: Int64 = 100_000_000, now: Date = Date()) -> (since: Date, items: [Change])? {
        let all = history()
        let week = now.addingTimeInterval(-6.5 * 86_400)
        guard let base = all.last(where: { $0.at <= week }) ?? all.first, now.timeIntervalSince(base.at) >= 3600 else { return nil }
        let current = measure(root: root, home: home)
        var grown: [String: Change] = [:]
        for (path, bytes) in current where !path.hasSuffix("/*") {
            let parent = (path as NSString).deletingLastPathComponent
            // Not listed before: it was at most as big as the smallest that was.
            guard let before = base.sizes[path] ?? base.sizes[parent + "/*"] ?? (base.sizes.keys.contains { $0.hasPrefix(parent + "/") } ? 0 : nil) else { continue }
            let grew = bytes - before
            if grew >= minBytes { grown[path] = Change(path: path, bytes: bytes, grew: grew) }
        }
        // A folder whose growth is mostly one folder inside it: show the inner one.
        for (path, change) in grown {
            let inner = grown.values.filter { $0.path.hasPrefix(path + "/") }.map(\.grew).max() ?? 0
            if inner * 10 >= change.grew * 6 { grown[path] = nil }
        }
        return (base.at, grown.values.sorted { $0.grew > $1.grew })
    }
}
