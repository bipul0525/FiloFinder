import AppKit

/// One job that can take a while (moving to the Trash, deleting, zipping, undoing…): what it is
/// doing, how far it is, and a way to stop it. Copies and moves have a queue of their own, `Transfers`.
///
/// The numbers are written by the thread that does the work and read by the card that shows them.
final class Work: TransferProgress, @unchecked Sendable {
    enum Kind { case trash, delete, zip, unzip, back, other }

    let title: String
    let kind: Kind
    /// The files it is about, for the picture on the card.
    let files: [String]
    /// nil = it cannot be stopped half-way.
    let control: TransferControl?
    let began = CACurrentMediaTime()

    private let lock = NSLock()
    private var done: UInt64 = 0
    private var total: UInt64 = 0
    private var countsBytes = false
    private var note = ""

    init(_ title: String, kind: Kind, files: [String] = [], cancellable: Bool = false) {
        self.title = title
        self.kind = kind
        self.files = files
        control = cancellable ? TransferControl() : nil
    }

    var isCancelled: Bool { control?.isCancelled() ?? false }

    /// What there is to do in all, once that is known. Until then the bar only moves to and fro.
    func expect(_ total: UInt64, bytes: Bool) {
        lock.lock()
        self.total = total
        countsBytes = bytes
        lock.unlock()
    }

    func advanced(bytes: UInt64) {
        lock.lock()
        done += bytes
        lock.unlock()
        #if DEBUG
        if Self.debugSlow > 0 { Thread.sleep(forTimeInterval: Self.debugSlow) }
        #endif
    }

    #if DEBUG
    /// Test hook: every piece of a zip takes this much longer, so its bar can be watched.
    nonisolated(unsafe) static var debugSlow: TimeInterval = 0
    #endif

    /// The item it is at now.
    func now(_ text: String) {
        lock.lock()
        note = text
        lock.unlock()
    }

    /// nil = not known.
    var fraction: Double? {
        lock.lock()
        defer { lock.unlock() }
        return total > 0 ? min(1, Double(done) / Double(total)) : nil
    }

    /// "1.2 GB of 4 GB", "3 of 12 · holiday.mov", "holiday.mov"
    var detail: String {
        lock.lock()
        let (done, total, bytes, note) = (min(self.done, self.total), self.total, countsBytes, self.note)
        lock.unlock()
        if isCancelled { return "Stopping…" }
        func size(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }
        guard total > 1 else { return note }
        let count = bytes ? "\(size(done)) of \(size(total))" : "\(done.formatted()) of \(total.formatted())"
        return note.isEmpty ? count : "\(count) · \(note)"
    }
}

/// What is under way in one window, and what was said when the last of it ended.
final class WorkList {
    struct Ending {
        let text: String
        let kind: Work.Kind
        /// Offers Undo, for as long as the card stays.
        let undo: Bool
        /// Stopped before it was through.
        let stopped: Bool
    }

    private(set) var active: [Work] = []
    /// Called on the main thread when something starts or ends.
    var onChange: () -> Void = {}
    var onEnd: (Work, Ending?) -> Void = { _, _ in }

    @discardableResult
    func begin(_ title: String, kind: Work.Kind = .other, files: [String] = [], cancellable: Bool = false) -> Work {
        let work = Work(title, kind: kind, files: files, cancellable: cancellable)
        begin(work)
        return work
    }

    func begin(_ work: Work) {
        active.append(work)
        onChange()
    }

    func end(_ work: Work, _ ending: Ending? = nil) {
        active.removeAll { $0 === work }
        onEnd(work, ending)
        onChange()
    }

    func end(_ work: Work, saying text: String?) {
        end(work, text.map { Ending(text: $0, kind: work.kind, undo: false, stopped: false) })
    }
}
