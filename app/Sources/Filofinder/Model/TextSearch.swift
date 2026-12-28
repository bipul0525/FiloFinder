import AppKit
import PDFKit

/// One search for words inside the files of a folder. The core walks the folder and reads what it
/// can; PDFs, RTF and old Word files are read here, with the system's own readers.
///
/// Results arrive on the main thread a few times a second, in the order they are found, so rows
/// already on screen never move.
final class TextSearch: TextSearchSink, @unchecked Sendable {
    struct Hit {
        let row: SearchRow
        let match: TextMatch
        /// "Page 3", "Line 12", or nothing.
        let place: String
    }

    struct Outcome {
        var read = 0, tooLong = 0, inCloud = 0, unreadable = 0
        var reachedLimit = false
        var seconds = 0.0
    }

    static let limit = 500

    let root: String
    let words: String
    private let control = TransferControl()
    private let onHits: ([Hit]) -> Void
    private let onDone: (Outcome) -> Void
    private let readers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        q.qualityOfService = .userInitiated
        return q
    }()

    // Shared between the threads that read; guarded by `lock`.
    private let lock = NSLock()
    private var waiting: [Hit] = []
    private var flushPlanned = false
    private var found = 0
    private var systemRead = 0
    private var systemUnreadable = 0

    init(root: String, words: String, onHits: @escaping ([Hit]) -> Void, onDone: @escaping (Outcome) -> Void) {
        self.root = root
        self.words = words.precomposedStringWithCanonicalMapping
        self.onHits = onHits
        self.onDone = onDone
    }

    /// Starts after a short wait, so a search is not begun for every letter typed.
    func start(hidden: Bool, after delay: Double) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [self] in
            guard !control.isCancelled() else { return }
            let began = CFAbsoluteTimeGetCurrent()
            let s = searchText(root: root, text: words, hidden: hidden, limit: UInt32(Self.limit), home: Tab.home, control: control, sink: self)
            readers.waitUntilAllOperationsAreFinished()
            guard !control.isCancelled() || reachedLimit else { return }
            let outcome = Outcome(read: Int(s.read) + systemRead, tooLong: Int(s.tooLong), inCloud: Int(s.inCloud),
                                  unreadable: Int(s.unreadable) + systemUnreadable, reachedLimit: s.reachedLimit || reachedLimit,
                                  seconds: CFAbsoluteTimeGetCurrent() - began)
            DispatchQueue.main.async { [self] in
                flush()
                if !dropped { onDone(outcome) }
            }
        }
    }

    /// Main thread. Nothing is reported after this.
    func cancel() {
        dropped = true
        control.cancel()
        readers.cancelAllOperations()
    }

    /// Main thread only.
    private var dropped = false
    private var reachedLimit: Bool { lock.withLock { found >= Self.limit } }

    // MARK: From the core, on its threads

    func found(doc: TextDoc, at match: TextMatch) {
        add(doc, match, place: match.line > 0 ? "Line \(match.line.formatted())" : "")
    }

    func readWithSystem(doc: TextDoc) {
        readers.addOperation { [self] in
            guard !control.isCancelled() else { return }
            autoreleasepool {
                let path = doc.parent == "/" ? "/" + doc.name : doc.parent + "/" + doc.name
                guard let pages = DocumentText.pages(path, modified: doc.modified, stop: { self.control.isCancelled() }) else {
                    lock.withLock { systemUnreadable += 1 }
                    return
                }
                lock.withLock { systemRead += 1 }
                for (i, page) in pages.enumerated() {
                    guard let match = findWords(words: words, text: page) else { continue }
                    add(doc, match, place: pages.count > 1 ? "Page \((i + 1).formatted())" : "")
                    return
                }
            }
        }
    }

    private func add(_ doc: TextDoc, _ match: TextMatch, place: String) {
        let row = SearchRow(name: doc.name, parent: doc.parent, size: doc.size, modified: doc.modified, isFolder: false, isPackage: false,
                            hidden: doc.hidden, dataless: false, class: 0, volumeId: "", online: true)
        let plan: Bool = lock.withLock {
            guard found < Self.limit else { return false }
            found += 1
            waiting.append(Hit(row: row, match: match, place: place))
            defer { flushPlanned = true }
            return !flushPlanned
        }
        // The first rows show quickly, newest first; later ones join below them.
        if plan { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flush() } }
    }

    private func flush() {
        let hits: [Hit] = lock.withLock {
            defer { waiting = []; flushPlanned = false }
            return waiting
        }
        guard !dropped, !hits.isEmpty else { return }
        onHits(hits.sorted { $0.row.modified != $1.row.modified ? $0.row.modified > $1.row.modified : $0.row.name < $1.row.name })
    }
}

/// The text of PDFs, RTF and old Word files, page by page. What was read is remembered for a
/// while, since the next search is often the same words with a letter more.
enum DocumentText {
    private final class Pages {
        let pages: [String]
        init(_ pages: [String]) { self.pages = pages }
    }

    private static let cache: NSCache<NSString, Pages> = {
        let c = NSCache<NSString, Pages>()
        c.totalCostLimit = 40 * 1024 * 1024
        return c
    }()

    /// Nil when the file cannot be read (damaged, or locked with a password). Blocking.
    static func pages(_ path: String, modified: UInt32, stop: () -> Bool) -> [String]? {
        let key = "\(modified)|\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit.pages }
        var pages: [String] = []
        if path.lowercased().hasSuffix(".pdf") {
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), !doc.isLocked else { return nil }
            for i in 0..<doc.pageCount {
                if stop() { return [] }
                autoreleasepool { pages.append(doc.page(at: i)?.string?.precomposedStringWithCanonicalMapping ?? "") }
            }
        } else {
            let type: NSAttributedString.DocumentType = path.lowercased().hasSuffix(".rtf") ? .rtf : .docFormat
            guard let data = FileManager.default.contents(atPath: path),
                  let text = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) else { return nil }
            pages = [text.string.precomposedStringWithCanonicalMapping]
        }
        cache.setObject(Pages(pages), forKey: key, cost: pages.reduce(0) { $0 + $1.utf16.count * 2 })
        return pages
    }
}
