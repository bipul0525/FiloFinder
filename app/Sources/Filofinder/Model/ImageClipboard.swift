import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Pictures to and from the clipboard: a copied picture becomes a file, and a
/// picture file is copied as PNG or JPEG to paste where files are not taken.
enum ImageClipboard {
    static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, jpegType, .tiff, heicType,
                                                                     NSPasteboard.PasteboardType("public.webp"), NSPasteboard.PasteboardType("com.compuserve.gif")]

    /// Whether the clipboard holds a picture. Looks at what kinds are there, not at the data.
    static var hasImage: Bool { NSPasteboard.general.availableType(from: imageTypes) != nil }

    /// The copied picture and, when it is already a PNG, its bytes as they are.
    static func read() -> (image: CGImage, png: Data?)? {
        let pb = NSPasteboard.general
        guard let type = pb.availableType(from: imageTypes), let data = pb.data(forType: type),
              let source = CGImageSourceCreateWithData(data as CFData, nil), let image = upright(source) else { return nil }
        return (image, type == .png ? data : nil)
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
        CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap(upright)
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    }

    /// JPEG has no see-through: what was clear becomes white, as on paper.
    private static func onWhite(_ image: CGImage) -> CGImage {
        guard hasAlpha(image), let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(.white)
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

    /// Puts the picture on the clipboard as `format` first. The other kinds apps ask
    /// for (PNG, TIFF) are only made if an app asks for them.
    static func put(_ image: CGImage, format: String = "png") {
        let provider = Provider(image)
        let item = NSPasteboardItem()
        let first: NSPasteboard.PasteboardType = format == "jpeg" ? jpegType : .png
        item.setDataProvider(provider, forTypes: [first] + [.png, jpegType, .tiff].filter { $0 != first })
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
        current = provider
    }

    private static var current: Provider?

    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            let format = type == .png ? "png" : type == .tiff ? "tiff" : "jpeg"
            if let data = ImageClipboard.data(image, format: format, quality: 0.92) { item.setData(data, forType: type) }
        }
    }
}
