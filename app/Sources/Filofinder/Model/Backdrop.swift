import AppKit
import CoreImage

/// A picture of the user's own behind the files: any image file, or
/// whatever picture is on the clipboard. It is softened (blurred) and
/// let through only as much as they choose, so names stay readable.
/// The picture is copied into the app's own folder, so the original can
/// be moved or deleted; it is blurred once when set, not while drawing.
final class Backdrop {
    static let shared = Backdrop()
    static let changed = Notification.Name("FilofinderBackdropChanged")

    private let file: URL
    private let defaults = UserDefaults.standard
    private let queue = DispatchQueue(label: "app.filofinder.backdrop", qos: .userInitiated)
    private var generation = 0
    /// The picture as it is drawn: scaled to the screen and blurred.
    private(set) var rendered: CGImage?
    /// The picture as chosen, scaled down (for the settings preview).
    private(set) var original: CGImage?

    /// 0 (sharp) to 40.
    var blur: Double {
        get { defaults.object(forKey: "backdropBlur") as? Double ?? 14 }
        set { defaults.set(min(40, max(0, newValue)), forKey: "backdropBlur"); render() }
    }

    /// How much of the picture shows through: 0.05 to 1.
    var strength: Double {
        get { defaults.object(forKey: "backdropStrength") as? Double ?? 0.35 }
        set { defaults.set(min(1, max(0.05, newValue)), forKey: "backdropStrength"); announce() }
    }

    /// The picture also runs behind the folder tree, as one picture across the window.
    var coversSidebar: Bool {
        get { defaults.object(forKey: "backdropSidebar") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "backdropSidebar"); announce() }
    }

    var isSet: Bool { original != nil }

    private init() {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("backdrop.png")
    }

    /// Reads the saved picture, if there is one. Off the main thread; the
    /// first window does not wait for it.
    func load() {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let file = self.file
        queue.async { [weak self] in
            guard let image = Self.read(file) else { return }
            DispatchQueue.main.async {
                self?.original = image
                self?.render()
            }
        }
    }

    /// A picture file becomes the backdrop. False if it could not be read as a picture.
    @discardableResult
    func set(file path: String) -> Bool {
        guard let image = Self.read(URL(fileURLWithPath: path)) else { return false }
        adopt(image)
        return true
    }

    /// The picture on the clipboard (a copied image, or a copied picture file) becomes the backdrop.
    @discardableResult
    func setFromClipboard() -> Bool {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first, set(file: url.path) { return true }
        guard let image = NSImage(pasteboard: board), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        adopt(Self.scaled(cg) ?? cg)
        return true
    }

    func remove() {
        try? FileManager.default.removeItem(at: file)
        original = nil
        rendered = nil
        generation += 1
        announce()
    }

    private func adopt(_ image: CGImage) {
        original = image
        let file = self.file
        queue.async {
            guard let out = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(out, image, nil)
            CGImageDestinationFinalize(out)
        }
        render()
    }

    /// Blurs the picture off the main thread, then tells the windows.
    private func render() {
        generation += 1
        let gen = generation
        guard let source = original else { announce(); return }
        let radius = blur
        queue.async { [weak self] in
            let out = Self.blurred(source, radius: radius)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.rendered = out
                self.announce()
            }
        }
    }

    private func announce() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    /// No bigger than a screen needs: a 40-megapixel photo is not kept whole.
    private static let maxSide = 2560

    private static func read(_ url: URL) -> CGImage? {
        if Svg.isSvg(url.path) { return Svg.image(at: url.path, side: maxSide) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func scaled(_ image: CGImage) -> CGImage? {
        let side = max(image.width, image.height)
        guard side > maxSide else { return image }
        let k = CGFloat(maxSide) / CGFloat(side)
        let (w, h) = (Int(CGFloat(image.width) * k), Int(CGFloat(image.height) * k))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static let context = CIContext()

    static func blurred(_ image: CGImage, radius: Double) -> CGImage {
        guard radius >= 0.5 else { return image }
        let input = CIImage(cgImage: image)
        // The radius is in points of a 1280-wide picture, so a slider position looks the same on any picture.
        let scale = Double(max(image.width, image.height)) / 1280
        let out = input.clampedToExtent().applyingGaussianBlur(sigma: radius * scale).cropped(to: input.extent)
        return context.createCGImage(out, from: input.extent) ?? image
    }
}
