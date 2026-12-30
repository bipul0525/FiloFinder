import AppKit
import ImageIO

/// The inspector's own picture preview. Quick Look draws in another process
/// and can stay blank; a picture is decoded here instead, so it always shows.
final class PicturePreview: NSView {
    private let view = NSImageView()
    /// Behind a picture with clear parts that could not be seen on the window as it is.
    private let plate = NSView()
    private var ink: Ink?
    private var insets: [NSLayoutConstraint] = []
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
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 8
        plate.isHidden = true
        addSubview(plate)
        for v in [view, note] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        insets = [view.leadingAnchor.constraint(equalTo: leadingAnchor), trailingAnchor.constraint(equalTo: view.trailingAnchor),
                  view.topAnchor.constraint(equalTo: topAnchor), bottomAnchor.constraint(equalTo: view.bottomAnchor)]
        NSLayoutConstraint.activate(insets + [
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
        // A drawing fills the pane whatever size it says it has.
        if Svg.isSvg(path) { return Svg.image(at: path, side: maxSide).map { NSImage(cgImage: $0, size: NSSize(width: $0.width / 2, height: $0.height / 2)) } }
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
        ink = nil
        placePlate()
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
            let ink = (path as NSString).pathExtension.lowercased() == "gif" ? nil : image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(Ink.init)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.note.isHidden = true
                guard let image else { self.path = nil; failed(); return }
                self.view.image = image
                self.ink = ink
                self.placePlate()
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
        ink = nil
        placePlate()
        note.isHidden = true
    }

    // MARK: What is behind it

    private func placePlate() {
        let color = ink?.plate(onDark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let room: CGFloat = color != nil || path.map(Svg.isSvg) == true ? 16 : 0
        for c in insets where c.constant != room { c.constant = room }
        plate.isHidden = color == nil
        plate.layer?.backgroundColor = color?.cgColor
        guard color != nil, let size = view.image?.size, size.width > 0, size.height > 0 else { return }
        let area = bounds.insetBy(dx: room, dy: room), k = min(1, area.width / size.width, area.height / size.height)
        let shown = NSSize(width: size.width * k, height: size.height * k)
        plate.frame = NSRect(x: bounds.midX - shown.width / 2, y: bounds.midY - shown.height / 2, width: shown.width, height: shown.height).insetBy(dx: -10, dy: -10)
    }

    override func layout() {
        super.layout()
        placePlate()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placePlate()
    }

    var debugPlate: Bool { !plate.isHidden }
}
