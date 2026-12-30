import AppKit

/// One copy or move: waiting its turn, under way, or finished.
final class TransferJob {
    enum State: Equatable {
        case queued, running, paused, done, cancelled
        /// Finished, but some items could not be done.
        case failed
    }

    struct Item {
        let source: String
        /// The name it gets in the destination.
        var name: String
        /// An item with this name is there already and goes to the Trash first.
        var replaces: Bool
    }

    /// What happens to the original after a move to another volume.
    enum Disposal {
        /// Removed once the copy has been compared with it.
        case delete
        /// Moved to the Trash once the copy has been compared with it
        /// (archiving: the original can still be put back for a while).
        case trash
    }

    struct Result {
        var moved: [(from: String, to: String)] = []
        var created: [String] = []
        /// Originals that went to the Trash (`.trash` disposal): where they were, where they are.
        var trashed: [(original: String, trashed: String)] = []
        var replaced = 0
        var errors: [String] = []
    }

    let id = UUID()
    let mode: FileOps.Mode
    let disposal: Disposal
    let dest: String
    let items: [Item]
    let control = TransferControl()
    fileprivate(set) var state: State = .queued
    /// Bytes to move, and how far it is. Main thread.
    fileprivate(set) var bytes: UInt64 = 0
    fileprivate(set) var fraction: Double = 0
    fileprivate(set) var itemsDone = 0
    /// Bytes per second, smoothed.
    fileprivate(set) var rate: Double = 0
    fileprivate(set) var result = Result()
    fileprivate var onFinish: (TransferJob) -> Void = { _ in }

    // Written by the worker thread.
    fileprivate let lock = NSLock()
    fileprivate var unitsDone: UInt64 = 0
    fileprivate var unitsTotal: UInt64 = 0
    fileprivate var workerItemsDone = 0
    fileprivate var lastUnits: UInt64 = 0
    fileprivate var lastTick: CFTimeInterval = 0

    #if DEBUG
    /// Test hooks, called on the worker thread: before each item, and
    /// whenever bytes are reported.
    var debugBeforeItem: (Int) -> Void = { _ in }
    var debugOnAdvance: () -> Void = {}
    #endif

    /// Work that is not a local copy or move (an upload, a download): it
    /// says what it is in its own words and does its own work.
    struct Custom {
        /// "Uploading" / "Uploaded"
        let doing: String
        let done: String
        /// "“a.txt”" or "12 items"
        let what: String
        /// "to “Work R2”"
        let place: String
        let bytes: UInt64
        /// Runs on the transfer queue. Reports bytes through the progress
        /// object, stops when the control says so, and returns what could
        /// not be done (one line each).
        let work: (TransferControl, TransferProgress) -> [String]
        /// The files here it reads: they must not go before it is done.
        var sources: [String] = []
    }

    /// The files it reads.
    var sources: [String] { custom?.sources ?? items.map(\.source) }

    fileprivate(set) var custom: Custom?

    fileprivate init(mode: FileOps.Mode, disposal: Disposal, dest: String, items: [Item]) {
        self.mode = mode
        self.disposal = disposal
        self.dest = dest
        self.items = items
    }

    var isActive: Bool { state == .queued || state == .running || state == .paused }

    private var destName: String {
        DriveRegistry.shared.drives.first { $0.root == dest }?.name ?? FileManager.default.displayName(atPath: dest)
    }

    private var what: String {
        items.count == 1 ? "“\((items[0].source as NSString).lastPathComponent)”" : "\(items.count.formatted()) items"
    }

    /// "Copying 12 items to “Backup SSD”"
    var title: String {
        if let c = custom {
            switch state {
            case .queued: return "Waiting: \(c.what) \(c.place)"
            case .running, .paused: return "\(c.doing) \(c.what) \(c.place)"
            case .done: return "\(c.done) \(c.what) \(c.place)"
            case .cancelled: return "Cancelled: \(c.doing.lowercased()) \(c.what) \(c.place)"
            case .failed: return "\(c.doing) \(c.what) \(c.place) did not finish"
            }
        }
        let count = result.moved.count + result.created.count
        let landed = count == 1 ? "1 item" : "\(count.formatted()) items"
        switch state {
        case .queued: return "Waiting: \(what) to “\(destName)”"
        case .running, .paused: return "\(mode == .cut ? "Moving" : "Copying") \(what) to “\(destName)”"
        case .done: return "\(mode == .cut ? "Moved" : "Copied") \(what) to “\(destName)”"
        case .cancelled: return "Cancelled · \(landed) \(mode == .cut ? "moved" : "copied") to “\(destName)”"
        case .failed: return "\(result.errors.count == 1 ? "1 item" : "\(result.errors.count) items") could not be \(mode == .cut ? "moved" : "copied") to “\(destName)”"
        }
    }

    /// "1.2 GB of 4 GB · 45 MB/s · about a minute left"
    var detail: String {
        let total = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        switch state {
        case .queued: return ""
        case .paused: return "Paused · \(Int(fraction * 100))% of \(total)"
        case .running:
            guard bytes > 0 else { return "Getting ready…" }
            let done = ByteCountFormatter.string(fromByteCount: Int64(Double(bytes) * fraction), countStyle: .file)
            var parts = ["\(done) of \(total)"]
            if rate > 50_000 {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
                let left = Double(bytes) * (1 - fraction) / rate
                if left >= 5 { parts.append(Self.remaining(left)) }
            }
            return parts.joined(separator: " · ")
        case .done: return total
        case .cancelled: return custom == nil ? "Nothing was lost: what was not finished is where it was" : ""
        case .failed: return result.errors.first ?? ""
        }
    }

    private static func remaining(_ seconds: Double) -> String {
        if seconds < 55 { return "about \(Int((seconds / 5).rounded(.up)) * 5) seconds left" }
        if seconds < 3300 { let m = Int((seconds / 60).rounded()); return "about \(m) \(m == 1 ? "minute" : "minutes") left" }
        let h = seconds / 3600
        return String(format: "about %.1f hours left", h)
    }
}

/// Every copy and move runs through here, one at a time, in the order
/// they were asked for. Each cloud account has a line of its own, so that
/// several are busy at once and none waits for another, or for the disks. Each can be paused or cancelled; a cancelled move
/// loses nothing (what was not finished stays where it was).
final class Transfers {
    static let shared = Transfers()
    /// Posted on the main thread when a job starts, advances or ends.
    static let changed = Notification.Name("FilofinderTransfersChanged")

    /// Newest last. Finished jobs stay listed for the session (the last 20).
    private(set) var jobs: [TransferJob] = []
    private let queue = DispatchQueue(label: "app.filofinder.transfers", qos: .userInitiated)
    private var lanes: [String: DispatchQueue] = [:]
    private func line(_ lane: String?) -> DispatchQueue {
        guard let lane else { return queue }
        if let known = lanes[lane] { return known }
        let new = DispatchQueue(label: "app.filofinder.transfers.cloud", qos: .userInitiated)
        lanes[lane] = new
        return new
    }
    #if DEBUG
    /// Test hook: new jobs wait, paused, until they are resumed.
    var debugStartPaused = false
    #endif
    private var timer: Timer?

    var active: [TransferJob] { jobs.filter(\.isActive) }
    /// Overall progress of what is under way (for the toolbar ring).
    var fraction: Double {
        let a = active
        let total = a.reduce(0.0) { $0 + Double(max($1.bytes, 1)) }
        return total > 0 ? a.reduce(0.0) { $0 + Double(max($1.bytes, 1)) * $1.fraction } / total : 0
    }

    @discardableResult
    func add(mode: FileOps.Mode, disposal: TransferJob.Disposal = .delete, dest: String, items: [TransferJob.Item],
             onFinish: @escaping (TransferJob) -> Void) -> TransferJob {
        let job = TransferJob(mode: mode, disposal: disposal, dest: dest, items: items)
        job.onFinish = onFinish
        #if DEBUG
        if debugStartPaused { job.control.setPaused(paused: true) }
        #endif
        jobs.append(job)
        if jobs.count > 20, let old = jobs.firstIndex(where: { !$0.isActive }) { jobs.remove(at: old) }
        queue.async { [weak self] in self?.run(job) }
        startTimer()
        notify()
        return job
    }

    /// Queues work that is not a local copy or move (see `TransferJob.Custom`), behind the rest of its `lane`.
    @discardableResult
    func add(_ custom: TransferJob.Custom, lane: String? = nil, onFinish: @escaping (TransferJob) -> Void) -> TransferJob {
        let job = TransferJob(mode: .copy, disposal: .delete, dest: "", items: [])
        job.custom = custom
        job.onFinish = onFinish
        #if DEBUG
        if debugStartPaused { job.control.setPaused(paused: true) }
        #endif
        jobs.append(job)
        if jobs.count > 20, let old = jobs.firstIndex(where: { !$0.isActive }) { jobs.remove(at: old) }
        line(lane).async { [weak self] in self?.run(job) }
        startTimer()
        notify()
        return job
    }

    func setPaused(_ job: TransferJob, _ paused: Bool) {
        guard job.isActive else { return }
        job.control.setPaused(paused: paused)
        // A job still waiting its turn keeps waiting; it starts paused or not.
        if job.state != .queued { job.state = paused ? .paused : .running }
        job.lastTick = 0
        notify()
    }

    func cancel(_ job: TransferJob) {
        guard job.isActive else { return }
        job.control.cancel()
        notify()
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: Progress (main thread)

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = CACurrentMediaTime()
        for job in jobs where job.state == .running {
            job.lock.lock()
            let (done, total, items) = (job.unitsDone, job.unitsTotal, job.workerItemsDone)
            job.lock.unlock()
            job.itemsDone = items
            job.fraction = total > 0 ? min(1, Double(done) / Double(total)) : 0
            if job.lastTick > 0, now > job.lastTick, total > 0 {
                // Units count a compared copy twice; the rate is in real bytes.
                let scale = Double(job.bytes) / Double(total)
                let instant = Double(done - min(done, job.lastUnits)) * scale / (now - job.lastTick)
                job.rate = job.rate == 0 ? instant : job.rate * 0.8 + instant * 0.2
            }
            job.lastUnits = done
            job.lastTick = now
        }
        if active.isEmpty {
            timer?.invalidate()
            timer = nil
        }
        notify()
    }

    // MARK: The work (transfer queue)

    private final class Advance: TransferProgress, @unchecked Sendable {
        let job: TransferJob
        init(_ job: TransferJob) { self.job = job }
        func advanced(bytes: UInt64) {
            job.lock.lock()
            job.unitsDone += bytes
            job.lock.unlock()
            #if DEBUG
            job.debugOnAdvance()
            #endif
        }
    }

    private func run(_ job: TransferJob) {
        if job.control.isCancelled() {
            finish(job, TransferJob.Result())
            return
        }
        let ffiMode: TransferMode = job.mode == .copy ? .copy : job.disposal == .trash ? .copyVerified : .move
        DispatchQueue.main.sync { job.state = job.control.isPaused() ? .paused : .running }
        if let custom = job.custom {
            job.lock.lock()
            job.unitsTotal = max(custom.bytes, 1)
            job.lock.unlock()
            DispatchQueue.main.async { job.bytes = custom.bytes }
            var result = TransferJob.Result()
            result.errors = custom.work(job.control, Advance(job))
            finish(job, result)
            return
        }
        let size = transferSize(paths: job.items.map(\.source), destDir: job.dest, mode: ffiMode)
        job.lock.lock()
        job.unitsTotal = size.units
        job.lock.unlock()
        DispatchQueue.main.async { job.bytes = size.bytes }

        var result = TransferJob.Result()
        let fmgr = FileManager.default
        let progress = Advance(job)
        for (i, item) in job.items.enumerated() {
            #if DEBUG
            job.debugBeforeItem(i)
            #endif
            if job.control.isCancelled() { break }
            var name = item.name
            let shown = (item.source as NSString).lastPathComponent
            // What was replaced comes back when nothing took its place.
            var replaced: (inTrash: String, original: String)?
            func bringBack() {
                guard let r = replaced, !fmgr.fileExists(atPath: r.original) else { return }
                let folder = (r.original as NSString).deletingLastPathComponent
                if (try? moveItem(src: r.inTrash, destDir: folder, name: (r.original as NSString).lastPathComponent)) != nil {
                    TrashBook.forget(r.inTrash)
                    result.replaced -= 1
                }
            }
            if item.replaces {
                let existing = (job.dest as NSString).appendingPathComponent(name)
                do {
                    var out: NSURL?
                    try fmgr.trashItem(at: URL(fileURLWithPath: existing), resultingItemURL: &out)
                    if let path = out?.path {
                        TrashBook.record(trashed: path, original: existing)
                        result.replaced += 1
                        replaced = (path, existing)
                    }
                } catch {
                    result.errors.append("\(shown): couldn’t move the existing item to the Trash — \(error.localizedDescription)")
                    continue
                }
            } else if fmgr.fileExists(atPath: (job.dest as NSString).appendingPathComponent(name)) {
                // Something took the name since the job was queued: never
                // overwrite. The next free name counts on from the original's
                // ("b 3.txt", not "b 2 2.txt").
                name = uniqueName(dir: job.dest, name: shown)
            }
            do {
                let to = try transferItem(src: item.source, destDir: job.dest, name: name, mode: ffiMode, control: job.control, progress: progress)
                if job.mode == .cut {
                    if job.disposal == .trash {
                        // The copy matches: the original goes to the Trash, where it can still be put back.
                        var out: NSURL?
                        do { try fmgr.trashItem(at: URL(fileURLWithPath: item.source), resultingItemURL: &out) } catch {
                            // No Trash there (some network drives): it was a copy, then, and both are safe.
                            result.created.append(to)
                            result.errors.append("“\(shown)” was copied. The original stays where it is: \(error.localizedDescription)")
                            continue
                        }
                        if let path = out?.path {
                            TrashBook.record(trashed: path, original: item.source)
                            result.trashed.append((item.source, path))
                        }
                    }
                    result.moved.append((item.source, to))
                } else {
                    result.created.append(to)
                }
            } catch FfiError.Cancelled {
                bringBack()
                break
            } catch {
                bringBack()
                result.errors.append("\(error)")
            }
            job.lock.lock()
            job.workerItemsDone = i + 1
            job.lock.unlock()
        }
        finish(job, result)
    }

    private func finish(_ job: TransferJob, _ result: TransferJob.Result) {
        DispatchQueue.main.async {
            job.result = result
            job.itemsDone = result.moved.count + result.created.count
            job.state = job.control.isCancelled() ? .cancelled : result.errors.isEmpty ? .done : .failed
            if job.state == .done { job.fraction = 1 }
            job.onFinish(job)
            self.notify()
        }
    }
}
