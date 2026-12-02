import AppKit
import CoreServices

/// Finder colour tags: reading them per file, finding tagged files with
/// Spotlight, and notifying views when tags change.
enum Tags {
    static let colors: [(name: String, color: NSColor)] = [
        ("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow), ("Green", .systemGreen),
        ("Blue", .systemBlue), ("Purple", .systemPurple), ("Gray", .systemGray),
    ]
    static let changed = Notification.Name("FilofinderTagsChanged")

    /// Pseudo-path for a tag's results tab ("tag:Red").
    static func path(for tag: String) -> String { "tag:" + tag }
    static func tag(fromPath path: String) -> String? { path.hasPrefix("tag:") ? String(path.dropFirst(4)) : nil }

    static func color(named name: String) -> NSColor? {
        let n = name.lowercased() == "grey" ? "gray" : name.lowercased()
        return colors.first { $0.name.lowercased() == n }?.color
    }

    // MARK: Colours per file (read in the background, cached)

    /// Posted on the main thread when colours that were not known (or were
    /// out of date) have been read. `object` is the `Set<String>` of paths
    /// whose colours changed; views repaint only those rows.
    static let colorsLoaded = Notification.Name("FilofinderTagColorsLoaded")

    private final class Entry {
        let colors: [NSColor]
        let epoch: Int
        init(_ colors: [NSColor], _ epoch: Int) { self.colors = colors; self.epoch = epoch }
    }

    // Main thread only.
    private static let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 20000
        return c
    }()
    private static var epoch = 0
    /// Paths waiting to be read; the most recently asked-for are read first,
    /// because those are the rows on screen now.
    private static var pending: [String] = []
    private static var requested = Set<String>()
    private static var reading = false
    private static let readQueue = DispatchQueue(label: "app.filofinder.tags", qos: .userInitiated)

    /// Marks every cached colour as possibly out of date. The old value keeps
    /// showing until the fresh one arrives, so refreshing a folder never
    /// makes the dots blink.
    static func clearCache() { epoch += 1 }

    /// Colours of a file's tags (non-colour tags are ignored).
    ///
    /// Never touches the disk: returns what is cached (nothing, the first
    /// time) and reads the real value in the background, then posts
    /// `colorsLoaded` if it differs. Reading tags can block for a long time
    /// (a macOS privacy check, a slow network drive), and this is called
    /// while rows are being drawn. Main thread only.
    static func colorsFor(_ path: String) -> [NSColor] {
        let hit = cache.object(forKey: path as NSString)
        if hit?.epoch != epoch, requested.insert(path).inserted {
            pending.append(path)
            readNextBatch()
        }
        return hit?.colors ?? []
    }

    private static func readNextBatch() {
        guard !reading, !pending.isEmpty else { return }
        reading = true
        let batch = Array(pending.suffix(64).reversed())
        pending.removeLast(batch.count)
        // Rows that scrolled far away are not worth a read; they ask again if they come back.
        if pending.count > 2000 {
            pending.prefix(pending.count - 2000).forEach { requested.remove($0) }
            pending.removeFirst(pending.count - 2000)
        }
        let readEpoch = epoch
        readQueue.async {
            let results = batch.map { path -> [NSColor] in
                let names = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
                return names.compactMap(color(named:))
            }
            DispatchQueue.main.async {
                var changed = Set<String>()
                for (path, colors) in zip(batch, results) {
                    requested.remove(path)
                    if (cache.object(forKey: path as NSString)?.colors ?? []) != colors { changed.insert(path) }
                    cache.setObject(Entry(colors, readEpoch), forKey: path as NSString)
                }
                reading = false
                if !changed.isEmpty { NotificationCenter.default.post(name: colorsLoaded, object: changed) }
                readNextBatch()
            }
        }
    }

    /// Every item on this Mac carrying `tag`, via the Spotlight index
    /// (blocking — call off the main thread).
    static func search(_ tag: String) -> [String] {
        let escaped = tag.replacingOccurrences(of: "\"", with: "\\\"")
        guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemUserTags == \"\(escaped)\"c" as CFString, nil, nil)
        else { return [] }
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var paths: [String] = []
        for i in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if let path = MDItemCopyAttribute(item, kMDItemPath) as? String { paths.append(path) }
        }
        return paths
    }

    /// "● ● Name": coloured dots before a name, as Finder shows tagged items.
    static func label(_ name: String, colors: [NSColor], font: NSFont, textColor: NSColor,
                      alignment: NSTextAlignment) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = alignment == .center ? .byWordWrapping : .byTruncatingMiddle
        let s = NSMutableAttributedString()
        for c in colors.prefix(3) {
            s.append(NSAttributedString(string: "●", attributes: [.foregroundColor: c, .font: font]))
        }
        if !colors.isEmpty { s.append(NSAttributedString(string: "\u{202F}", attributes: [.font: font])) }
        s.append(NSAttributedString(string: name, attributes: [.foregroundColor: textColor, .font: font]))
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        return s
    }
}
