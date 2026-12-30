import AppKit

extension CloudEntry {
    /// The name a download gets: a Google Sheet arrives as an Excel file, say.
    var savedName: String {
        guard let ext = online?.savesAs, !name.lowercased().hasSuffix("." + ext) else { return name }
        return name + "." + ext
    }
}

/// What can be done in a cloud account, as jobs: uploads and downloads
/// go through the transfer queue (progress, pause, cancel); the rest are
/// quick calls on a background queue.
enum CloudOps {
    private static let queue = DispatchQueue(label: "app.filofinder.cloud", qos: .userInitiated, attributes: .concurrent)

    static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// Runs a quick call off the main thread and hands back the result.
    static func run<T>(_ work: @escaping () throws -> T, then: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = Result { try work() }
            DispatchQueue.main.async { then(result) }
        }
    }

    /// Words for an error, fit to show.
    static func text(_ error: Error) -> String {
        switch error {
        case CloudFailure.Cancelled: return "Cancelled"
        case CloudFailure.Denied(let m), CloudFailure.NotFound(let m), CloudFailure.Other(let m): return m
        default: return "\(error)"
        }
    }

    private static func what(_ names: [String]) -> String {
        names.count == 1 ? "“\(names[0])”" : "\(names.count.formatted()) items"
    }

    /// Every file under `path` (itself, if it is a file) with the name it gets under `folder`.
    private static func plan(upload path: String, as name: String, into folder: String) -> [(local: String, remote: String)] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return [] }
        guard isDir.boolValue else { return [(path, join(folder, name))] }
        var out: [(String, String)] = []
        let base = join(folder, name)
        if let walk = FileManager.default.enumerator(atPath: path) {
            for case let rel as String in walk {
                let full = path + "/" + rel
                var sub: ObjCBool = false
                FileManager.default.fileExists(atPath: full, isDirectory: &sub)
                let hidden = rel.split(separator: "/").contains { $0 == ".DS_Store" }
                if !sub.boolValue, !hidden { out.append((full, base + "/" + rel)) }
            }
        }
        return out
    }

    /// Every folder at and under `path`, with the name it gets under `folder`; outer ones first.
    private static func folders(in path: String, as name: String, into folder: String) -> [String] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return [] }
        let base = join(folder, name)
        var out = [base]
        if let walk = FileManager.default.enumerator(atPath: path) {
            for case let rel as String in walk where walk.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { out.append(base + "/" + rel) }
        }
        return out
    }

    /// Uploads files and folders into `folder` of an account. Never over something that is there: most of
    /// these services keep no old version, so a name that is taken gets a number instead.
    @discardableResult
    static func upload(_ paths: [String], to account: CloudAccount, folder: String, done: @escaping (TransferJob) -> Void) -> TransferJob? {
        guard let client = CloudAccounts.shared.client(for: account.id), !paths.isEmpty else { return nil }
        let names = paths.map { ($0 as NSString).lastPathComponent }
        // Sizes are added up on the transfer queue, not here: a folder can be big.
        let bytes = paths.flatMap { plan(upload: $0, as: "", into: "") }.reduce(UInt64(0)) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.local)[.size]) as? UInt64) ?? 0) }
        var renamed: [(from: String, to: String)] = []
        var job = TransferJob.Custom(doing: "Uploading", done: "Uploaded", what: what(names), place: "to “\(account.name)”", bytes: bytes) { control, progress in
            var errors: [String] = []
            // Without knowing what is there, nothing is sent: it might replace something.
            var taken: Set<String>
            do { taken = Set(try client.list(path: folder).map(\.name)) } catch { return [text(error)] }
            let named = zip(paths, names).map { path, name -> (path: String, name: String) in
                let new = free(name, taken)
                taken.insert(new)
                if new != name { renamed.append((name, new)) }
                return (path, new)
            }
            let files = named.flatMap { plan(upload: $0.path, as: $0.name, into: folder) }
            // Empty folders exist only if they are made. S3 has no real folders: there the outer
            // one is enough, and the rest come with their files.
            for p in named {
                let all = folders(in: p.path, as: p.name, into: folder)
                for f in account.kind == .s3 ? Array(all.prefix(1)) : all where !control.isCancelled() { try? client.makeFolder(path: f) }
            }
            for file in files {
                if control.isCancelled() { break }
                do {
                    try client.upload(src: file.local, path: file.remote, control: control, progress: progress)
                } catch CloudFailure.Cancelled {
                    break
                } catch {
                    errors.append("\((file.local as NSString).lastPathComponent): \(text(error))")
                }
            }
            return errors
        }
        job.sources = paths
        return Transfers.shared.add(job, lane: account.id) { finished in
            CloudAccounts.shared.refreshUsage(account.id)
            if finished.state == .done, let one = renamed.first {
                let words = renamed.count == 1 ? "“\(one.from)” was there already. This one is “\(one.to)”." : "\(renamed.count) names were taken: the new files have a number"
                // After the message that it is done.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { UI.hud(words, in: NSApp.keyWindow ?? NSApp.mainWindow) }
            }
            done(finished)
        }
    }

    /// Downloads entries of `folder` into the local folder `dest`.
    @discardableResult
    static func download(_ entries: [CloudEntry], from account: CloudAccount, folder: String, into dest: String,
                         done: @escaping (TransferJob, [String]) -> Void) -> TransferJob? {
        guard let client = CloudAccounts.shared.client(for: account.id), !entries.isEmpty else { return nil }
        let bytes = entries.reduce(UInt64(0)) { $0 + $1.size }
        var landed: [String] = []
        let lock = NSLock()
        let job = TransferJob.Custom(doing: "Downloading", done: "Downloaded", what: what(entries.map(\.name)), place: "from “\(account.name)”", bytes: bytes) { control, progress in
            var errors: [String] = []
            func fetch(_ entry: CloudEntry, remoteFolder: String, localFolder: String, top: Bool) {
                if control.isCancelled() { return }
                // Names come from the service: none may lead out of the folder being filled.
                guard entry.name != ".", entry.name != "..", !entry.name.contains("/") else {
                    errors.append("“\(entry.name)” cannot be a file name on a Mac")
                    return
                }
                // Never over something that is there: a free name is taken instead.
                let name = top ? uniqueName(dir: localFolder, name: entry.savedName) : entry.savedName
                let local = (localFolder as NSString).appendingPathComponent(name)
                let remote = join(remoteFolder, entry.name)
                if entry.isFolder {
                    do {
                        try FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
                        for child in try client.list(path: remote) { fetch(child, remoteFolder: remote, localFolder: local, top: false) }
                    } catch {
                        errors.append("\(entry.name): \(text(error))")
                    }
                } else {
                    do {
                        try client.download(path: remote, dest: local, control: control, progress: progress)
                    } catch CloudFailure.Cancelled {
                        return
                    } catch {
                        errors.append("\(entry.name): \(text(error))")
                        return
                    }
                }
                if top {
                    lock.lock()
                    landed.append(name)
                    lock.unlock()
                }
            }
            for entry in entries { fetch(entry, remoteFolder: folder, localFolder: dest, top: true) }
            return errors
        }
        return Transfers.shared.add(job, lane: account.id) { finished in done(finished, landed) }
    }

    /// Copies entries of one account into another, by way of this Mac: each file is fetched, sent on and
    /// removed here again before the next one. Never over something that is there.
    @discardableResult
    static func copy(_ entries: [CloudEntry], from account: CloudAccount, folder: String, to target: CloudAccount, done: @escaping (TransferJob) -> Void) -> TransferJob? {
        guard let source = CloudAccounts.shared.client(for: account.id), let sink = CloudAccounts.shared.client(for: target.id), !entries.isEmpty else { return nil }
        // Every byte is counted on its way here and on its way out.
        let bytes = entries.reduce(UInt64(0)) { $0 + $1.size } * 2
        let job = TransferJob.Custom(doing: "Copying", done: "Copied", what: what(entries.map(\.name)), place: "from “\(account.name)” to “\(target.name)”", bytes: bytes) { control, progress in
            var errors: [String] = []
            let desk = NSTemporaryDirectory() + "filofinder-" + UUID().uuidString
            defer { try? FileManager.default.removeItem(atPath: desk) }
            func pass(_ entry: CloudEntry, from here: String, into there: String, as name: String) {
                if control.isCancelled() { return }
                let from = join(here, entry.name), to = join(there, name)
                do {
                    if entry.isFolder {
                        try sink.makeFolder(path: to)
                        for child in try source.list(path: from) { pass(child, from: from, into: to, as: child.savedName) }
                    } else {
                        let local = desk + "/" + UUID().uuidString
                        defer { try? FileManager.default.removeItem(atPath: local) }
                        try source.download(path: from, dest: local, control: control, progress: progress)
                        if entry.modified > 0 { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(entry.modified))], ofItemAtPath: local) }
                        try sink.upload(src: local, path: to, control: control, progress: progress)
                    }
                } catch CloudFailure.Cancelled {
                    return
                } catch {
                    errors.append("\(entry.name): \(text(error))")
                }
            }
            do {
                try FileManager.default.createDirectory(atPath: desk, withIntermediateDirectories: true)
                var taken = Set(try sink.list(path: target.inbox).map(\.name))
                for entry in entries {
                    let name = free(entry.savedName, taken)
                    taken.insert(name)
                    pass(entry, from: folder, into: target.inbox, as: name)
                }
            } catch CloudFailure.Cancelled {
            } catch {
                errors.append(text(error))
            }
            return errors
        }
        return Transfers.shared.add(job, lane: target.id) { finished in
            CloudAccounts.shared.refreshUsage(target.id)
            done(finished)
        }
    }

    /// "report.pdf" → "report 2.pdf" where that is taken.
    static func free(_ name: String, _ taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension, base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        return (2...).lazy.map { "\(base) \($0)" + (ext.isEmpty ? "" : "." + ext) }.first { !taken.contains($0) } ?? name
    }

    // MARK: Open and edit

    /// A file fetched to be opened. What is saved in it is sent back, however long that takes: an edit is
    /// never thrown away because it could not be sent, and the list outlives the app.
    private struct Opened: Codable {
        let account: String
        let remote: String
        let local: String
        /// When the file here was last changed, as far as the cloud knows.
        var stamp: Date
        /// How the cloud's version was dated when it was fetched; nil when it is our own.
        var version: Int64?
        /// Not tried again before this.
        var after: Date?
        var folder: String { (remote as NSString).deletingLastPathComponent }
        var name: String { (local as NSString).lastPathComponent }
    }
    private static var opened: [Opened] = (try? Data(contentsOf: openedFile)).flatMap { try? JSONDecoder().decode([Opened].self, from: $0) } ?? []
    private static var sending = Set<String>()
    private static var watcher: Timer?
    /// How long until an edit that could not be sent is sent again.
    static var retryAfter: TimeInterval = 30

    /// Beside the app's own data, not among the caches: those may be emptied at any time, by macOS or by Free Up Space.
    private static var openedRoot: String {
        // (Tests keep theirs beside their own settings.)
        let own = ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
        let dir = (own ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")).appendingPathComponent("cloud").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var openedFile: URL { URL(fileURLWithPath: openedRoot).appendingPathComponent("opened.json") }

    private static func remember() {
        if let data = try? JSONEncoder().encode(opened) { try? data.write(to: openedFile, options: .atomic) }
    }

    private static func stamp(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    }
    private static func isEdited(_ o: Opened) -> Bool { stamp(o.local).map { $0 > o.stamp } ?? false }

    /// After a launch: edits saved while the app was closed, or not sent before it was, go now.
    /// Copies nobody changed go after a week.
    static func resumeOpened() {
        guard !opened.isEmpty else { return }
        for i in opened.indices { opened[i].after = nil }
        let old = Date().addingTimeInterval(-7 * 86_400)
        opened.removeAll { o in
            guard let now = stamp(o.local) else { return true }
            guard !isEdited(o), now < old, o.stamp < old, CloudAccounts.shared.account(o.account) != nil else { return false }
            try? FileManager.default.removeItem(atPath: o.local)
            return true
        }
        remember()
        startWatching(window: nil)
    }

    /// The copies of an account's files that were opened here go when it is disconnected. An edit that
    /// was never sent is moved to Downloads first.
    static func forget(_ account: String) {
        guard !account.isEmpty, !account.contains("/") else { return }
        let unsent = opened.filter { $0.account == account && isEdited($0) }
        opened.removeAll { $0.account == account }
        remember()
        let downloads = Tab.home + "/Downloads"
        var kept = 0
        for o in unsent where (try? moveItem(src: o.local, destDir: downloads, name: uniqueName(dir: downloads, name: o.name))) != nil { kept += 1 }
        if kept > 0 { UI.hud(kept == 1 ? "“\(unsent[0].name)” had changes that were not sent. It is in Downloads." : "\(kept) files had changes that were not sent. They are in Downloads.", in: NSApp.keyWindow) }
        guard kept == unsent.count else { return }
        try? FileManager.default.removeItem(atPath: (openedRoot as NSString).appendingPathComponent(account))
    }

    /// Fetches a file to this Mac and opens it. If it is then edited and saved, the new version is sent back.
    static func open(_ entry: CloudEntry, in account: CloudAccount, folder: String, window: NSWindow?, opener: @escaping (String) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }) {
        let remote = join(folder, entry.name)
        let localDir = (openedRoot as NSString).appendingPathComponent(account.id + "/" + folder)
        try? FileManager.default.createDirectory(atPath: localDir, withIntermediateDirectories: true)
        let local = (localDir as NSString).appendingPathComponent(entry.name)
        if let i = opened.firstIndex(where: { $0.local == local }), isEdited(opened[i]) {
            // The version here is newer than the one there: it is opened, and sent again.
            opened[i].after = nil
            startWatching(window: window)
            UI.hud("This is your edited version. It is still being sent to “\(account.name)”.", in: window)
            opener(local)
            return
        }
        guard let client = CloudAccounts.shared.client(for: account.id) else { return }
        // Beside the older copy from last time, which goes only when the new one is whole.
        let fresh = (localDir as NSString).appendingPathComponent(".fetching-" + UUID().uuidString)
        let job = TransferJob.Custom(doing: "Opening", done: "Opened", what: "“\(entry.name)”", place: "from “\(account.name)”", bytes: entry.size) { control, progress in
            do {
                try client.download(path: remote, dest: fresh, control: control, progress: progress)
                return []
            } catch CloudFailure.Cancelled {
                return []
            } catch {
                return ["\(entry.name): \(text(error))"]
            }
        }
        // Not behind a long upload: someone is waiting for it to open.
        Transfers.shared.add(job, lane: account.id + " open") { finished in
            defer { try? FileManager.default.removeItem(atPath: fresh) }
            guard finished.state == .done, FileManager.default.fileExists(atPath: fresh) else {
                if finished.state == .failed { UI.hud(finished.result.errors.first ?? "Could not open “\(entry.name)”", in: window) }
                return
            }
            // Edited while it was being fetched again: that stays.
            if let i = opened.firstIndex(where: { $0.local == local }), isEdited(opened[i]) { opener(local); return }
            guard rename(fresh, local) == 0, let stamp = stamp(local) else { UI.hud("Could not open “\(entry.name)”", in: window); return }
            opened.removeAll { $0.local == local }
            opened.append(Opened(account: account.id, remote: remote, local: local, stamp: stamp, version: entry.modified > 0 ? entry.modified : nil))
            remember()
            startWatching(window: window)
            opener(local)
        }
    }

    /// Looks every two seconds whether a file opened from the cloud was
    /// saved, and sends it back when it was. Runs only while such files exist.
    private static func startWatching(window: NSWindow?) {
        guard watcher == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { _ in checkOpened(window: window) }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        watcher = t
    }

    static func checkOpened(window: NSWindow?) {
        let there = opened.count
        opened.removeAll { !FileManager.default.fileExists(atPath: $0.local) }
        if opened.count != there { remember() }
        for item in opened where !sending.contains(item.local) && (item.after ?? .distantPast) < Date() {
            guard let now = stamp(item.local), now > item.stamp else { continue }
            guard let account = CloudAccounts.shared.account(item.account), let client = CloudAccounts.shared.client(for: item.account) else { continue }
            sending.insert(item.local)
            let name = item.name
            let size = ((try? FileManager.default.attributesOfItem(atPath: item.local)[.size]) as? UInt64) ?? 0
            let isRetry = item.after != nil
            var sentAs = item.remote
            var job = TransferJob.Custom(doing: "Saving", done: "Saved", what: "“\(name)”", place: "to “\(account.name)”", bytes: size) { control, progress in
                #if DEBUG
                if debugOffline { return ["\(name): no connection"] }
                #endif
                do {
                    // Changed there as well since it was fetched: both versions stay.
                    if let version = item.version {
                        let all = try client.list(path: item.folder), remoteName = (item.remote as NSString).lastPathComponent
                        if let there = all.first(where: { $0.name == remoteName }), there.modified > version { sentAs = join(item.folder, free(remoteName, Set(all.map(\.name)))) }
                    }
                    try client.upload(src: item.local, path: sentAs, control: control, progress: progress)
                    return []
                } catch CloudFailure.Cancelled {
                    return []
                } catch {
                    return ["\(name): \(text(error))"]
                }
            }
            job.sources = [item.local]
            Transfers.shared.add(job, lane: account.id + " open") { finished in
                sending.remove(item.local)
                let window = window ?? NSApp.keyWindow
                if let i = opened.firstIndex(where: { $0.local == item.local }) {
                    if finished.state == .done {
                        // (Saved once more while it was being sent: `now` is older than that, so it goes again.)
                        opened[i].stamp = now
                        opened[i].after = nil
                        opened[i].version = nil
                    } else {
                        // It stays here as it is. Stopped by hand, it waits for the next save or the next launch.
                        opened[i].after = finished.state == .cancelled ? .distantFuture : Date().addingTimeInterval(retryAfter)
                    }
                    remember()
                }
                if finished.state == .done {
                    UI.hud(sentAs == item.remote ? "Saved “\(name)” to “\(account.name)”" : "“\(name)” had changed there too. Yours is “\((sentAs as NSString).lastPathComponent)”.", in: window)
                } else if !isRetry {
                    UI.hud("“\(name)” could not be sent to “\(account.name)” yet. Your changes are kept here and sent again.", in: window)
                }
                NotificationCenter.default.post(name: CloudAccounts.changed, object: nil)
            }
        }
        if opened.isEmpty {
            watcher?.invalidate()
            watcher = nil
        }
    }

    #if DEBUG
    /// Test hook: edits cannot be sent.
    static var debugOffline = false
    /// Test hook: as if the app had just been started again.
    static func debugRelaunch() {
        watcher?.invalidate()
        watcher = nil
        sending = []
        opened = (try? Data(contentsOf: openedFile)).flatMap { try? JSONDecoder().decode([Opened].self, from: $0) } ?? []
        resumeOpened()
    }
    #endif
}
