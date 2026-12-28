import AppKit
import CoreServices

/// Follows a volume's file-system events (FSEvents), from a saved point.
/// Events name the *folders* in which something changed.
final class EventStream {
    struct Batch {
        var paths: [String] = []
        /// Parallel to `paths`: everything below changed too.
        var recursive: [Bool] = []
        var lastID: UInt64 = 0
        /// Everything that happened before the stream started has been delivered.
        var historyDone = false
        /// The saved point is no longer in the system's history.
        /// The system dropped events for the whole volume.
        var historyLost = false
        /// The event ids started over: there is nothing to replay from.
        var idsWrapped = false
    }

    private var stream: FSEventStreamRef?
    private let handler: (Batch) -> Void
    #if DEBUG
    /// Test hook: this many of the next deliveries are thrown away, as the system does when it cannot keep up.
    nonisolated(unsafe) static var debugLosses = 0
    #endif
    private let root: String
    /// Event paths are relative to the volume (see `init`).
    private let relative: Bool

    /// `device`: follow that volume by device, not by path. This is what
    /// makes a removable drive's history usable: its saved point stays
    /// valid when the drive comes back, wherever it is mounted.
    init?(root: String, device: dev_t? = nil, since: UInt64, queue: DispatchQueue, handler: @escaping (Batch) -> Void) {
        self.root = root
        self.handler = handler
        relative = device != nil
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let me = Unmanaged<EventStream>.fromOpaque(info).takeUnretainedValue()
            let cPaths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var batch = Batch()
            for i in 0..<count {
                let f = Int(flags[i])
                if f & kFSEventStreamEventFlagHistoryDone != 0 { batch.historyDone = true; batch.lastID = max(batch.lastID, ids[i]); continue }
                if f & kFSEventStreamEventFlagEventIdsWrapped != 0 { batch.historyLost = true; batch.idsWrapped = true; break }
                if f & kFSEventStreamEventFlagRootChanged != 0 { continue }
                // A volume mounted or unmounted at this path. For a drive
                // followed by device this is the drive itself, and the
                // system folds changes to its top folder into the same
                // event: the folder is listed again like any other.
                let deep = f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped) != 0
                var path = String(cString: cPaths[i])
                if path.count > 1, path.hasSuffix("/") { path.removeLast() }
                if me.relative { path = path.isEmpty || path == "/" ? me.root : me.root + "/" + path }
                // The system dropped events for the whole volume. Everything before
                // this one did arrive: `lastID` stays there, to go on from.
                if deep, path == me.root || path == "/" { batch.historyLost = true; break }
                batch.lastID = max(batch.lastID, ids[i])
                batch.paths.append(path)
                batch.recursive.append(deep)
            }
            #if DEBUG
            if EventStream.debugLosses > 0 {
                EventStream.debugLosses -= 1
                batch = Batch()
                batch.historyLost = true
            }
            #endif
            me.handler(batch)
        }
        // WatchRoot is not needed; NoDefer delivers the first change at once
        // and then at most one batch per second.
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        let created = if let device {
            FSEventStreamCreateRelativeToDevice(nil, callback, &context, device, [""] as CFArray, since, 1.0, flags)
        } else {
            FSEventStreamCreate(nil, callback, &context, [root] as CFArray, since, 1.0, flags)
        }
        guard let s = created else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
            return nil
        }
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }

    /// Identifies the event history of the volume `path` is on. It changes
    /// when the system has thrown that history away. Empty: the volume
    /// keeps no history (network shares, read-only disks).
    static func historyID(forVolumeOf path: String) -> String {
        guard let dev = device(of: path), let uuid = FSEventsCopyUUIDForDevice(dev) else { return "" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func device(of path: String) -> dev_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_dev : nil
    }
}

/// The disk index: builds it, keeps it current, and answers searches and
/// folder sizes. One instance for the app.
///
/// The index of the Mac's own disk is built the first time something needs
/// it (search, folder sizes, the Storage page), never at install. After
/// that it is only ever brought up to date: on launch the system replays
/// what changed since the app last ran, and while the app runs changes
/// arrive within about a second.
final class IndexService {
    static private(set) var shared = IndexService()
    /// Posted on the main thread when a volume's state changes or files
    /// changed on disk (at most about once a second).
    static let changed = Notification.Name("FilofinderIndexChanged")

    enum State: Equatable {
        /// No index yet.
        case missing
        /// The Mac's disk cannot be indexed without Full Disk Access.
        case needsAccess
        case building(items: UInt64)
        /// Built, and catching up with what happened while the app was closed.
        case catchingUp
        case ready
        case failed(String)

        var isUsable: Bool { self == .ready || self == .catchingUp }
    }

    let store: IndexStore
    /// The Mac's own startup volume.
    let boot: IndexVolumeConfig
    /// Everything slow: walks, writing down changes, saving. One at a time.
    private let queue = DispatchQueue(label: "app.filofinder.index", qos: .utility)
    /// Only takes in what the system reports, so it always keeps up: when a
    /// receiver falls behind, the system throws events away.
    private let inbox = DispatchQueue(label: "app.filofinder.index.inbox", qos: .utility)
    /// Drives coming and going. These can have to wait for the index, which the main thread must not.
    private let drivesQueue = DispatchQueue(label: "app.filofinder.index.drives", qos: .userInitiated)
    private var streams: [String: EventStream] = [:]
    /// Used on `queue`.
    private var lastEvent: [String: UInt64] = [:]
    /// Used on `queue`: changes after this event may be missing until the volume
    /// has been walked again, so the file must not claim to be newer.
    private var holdAt: [String: UInt64] = [:]
    /// Main thread: how often each volume lost events, and when it may be walked again.
    private var losses: [String: Losses] = [:]
    /// Main thread: the volumes whose index is open, and whether they are connected.
    /// Kept here so that the window never has to wait for the index to ask.
    private(set) var roster: [String: Bool] = [:]
    private var configs: [String: IndexVolumeConfig] = [:]
    private var saveTimer: DispatchSourceTimer?
    private var notifyPending = false
    private var changedPaths = Set<String>()
    private var changedOverflow = false
    /// Indexed drives that are plugged in and being followed (or walked).
    private var liveDrives: [String: String] = [:] // id → mount point
    /// Drives that are away and whose saved index has been opened, or does not exist.
    private var lookedFor = Set<String>()
    private var driveObserver: NSObjectProtocol?
    private var stopped = false

    /// What has gone wrong with following one volume.
    private struct Losses {
        /// When events were lost lately.
        var recent: [TimeInterval] = []
        /// When the last walk because of it ended, and how long it took.
        var walkedAt: TimeInterval = -.infinity
        var walkTook: TimeInterval = 0
        /// How many such walks there were in a row.
        var walks = 0
        /// A walk is waiting for its time.
        var waiting = false
    }

    /// Times that decide when a volume is read again (tests shorten them).
    struct Patience {
        /// This many losses within `window` seconds: replaying is not enough.
        var replays = 3
        var window: TimeInterval = 600
        /// Before the first walk because of a loss: what caused it is still going on.
        var first: TimeInterval = 20
        /// Between two such walks, at least; doubled each time, up to `longest`.
        var between: TimeInterval = 900
        var longest: TimeInterval = 4 * 3600
    }
    static var patience = Patience()
    /// True for the first moments of the app's life.
    private var launching: Bool { ProcessInfo.processInfo.systemUptime - Self.born < 2 }
    private static let born = ProcessInfo.processInfo.systemUptime
    // Main thread only.
    private(set) var states: [String: State] = [:]

    var bootState: State { states[boot.id] ?? .missing }

    /// Folders that change constantly and that nobody searches.
    private static let bootExcludes = ["/Volumes", "/System/Volumes", "/dev", "/private/var/vm", "/private/var/folders", "/.vol", "/cores"]

    init() {
        let env = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Filofinder/Index").path
        store = IndexStore(dir: env["FILOFINDER_INDEX_DIR"] ?? support)
        #if DEBUG
        // Test hook: FILOFINDER_INDEX_ROOT=<folder> stands in for the Mac's disk.
        if let root = env["FILOFINDER_INDEX_ROOT"] {
            // The real path, as file-system events report it (/private/tmp, not /tmp).
            let real = realpath(root, nil).map { p -> String in defer { free(p) }; return String(cString: p) } ?? root
            boot = IndexVolumeConfig(id: "test-root", root: real, exclude: [], alsoDevicesOf: [])
            return
        }
        #endif
        let uuid = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? "startup-disk"
        boot = IndexVolumeConfig(id: uuid, root: "/", exclude: Self.bootExcludes, alsoDevicesOf: ["/System/Volumes/Data"])
    }

    // MARK: Lifecycle

    /// At launch: open the indexes that exist and start following changes.
    /// Builds nothing.
    func start() {
        open(boot)
        // Other drives a moment later: looking at what is mounted is not
        // needed to draw the first window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.stopped else { return }
            #if DEBUG
            // Test hook: FILOFINDER_INDEX_DRIVE=<volume name> includes that drive in search.
            if let name = ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DRIVE"],
               let drive = DriveRegistry.shared.drives.first(where: { $0.name.replacingOccurrences(of: " ", with: "") == name }) {
                DriveRegistry.shared.setIndexed(drive.id, true)
            }
            #endif
            self.syncDrives()
            self.driveObserver = NotificationCenter.default.addObserver(forName: DriveRegistry.changed, object: nil, queue: .main) { [weak self] _ in
                self?.syncDrives()
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 300, repeating: 300)
        timer.setEventHandler { [weak self] in self?.saveAll(compactOver: 50000) }
        timer.resume()
        saveTimer = timer
    }

    /// Opens a volume's saved index, if it has one that is still valid.
    @discardableResult
    func open(_ config: IndexVolumeConfig) -> Bool {
        configs[config.id] = config
        guard store.attach(config: config, online: true),
              let info = store.volumes().first(where: { $0.id == config.id }) else { return false }
        // The system threw the event history away (or the disk was restored):
        // what changed since cannot be known, so the index is not trusted.
        guard info.fsUuid.caseInsensitiveCompare(EventStream.historyID(forVolumeOf: config.root)) == .orderedSame else {
            store.forget(id: config.id)
            setState(.missing, for: config.id)
            return false
        }
        roster[config.id] = true
        setState(.catchingUp, for: config.id)
        // Catching up reads folders on other cores, and that still slows
        // the first window by a few percent: it starts once the window is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + (launching ? 1.0 : 0)) { [weak self] in
            guard let self, !self.stopped, self.states[config.id] == .catchingUp else { return }
            self.follow(config, since: info.eventId)
        }
        return true
    }

    // MARK: Other drives

    private func config(for drive: Drive) -> IndexVolumeConfig {
        IndexVolumeConfig(id: drive.id, root: drive.root, exclude: [], alsoDevicesOf: [])
    }

    /// Brings the indexes in line with which drives are plugged in. A drive
    /// that went away keeps its index: its files stay findable, shown as
    /// "not connected".
    private func syncDrives() {
        let registry = DriveRegistry.shared
        var wanted: [String: Drive] = [:]
        for drive in registry.drives where drive.indexed && drive.kind != .startup && drive.id != boot.id {
            if registry.isConnected(drive.id) {
                wanted[drive.id] = drive
            } else if liveDrives[drive.id] == nil, roster[drive.id] == nil, !lookedFor.contains(drive.id) {
                // Remembered from an earlier run.
                lookedFor.insert(drive.id)
                let id = drive.id, config = config(for: drive)
                drivesQueue.async { [weak self] in
                    guard let self, self.store.attach(config: config, online: false) else { return }
                    DispatchQueue.main.async {
                        if self.roster[id] == nil { self.roster[id] = false }
                        NotificationCenter.default.post(name: Self.changed, object: nil)
                    }
                }
            }
        }
        for (id, root) in liveDrives where wanted[id]?.root != root { unplugged(id) }
        for (id, drive) in wanted where liveDrives[id] == nil { plugged(drive) }
    }

    private func plugged(_ drive: Drive) {
        let config = config(for: drive), id = drive.id, root = drive.root
        liveDrives[id] = root
        configs[id] = config
        drivesQueue.async { [weak self] in
            guard let self else { return }
            let history = EventStream.historyID(forVolumeOf: root)
            // Still open from before it was unplugged: that knows more than the file.
            let open = self.store.volumes().contains { $0.id == id } || self.store.attach(config: config, online: true)
            let info = open ? self.store.volumes().first { $0.id == id } : nil
            if open { self.store.setOnline(id: id, online: true, root: root) }
            DispatchQueue.main.async {
                guard !self.stopped, self.liveDrives[id] == root else { return } // unplugged again meanwhile
                if open { self.roster[id] = true }
                if let info, !history.isEmpty, info.fsUuid.caseInsensitiveCompare(history) == .orderedSame {
                    // The drive remembers what changed while it was away (also on
                    // another Mac): only those folders are read again.
                    self.setState(.catchingUp, for: id)
                    self.follow(config, since: info.eventId)
                } else {
                    // No usable history: walk it. The old index, if there is one,
                    // answers searches until the new one is ready.
                    self.build(config)
                }
            }
        }
    }

    private func unplugged(_ id: String) {
        liveDrives[id] = nil
        streams.removeValue(forKey: id)?.stop()
        store.cancelBuild(id: id)
        losses[id] = nil
        if roster[id] != nil { roster[id] = false }
        drivesQueue.async { [weak self] in self?.store.setOnline(id: id, online: false, root: nil) }
        queue.async { [weak self] in
            guard let self, let event = self.lastEvent.removeValue(forKey: id) else { return }
            _ = self.store.save(id: id, eventId: self.holdAt.removeValue(forKey: id) ?? event, compactOver: 1)
        }
        states[id] = nil
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Deletes an index, away from the main thread.
    private func drop(_ id: String) {
        roster[id] = nil
        lookedFor.remove(id)
        queue.async { [weak self] in
            guard let self else { return }
            self.lastEvent[id] = nil
            self.holdAt[id] = nil
            self.store.forget(id: id)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
        }
    }

    /// Whether a drive's files are in the index ("Include in Search").
    func isIndexed(_ id: String) -> Bool {
        id == boot.id || DriveRegistry.shared.drive(id)?.indexed == true
    }

    /// Turns "Include in Search" on or off for a drive. Off deletes its index.
    func setIndexed(_ id: String, _ on: Bool) {
        guard id != boot.id else { return }
        DriveRegistry.shared.setIndexed(id, on) // → syncDrives, which starts the walk
        if !on {
            if liveDrives[id] != nil { unplugged(id) }
            drop(id)
        }
    }

    /// Forgets a drive that is not connected: its index and its name.
    func forgetDrive(_ id: String) {
        guard !DriveRegistry.shared.isConnected(id) else { return }
        drop(id)
        DriveRegistry.shared.forget(id)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Makes sure the Mac's disk is indexed (first use of search or sizes).
    func ensureBootIndex() {
        switch bootState {
        case .missing, .failed, .needsAccess:
            // Walking the disk without Full Disk Access would bring up one
            // permission prompt per protected folder and still miss a lot.
            var allowed = boot.root != "/" || DiskAccess.isGranted
            #if DEBUG
            if ProcessInfo.processInfo.environment["FILOFINDER_FAKE_NO_ACCESS"] != nil { allowed = false }
            #endif
            guard allowed else { setState(.needsAccess, for: boot.id); return }
            build(boot)
        default: break
        }
    }

    /// Walks a volume and writes its index, replacing any older one.
    /// `again`: only to be sure nothing was missed. The index there is keeps
    /// answering, and nothing on screen says otherwise.
    func build(_ config: IndexVolumeConfig, again: Bool = false) {
        if case .building = states[config.id] { return }
        let quiet = again && roster[config.id] == true
        #if DEBUG
        debugBuilds += 1
        #endif
        configs[config.id] = config
        setState(quiet ? .catchingUp : .building(items: 0), for: config.id)
        streams.removeValue(forKey: config.id)?.stop()
        // Taken before the walk, so anything that changes during it is replayed.
        var since = FSEventsGetCurrentEventId()
        if config.id != boot.id, let dev = EventStream.device(of: config.root) {
            // A drive counts its own events.
            let last = FSEventsGetLastEventIdForDeviceBeforeTime(dev, CFAbsoluteTimeGetCurrent())
            if last > 0 { since = last }
        }
        let historyID = EventStream.historyID(forVolumeOf: config.root)
        queue.async { [weak self] in
            guard let self else { return }
            let progress = Progress { [weak self] n in
                if !quiet { DispatchQueue.main.async { self?.setState(.building(items: n), for: config.id) } }
            }
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let stats = try self.store.build(config: config, eventId: since, fsUuid: historyID, progress: progress)
                Self.log("built \(config.root): \(stats.entries) items in \(stats.millis) ms, \(stats.fileBytes / 1_000_000) MB")
                // The walk needed a few hundred MB for a moment; hand it back now,
                // and again once the worker threads have let go of theirs.
                malloc_zone_pressure_relief(nil, 0)
                for delay in [2.0, 10.0] {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { malloc_zone_pressure_relief(nil, 0) }
                }
                self.lastEvent[config.id] = since
                self.holdAt[config.id] = nil
                DispatchQueue.main.async {
                    if again {
                        self.losses[config.id]?.walkedAt = ProcessInfo.processInfo.systemUptime
                        self.losses[config.id]?.walkTook = ProcessInfo.processInfo.systemUptime - started
                    }
                    guard config.id == self.boot.id || self.liveDrives[config.id] != nil else {
                        // Unplugged as the walk finished.
                        self.roster[config.id] = false
                        self.drivesQueue.async { self.store.setOnline(id: config.id, online: false, root: nil) }
                        return
                    }
                    self.roster[config.id] = true
                    self.setState(.catchingUp, for: config.id)
                    self.follow(config, since: since)
                }
            } catch {
                Self.log("building \(config.root) failed: \(error)")
                DispatchQueue.main.async {
                    guard !self.stopped, config.id == self.boot.id || self.liveDrives[config.id] != nil else { return }
                    // The index there was is as good as before the attempt.
                    if quiet { self.follow(config, since: nil); return }
                    self.setState(.failed("\(error)"), for: config.id)
                }
            }
        }
    }

    private final class Progress: IndexProgress, @unchecked Sendable {
        let report: (UInt64) -> Void
        init(_ report: @escaping (UInt64) -> Void) { self.report = report }
        func indexed(items: UInt64) { report(items) }
    }

    /// What the system reported and has not been written down yet. Folders that
    /// change again and again meanwhile are in here once.
    private final class Pending {
        /// Folder → whether everything below it has to be looked at.
        var folders: [String: Bool] = [:]
        var lastID: UInt64 = 0
        var historyDone = false
        /// The replay has come to its end at some time: what arrives is new.
        var live = false
        /// Events were lost after `lastID`.
        var lost = false
        var wrapped = false
        /// Writing down is on its way.
        var scheduled = false
        /// More folders than this: walking the volume is quicker.
        static let most = 200_000
    }

    /// Follows the changes on a volume. `since`: first replay what happened after
    /// that event; nil: only what happens from now on.
    private func follow(_ config: IndexVolumeConfig, since: UInt64?) {
        streams.removeValue(forKey: config.id)?.stop()
        let id = config.id
        let isBoot = config.root == "/"
        // The Mac's own disk (and a test folder) is followed by path; any other volume by device.
        let device = id == boot.id ? nil : EventStream.device(of: config.root)
        let pending = Pending()
        streams[id] = EventStream(root: config.root, device: device, since: since ?? UInt64(kFSEventStreamEventIdSinceNow), queue: inbox) { [weak self] batch in
            // Quick on purpose: nothing here may wait for the disk or the index.
            guard let self, !pending.lost else { return }
            for (i, raw) in batch.paths.enumerated() {
                // The startup volume reports some paths by where its data really lives.
                var path = raw
                if isBoot, path.hasPrefix("/System/Volumes/Data/") { path = String(path.dropFirst("/System/Volumes/Data".count)) }
                if isBoot, Self.bootExcludes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
                if pending.folders[path] != true { pending.folders[path] = batch.recursive[i] }
            }
            pending.lastID = max(pending.lastID, batch.lastID)
            if batch.historyDone { pending.historyDone = true; pending.live = true }
            if batch.historyLost { pending.lost = true }
            if batch.idsWrapped { pending.wrapped = true }
            if pending.folders.count > Pending.most { pending.folders = [:]; pending.lost = true; pending.wrapped = true }
            guard !pending.scheduled else { return }
            pending.scheduled = true
            self.queue.async { [weak self] in self?.record(pending, of: config, since: since) }
        }
        if streams[id] == nil { setState(.failed("Could not follow changes on \(config.root)"), for: id) } else if since == nil { setState(.ready, for: id) }
    }

    /// Writes down what has come in (on `queue`).
    private func record(_ pending: Pending, of config: IndexVolumeConfig, since: UInt64?) {
        let id = config.id
        let (folders, lastID, done, live, lost, wrapped) = inbox.sync {
            defer { pending.folders = [:]; pending.historyDone = false; pending.scheduled = false }
            return (pending.folders, pending.lastID, pending.historyDone, pending.live, pending.lost, pending.wrapped)
        }
        var changed: UInt32 = 0
        if !folders.isEmpty {
            // Folders before what is in them: a new one is looked through once.
            let paths = folders.keys.sorted()
            changed = store.applyChanges(id: id, paths: paths, recursive: paths.map { folders[$0] ?? false })
            // Quitting: not all of it was written down, so the index must not claim it was.
            if isStopping { return }
            if changed > 0 { notifySoon(paths) }
        }
        if lastID > 0 { lastEvent[id] = max(lastEvent[id] ?? 0, lastID) }
        if lost {
            let from = lastEvent[id] ?? since ?? 0
            // A replay that was cut off before it got anywhere would only be cut off again.
            let gotAnywhere = live || since == nil || lastID > since ?? 0
            DispatchQueue.main.async { self.lostEvents(config, after: from, canReplay: !wrapped && from > 0 && gotAnywhere) }
            return
        }
        if done {
            // Caught up. If a lot happened while the app was closed, fold it into the file now.
            save(id, compactOver: 5000)
            DispatchQueue.main.async { self.setState(.ready, for: id) }
        }
    }

    /// The system could not keep up and threw events away. They are nearly always
    /// still in the log it keeps on disk: replaying that costs little. Only when
    /// that does not help is the whole volume walked again, and never twice in a
    /// short time: a walk is work for the disk too, and could cause the next loss.
    private func lostEvents(_ config: IndexVolumeConfig, after event: UInt64, canReplay: Bool) {
        let id = config.id, now = ProcessInfo.processInfo.systemUptime, patience = Self.patience
        guard !stopped, id == boot.id || liveDrives[id] != nil else { return }
        if case .building = states[id] { return }
        var l = losses[id] ?? Losses()
        l.recent = l.recent.filter { now - $0 < patience.window } + [now]
        defer { losses[id] = l }
        if canReplay, !l.waiting, l.recent.count < patience.replays {
            Self.log("events lost for \(config.root): replaying them from \(event)")
            follow(config, since: event)
            return
        }
        // What was missed stays missed until the walk; what happens from now on is still followed.
        queue.async { [weak self] in
            guard let self else { return }
            if self.holdAt[id] == nil { self.holdAt[id] = event }
        }
        follow(config, since: nil)
        guard !l.waiting else { return }
        l.waiting = true
        // A quiet day: the next loss starts from the beginning.
        if now - l.walkedAt > patience.longest * 2 { l.walks = 0 }
        let gap = min(patience.longest, max(patience.between, l.walkTook * 10) * pow(2, Double(max(0, l.walks - 1))))
        let wait = max(patience.first, l.walkedAt + gap - now)
        l.walks += 1
        Self.log("events lost for \(config.root): reading it again in \(Int(wait)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.stopped, self.losses[id]?.waiting == true else { return }
            self.losses[id]?.waiting = false
            self.losses[id]?.recent = []
            self.build(config, again: true)
        }
    }

    /// Posts `changed`, at most once a second, with the folders in which
    /// something changed (`userInfo["paths"]`; left out when there were
    /// too many to name).
    private func notifySoon(_ paths: [String]) {
        DispatchQueue.main.async {
            if self.changedPaths.count + paths.count <= 500 { self.changedPaths.formUnion(paths) } else { self.changedOverflow = true }
            guard !self.notifyPending else { return }
            self.notifyPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.notifyPending = false
                let info: [String: Any]? = self.changedOverflow ? ["paths": ["/"]] : ["paths": Array(self.changedPaths)]
                self.changedPaths.removeAll()
                self.changedOverflow = false
                NotificationCenter.default.post(name: Self.changed, object: nil, userInfo: info)
            }
        }
    }

    /// Fills in the sizes of the folders in a listing (any thread).
    /// 0: not indexed, or the index is busy · 1: filled in, nothing new ·
    /// 2: filled in, changed. With `wait` a busy index is given a moment;
    /// without, the answer is immediate (opening a folder never waits).
    func fillSizes(_ listing: ListingHandle, wait: Bool) -> UInt8 {
        store.fillFolderSizes(listing: listing, wait: wait)
    }

    /// Whether any index is open (main thread).
    var hasIndex: Bool { states.values.contains { $0.isUsable } }

    private func setState(_ state: State, for id: String) {
        guard states[id] != state else { return }
        states[id] = state
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func saveAll(compactOver: UInt32) {
        for id in Array(lastEvent.keys) { save(id, compactOver: compactOver) }
    }

    /// Records how far a volume's index got (on `queue`).
    private func save(_ id: String, compactOver: UInt32) {
        guard let event = lastEvent[id] else { return }
        _ = store.save(id: id, eventId: min(event, holdAt[id] ?? event), compactOver: compactOver)
    }

    /// Set once, when quitting; read on `queue`.
    private let stopLock = NSLock()
    private var stopping = false
    private var isStopping: Bool { stopLock.withLock { stopping } }

    /// Stops following and records how far each index got (app quit).
    func shutdown() {
        stopped = true
        if driveObserver != nil { DriveRegistry.shared.stampAndSave() }
        saveTimer?.cancel()
        saveTimer = nil
        if let driveObserver { NotificationCenter.default.removeObserver(driveObserver) }
        for stream in streams.values { stream.stop() }
        streams.removeAll()
        // A walk or a big update under way ends at the next folder: quitting does not wait for it.
        stopLock.withLock { stopping = true }
        store.stop()
        queue.sync { self.saveAll(compactOver: .max) }
    }

    // MARK: Names for the UI

    struct OtherVolume {
        let id: String
        let name: String
        let online: Bool
    }

    /// Indexed volumes other than the Mac's own disk.
    func otherVolumes() -> [OtherVolume] {
        roster.filter { $0.key != boot.id }.map { OtherVolume(id: $0.key, name: volumeName($0.key), online: $0.value) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func volumeName(_ id: String) -> String {
        id == boot.id ? "This Mac" : DriveRegistry.shared.drive(id)?.name ?? "A drive"
    }

    /// "last seen 3 days ago"
    func lastSeenText(_ id: String) -> String {
        guard let seen = DriveRegistry.shared.drive(id)?.lastSeen else { return "last seen some time ago" }
        if Date().timeIntervalSince(seen) < 90 { return "last seen just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "last seen " + f.localizedString(for: seen, relativeTo: Date())
    }

    // MARK: Questions

    /// Whether the sizes inside a folder are known, as far as can be said at
    /// once (main thread): its drive is indexed, and it is not left out.
    func covers(_ folder: String) -> Bool {
        guard folder.hasPrefix("/") else { return false }
        let drive = DriveRegistry.shared.drive(containing: folder)
        let id = drive.map { $0.kind == .startup ? boot.id : $0.id } ?? boot.id
        guard roster[id] == true, states[id]?.isUsable == true else { return false }
        guard id == boot.id else { return true }
        if boot.root != "/" { return folder == boot.root || folder.hasPrefix(boot.root + "/") }
        return !Self.bootExcludes.contains { folder == $0 || folder.hasPrefix($0 + "/") }
    }

    /// Size of everything inside a folder; nil if its volume is not indexed.
    /// Can have to wait a moment: off the main thread.
    func folderSize(_ path: String) -> FolderSize? {
        store.folderSize(path: path)
    }

    private static func log(_ text: String) {
        #if DEBUG
        FileHandle.standardError.write(Data("[index] \(text)\n".utf8))
        #endif
    }

    #if DEBUG
    /// Test hook: how many full walks this run has started.
    nonisolated(unsafe) static var debugBuildCount = 0
    private var debugBuilds: Int {
        get { Self.debugBuildCount }
        set { Self.debugBuildCount = newValue }
    }

    /// Test hook: a fresh service, as after quitting and starting the app.
    static func relaunchForTests() {
        shared.shutdown()
        shared = IndexService()
        shared.start()
    }
    #endif
}
