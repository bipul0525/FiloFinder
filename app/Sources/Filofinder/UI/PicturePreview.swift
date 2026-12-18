import AppKit
import ImageIO

/// The inspector's own picture preview. Quick Look draws in another process
/// and can stay blank; a picture is decoded here instead, so it always shows.
final class PicturePreview: NSView {
    private let view = NSImageView()
    private let note = UI.label("", size: 12, color: .tertiaryLabelColor)
    private var generation = 0
    private(set) var path: String?
    /// The size of the picture on screen now, in pixels (nil while loading or when it failed).
    private(set) var shownPixels: NSSize?
    private static let queue = DispatchQueue(label: "app.filofinder.picture", qos: .userInitiated)

    override init(frame: NSRect) {
        super.init(frame: frame)
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.animates = true
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .vertical)
        note.alignment = .center
        note.isHidden = true
        for v in [view, note] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
            note.centerXAnchor.constraint(equalTo: centerXAnchor), note.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Decodes a picture small enough for the pane, turned the way it is meant to be seen.
    static func decode(_ path: String, maxSide: Int = 1800) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "gif" { return NSImage(contentsOf: url) } // keeps its frames
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxSide]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Shown at its own size in points on a Retina screen: two pixels to a point.
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
    }

    /// Shows the picture at `path`. `failed` is called if it cannot be read here.
    func load(_ path: String, failed: @escaping () -> Void) {
        generation += 1
        let gen = generation
        self.path = path
        shownPixels = nil
        view.image = nil
        note.isHidden = true
        setAccessibilityLabel((path as NSString).lastPathComponent)
        // Only say "Loading" when it takes long enough to notice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, gen == self.generation, self.view.image == nil else { return }
            self.note.stringValue = "Loading…"
            self.note.isHidden = false
        }
        Self.queue.async { [weak self] in
            let image = Self.decode(path)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.note.isHidden = true
                guard let image else { self.path = nil; failed(); return }
                self.view.image = image
                let rep = image.representations.first
                self.shownPixels = NSSize(width: rep?.pixelsWide ?? Int(image.size.width), height: rep?.pixelsHigh ?? Int(image.size.height))
            }
        }
    }

    func clear() {
        generation += 1
        path = nil
        shownPixels = nil
        view.image = nil
        note.isHidden = true
    }
}
