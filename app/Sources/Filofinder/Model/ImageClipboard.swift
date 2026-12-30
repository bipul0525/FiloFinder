import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Pictures to and from the clipboard: a copied picture becomes a file, and a
/// picture file is copied as the picture it holds, in its own format or another one.
enum ImageClipboard {
    static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, jpegType, .tiff, heicType,
                                                                     NSPasteboard.PasteboardType("public.webp"), NSPasteboard.PasteboardType("com.compuserve.gif")]

    /// Whether the clipboard holds a picture. Looks at what kinds are there, not at the data.
    static var hasImage: Bool { NSPasteboard.general.availableType(from: imageTypes) != nil }

    /// A picture read from the clipboard. `data` is what was copied, as it is, when that is a PNG, JPEG or HEIC.
    struct Found {
        let image: CGImage
        let data: Data?
        /// "png", "jpeg" or "heic"; nil for other kinds.
        let format: String?
        /// The copied file's name without its extension, when a file was copied.
        var name: String?
    }

    static func read() -> Found? {
        if let file {
            if Svg.isSvg(file) {
                let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
                return Svg.image(at: file).map { Found(image: $0, data: nil, format: nil, name: name) }
            }
            guard let data = FileManager.default.contents(atPath: file), var found = found(data) else { return nil }
            found.name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            return found
        }
        let pb = NSPasteboard.general
        guard let type = kind, let data = pb.data(forType: type) else { return nil }
        return found(data)
    }

    private static func found(_ data: Data) -> Found? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = upright(source) else { return nil }
        let format = CGImageSourceGetType(source).flatMap { formats[$0 as String] }
        return Found(image: image, data: format == nil ? nil : data, format: format)
    }

    private static let formats = ["public.png": "png", "public.jpeg": "jpeg", "public.heic": "heic"]

    /// The kind to read: JPEG or HEIC when it was put there first, as it was then copied as that; otherwise PNG before the rest.
    private static var kind: NSPasteboard.PasteboardType? {
        let pb = NSPasteboard.general
        if let first = pb.types?.first(where: imageTypes.contains), first == jpegType || first == heicType { return first }
        return pb.availableType(from: imageTypes)
    }

    /// "JPEG", "PNG", …: what the copied picture is.
    static var kindName: String? {
        if let file { return kindName(of: file) }
        return kind.flatMap { UTType($0.rawValue) }.map(name)
    }
    static func kindName(of path: String) -> String { UTType(filenameExtension: (path as NSString).pathExtension).map(name) ?? "Picture" }
    private static func name(_ type: UTType) -> String { (type.preferredFilenameExtension ?? "picture").uppercased().replacingOccurrences(of: "JPG", with: "JPEG") }

    // MARK: Picture files

    private static let readable = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])

    /// A file that can go on the clipboard as the picture it holds. Not one that is only in the cloud: it would have to be downloaded first.
    static func canCarry(_ path: String) -> Bool {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension), type.conforms(to: .image), readable.contains(type.identifier) || Svg.isSvg(path) else { return false }
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    /// What was copied here, so it need not be read back from the clipboard.
    private static var mine: (path: String, count: Int)?
    /// Files that were cut are on their way elsewhere: no picture is offered for them.
    static var cutAt = -1

    /// The one picture file on the clipboard, copied here, in Finder or in another app.
    static var file: String? {
        let pb = NSPasteboard.general, count = pb.changeCount
        guard count != cutAt else { return nil }
        if let mine, mine.count == count { return mine.path }
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], urls.count == 1, canCarry(urls[0].path) else { return nil }
        return urls[0].path
    }

    /// Copies a picture file: the picture itself in the format it has, for chats, editors and websites,
    /// and the file, for folders. Nothing is read or converted until an app asks for it.
    static func put(file path: String) {
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        // By what is inside: a JPEG may be called .png.
        let id = source.flatMap(CGImageSourceGetType) as String? ?? UTType(filenameExtension: (path as NSString).pathExtension)?.identifier ?? "public.png"
        let own = NSPasteboard.PasteboardType(id)
        let provider = FileProvider(path, own: own), item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [own] + [.png, .tiff].filter { $0 != own })
        item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
        current = provider
        mine = (path, pb.changeCount)
    }

    private final class FileProvider: NSObject, NSPasteboardItemDataProvider {
        let path: String, own: NSPasteboard.PasteboardType
        init(_ path: String, own: NSPasteboard.PasteboardType) { self.path = path; self.own = own }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            let data = type == own ? FileManager.default.contents(atPath: path)
                : ImageClipboard.image(at: path).flatMap { ImageClipboard.data($0, format: type == .tiff ? "tiff" : "png") }
            if let data { item.setData(data, forType: type) }
        }
    }

    /// Small, for the card, with how many pixels the picture itself has. Off the main thread.
    static func small(_ path: String, side: Int) -> (image: CGImage, pixels: CGSize)? {
        if Svg.isSvg(path) {
            guard let size = Svg.size(path), let image = Svg.image(at: path, side: side) else { return nil }
            return (image, size)
        }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? CGFloat ?? 0, h = props[kCGImagePropertyPixelHeight] as? CGFloat ?? 0
        // A camera held upright notes that the picture is to be turned.
        let turned = (props[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return (small, turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h))
    }

    /// The picture as it is seen: a camera's "this side up" note is applied.
    static func upright(_ source: CGImageSource) -> CGImage? {
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        if orientation == 1 { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        let side = max((props[kCGImagePropertyPixelWidth] as? Int) ?? 0, (props[kCGImagePropertyPixelHeight] as? Int) ?? 0, 1)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func image(at path: String) -> CGImage? {
        if Svg.isSvg(path) { return Svg.image(at: path) }
        return CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap(upright)
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    }

    /// JPEG has no see-through: what was clear becomes white, as on paper. Behind a white picture, which would vanish, it becomes dark.
    private static func onWhite(_ image: CGImage) -> CGImage {
        guard hasAlpha(image), let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(Ink(image).plate(onDark: false)?.cgColor ?? .white)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    /// `format` is "png", "jpeg", "heic" or "tiff".
    static func data(_ image: CGImage, format: String, quality: CGFloat = 0.9) -> Data? {
        let type: UTType = format == "png" ? .png : format == "heic" ? .heic : format == "tiff" ? .tiff : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, format == "jpeg" ? onWhite(image) : image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func fileExtension(_ format: String) -> String { format == "jpeg" ? "jpg" : format }

    /// Puts the picture on the clipboard as `format` ("png", "jpeg" or "heic") first. The other kinds apps
    /// ask for (PNG, JPEG, TIFF) are only made if an app asks for them. `original`: its bytes, when it has that format already.
    static func put(_ image: CGImage, format: String = "png", original: Data? = nil) {
        let first: NSPasteboard.PasteboardType = format == "jpeg" ? jpegType : format == "heic" ? heicType : .png
        let provider = Provider(image, first: first, original: original)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [first] + [.png, jpegType, .tiff].filter { $0 != first })
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
        current = provider
    }

    private static var current: NSObject?

    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let image: CGImage, first: NSPasteboard.PasteboardType, original: Data?
        init(_ image: CGImage, first: NSPasteboard.PasteboardType, original: Data?) { self.image = image; self.first = first; self.original = original }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            let format = type == .png ? "png" : type == .tiff ? "tiff" : type == heicType ? "heic" : "jpeg"
            if let data = (type == first ? original : nil) ?? ImageClipboard.data(image, format: format, quality: 0.92) { item.setData(data, forType: type) }
        }
    }
}
