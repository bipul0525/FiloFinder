import AppKit
import ImageIO
import QuickLookThumbnailing

/// Image thumbnails via ImageIO: uses the embedded EXIF thumbnail when one
/// exists, else a subsampled decode (PLAN §4 thumbs; moves into the Rust
/// core with a disk cache later). Never reads iCloud placeholders.
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, NSImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 6
        q.qualityOfService = .userInitiated
        return q
    }()

    init() {
        cache.countLimit = 3000
    }

    func cached(_ path: String, pixels: Int) -> NSImage? {
        cache.object(forKey: key(path, pixels))
    }

    /// Loads off the main thread; `done` runs on the main thread.
    /// Cancel the returned operation when the cell is reused.
    @discardableResult
    func load(_ path: String, pixels: Int, done: @escaping (NSImage?) -> Void) -> Operation? {
        let k = key(path, pixels)
        if let hit = cache.object(forKey: k) {
            done(hit)
            return nil
        }
        let op = BlockOperation()
        op.addExecutionBlock { [weak op, cache] in
            guard let op, !op.isCancelled else { return }
            let image = Self.makeThumbnail(path, pixels: pixels)
            if let image { cache.setObject(image, forKey: k) }
            OperationQueue.main.addOperation {
                if !op.isCancelled { done(image) }
            }
        }
        queue.addOperation(op)
        return op
    }

    /// Thumbnails for everything that isn't a plain image (PDF, video,
    /// documents, apps…) from the system Quick Look generator — the same
    /// previews Finder shows. Returns the request so it can be cancelled.
    @discardableResult
    func loadQuickLook(_ path: String, side: CGFloat, scale: CGFloat,
                       done: @escaping (NSImage?) -> Void) -> QLThumbnailGenerator.Request? {
        let k = "ql|\(Int(side * scale))|\(path)" as NSString
        if let hit = cache.object(forKey: k) {
            done(hit)
            return nil
        }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side),
                                                   scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [cache] rep, _ in
            let image = rep?.nsImage
            if let image { cache.setObject(image, forKey: k) }
            DispatchQueue.main.async { done(image) }
        }
        return request
    }

    func cancel(_ request: QLThumbnailGenerator.Request?) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
    }

    func image(_ path: String, maxPixels: Int, done: @escaping (NSImage?) -> Void) {
        queue.addOperation {
            let image = Self.makeThumbnail(path, pixels: maxPixels)
            OperationQueue.main.addOperation { done(image) }
        }
    }

    private func key(_ path: String, _ pixels: Int) -> NSString {
        versionLock.lock()
        let version = versions[path] ?? 0
        versionLock.unlock()
        return "\(pixels)|\(version)|\(path)" as NSString
    }

    private var versions: [String: Int] = [:]
    private let versionLock = NSLock()
    /// The picture at `path` was changed in place: what was drawn of it before is not used again.
    func forget(_ path: String) {
        versionLock.lock()
        versions[path, default: 0] += 1
        versionLock.unlock()
    }

    /// SF_DATALESS from <sys/stat.h>.
    private static let datalessFlag: UInt32 = 0x4000_0000

    private static func makeThumbnail(_ path: String, pixels: Int) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        // Reading a cloud placeholder would download the whole file.
        if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           status != .current {
            return nil
        }
        // Same for other cloud drives (Dropbox, OneDrive, Google Drive…):
        // a file whose contents are not on this Mac is marked "dataless".
        var info = stat()
        let there = lstat(path, &info) == 0
        if there, info.st_flags & Self.datalessFlag != 0 { return nil }
        let plain = [kCGImageSourceShouldCache: false] as CFDictionary
        // A picture in a ZIP is read from there, without unpacking it to the disk.
        let packed = there ? nil : packedPeek(path: path, max: 60_000_000)
        guard let source = packed.map({ CGImageSourceCreateWithData($0 as CFData, plain) }) ?? CGImageSourceCreateWithURL(url as CFURL, plain)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// Icons as Finder shows them.
enum Icons {
    /// Posted on the main thread when icons asked for with
    /// `icon(for:path:pixels:)` have been read. `object` is the
    /// `Set<String>` of their paths.
    static let loaded = Notification.Name("FilofinderIconsLoaded")

    // Main thread only.
    private static var byType: [String: NSImage] = [:]
    private static let byPath: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 4000
        return c
    }()
    private static var requested = Set<String>()

    /// Night Glass folders with their pictures peeking out, by path.
    private static let glassByPath: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1500
        return c
    }()
    /// Each theme draws its own.
    private static func key(_ path: String, _ style: AppTheme) -> NSString { "\(style.rawValue):\(path)" as NSString }
    /// Folders looked at that hold no pictures (they keep the plain glass folder).
    private static var noPictures = Set<String>()
    private static var glassRequested = Set<String>()
    private static var counts: [String: Int] = [:]
    /// When each of those folders last changed, as it was looked at.
    private static var stamps: [String: timespec] = [:]
    private static var rechecking = false, recheckAgain = false

    private static func stamp(_ path: String) -> timespec? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_mtimespec : nil
    }

    /// Something may have changed on disk: the folders looked at before are compared with what they
    /// were, in the background, and those that differ are looked at again. What is shown stays until then.
    static func recheckFolders() {
        guard AppTheme.isStyled, !stamps.isEmpty else { return }
        if rechecking { recheckAgain = true; return }
        rechecking = true
        let known = stamps
        queue.addOperation {
            var changed: [String] = [], gone = Set<String>()
            for (path, was) in known {
                guard let now = stamp(path) else { gone.insert(path); changed.append(path); continue }
                if now.tv_sec != was.tv_sec || now.tv_nsec != was.tv_nsec { changed.append(path) }
            }
            DispatchQueue.main.async {
                rechecking = false
                for path in changed {
                    stamps[path] = nil
                    noPictures.remove(path)
                    // The other themes' drawings of it are as old.
                    for style in AppTheme.all where style != AppTheme.chosen { glassByPath.removeObject(forKey: key(path, style)) }
                    if !gone.contains(path) { requestGlass(path) } else {
                        counts[path] = nil
                        glassByPath.removeObject(forKey: key(path, AppTheme.chosen))
                    }
                }
                if recheckAgain { recheckAgain = false; recheckFolders() }
            }
        }
    }

    /// How many items a folder holds (Night Glass), once looked up; asks for it if not.
    static func itemCount(_ path: String) -> Int? {
        if let hit = counts[path] { return hit }
        if AppTheme.isStyled { requestGlass(path) }
        return nil
    }

    /// "12 items", "1 item", "Empty".
    static func countText(_ n: Int) -> String { n == 0 ? "Empty" : n == 1 ? "1 item" : "\(n) items" }

    /// The folder's pictures are looked up in the background; the folder is drawn again with them.
    /// Not on network drives: it lists the whole folder.
    private static func requestGlass(_ path: String) {
        guard counts[path] == nil || !noPictures.contains(path), !Volumes.isNetwork(path), queue.operationCount < 400,
              glassRequested.insert(path).inserted else { return }
        let tint = GlassFolder.tint(for: path), style = AppTheme.chosen
        queue.addOperation {
            // Read first: a change while the folder is being listed is then seen next time.
            let seen = stamp(path)
            let image = GlassFolder.withPreviews(path: path, tint: tint, style: style)
            let count = (try? listDir(path: path, showHidden: false, backend: .bulk)).map { Int($0.count()) }
            DispatchQueue.main.async {
                glassRequested.remove(path)
                if let count { counts[path] = count }
                stamps[path] = seen
                if let image { glassByPath.setObject(image, forKey: key(path, style)) } else {
                    noPictures.insert(path)
                    glassByPath.removeObject(forKey: key(path, style))
                }
                if arrived.isEmpty {
                    DispatchQueue.main.async {
                        let paths = arrived
                        arrived = []
                        NotificationCenter.default.post(name: loaded, object: paths)
                    }
                }
                arrived.insert(path)
            }
        }
    }
    private static var arrived = Set<String>()
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Folders and packages (apps, bundles) get their *own* icon — app logos,
    /// Desktop/Documents/Downloads symbols, custom folder icons. Plain files
    /// share one icon per type, which is far cheaper.
    ///
    /// Never reads the disk on the calling (main) thread. Reading and first
    /// drawing an app's icon takes around 15 ms, so a folder of apps used to
    /// stall the window for a few hundred milliseconds. The type's generic
    /// icon is returned at once; the real one is read in the background at
    /// `pixels` size and announced with `loaded`.
    static func icon(for entry: EntryRow, path: String, pixels: Int) -> NSImage {
        switch entry.kind {
        case .folder where AppTheme.isStyled:
            if let hit = glassByPath.object(forKey: key(path, AppTheme.chosen)) { return hit }
            requestGlass(path)
            return GlassFolder.image(for: path)
        case .folder, .package, .symlink:
            if let hit = byPath.object(forKey: path as NSString) { return hit }
            request(path, pixels: pixels)
            return icon(for: entry)
        default:
            return icon(for: entry)
        }
    }

    /// The item's own icon if it has been read already.
    static func loadedIcon(_ path: String) -> NSImage? {
        if AppTheme.isStyled {
            if let glass = glassByPath.object(forKey: key(path, AppTheme.chosen)) { return glass }
            // A folder: the theme draws it, whatever icon the plain look read for it before.
            if counts[path] != nil || glassRequested.contains(path) { return GlassFolder.image(for: path) }
        }
        return byPath.object(forKey: path as NSString)
    }

    private static func request(_ path: String, pixels: Int) {
        // During a fast scroll through a huge folder, rows that are long
        // gone are not worth reading; they ask again when they come back.
        guard queue.operationCount < 400, requested.insert(path).inserted else { return }
        queue.addOperation {
            let image = NSWorkspace.shared.icon(forFile: path)
            warm(image, pixels: pixels)
            DispatchQueue.main.async {
                requested.remove(path)
                byPath.setObject(image, forKey: path as NSString)
                // One notification for everything that arrived in this turn of the run loop.
                if arrived.isEmpty {
                    DispatchQueue.main.async {
                        let paths = arrived
                        arrived = []
                        NotificationCenter.default.post(name: loaded, object: paths)
                    }
                }
                arrived.insert(path)
            }
        }
    }

    /// Draws the icon once, off screen. The first draw is the slow part (the
    /// system decodes and caches the icon), so it happens here and not when
    /// the row is painted.
    private static func warm(_ image: NSImage, pixels: Int) {
        let side = max(16, min(pixels, 512))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
    }

    static func icon(for entry: EntryRow) -> NSImage {
        let ext = (entry.name as NSString).pathExtension.lowercased()
        let key = (entry.kind == .package ? "pkg." : "") + ext
        if entry.kind == .folder { return AppTheme.isStyled ? GlassFolder.plain : NSWorkspace.shared.icon(for: .folder) }
        if let hit = byType[key] { return hit }
        let image = NSWorkspace.shared.icon(for: .init(filenameExtension: ext) ?? .data)
        byType[key] = image
        return image
    }
}
