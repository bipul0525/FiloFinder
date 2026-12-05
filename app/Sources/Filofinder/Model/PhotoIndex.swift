import AppKit
import Vision

/// Finding pictures by what is in them ("dog", "beach", "receipt").
///
/// Off unless the user turns it on. When on, the pictures in the home
/// folder are looked at once each, on this Mac, with the system's own
/// image classifier (nothing is downloaded and nothing leaves the Mac),
/// and the words that describe each are kept in a small file.
final class PhotoIndex {
    static let shared = PhotoIndex()
    static let changed = Notification.Name("FilofinderPhotoIndexChanged")
    private static let key = "photoSearch"

    private struct Entry: Codable {
        var modified: Int
        var labels: [String]
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    private let file: URL
    private let queue = DispatchQueue(label: "app.filofinder.photos", qos: .utility)
    private var cancelled = false
    private(set) var scanning = false
    /// Pictures looked at so far / pictures there are (while scanning).
    private(set) var progress: (done: Int, total: Int) = (0, 0)

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.key) }
    var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    init() {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("photo-labels.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved }
    }

    /// Turns photo search on (and starts reading pictures) or off (and
    /// forgets what was read).
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.key)
        if on {
            scan()
        } else {
            cancelled = true
            lock.lock()
            entries = [:]
            lock.unlock()
            try? FileManager.default.removeItem(at: file)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    private func save() {
        lock.lock()
        let data = try? JSONEncoder().encode(entries)
        lock.unlock()
        if let data { try? data.write(to: file, options: .atomic) }
    }

    /// The words the system's classifier is confident about for a picture.
    static func labels(for path: String) -> [String] {
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])) != nil else { return [] }
        return (request.results ?? []).filter { $0.hasMinimumPrecision(0.75, forRecall: 0.3) || $0.confidence > 0.6 }
            .prefix(12).map { $0.identifier.replacingOccurrences(of: "_", with: " ").lowercased() }
    }

    /// Looks at the pictures that are new or changed. Runs in the
    /// background at low priority; safe to call again any time.
    func scan(home: String = Archive.home, done: (() -> Void)? = nil) {
        guard isEnabled, !scanning else { done?(); return }
        scanning = true
        cancelled = false
        let store = IndexService.shared.store
        queue.async { [weak self] in
            guard let self else { return }
            // The disk index knows where every picture is.
            let q = SearchQuery(text: "", foldersOnly: false, filesOnly: true, classes: [1], exts: [], minSize: 0, maxSize: 0, after: 0, before: 0,
                                under: home, volumes: [], skipBuried: true, sort: .date, limit: 50_000, boost: [], home: "", now: 0)
            let found = store.search(query: q).rows.filter { !$0.hidden && !$0.dataless && $0.size > 10_000 }
            let live = Set(found.map { SearchPanel.path(of: $0) })
            self.lock.lock()
            self.entries = self.entries.filter { live.contains($0.key) } // pictures that are gone
            let todo = found.filter { self.entries[SearchPanel.path(of: $0)]?.modified != Int($0.modified) }
            self.lock.unlock()
            DispatchQueue.main.async { self.progress = (0, todo.count) }
            for (i, row) in todo.enumerated() {
                if self.cancelled { break }
                let path = SearchPanel.path(of: row)
                let labels = Self.labels(for: path)
                self.lock.lock()
                self.entries[path] = Entry(modified: Int(row.modified), labels: labels)
                self.lock.unlock()
                if i % 50 == 49 {
                    self.save()
                    DispatchQueue.main.async {
                        self.progress.done = i + 1
                        NotificationCenter.default.post(name: Self.changed, object: nil)
                    }
                }
            }
            self.save()
            DispatchQueue.main.async {
                self.scanning = false
                self.progress = (todo.count, todo.count)
                NotificationCenter.default.post(name: Self.changed, object: nil)
                done?()
            }
        }
    }

    /// Pictures whose description has every one of `words` (a word may be
    /// the start of a label's word: "mount" finds "mountain").
    func search(_ words: [String], limit: Int = 60) -> [(path: String, label: String)] {
        let wanted = words.map { $0.lowercased() }.filter { $0.count >= 3 }
        guard isEnabled, !wanted.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        var out: [(String, String)] = []
        for (path, entry) in entries {
            var hit = ""
            let all = wanted.allSatisfy { w in
                guard let label = entry.labels.first(where: { $0.split(separator: " ").contains { $0.hasPrefix(w) } }) else { return false }
                hit = label
                return true
            }
            if all { out.append((path, hit)) }
        }
        return Array(out.sorted { $0.0 < $1.0 }.prefix(limit))
    }

    #if DEBUG
    func debugLabels(_ path: String) -> [String] { lock.lock(); defer { lock.unlock() }; return entries[path]?.labels ?? [] }
    #endif
}
