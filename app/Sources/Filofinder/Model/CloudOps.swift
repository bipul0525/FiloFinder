import AppKit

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
    private static func plan(upload path: String, into folder: String) -> [(local: String, remote: String)] {
        let name = (path as NSString).lastPathComponent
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

    /// Uploads files and folders into `folder` of an account.
    @discardableResult
    static func upload(_ paths: [String], to account: CloudAccount, folder: String, done: @escaping (TransferJob) -> Void) -> TransferJob? {
        guard let client = CloudAccounts.shared.client(for: account.id), !paths.isEmpty else { return nil }
        let names = paths.map { ($0 as NSString).lastPathComponent }
        // Sizes are added up on the transfer queue, not here: a folder can be big.
        let files = paths.flatMap { plan(upload: $0, into: folder) }
        let bytes = files.reduce(UInt64(0)) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.local)[.size]) as? UInt64) ?? 0) }
        let job = TransferJob.Custom(doing: "Uploading", done: "Uploaded", what: what(names), place: "to “\(account.name)”", bytes: bytes) { control, progress in
            var errors: [String] = []
            // Empty folders exist only if they are made.
            for p in paths {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    try? client.makeFolder(path: join(folder, (p as NSString).lastPathComponent))
                }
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
        return Transfers.shared.add(job) { finished in
            CloudAccounts.shared.refreshUsage(account.id)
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
                // Never over something that is there: a free name is taken instead.
                let name = top ? uniqueName(dir: localFolder, name: entry.name) : entry.name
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
        return Transfers.shared.add(job) { finished in done(finished, landed) }
    }

    // MARK: Open and edit

    private struct Opened {
        let account: String
        let remote: String
        let local: String
        var stamp: Date
    }
    private static var opened: [Opened] = []
    private static var watcher: Timer?

    private static var cacheRoot: String {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder/cloud").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func stamp(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    }

    /// Fetches a file to the Mac's cache and opens it. If it is then
    /// edited and saved, the new version is sent back.
    static func open(_ entry: CloudEntry, in account: CloudAccount, folder: String, window: NSWindow?, opener: @escaping (String) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }) {
        let remote = join(folder, entry.name)
        let localDir = (cacheRoot as NSString).appendingPathComponent(account.id + "/" + folder)
        try? FileManager.default.createDirectory(atPath: localDir, withIntermediateDirectories: true)
        let local = (localDir as NSString).appendingPathComponent(entry.name)
        try? FileManager.default.removeItem(atPath: local) // an older copy from last time
        guard let client = CloudAccounts.shared.client(for: account.id) else { return }
        let job = TransferJob.Custom(doing: "Opening", done: "Opened", what: "“\(entry.name)”", place: "from “\(account.name)”", bytes: entry.size) { control, progress in
            do {
                try client.download(path: remote, dest: local, control: control, progress: progress)
                return []
            } catch CloudFailure.Cancelled {
                return []
            } catch {
                return ["\(entry.name): \(text(error))"]
            }
        }
        Transfers.shared.add(job) { finished in
            guard finished.state == .done, let stamp = stamp(local) else {
                if finished.state == .failed { UI.hud(finished.result.errors.first ?? "Could not open “\(entry.name)”", in: window) }
                return
            }
            opened.removeAll { $0.local == local }
            opened.append(Opened(account: account.id, remote: remote, local: local, stamp: stamp))
            startWatching(window: window)
            opener(local)
        }
    }

    /// Looks every two seconds whether a file opened from the cloud was
    /// saved, and sends it back when it was. Runs only while such files exist.
    private static func startWatching(window: NSWindow?) {
        guard watcher == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { _ in checkOpened(window: window) }
        RunLoop.main.add(t, forMode: .common)
        watcher = t
    }

    static func checkOpened(window: NSWindow?) {
        opened.removeAll { !FileManager.default.fileExists(atPath: $0.local) }
        for i in opened.indices {
            guard let now = stamp(opened[i].local), now > opened[i].stamp else { continue }
            opened[i].stamp = now
            let item = opened[i]
            guard let account = CloudAccounts.shared.account(item.account), let client = CloudAccounts.shared.client(for: item.account) else { continue }
            let name = (item.local as NSString).lastPathComponent
            let size = ((try? FileManager.default.attributesOfItem(atPath: item.local)[.size]) as? UInt64) ?? 0
            let job = TransferJob.Custom(doing: "Saving", done: "Saved", what: "“\(name)”", place: "to “\(account.name)”", bytes: size) { control, progress in
                do {
                    try client.upload(src: item.local, path: item.remote, control: control, progress: progress)
                    return []
                } catch CloudFailure.Cancelled {
                    return []
                } catch {
                    return ["\(name): \(text(error))"]
                }
            }
            Transfers.shared.add(job) { finished in
                UI.hud(finished.state == .done ? "Saved “\(name)” to “\(account.name)”" : "“\(name)” could not be saved to “\(account.name)”", in: window ?? NSApp.keyWindow)
                NotificationCenter.default.post(name: CloudAccounts.changed, object: nil)
            }
        }
        if opened.isEmpty {
            watcher?.invalidate()
            watcher = nil
        }
    }
}
