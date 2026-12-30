import AppKit

/// Files in a folder that a cloud app keeps in step (Google Drive, Dropbox, OneDrive, iCloud Drive):
/// a file put there is on this Mac at once, and in the cloud only when that app has sent it.
/// macOS knows which of the two it is, whatever the app.
enum CloudSync {
    enum State: Equatable {
        /// In the cloud, and on this Mac too.
        case uploaded
        /// In the cloud only: it is fetched when it is opened.
        case online
        case uploading, waiting
        /// Not in the cloud, and why.
        case failed(String)

        /// This Mac has the only copy.
        var isUnsent: Bool { self != .uploaded && self != .online }
    }

    struct Place: Equatable {
        /// The account's own folder.
        let root: String
        /// "Google Drive"
        let name: String
    }

    static let iCloudRoot = Tab.home + "/Library/Mobile Documents"

    /// The cloud `path` is kept in, going by the path alone. nil for ordinary folders.
    static func place(of path: String) -> Place? {
        if path.hasPrefix(SyncedFolder.root + "/") {
            let account = path.dropFirst(SyncedFolder.root.count + 1).prefix { $0 != "/" }
            guard !account.isEmpty, !account.hasPrefix(".") else { return nil }
            return Place(root: SyncedFolder.root + "/" + account, name: SyncedFolder.title(String(account)))
        }
        return path.hasPrefix(iCloudRoot + "/") ? Place(root: iCloudRoot, name: "iCloud Drive") : nil
    }

    /// Going from one to the other leaves this Mac's safe keeping, or a cloud's.
    static func crosses(_ source: String, _ folder: String) -> Bool { place(of: source)?.root != place(of: folder)?.root }

    /// What macOS says about one item now; nil when no cloud keeps it. Asks another program: off the main thread.
    static func state(_ path: String) -> State? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_CLOUDSTORAGE"] != nil { return debugState(path) }
        #endif
        var url = URL(fileURLWithPath: path)
        url.removeAllCachedResourceValues()
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey,
                                                        .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsExcludedFromSyncKey]),
              v.isUbiquitousItem == true else { return nil }
        // An item that is there already may carry an old error; one that is not there is what matters.
        if v.ubiquitousItemIsUploaded == true { return v.ubiquitousItemDownloadingStatus == .notDownloaded ? .online : .uploaded }
        if let error = v.ubiquitousItemUploadingError { return .failed(error.localizedDescription) }
        if v.ubiquitousItemIsExcludedFromSync == true { return .failed("This kind of file is not sent to the cloud.") }
        return v.ubiquitousItemIsUploading == true ? .uploading : .waiting
    }

    #if DEBUG
    /// Test hook: the stand-in for ~/Library/CloudStorage has no cloud behind it, so a mark on the file says how far it is.
    static let debugMark = "app.filofinder.test.upload"
    private static func debugState(_ path: String) -> State? {
        guard place(of: path) != nil else { return nil }
        var buffer = [UInt8](repeating: 0, count: 64)
        let n = getxattr(path, debugMark, &buffer, 64, 0, XATTR_NOFOLLOW)
        switch n > 0 ? String(decoding: buffer[0..<n], as: UTF8.self) : "" {
        case "uploaded": return .uploaded
        case "online": return .online
        case "uploading": return .uploading
        case "full": return .failed("Google Drive is full.")
        default: return .waiting
        }
    }
    static func debugSet(_ path: String, _ state: String) { setxattr(path, debugMark, state, state.utf8.count, 0, XATTR_NOFOLLOW) }
    #endif

    /// A folder that was never opened on this Mac. Looking into it would fetch it, and what is in it is in the cloud.
    private static func isOnlineOnly(_ folder: String) -> Bool {
        var info = stat()
        return lstat(folder, &info) == 0 && info.st_flags & 0x4000_0000 != 0 // SF_DATALESS
    }

    /// The files at and under `path`; what a cloud never takes (.DS_Store) is left out. Off the main thread.
    static func files(under path: String, limit: Int = 20_000) -> [String] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return [] }
        guard isDir.boolValue, !isOnlineOnly(path) else { return [path] }
        var out: [String] = []
        let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey])
        while let url = walk?.nextObject() as? URL, out.count < limit {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if isOnlineOnly(url.path) { walk?.skipDescendants() }
                continue
            }
            if url.lastPathComponent == ".DS_Store" { continue }
            out.append(url.path)
        }
        // An empty folder has to arrive as well.
        return out.isEmpty ? [path] : out
    }
}

/// Follows files from the moment they land in a cloud folder until they are really in the cloud, so that
/// the app can say which it is, and warn before the only copy is deleted. Kept over a restart. Main thread.
final class UploadWatch {
    static let shared = UploadWatch()
    /// Posted when something was added, arrived or failed.
    static let changed = Notification.Name("FilofinderUploadsChanged")

    struct Item: Codable {
        var path: String
        /// What it was copied from, or where the original is now (the Trash).
        var original: String?
        var landed: Date
        var problem: String?
    }

    /// One paste or drop.
    struct Batch: Codable {
        let id: UUID
        let place: String
        /// "“holiday.mov”" or "12 items"
        let what: String
        let total: Int
        var items: [Item]
        var left: Int { items.count }
        var problem: String? { items.lazy.compactMap(\.problem).first }

        var title: String {
            left == 0 ? "\(what) \(what.hasPrefix("“") ? "is" : "are") in \(place)"
                : problem != nil && items.allSatisfy({ $0.problem != nil }) ? "\(left == 1 ? "1 file is" : "\(left.formatted()) files are") not in \(place)"
                : "\(place) is uploading \(what)"
        }
        var detail: String {
            if left == 0 { return "Uploaded" }
            if let problem { return problem + " Keep the original." }
            return (total > 1 ? "\((total - left).formatted()) of \(total.formatted()) uploaded · " : "") + "Keep the original until this is done"
        }
        var fraction: Double { total > 0 ? Double(total - left) / Double(total) : 1 }
    }

    /// Newest last; those that are done stay listed for the session.
    private(set) var batches: [Batch] = []
    var pending: [Item] { batches.flatMap(\.items) }
    var active: [Batch] { batches.filter { $0.left > 0 } }
    var fraction: Double {
        let a = active, total = a.reduce(0) { $0 + $1.total }
        return total > 0 ? Double(total - a.reduce(0) { $0 + $1.left }) / Double(total) : 1
    }

    private let queue = DispatchQueue(label: "app.filofinder.uploads", qos: .utility)
    private var timer: Timer?
    private var looking = false, quiet = 0, next = 0
    /// Asked right after a copy macOS may not have noticed the file yet, so its answer counts from this age on.
    private static let settle: TimeInterval = 3

    private init() {
        guard let data = try? Data(contentsOf: Self.file), let kept = try? JSONDecoder().decode([Batch].self, from: data) else { return }
        batches = kept
    }

    private static var file: URL {
        let own = ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
        let dir = own ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("uploads.json")
    }

    private func save() {
        let open = active
        if open.isEmpty { try? FileManager.default.removeItem(at: Self.file) } else if let data = try? JSONEncoder().encode(open) { try? data.write(to: Self.file, options: .atomic) }
    }

    private func tell() {
        save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// After a launch: goes on with what was still on its way.
    func resume() {
        guard !active.isEmpty else { return }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        start()
    }

    /// Things that have just been put somewhere. What is not in a cloud folder is passed over.
    func landed(_ things: [(from: String?, to: String)]) {
        let ours = things.filter { CloudSync.place(of: $0.to) != nil }
        guard let first = ours.first, let place = CloudSync.place(of: first.to) else { return }
        let now = Date()
        // Known at once, whole; the files inside a folder are counted a moment later.
        let what = ours.count == 1 ? "“\((first.to as NSString).lastPathComponent)”" : "\(ours.count.formatted()) items"
        let id = UUID()
        batches.append(Batch(id: id, place: place.name, what: what, total: ours.count, items: ours.map { Item(path: $0.to, original: $0.from, landed: now) }))
        if batches.count > 20, let old = batches.firstIndex(where: { $0.left == 0 }) { batches.remove(at: old) }
        tell()
        queue.async { [weak self] in
            var items: [Item] = []
            for (from, to) in ours {
                for file in CloudSync.files(under: to) {
                    items.append(Item(path: file, original: from.map { $0 + file.dropFirst(to.count) }, landed: now))
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if !items.isEmpty, let i = self.batches.firstIndex(where: { $0.id == id }) {
                    self.batches[i] = Batch(id: id, place: place.name, what: what, total: items.count, items: items)
                    self.tell()
                }
                self.start()
            }
        }
    }

    /// Something was renamed or moved: what is known about it goes along.
    func moved(_ from: String, to: String) {
        func swap(_ path: String) -> String? { path == from ? to : path.hasPrefix(from + "/") ? to + path.dropFirst(from.count) : nil }
        var any = false
        for b in batches.indices {
            for i in batches[b].items.indices {
                if let new = swap(batches[b].items[i].path) { batches[b].items[i].path = new; any = true }
                if let new = batches[b].items[i].original.flatMap(swap) { batches[b].items[i].original = new; any = true }
            }
        }
        if any { tell() }
    }

    func clearFinished() {
        batches.removeAll { $0.left == 0 }
        tell()
    }

    /// "3 files still uploading, 1 could not be", for `folder` and what is in it; nil when all is well.
    func summary(under folder: String) -> String? {
        let here = pending.filter { $0.path.hasPrefix(folder + "/") }, failed = here.lazy.filter { $0.problem != nil }.count, going = here.count - failed
        guard !here.isEmpty else { return nil }
        func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n.formatted()) files" }
        if going == 0 { return "\(files(failed)) could not be uploaded" }
        return "\(files(going)) still uploading" + (failed > 0 ? ", \(failed.formatted()) could not be" : "")
    }

    /// What a folder says about the files in it that are not in the cloud; a problem comes first.
    func state(inside folder: String) -> CloudSync.State? {
        var found: CloudSync.State?
        for b in batches {
            for i in b.items where i.path == folder || i.path.hasPrefix(folder + "/") {
                if let problem = i.problem { return .failed(i.path == folder ? problem : "“\((i.path as NSString).lastPathComponent)” in it could not be uploaded. \(problem)") }
                found = .uploading
            }
        }
        return found
    }

    /// How many files at and under `folder` are still to be uploaded.
    func count(under folder: String) -> Int {
        batches.reduce(0) { $0 + $1.items.lazy.filter { $0.path == folder || $0.path.hasPrefix(folder + "/") }.count }
    }

    // MARK: Looking

    private func start() {
        quiet = 0
        guard timer == nil, !active.isEmpty else { return }
        schedule()
    }

    /// Every two seconds; when nothing has moved for a minute, every ten. Nothing runs when all has arrived.
    private func schedule() {
        let t = Timer(timeInterval: quiet > 30 ? 10 : 2, repeats: false) { [weak self] _ in
            self?.timer = nil
            self?.look()
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func look() {
        let items = pending
        guard !looking, !items.isEmpty else { return }
        looking = true
        let from = next % items.count
        queue.async { [weak self] in
            // Each question takes some milliseconds: a share of the files at a time, going round.
            let until = Date().addingTimeInterval(0.5)
            var seen: [(path: String, state: CloudSync.State?, there: Bool)] = []
            for k in 0..<items.count {
                let item = items[(from + k) % items.count]
                if Date().timeIntervalSince(item.landed) < Self.settle { continue }
                var info = stat()
                let there = lstat(item.path, &info) == 0
                seen.append((item.path, there ? CloudSync.state(item.path) : nil, there))
                if Date() > until { break }
            }
            DispatchQueue.main.async { self?.take(seen) }
        }
    }

    private func take(_ seen: [(path: String, state: CloudSync.State?, there: Bool)]) {
        looking = false
        next += seen.count
        var change = false, arrived: [Batch] = []
        let found = Dictionary(seen.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for b in batches.indices where batches[b].left > 0 {
            var confirmed = 0
            batches[b].items = batches[b].items.compactMap { item in
                guard let s = found[item.path] else { return item }
                // Gone from there, or no cloud after all: nothing more can be said about it.
                guard s.there, let state = s.state else { change = true; return nil }
                guard state.isUnsent else { confirmed += 1; change = true; return nil }
                var item = item
                if case .failed(let why) = state { if item.problem != why { item.problem = why; change = true } }
                else if item.problem != nil { item.problem = nil; change = true }
                return item
            }
            if batches[b].left == 0, confirmed > 0 { arrived.append(batches[b]) }
            else if batches[b].left == 0 { batches[b] = Batch(id: batches[b].id, place: "", what: "", total: 0, items: []) }
        }
        batches.removeAll { $0.total == 0 }
        quiet = change ? 0 : quiet + 1
        if change { tell() }
        if active.isEmpty, let last = arrived.last {
            UI.hud(last.title + " now", in: NSApp.keyWindow ?? NSApp.mainWindow)
        }
        if !active.isEmpty, timer == nil { schedule() }
    }

    // MARK: Before something is deleted

    struct Risk {
        /// The files that would be lost, or cut off.
        var files: [String] = []
        var place = ""
        /// They are the originals of copies that are still on their way.
        var isOriginal = false
        /// A copy or an upload of this app is still reading them.
        var isReading = false
        var problem: String?
    }

    /// What has no safe copy yet among `paths` and in them. Answers at once when there is nothing to ask about.
    func risk(of paths: [String], then: @escaping (Risk?) -> Void) {
        func touches(_ a: String) -> Bool { paths.contains { a == $0 || a.hasPrefix($0 + "/") } }
        // Things in the Trash are known by where they were, too.
        let before = paths.compactMap { TrashBook.original(for: $0) }
        func original(_ a: String) -> Bool { touches(a) || before.contains { a == $0 || a.hasPrefix($0 + "/") } }

        let reading = Transfers.shared.active.flatMap(\.sources).filter { s in touches(s) || paths.contains { $0.hasPrefix(s + "/") } }
        if !reading.isEmpty { then(Risk(files: reading, isReading: true)); return }

        let copies = batches.flatMap { b in b.items.compactMap { i in i.original.map(original) == true ? (item: i, place: b.place) : nil } }
        let kept = paths.filter { CloudSync.place(of: $0) != nil }
        guard !copies.isEmpty || !kept.isEmpty else { then(nil); return }
        queue.async {
            let until = Date().addingTimeInterval(1.5)
            var risk = Risk()
            for c in copies {
                // What is known may be some seconds old. When time is up, it counts as not there yet.
                let state = Date() < until ? CloudSync.state(c.item.path) : .waiting
                guard state?.isUnsent == true else { continue }
                risk.files.append(c.item.original ?? "")
                risk.place = c.place
                risk.isOriginal = true
                if case .failed(let why)? = state { risk.problem = why }
            }
            if risk.files.isEmpty {
                search: for p in kept {
                    for file in CloudSync.files(under: p) {
                        if Date() > until { break search }
                        guard let state = CloudSync.state(file), state.isUnsent else { continue }
                        risk.files.append(file)
                        risk.place = CloudSync.place(of: file)?.name ?? ""
                        if case .failed(let why) = state { risk.problem = why }
                    }
                }
            }
            DispatchQueue.main.async { then(risk.files.isEmpty ? nil : risk) }
        }
    }
}

/// The small cloud beside each file in a cloud folder. Read in the background and kept, like tag colours. Main thread.
enum CloudBadge {
    /// Posted with the `Set<String>` of paths whose mark changed.
    static let changed = Notification.Name("FilofinderCloudBadgesChanged")
    private final class Known { let state: CloudSync.State?, epoch: Int; init(_ s: CloudSync.State?, _ e: Int) { state = s; epoch = e } }
    private static let cache: NSCache<NSString, Known> = { let c = NSCache<NSString, Known>(); c.countLimit = 20_000; return c }()
    private static var epoch = 0
    private static var asked = Set<String>(), waiting: [String] = [], reading = false
    /// Marks that will still change, on rows that were drawn: looked at again until they settle.
    private static var unsettled = Set<String>()
    private static var timer: Timer?, rounds = 0
    private static let queue = DispatchQueue(label: "app.filofinder.cloudbadges", qos: .userInitiated)

    /// What is known of `path` now; asks for the rest. nil: not in a cloud folder, or not known yet.
    static func state(for path: String) -> CloudSync.State? {
        guard CloudSync.place(of: path) != nil else { return nil }
        let known = cache.object(forKey: path as NSString)
        if known?.epoch != epoch { ask(path) }
        // A folder says what is on its way inside it.
        let inside = UploadWatch.shared.state(inside: path)
        if case .failed? = inside { return inside }
        if known?.state?.isUnsent != true, let inside { return inside }
        return known?.state
    }

    /// The folder was read again: what is known is checked once more, and shown meanwhile.
    static func recheck() { epoch += 1; rounds = 0 }

    private static func ask(_ path: String) {
        guard asked.insert(path).inserted else { return }
        waiting.append(path)
        read()
    }

    private static func read() {
        guard !reading, !waiting.isEmpty else { return }
        reading = true
        let batch = Array(waiting.suffix(32))
        waiting.removeLast(batch.count)
        if waiting.count > 1000 {
            waiting.prefix(waiting.count - 1000).forEach { asked.remove($0) }
            waiting.removeFirst(waiting.count - 1000)
        }
        let at = epoch
        queue.async {
            let states = batch.map(CloudSync.state)
            DispatchQueue.main.async {
                var new = Set<String>()
                for (path, state) in zip(batch, states) {
                    asked.remove(path)
                    let old = cache.object(forKey: path as NSString)
                    if old == nil || old?.state != state { new.insert(path) }
                    cache.setObject(Known(state, at), forKey: path as NSString)
                    if state?.isUnsent == true { unsettled.insert(path) } else { unsettled.remove(path) }
                }
                reading = false
                if !new.isEmpty { rounds = 0; NotificationCenter.default.post(name: changed, object: new) }
                read()
                lookAgain()
            }
        }
    }

    private static func lookAgain() {
        guard timer == nil, !unsettled.isEmpty else { return }
        let t = Timer(timeInterval: rounds > 30 ? 10 : 2, repeats: false) { _ in
            timer = nil
            rounds += 1
            let paths = unsettled
            unsettled = []
            // Only while someone can see it.
            guard NSApp.windows.contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) || NSApp.isHidden == false && ProcessInfo.processInfo.environment["FILOFINDER_TEST"] != nil else {
                unsettled = paths
                rounds = 31
                lookAgain()
                return
            }
            for p in paths where FileManager.default.fileExists(atPath: p) { ask(p) }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The mark, its colour and what it says under the pointer.
    static func look(_ state: CloudSync.State, place: String) -> (symbol: String, tint: NSColor, words: String) {
        switch state {
        case .uploaded: return ("checkmark.icloud", .tertiaryLabelColor, "In \(place) and on this Mac")
        case .online: return ("icloud", .tertiaryLabelColor, "In \(place) only: it is fetched when you open it")
        case .uploading: return ("icloud.and.arrow.up", .labelColor, "Uploading to \(place). Keep the original until this is done.")
        case .waiting: return ("icloud.and.arrow.up", .secondaryLabelColor, "Not in \(place) yet: waiting to be uploaded. Keep the original until this is done.")
        case .failed(let why): return ("exclamationmark.icloud.fill", .systemRed, "Not in \(place): \(why)")
        }
    }

    /// The same in a few words, for the preview pane and Get Info.
    static func short(_ state: CloudSync.State, place: String) -> String {
        switch state {
        case .uploaded: return "In \(place) and on this Mac"
        case .online: return "In \(place), not on this Mac"
        case .uploading: return "Still uploading to \(place)"
        case .waiting: return "Not in \(place) yet, waiting to upload"
        case .failed(let why): return "Not in \(place): \(why)"
        }
    }

    private static var images: [String: NSImage] = [:]
    static func image(_ symbol: String, size: CGFloat) -> NSImage? {
        let key = "\(symbol) \(size)"
        if let i = images[key] { return i }
        let i = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        images[key] = i
        return i
    }
}
