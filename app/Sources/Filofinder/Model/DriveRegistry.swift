import AppKit

/// A drive FiloFinder has seen: connected now, or remembered.
struct Drive: Codable, Equatable {
    enum Kind: String, Codable {
        case startup, internalDisk, external, network
    }

    /// The volume's UUID (stays the same when the drive is renamed).
    var id: String
    var name: String
    /// Where it is, or was last, mounted.
    var root: String
    var lastSeen: Date
    var capacity: Int64
    var available: Int64
    var kind: Kind
    /// Its files are in the search index (and stay searchable when it is unplugged).
    var indexed: Bool

    var used: Int64 { max(0, capacity - available) }
}

/// Every drive: what is connected now, and what was connected before.
/// Remembering unplugged drives is what lets search say "on Backup SSD,
/// last seen 3 days ago".
final class DriveRegistry {
    static let shared = DriveRegistry()
    /// Posted on the main thread when a drive appears, goes, or changes.
    static let changed = Notification.Name("FilofinderDrivesChanged")

    private(set) var drives: [Drive] = []
    private(set) var connected: Set<String> = []
    private let file: URL
    private var loadedFromDisk = false

    init() {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("drives.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Drive].self, from: data) {
            drives = saved
            loadedFromDisk = true
        }
        refresh()
        loadedFromDisk = true
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
    }

    func drive(_ id: String) -> Drive? { drives.first { $0.id == id } }
    func isConnected(_ id: String) -> Bool { connected.contains(id) }

    /// The connected drive a path is on (the longest mount point that contains it).
    func drive(containing path: String) -> Drive? {
        drives.filter { connected.contains($0.id) && (path == $0.root || path.hasPrefix($0.root == "/" ? "/" : $0.root + "/")) }
            .max { $0.root.count < $1.root.count }
    }

    /// Looks at what is mounted now.
    func refresh() {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIsLocalKey,
                                      .volumeIsInternalKey, .volumeURLForRemountingKey]
        var now = Set<String>()
        var updated = drives
        let stamp = Date()
        // A drive that has just gone was last seen now, not at the last look.
        for i in updated.indices where connected.contains(updated[i].id) { updated[i].lastSeen = stamp }
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isLocal = v.volumeIsLocal ?? true
            // Network shares have no UUID: the address they were mounted from identifies them.
            let id = v.volumeUUIDString ?? v.volumeURLForRemounting.map { "net:" + $0.absoluteString } ?? "path:" + url.path
            let kind: Drive.Kind = url.path == "/" ? .startup : !isLocal ? .network : (v.volumeIsInternal ?? false) ? .internalDisk : .external
            let available = v.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil } ?? Int64(v.volumeAvailableCapacity ?? 0)
            let seen = Drive(id: id, name: v.volumeLocalizedName ?? url.lastPathComponent, root: url.path, lastSeen: stamp,
                             capacity: Int64(v.volumeTotalCapacity ?? 0), available: available, kind: kind,
                             indexed: updated.first { $0.id == id }?.indexed ?? (kind == .startup))
            now.insert(id)
            if let i = updated.firstIndex(where: { $0.id == id }) { updated[i] = seen } else { updated.append(seen) }
        }
        // Drives that are neither connected nor in the index are not worth remembering.
        updated.removeAll { !now.contains($0.id) && !$0.indexed }
        let same = now == connected && updated.count == drives.count && zip(updated, drives).allSatisfy { a, b in
            var a = a
            a.lastSeen = b.lastSeen
            return a == b
        }
        // "Last seen" on disk only needs to be right to the day while a drive stays plugged in.
        let stale = zip(updated, drives).contains { $0.lastSeen.timeIntervalSince($1.lastSeen) > 86_400 }
        drives = updated
        connected = now
        if !same || stale || !loadedFromDisk { save() }
        if !same { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    func setIndexed(_ id: String, _ on: Bool) {
        guard let i = drives.firstIndex(where: { $0.id == id }), drives[i].indexed != on else { return }
        drives[i].indexed = on
        save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Forgets a drive that is not connected.
    func forget(_ id: String) {
        guard !connected.contains(id) else { return }
        drives.removeAll { $0.id == id }
        save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Connected drives were last seen now (app quit).
    func stampAndSave() {
        let now = Date()
        for i in drives.indices where connected.contains(drives[i].id) { drives[i].lastSeen = now }
        save()
    }

    /// Indexed drives that are not plugged in.
    var remembered: [Drive] { drives.filter { $0.indexed && !connected.contains($0.id) && $0.kind != .startup } }

    private func save() {
        if let data = try? JSONEncoder().encode(drives) { try? data.write(to: file, options: .atomic) }
    }

    #if DEBUG
    /// Test hook: pretend a remembered drive exists (connected or not).
    func debugAdd(_ drive: Drive, connected isConnected: Bool) {
        drives.removeAll { $0.id == drive.id }
        drives.append(drive)
        if isConnected { connected.insert(drive.id) } else { connected.remove(drive.id) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    #endif
}
