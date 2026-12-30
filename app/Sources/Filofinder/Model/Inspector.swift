import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Everything the inspector pane says about the selection, gathered off
/// the main thread. Sections with nothing to say are simply absent.
struct Inspection {
    struct Row: Equatable {
        let label: String
        let value: String
        /// What a click copies (the value, unless something fuller is meant, like a whole path).
        var copy: String?
    }

    struct Section: Equatable {
        let title: String
        var rows: [Row]
    }

    struct Big: Equatable {
        let name: String
        let path: String
        let bytes: Int64
        let isFolder: Bool
    }

    var paths: [String] = []
    var title = ""
    /// "JPEG image · 14 KB"
    var subtitle = ""
    /// Where the file's bytes are: this Mac, a named drive, iCloud, an archive.
    var place = ""
    var sections: [Section] = []
    /// Where it was downloaded from: the site's name, and the page to open.
    var sourceName = ""
    var sourcePage = ""
    /// A folder's biggest contents.
    var biggest: [Big] = []
    /// Other files that are the same, byte for byte (from the last Duplicates scan).
    var copies: [String] = []
    /// A better name, where this one says nothing; and why.
    var suggestedName = ""
    var suggestedWhy = ""
    var isImage = false
    /// The size a drawing (SVG) says it has. It can be made into a picture of any size, but not turned in place.
    var drawing: CGSize?
    /// The picture records where it was taken.
    var hasLocation = false
    var isFolder = false
    /// "Still uploading to Google Drive"; empty for what is in no cloud folder.
    var cloud = ""
    /// Text found in the picture or PDF (filled in a moment after the rest).
    var text: [String] = []
}

enum Inspector {
    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "bmp", "webp", "svg"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Where the file lives, in a few words.
    static func place(of path: String, info: FileInfo) -> String {
        if !info.cloud.isEmpty { return info.cloud }
        if let entry = Archive.shared.current.first(where: { Archive.shared.location(of: $0) == path || path.hasPrefix((Archive.shared.location(of: $0) ?? "\u{0}") + "/") }) {
            return "Archived on “\(entry.driveName)” · from \(SearchCell.tidy((entry.original as NSString).deletingLastPathComponent))"
        }
        if let drive = DriveRegistry.shared.drive(containing: path) {
            switch drive.kind {
            case .startup: return "On this Mac"
            case .network: return "On “\(drive.name)” (network)"
            default: return "On “\(drive.name)”"
            }
        }
        return "On this Mac"
    }

    private static func media(_ path: String) -> [Inspection.Row] {
        var rows: [Inspection.Row] = []
        let ext = (path as NSString).pathExtension.lowercased()
        let url = URL(fileURLWithPath: path)
        if isImage(path), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                rows.append(.init(label: "Dimensions", value: "\(w) × \(h)"))
            }
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                let f = DateFormatter()
                f.dateFormat = "yyyy:MM:dd HH:mm:ss"
                if let d = f.date(from: taken) { rows.append(.init(label: "Taken", value: dates.string(from: d))) }
            }
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let camera = [tiff[kCGImagePropertyTIFFMake] as? String, tiff[kCGImagePropertyTIFFModel] as? String].compactMap { $0 }.joined(separator: " ")
                if !camera.isEmpty { rows.append(.init(label: "Camera", value: camera)) }
            }
            if props[kCGImagePropertyGPSDictionary] != nil { rows.append(.init(label: "Location", value: "Recorded in the photo")) }
        } else if ext == "pdf", let doc = PDFDocument(url: url) {
            rows.append(.init(label: "Pages", value: "\(doc.pageCount)"))
            if let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty { rows.append(.init(label: "Title", value: title)) }
            if let author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty { rows.append(.init(label: "Author", value: author)) }
        } else if let type = UTType(filenameExtension: ext), type.conforms(to: .audiovisualContent) {
            let asset = AVURLAsset(url: url)
            let seconds = CMTimeGetSeconds(asset.duration)
            if seconds.isFinite, seconds > 0 {
                let s = Int(seconds.rounded())
                rows.append(.init(label: "Duration", value: s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)))
            }
            if let track = asset.tracks(withMediaType: .video).first {
                let size = track.naturalSize.applying(track.preferredTransform)
                rows.append(.init(label: "Dimensions", value: "\(Int(abs(size.width))) × \(Int(abs(size.height)))"))
            }
        }
        return rows
    }

    /// An app's version and which Macs it runs on.
    private static func app(_ path: String) -> [Inspection.Row] {
        guard (path as NSString).pathExtension.lowercased() == "app", let bundle = Bundle(path: path) else { return [] }
        var rows: [Inspection.Row] = []
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !version.isEmpty {
            rows.append(.init(label: "Version", value: version))
        }
        let archs = Set((bundle.executableArchitectures ?? []).map(\.intValue))
        let (arm, intel) = (archs.contains(NSBundleExecutableArchitectureARM64), archs.contains(NSBundleExecutableArchitectureX86_64))
        if arm || intel { rows.append(.init(label: "Made for", value: arm && intel ? "Apple silicon and Intel" : arm ? "Apple silicon" : "Intel (runs through Rosetta)")) }
        if let id = bundle.bundleIdentifier { rows.append(.init(label: "Identifier", value: id)) }
        return rows
    }

    /// Lines and words of a plain-text file (up to 5 MB; bigger ones are not read for this).
    private static func textCounts(_ path: String, size: Int64) -> [Inspection.Row] {
        let ext = (path as NSString).pathExtension.lowercased()
        guard size > 0, size <= 5_000_000, let type = UTType(filenameExtension: ext), type.conforms(to: .text),
              let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return [] }
        var lines = 0, words = 0, inWord = false
        for u in text.unicodeScalars {
            if u == "\n" { lines += 1 }
            let space = u.properties.isWhitespace
            if !space, !inWord { words += 1 }
            inWord = !space
        }
        if let last = text.unicodeScalars.last, last != "\n" { lines += 1 }
        return [.init(label: "Lines", value: lines.formatted()), .init(label: "Words", value: words.formatted())]
    }

    /// The file's SHA-256, read in pieces so a big file does not fill memory. Blocking.
    static func sha256(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            // Nothing more (nil or empty) is the end of the file; only a thrown error is a failure.
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        } catch { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Everything about the selection except the text in it (see `text`).
    /// Reads the disk, the index and Spotlight: off the main thread.
    static func load(_ paths: [String]) -> Inspection {
        var out = Inspection()
        out.paths = paths
        guard let first = paths.first else { return out }
        if paths.count > 1 {
            let all = paths.map(FileInfo.load)
            let known = all.compactMap { $0.isFolder ? $0.onDisk : $0.size }
            let folders = all.filter(\.isFolder).count
            out.title = "\(paths.count.formatted()) items"
            out.subtitle = (known.count < all.count ? "at least " : "") + Storage.text(known.reduce(0, +))
            out.place = "\(folders) \(folders == 1 ? "folder" : "folders"), \(all.count - folders) \(all.count - folders == 1 ? "file" : "files")"
            let folder = (first as NSString).deletingLastPathComponent
            out.sections = [.init(title: "Details", rows: [.init(label: "Where", value: SearchCell.tidy(folder), copy: folder)])]
            return out
        }
        let info = FileInfo.load(first)
        out.title = info.name
        out.isFolder = info.isFolder
        out.isImage = isImage(first)
        if Svg.isSvg(first), !info.isFolder { out.drawing = Svg.size(first) }
        let size = info.isFolder ? info.onDisk : info.size
        out.subtitle = info.kind + (size.map { " · " + Storage.text($0) } ?? "") + (info.items.map { " · \($0.formatted()) \($0 == 1 ? "item" : "items")" } ?? "")
        out.place = place(of: first, info: info)
        out.cloud = info.cloud

        var details: [Inspection.Row] = []
        if let d = info.created { details.append(.init(label: "Created", value: dates.string(from: d))) }
        if let d = info.modified { details.append(.init(label: "Modified", value: dates.string(from: d))) }
        if let d = info.lastOpened { details.append(.init(label: "Last opened", value: dates.string(from: d))) }
        if let added = (try? URL(fileURLWithPath: first).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate {
            details.append(.init(label: "Added", value: dates.string(from: added)))
        }
        let folder = (first as NSString).deletingLastPathComponent
        details.append(.init(label: "Where", value: SearchCell.tidy(folder), copy: first))
        if let s = info.size, let d = info.onDisk, !info.isFolder, abs(d - s) > 65_536 { details.append(.init(label: "On disk", value: Storage.text(d))) }
        if info.access != "You can read and write" { details.append(.init(label: "Access", value: info.access)) }
        out.sections.append(.init(title: "Details", rows: details))

        let media = info.isFolder ? [] : out.drawing.map { [.init(label: "Dimensions", value: "\(Int($0.width.rounded())) × \(Int($0.height.rounded()))")] } ?? media(first)
        if !media.isEmpty { out.sections.append(.init(title: "Media", rows: media)) }
        out.hasLocation = media.contains { $0.label == "Location" }
        let app = app(first)
        if !app.isEmpty { out.sections.append(.init(title: "App", rows: app)) }
        if !info.isFolder, out.drawing == nil, let s = info.size {
            let counts = textCounts(first, size: s)
            if !counts.isEmpty { out.sections.append(.init(title: "Length", rows: counts)) }
        }

        if !info.downloadedFrom.isEmpty {
            let page = info.downloadedFrom.last { URL(string: $0)?.host != nil } ?? info.downloadedFrom[0]
            out.sourcePage = page
            out.sourceName = FileInfo.site([page]) ?? page
            var rows = [Inspection.Row(label: "Page", value: page)]
            if let file = info.downloadedFrom.first, file != page { rows.append(.init(label: "File", value: file)) }
            out.sections.append(.init(title: "Downloaded From", rows: rows))
        }

        if info.isFolder {
            let listing = IndexService.shared.store.spaceIn(path: first, volume: nil, limit: 5)
            out.biggest = listing.children.filter { $0.disk > 0 }.map {
                Inspection.Big(name: $0.name, path: first + "/" + $0.name, bytes: Int64($0.disk), isFolder: $0.isFolder && !$0.isPackage)
            }
        } else {
            out.copies = KnownDuplicates.others(of: first)
        }
        return out
    }

    /// A better name for a file whose name says nothing, from what is inside it. This can
    /// read the words in a picture, which takes a moment: asked for after the rest is shown.
    static func suggestion(for path: String) -> (name: String, why: String)? {
        let file = (path as NSString).lastPathComponent, folder = (path as NSString).deletingLastPathComponent
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        guard SmartRename.isMeaningless((file as NSString).deletingPathExtension), let found = SmartRename.suggest(path) else { return nil }
        let ext = (file as NSString).pathExtension
        let name = found.name + (ext.isEmpty ? "" : "." + ext)
        guard name != file, !FileManager.default.fileExists(atPath: folder + "/" + name) else { return nil }
        return (name, "From " + found.reason)
    }

    /// The text in a picture or PDF (slower: asked for once the selection rests).
    static func text(_ path: String) -> [String] {
        TextReader.canRead(path) ? TextReader.lines(in: path, limit: 40) : []
    }
}

/// What the last Duplicates scan found, so other parts of the app can
/// say "there are 2 more copies of this".
enum KnownDuplicates {
    private static var groups: [[String]] = []
    private static let lock = NSLock()

    static func set(_ found: [[String]]) {
        lock.lock()
        groups = found
        lock.unlock()
    }

    static func others(of path: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return groups.first { $0.contains(path) }?.filter { $0 != path && FileManager.default.fileExists(atPath: $0) } ?? []
    }
}

/// Quick changes to a picture. Each writes a new file beside the
/// original; the original is never changed.
enum ImageActions {
    enum Action: Equatable {
        case convert(to: String, side: Int? = nil)      // "png", "jpeg", "heic"; `side` for a drawing (SVG): the longer side
        case resize(maxSide: Int)
        case compress                  // JPEG at lower quality
        case rotate                    // a quarter turn clockwise
        case removeLocation            // the same picture without where it was taken
    }

    /// A copy without the recorded location; everything else (date, camera) stays.
    /// The pixels are copied as they are where the format allows it.
    private static func withoutLocation(_ source: CGImageSource, path: String) throws -> String {
        let ns = (path as NSString).lastPathComponent as NSString
        let folder = (path as NSString).deletingLastPathComponent
        let dest = folder + "/" + uniqueName(dir: folder, name: ns.deletingPathExtension + " no location." + ns.pathExtension)
        let url = URL(fileURLWithPath: dest) as CFURL
        let failed = NSError(domain: "Filofinder", code: 4, userInfo: [NSLocalizedDescriptionKey: "The location could not be taken out of this picture."])
        guard let type = CGImageSourceGetType(source) else { throw failed }
        var done = false
        if let out = CGImageDestinationCreateWithURL(url, type, 1, nil) {
            let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
            var gps: [String] = []
            CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { tagPath, _ in
                if (tagPath as String).contains("GPS") { gps.append(tagPath as String) }
                return true
            }
            for tagPath in gps { CGImageMetadataRemoveTagWithPath(meta, nil, tagPath as CFString) }
            done = CGImageDestinationCopyImageSource(out, source, [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: false] as CFDictionary, nil)
        }
        if !done {
            // This format cannot be rewritten without re-encoding: write it again, minus the location.
            try? FileManager.default.removeItem(atPath: dest)
            guard let out = CGImageDestinationCreateWithURL(url, type, 1, nil) else { throw failed }
            CGImageDestinationAddImageFromSource(out, source, 0, [kCGImagePropertyGPSDictionary: kCFNull as Any, kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(out) else { try? FileManager.default.removeItem(atPath: dest); throw failed }
        }
        // Only hand it over if the location is really gone.
        guard let check = CGImageSourceCreateWithURL(url, nil), let props = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyGPSDictionary] == nil else {
            try? FileManager.default.removeItem(atPath: dest)
            throw failed
        }
        return dest
    }

    /// Turns the picture itself a quarter clockwise, as Finder's Rotate does: no second file.
    /// The turned picture is written beside the original and then put in its place, so a
    /// failure half way leaves the original as it was. Date, camera and place are kept.
    private static func rotateInPlace(_ source: CGImageSource, path: String) throws -> String {
        let failed = NSError(domain: "Filofinder", code: 5, userInfo: [NSLocalizedDescriptionKey: "This picture could not be turned."])
        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let (pw, ph) = ((props[kCGImagePropertyPixelWidth] as? Int) ?? 0, (props[kCGImagePropertyPixelHeight] as? Int) ?? 0)
        // As it is seen: a camera's "this side up" note is applied first, then dropped.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(pw, ph, 1)]
        guard pw > 0, ph > 0, let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let type = CGImageSourceGetType(source) else { throw failed }
        let (w, h) = (upright.height, upright.width)
        let alpha: CGImageAlphaInfo = [.none, .noneSkipLast, .noneSkipFirst].contains(upright.alphaInfo) ? .noneSkipLast : .premultipliedLast
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: upright.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: alpha.rawValue) else { throw failed }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.rotate(by: -.pi / 2)
        ctx.draw(upright, in: CGRect(x: 0, y: 0, width: upright.width, height: upright.height))
        guard let turned = ctx.makeImage() else { throw failed }
        for key in [kCGImagePropertyOrientation, kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight] { props[key] = nil }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = w
            exif[kCGImagePropertyExifPixelYDimension] = h
            props[kCGImagePropertyExifDictionary] = exif
        }
        props[kCGImageDestinationLossyCompressionQuality] = 0.95
        let folder = (path as NSString).deletingLastPathComponent
        let temp = folder + "/.turning-" + UUID().uuidString + "." + (path as NSString).pathExtension
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: temp) as CFURL, type, 1, nil) else { throw failed }
        CGImageDestinationAddImage(out, turned, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { try? FileManager.default.removeItem(atPath: temp); throw failed }
        do {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: temp))
        } catch {
            try? FileManager.default.removeItem(atPath: temp)
            throw error
        }
        return path
    }

    private static func type(_ ext: String) -> CFString {
        switch ext.lowercased() {
        case "png": return UTType.png.identifier as CFString
        case "heic", "heif": return UTType.heic.identifier as CFString
        case "tiff", "tif": return UTType.tiff.identifier as CFString
        default: return UTType.jpeg.identifier as CFString
        }
    }

    /// A drawing made into a picture. It has no size of its own to speak of: `side` is the one chosen.
    private static func drawing(_ action: Action, path: String) throws -> String {
        guard case .convert(let to, let side) = action else {
            throw NSError(domain: "Filofinder", code: 6, userInfo: [NSLocalizedDescriptionKey: "Convert the drawing to a picture first."])
        }
        guard let image = Svg.image(at: path, side: side), let data = ImageClipboard.data(image, format: to) else {
            throw NSError(domain: "Filofinder", code: 1, userInfo: [NSLocalizedDescriptionKey: "This drawing could not be read."])
        }
        let folder = (path as NSString).deletingLastPathComponent, stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = uniqueName(dir: folder, name: stem + (side.map { " \($0)px" } ?? "") + "." + ImageClipboard.fileExtension(to))
        try data.write(to: URL(fileURLWithPath: folder + "/" + name), options: .withoutOverwriting)
        return folder + "/" + name
    }

    /// Does the action and returns the new file's path. Blocking.
    static func perform(_ action: Action, on path: String) throws -> String {
        if Svg.isSvg(path) { return try drawing(action, path: path) }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "Filofinder", code: 1, userInfo: [NSLocalizedDescriptionKey: "This picture could not be read."])
        }
        if action == .removeLocation { return try withoutLocation(source, path: path) }
        if action == .rotate { return try rotateInPlace(source, path: path) }
        let ns = (path as NSString).lastPathComponent as NSString
        let (stem, oldExt) = (ns.deletingPathExtension, ns.pathExtension)
        var ext = oldExt.isEmpty ? "jpg" : oldExt
        var suffix = ""
        var quality: CGFloat = 0.9
        func redraw(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            draw(ctx)
            return ctx.makeImage()
        }
        switch action {
        case .convert(let to, _):
            ext = to == "jpeg" ? "jpg" : to
        case .resize(let maxSide):
            let scale = min(1, CGFloat(maxSide) / CGFloat(max(image.width, image.height)))
            let (w, h) = (max(1, Int(CGFloat(image.width) * scale)), max(1, Int(CGFloat(image.height) * scale)))
            if let small = redraw(width: w, height: h, { $0.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }) { image = small }
            suffix = " \(max(image.width, image.height))px"
        case .compress:
            ext = "jpg"
            quality = 0.6
            suffix = " smaller"
        case .rotate:
            let (w, h) = (image.height, image.width)
            let original = image
            if let turned = redraw(width: w, height: h, { ctx in
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.rotate(by: -.pi / 2)
                ctx.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height))
            }) { image = turned }
            suffix = " rotated"
        case .removeLocation: break
        }
        let folder = (path as NSString).deletingLastPathComponent
        let name = uniqueName(dir: folder, name: stem + suffix + "." + ext)
        let dest = folder + "/" + name
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dest) as CFURL, type(ext), 1, nil) else {
            throw NSError(domain: "Filofinder", code: 2, userInfo: [NSLocalizedDescriptionKey: "This Mac cannot write \(ext.uppercased()) pictures."])
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(out) else {
            try? FileManager.default.removeItem(atPath: dest)
            throw NSError(domain: "Filofinder", code: 3, userInfo: [NSLocalizedDescriptionKey: "The new picture could not be written."])
        }
        return dest
    }
}
