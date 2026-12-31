import AppKit
import CoreImage

/// How the window looks. Default is the plain look and follows Light or Dark. Night Glass is
/// always dark: frosted glass over the desktop, a soft glow at the top, folders made of glass,
/// and the logo's pink as its accent. Filo is always light and drawn like the logo (see `Filo`).
enum AppTheme: String {
    case standard, glass, filo

    static let changed = Notification.Name("FilofinderThemeChanged")

    /// The theme the user picked.
    static var chosen: AppTheme {
        get { AppTheme(rawValue: UserDefaults.standard.string(forKey: "appTheme") ?? "") ?? .standard }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: "appTheme")
            apply()
        }
    }

    /// Glass is showing. With "Reduce transparency" on in System Settings the plain look is used.
    static var isGlass: Bool { chosen == .glass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }

    static var isFilo: Bool { chosen == .filo }

    /// A look of its own is showing, with its own folders, icons and controls (not the plain one).
    static var isStyled: Bool { isGlass || isFilo }

    // MARK: Surfaces

    private final class Surface {
        weak var view: NSVisualEffectView?
        let material: NSVisualEffectView.Material
        /// Keeps the window's top bars as dark as the rest in Night Glass, whatever the desktop's colours, and paints them in Filo.
        let shade = PassiveView()
        init(_ view: NSVisualEffectView, _ material: NSVisualEffectView.Material) {
            self.view = view
            self.material = material
            shade.frame = view.bounds
            shade.wantsLayer = true
            shade.autoresizingMask = [.width, .height]
            view.addSubview(shade, positioned: .below, relativeTo: nil)
        }
    }

    private static var surfaces: [Surface] = []
    private static var watching = false

    /// A bar or card that has `material` in the plain look and is frosted glass in Glass.
    static func surface(_ view: NSVisualEffectView, material: NSVisualEffectView.Material) {
        if !watching {
            watching = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                              object: nil, queue: .main) { _ in apply() }
        }
        surfaces.removeAll { $0.view == nil }
        let s = Surface(view, material)
        surfaces.append(s)
        style(s)
    }

    private static func style(_ s: Surface) {
        guard let view = s.view else { return }
        let bar = s.material == .titlebar
        s.shade.isHidden = !(isFilo || isGlass && bar)
        s.shade.layer?.backgroundColor = (isFilo ? (bar ? Filo.blush : Filo.paper) : headerShade).cgColor
        if isGlass {
            view.material = glassMaterial
            view.blendingMode = .behindWindow
            view.state = .active
        } else {
            view.material = s.material
            view.blendingMode = .withinWindow
            view.state = .followsWindowActiveState
        }
    }

    static let glassMaterial: NSVisualEffectView.Material = .sidebar

    private static func apply() {
        surfaces.removeAll { $0.view == nil }
        let windows = Set(surfaces.compactMap { $0.view?.window }).filter(\.isVisible)
        windows.forEach(melt)
        surfaces.forEach(style)
        NotificationCenter.default.post(name: changed, object: nil)
        // All of the new look goes in with the first frame, not bit by bit while the old one fades.
        for window in windows {
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }
    }

    /// How long one look takes to melt into the next.
    private static var meltTime: CFTimeInterval = 0.5

    /// The whole window, title bar and all, fades from how it looks now to how it looks after this change.
    private static func melt(_ window: NSWindow) {
        guard let layer = (window.contentView?.superview ?? window.contentView)?.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = meltTime
        // Slow to start: folder pictures drawn in the background are in place before the new look shows.
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
        layer.add(fade, forKey: "theme")
    }

    #if DEBUG
    /// Switches for this run only (the saved choice stays), `slow` times slower, and says how long the change itself took.
    static func debugSwitch(to theme: AppTheme, slow: Double) {
        meltTime = 0.5 * slow
        let defaults = UserDefaults.standard
        var given = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        given["appTheme"] = theme.rawValue
        defaults.setVolatileDomain(given, forName: UserDefaults.argumentDomain)
        let start = CACurrentMediaTime()
        apply()
        FileHandle.standardError.write(Data("[theme] \(theme.rawValue) in \(Int((CACurrentMediaTime() - start) * 1000)) ms\n".utf8))
    }
    #endif

    // MARK: Colours

    /// The logo's pink.
    static let brandPink = NSColor(srgbRed: 1.0, green: 0.2, blue: 0.4, alpha: 1)

    /// Selection, focus and lit buttons: the system accent, or the logo's pink in Night Glass.
    static var accent: NSColor { isGlass ? brandPink : isFilo ? Filo.coral : .controlAccentColor }
    /// What fills a bar or a ring: the theme's colour, and in Default none.
    static var gauge: NSColor { isStyled ? accent : NSColor.labelColor.withAlphaComponent(0.6) }

    /// Night Glass is dark and Filo light, whatever the Mac is set to.
    static var appearance: NSAppearance? { isGlass ? NSAppearance(named: .darkAqua) : isFilo ? NSAppearance(named: .aqua) : nil }

    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// Behind the files: the usual solid colour, or nothing so the glass shows.
    static var fileFill: NSColor { isStyled ? .clear : .controlBackgroundColor }

    /// Over the frosted glass of the top bars: dark, with only a trace of the desktop left for the glass on it to catch.
    static let headerShade = NSColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 0.78)

    /// A wash over the glass behind the files, so names stay readable over any desktop.
    static let fileTint = dynamic(dark: NSColor.black.withAlphaComponent(0.1), light: NSColor.white.withAlphaComponent(0.4))

    /// A raised piece of glass (the open tab, a focused pane's header).
    static let raised = dynamic(dark: NSColor.white.withAlphaComponent(0.14), light: NSColor.white.withAlphaComponent(0.55))

    /// The bright rim of a piece of glass.
    static let rim = dynamic(dark: NSColor.white.withAlphaComponent(0.22), light: NSColor.white.withAlphaComponent(0.8))
}

/// A view that is only looked at: clicks go to what is under it.
class PassiveView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a group of controls sits on. In Night Glass: Apple's Liquid Glass from macOS 26, and a
/// drawn likeness before that. In Filo: a white plate with the logo's black outline. Hidden in the plain look. It lies under the controls
/// of the view it is added to and takes that view's rounded shape.
final class GlassPane: PassiveView {
    private var observer: NSObjectProtocol?
    private var liquid: NSView?
    /// The corner of a larger piece; nil = fully round ends, for a row of buttons.
    var radius: CGFloat? { didSet { needsLayout = true; needsDisplay = true } }
    /// A card with a material of its own in Night Glass takes only Filo's plate.
    var filoOnly = false { didSet { applyTheme() } }
    /// A dark wash in the glass, under its lit edge, where text has to stay readable over whatever is behind.
    var wash: NSColor? { didSet { washView.layer?.backgroundColor = wash?.cgColor; needsDisplay = true } }
    private let washView = PassiveView()
    private var corner: CGFloat { min(radius ?? .infinity, min(bounds.width, bounds.height) / 2) }
    /// The light the edge catches: bright along the top, fading down the sides, a little back at the foot.
    private let rim = CAGradientLayer()
    private let rimShape = CAShapeLayer()
    private let plate = CAShapeLayer()

    /// Loose controls joined on one piece of glass. In the plain look they stand as they are.
    static func group(_ views: [NSView], spacing: CGFloat = 0, above: CGFloat = 0) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        add(to: box)
        let row = UI.hstack(views, spacing: spacing)
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor), row.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: above), row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -above),
        ])
        return box
    }

    /// Adds glass under everything in `host`. Call it before the host's own content is added.
    @discardableResult
    static func add(to host: NSView) -> GlassPane {
        let pane = GlassPane(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane, positioned: .below, relativeTo: nil)
        return pane
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            addSubview(glass)
            liquid = glass
        }
        washView.frame = bounds
        washView.autoresizingMask = [.width, .height]
        washView.wantsLayer = true
        addSubview(washView)
        let light = PassiveView(frame: bounds)
        light.autoresizingMask = [.width, .height]
        light.wantsLayer = true
        addSubview(light)
        rim.colors = [0.42, 0.1, 0.05, 0.2].map { NSColor.white.withAlphaComponent($0).cgColor }
        rim.locations = [0, 0.35, 0.7, 1]
        rim.startPoint = CGPoint(x: 0.5, y: 1)
        rim.endPoint = CGPoint(x: 0.5, y: 0)
        rimShape.fillColor = nil
        rimShape.strokeColor = NSColor.black.cgColor
        rimShape.lineWidth = 1
        rim.mask = rimShape
        light.layer?.addSublayer(rim)
        plate.fillColor = Filo.white.cgColor
        plate.strokeColor = Filo.ink.cgColor
        plate.lineWidth = Filo.line
        light.layer?.addSublayer(plate)
        applyTheme()
        observer = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.applyTheme()
            self.superview?.needsDisplay = true
        }
    }

    private func applyTheme() {
        isHidden = filoOnly ? !AppTheme.isFilo : !AppTheme.isStyled
        let glass = AppTheme.isGlass
        liquid?.isHidden = !glass
        washView.isHidden = !glass
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.isHidden = !glass
        plate.isHidden = glass
        CATransaction.commit()
        needsDisplay = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// A group that is hidden is squeezed to almost nothing meanwhile, and its glass came back out of place.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        if let host = superview { frame = host.bounds }
    }

    override func layout() {
        super.layout()
        if #available(macOS 26.0, *), let glass = liquid as? NSGlassEffectView { glass.cornerRadius = corner }
        let edge = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard edge.width > 0, edge.height > 0 else { return }
        let r = max(corner - 0.5, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        washView.layer?.cornerRadius = corner
        rim.frame = bounds
        rimShape.frame = bounds
        rimShape.path = CGPath(roundedRect: edge, cornerWidth: r, cornerHeight: r, transform: nil)
        plate.frame = bounds
        let inset = Filo.line / 2, outline = bounds.insetBy(dx: inset, dy: inset), pr = max(min(corner - inset, min(outline.width, outline.height) / 2), 0)
        plate.path = CGPath(roundedRect: outline, cornerWidth: pr, cornerHeight: pr, transform: nil)
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        if liquid == nil { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard liquid == nil, AppTheme.isGlass else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: corner, yRadius: corner)
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.15), NSColor.white.withAlphaComponent(0.06)])?.draw(in: shape, angle: -90)
    }
}

/// A folder made of glass: a see-through body in the colour of its place, a bright top edge and
/// a soft sheen. Drawn once per colour and symbol at a few sizes, then reused, so a folder of
/// thousands scrolls as fast as with the system's icon.
enum GlassFolder {
    private static var cache: [String: NSImage] = [:]

    private static let glyphs: [String: String] = {
        let home = Tab.home
        func h(_ p: String) -> String { (home as NSString).appendingPathComponent(p) }
        return [h("Desktop"): "menubar.dock.rectangle", h("Documents"): "doc", h("Downloads"): "arrow.down.circle",
                h("Pictures"): "photo", h("Movies"): "film", h("Music"): "music.note", h("Public"): "figure.walk.diamond",
                h("Applications"): "square.grid.3x3", "/Applications": "square.grid.3x3", h("Library"): "building.columns",
                "/Library": "building.columns", "/Users": "person.2", "/System": "gearshape"]
    }()

    /// Any folder, with no place of its own.
    static var plain: NSImage { image(tint: .systemBlue, glyph: nil) }

    /// The folder at `path`: tinted like its place, with the symbol of a well-known folder.
    static func image(for path: String) -> NSImage { image(tint: tint(for: path), glyph: glyphs[path]) }

    /// The colour a folder at `path` is tinted, as plain RGB (main thread: system colours resolve here).
    static func tint(for path: String) -> NSColor {
        let place = PlaceColor.color(for: path)
        // A folder with no place of its own is plain frost, with no colour.
        let tint = place == .systemGray || place == .systemBlue ? NSColor(white: 0.85, alpha: 1) : place
        var rgb = tint
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { rgb = tint.usingColorSpace(.deviceRGB) ?? tint }
        return rgb
    }

    private static func image(tint: NSColor, glyph: String?) -> NSImage {
        let rgb = tint.usingColorSpace(.deviceRGB) ?? tint
        let style = AppTheme.chosen
        // Filo's folders are all in the logo's own colours.
        let key = style == .filo ? "filo|\(glyph ?? "")" : "\(rgb.redComponent),\(rgb.greenComponent),\(rgb.blueComponent)|\(glyph ?? "")"
        if let hit = cache[key] { return hit }
        let image = render(tint: rgb, glyph: glyph, previews: [], style: style)
        cache[key] = image
        return image
    }

    /// A folder at `path` with its first pictures peeking out of the top, or nil when it holds
    /// none. Reads the disk: call it off the main thread.
    static func withPreviews(path: String, tint: NSColor, style: AppTheme) -> NSImage? {
        guard let listing = try? listDir(path: path, showHidden: false, backend: .bulk) else { return nil }
        var pictures: [CGImage] = []
        for i in 0..<listing.count() where pictures.count < 3 {
            guard let row = listing.row(index: i), row.kind == .file, isImageName(name: row.name) else { continue }
            let url = URL(fileURLWithPath: (path as NSString).appendingPathComponent(row.name)) as CFURL
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            if let source = CGImageSourceCreateWithURL(url, nil), let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                pictures.append(thumb)
            }
        }
        guard !pictures.isEmpty else { return nil }
        return render(tint: tint, glyph: glyphs[path], previews: pictures, style: style)
    }

    /// A plain folder of one look, whichever is showing (for the theme menu).
    static func sample(_ style: AppTheme) -> NSImage {
        if let hit = cache["sample|\(style.rawValue)"] { return hit }
        let image = render(tint: NSColor(srgbRed: 0.35, green: 0.75, blue: 0.9, alpha: 1), glyph: nil, previews: [], style: style)
        cache["sample|\(style.rawValue)"] = image
        return image
    }

    private static func render(tint: NSColor, glyph: String?, previews: [CGImage], style: AppTheme) -> NSImage {
        let image = NSImage(size: NSSize(width: 128, height: 128))
        for pixels in [32, 64, 128, 256, 512] {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            // The drawing is made for a 128-point square; each size is that, scaled.
            let scale = NSAffineTransform()
            scale.scale(by: CGFloat(pixels) / 128)
            scale.concat()
            if style == .filo { Filo.drawFolder(glyph: glyph, previews: previews) } else { draw(tint: tint, glyph: glyph, previews: previews) }
            NSGraphicsContext.restoreGraphicsState()
            rep.size = NSSize(width: 128, height: 128)
            image.addRepresentation(rep)
        }
        return image
    }

    private static let blurrer = CIContext()

    /// A closed shape through `points`, each corner rounded by its radius.
    private static func rounded(_ points: [NSPoint], _ radii: [CGFloat]) -> NSBezierPath {
        let path = NSBezierPath()
        let n = points.count
        path.move(to: NSPoint(x: (points[n - 1].x + points[0].x) / 2, y: (points[n - 1].y + points[0].y) / 2))
        for i in 0..<n { path.appendArc(from: points[i], to: points[(i + 1) % n], radius: radii[i]) }
        path.close()
        return path
    }

    /// Drawn on a 128-point square, origin bottom-left: a dark back, sheets of paper (or the
    /// folder's own pictures) standing in it, and in front a pane of frosted glass cut like a
    /// folder, through which what is inside shows blurred.
    private static func draw(tint: NSColor, glyph: String?, previews: [CGImage]) {
        let white = NSColor.white
        guard let context = NSGraphicsContext.current else { return }
        let cg = context.cgContext
        let whole = NSRect(x: 0, y: 0, width: 128, height: 128)

        // The back.
        let back = NSBezierPath(roundedRect: NSRect(x: 16, y: 28, width: 96, height: 78), xRadius: 9, yRadius: 9)
        NSColor(white: 0.15, alpha: 0.96).setFill()
        back.fill()
        white.withAlphaComponent(0.12).setStroke()
        back.lineWidth = 1
        back.stroke()

        // What is inside, back to front; the one in front stands at the left.
        let slots: [(x: CGFloat, y: CGFloat, angle: CGFloat, scale: CGFloat)]
        switch previews.count {
        case 0: slots = [(90, 69, 9, 0.78), (74, 73, 9, 0.85), (52, 78, 11, 0.93)]
        case 1: slots = [(64, 82, 5, 1.15)]
        case 2: slots = [(82, 80, -6, 1), (48, 82, 8, 1)]
        default: slots = [(88, 78, -9, 0.95), (66, 82, 0, 1), (42, 80, 9, 1)]
        }
        for (i, slot) in slots.enumerated() {
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: slot.x, yBy: slot.y)
            t.rotate(byDegrees: slot.angle)
            t.scale(by: slot.scale)
            t.concat()
            let isPicture = i < previews.count
            let card = isPicture ? NSRect(x: -24, y: -22, width: 48, height: 40) : NSRect(x: -21, y: -30, width: 42, height: 60)
            let cardShadow = NSShadow()
            cardShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            cardShadow.shadowBlurRadius = 4
            cardShadow.shadowOffset = NSSize(width: -1, height: -1)
            cardShadow.set()
            NSColor(white: 0.97, alpha: 1).setFill()
            NSBezierPath(roundedRect: card, xRadius: 6, yRadius: 6).fill()
            NSShadow().set()
            if isPicture {
                let picture = previews[i]
                let photo = card.insetBy(dx: 2.5, dy: 2.5)
                NSBezierPath(roundedRect: photo, xRadius: 4, yRadius: 4).addClip()
                let w = CGFloat(picture.width), h = CGFloat(picture.height)
                let fit = max(photo.width / w, photo.height / h)
                cg.draw(picture, in: NSRect(x: photo.midX - w * fit / 2, y: photo.midY - h * fit / 2, width: w * fit, height: h * fit))
            } else {
                // Lines of writing: a heading, then short runs.
                NSColor(white: 0.8, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: -14, y: 16, width: 27, height: 4.5), xRadius: 2.2, yRadius: 2.2).fill()
                NSColor(white: 0.84, alpha: 1).setFill()
                for row in 0..<3 {
                    let y = 8 - CGFloat(row) * 6.5
                    NSBezierPath(roundedRect: NSRect(x: -14, y: y, width: 9, height: 2.6), xRadius: 1.3, yRadius: 1.3).fill()
                    NSBezierPath(roundedRect: NSRect(x: -2, y: y, width: row == 1 ? 12 : 15, height: 2.6), xRadius: 1.3, yRadius: 1.3).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // What the glass will show: everything drawn so far, blurred.
        context.flushGraphics()
        var frosted: CGImage?
        if let behind = cg.makeImage() {
            let source = CIImage(cgImage: behind)
            let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(behind.width) / 128 * 8).cropped(to: source.extent)
            frosted = blurrer.createCGImage(blurred, from: source.extent)
        }

        // The glass: taller at the left, stepping down like a folder's tab, leaning a little forward.
        let front = rounded([NSPoint(x: 15, y: 13), NSPoint(x: 8, y: 80), NSPoint(x: 57, y: 80), NSPoint(x: 69, y: 67),
                             NSPoint(x: 120, y: 67), NSPoint(x: 113, y: 13)], [11, 9, 6, 6, 9, 11])
        NSGraphicsContext.saveGraphicsState()
        let lift = NSShadow()
        lift.shadowColor = NSColor.black.withAlphaComponent(0.4)
        lift.shadowBlurRadius = 7
        lift.shadowOffset = NSSize(width: 0, height: -2)
        lift.set()
        NSColor.black.withAlphaComponent(0.3).setFill()
        front.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        front.addClip()
        cg.clear(whole)
        NSColor(white: 0.16, alpha: 0.5).setFill()
        whole.fill()
        if let frosted {
            // What shines through melts away down the glass, so it never ends in an edge of its own.
            cg.saveGState()
            cg.setAlpha(0.5)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            // Drawn in pixels: the snapshot is the size of the whole bitmap.
            cg.saveGState()
            cg.concatenate(cg.ctm.inverted())
            cg.draw(frosted, in: CGRect(x: 0, y: 0, width: frosted.width, height: frosted.height))
            cg.restoreGState()
            cg.setBlendMode(.destinationIn)
            let fade = [1, 0.86, 0.5, 0.18, 0.04, 0].map { NSColor.black.withAlphaComponent($0).cgColor } as CFArray
            if let mask = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: fade, locations: [0, 0.2, 0.45, 0.68, 0.85, 1]) {
                cg.drawLinearGradient(mask, start: CGPoint(x: 64, y: 80), end: CGPoint(x: 64, y: 16), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            cg.endTransparencyLayer()
            cg.restoreGState()
        }
        // Frost: bright where the light falls on it, clearer below.
        NSGradient(colors: [white.withAlphaComponent(0.16), white.withAlphaComponent(0.09), white.withAlphaComponent(0.05)],
                   atLocations: [0, 0.4, 1], colorSpace: .deviceRGB)?.draw(in: NSRect(x: 0, y: 13, width: 128, height: 67), angle: -90)
        // A place's own colour glows in the glass; any other folder has a breath of violet.
        let rgb = tint.usingColorSpace(.deviceRGB) ?? tint
        let plain = max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) - min(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) < 0.12
        let colour = plain ? NSColor(srgbRed: 0.7, green: 0.64, blue: 1, alpha: 1) : rgb
        // The whole pane carries some of it, so the light coming through is tinted too, not plain white.
        colour.withAlphaComponent(plain ? 0.06 : 0.2).setFill()
        whole.fill()
        NSGradient(colors: [colour.withAlphaComponent(plain ? 0.18 : 0.34), colour.withAlphaComponent(0)])?
            .draw(fromCenter: NSPoint(x: 40, y: plain ? 80 : 20), radius: 0, toCenter: NSPoint(x: 40, y: plain ? 80 : 20), radius: 72, options: [])
        // The lit rim, strongest along the top.
        let rim = rounded([NSPoint(x: 15.7, y: 13.7), NSPoint(x: 8.8, y: 79.3), NSPoint(x: 56.7, y: 79.3), NSPoint(x: 68.7, y: 66.3),
                           NSPoint(x: 119.2, y: 66.3), NSPoint(x: 112.3, y: 13.7)], [10.4, 8.4, 5.6, 5.6, 8.4, 10.4])
        rim.lineWidth = 1.4
        white.withAlphaComponent(0.16).setStroke()
        rim.stroke()
        // (Drawn through its own outline with a gradient, so it fades down the sides instead of stopping.)
        cg.saveGState()
        cg.addPath(rim.cgOutline)
        cg.setLineWidth(1.4)
        cg.replacePathWithStrokedPath()
        cg.clip()
        NSGradient(colors: [white.withAlphaComponent(0.42), white.withAlphaComponent(0.3), white.withAlphaComponent(0)],
                   atLocations: [0, 0.35, 1], colorSpace: .deviceRGB)?.draw(in: NSRect(x: 0, y: 34, width: 128, height: 46), angle: -90)
        cg.restoreGState()
        NSGraphicsContext.restoreGraphicsState()

        if let glyph, let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .semibold).applying(.init(paletteColors: [white.withAlphaComponent(0.82)]))) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: 64 - size.width / 2, y: 38 - size.height / 2, width: size.width, height: size.height))
        }
    }
}

/// Night Glass's small icons, for the sidebar. Each is the thing itself, made of two shapes and
/// nothing behind them: one part solid, in the place's colour, and the other part a piece of
/// frosted glass laid over it, through which the solid part shows soft and blurred. (A folder is
/// a solid back and a glass front; a picture is a solid sun behind a glass frame.)
enum GlassIcon {
    private static var cache: [String: NSImage] = [:]

    private struct Parts {
        var solid: [NSBezierPath] = []
        var glass: [NSBezierPath] = []
        var marks: [NSBezierPath] = []
    }

    /// The icon for `symbol`, or nil when there is no glass drawing of it.
    static func image(symbol: String, path: String, side: CGFloat) -> NSImage? {
        guard let parts = parts(symbol) else { return nil }
        let place = PlaceColor.color(for: path)
        // Folders inside a place are plain silver glass: a whole branch in the place's colour is too loud.
        let plain = place == .systemGray || symbol == "folder"
        let filo = AppTheme.isFilo
        let key = filo ? "filo|\(symbol)|\(side)" : "\(symbol)|\(plain ? "plain" : place.description)|\(side)"
        if let hit = cache[key] { return hit }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            if filo { drawOutlined(parts, in: rect); return true }
            let solid = (plain ? NSColor(white: 0.72, alpha: 1) : place).usingColorSpace(.deviceRGB) ?? place
            draw(parts, in: rect, solid: solid)
            return true
        }
        cache[key] = image
        return image
    }

    // Shapes are given on a unit square, origin bottom-left.
    private static func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    private static func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    private static func poly(_ points: [(CGFloat, CGFloat)], _ r: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let p = points.map { NSPoint(x: $0.0, y: $0.1) }
        path.move(to: NSPoint(x: (p[p.count - 1].x + p[0].x) / 2, y: (p[p.count - 1].y + p[0].y) / 2))
        for i in 0..<p.count { path.appendArc(from: p[i], to: p[(i + 1) % p.count], radius: r) }
        path.close()
        return path
    }

    private static func parts(_ symbol: String) -> Parts? {
        switch symbol {
        case "folder":      // a solid back with its tab, a glass front
            return Parts(solid: [rr(0.12, 0.30, 0.76, 0.54, 0.1), rr(0.12, 0.62, 0.40, 0.30, 0.09)], glass: [rr(0.05, 0.10, 0.90, 0.54, 0.14)])
        case "square.grid.3x3":     // one app solid behind, one of glass in front
            return Parts(solid: [rr(0.30, 0.30, 0.62, 0.62, 0.17)], glass: [rr(0.08, 0.08, 0.62, 0.62, 0.17)],
                         marks: [dot(0.30, 0.30, 0.055), dot(0.48, 0.30, 0.055), dot(0.30, 0.48, 0.055), dot(0.48, 0.48, 0.055)])
        case "menubar.dock.rectangle":      // a glass screen on a solid stand
            return Parts(solid: [rr(0.38, 0.10, 0.24, 0.40, 0.05), rr(0.22, 0.06, 0.56, 0.12, 0.06)], glass: [rr(0.05, 0.28, 0.90, 0.62, 0.13)],
                         marks: [rr(0.30, 0.37, 0.40, 0.06, 0.03)])
        case "doc":     // a solid page behind a glass page
            return Parts(solid: [rr(0.30, 0.18, 0.58, 0.76, 0.1)], glass: [rr(0.12, 0.06, 0.54, 0.72, 0.1)],
                         marks: [rr(0.22, 0.56, 0.32, 0.06, 0.03), rr(0.22, 0.42, 0.32, 0.06, 0.03), rr(0.22, 0.28, 0.19, 0.06, 0.03)])
        case "arrow.down.circle":       // a glass disc with its arrow, coming down onto a solid tray
            return Parts(solid: [rr(0.08, 0.06, 0.84, 0.40, 0.14)], glass: [dot(0.5, 0.58, 0.37)],
                         marks: [rr(0.465, 0.50, 0.07, 0.27, 0.035), poly([(0.33, 0.55), (0.67, 0.55), (0.5, 0.36)], 0.03)])
        case "photo":       // a solid sun behind a glass picture
            return Parts(solid: [dot(0.64, 0.64, 0.28)], glass: [rr(0.05, 0.08, 0.80, 0.66, 0.14)],
                         marks: [poly([(0.16, 0.20), (0.38, 0.50), (0.60, 0.20)], 0.04)])
        case "film":        // a solid screen behind a tall glass one with the play mark
            return Parts(solid: [rr(0.03, 0.26, 0.94, 0.48, 0.12)], glass: [rr(0.24, 0.07, 0.52, 0.86, 0.13)],
                         marks: [poly([(0.42, 0.37), (0.42, 0.63), (0.63, 0.5)], 0.03)])
        case "music.note":      // solid note heads, glass stems and beam
            return Parts(solid: [dot(0.29, 0.25, 0.18), dot(0.74, 0.33, 0.18)],
                         glass: [poly([(0.29, 0.18), (0.29, 0.92), (0.87, 0.92), (0.87, 0.26), (0.74, 0.26), (0.74, 0.66), (0.42, 0.66), (0.42, 0.18)], 0.05)])
        case "house":       // a solid roof over a glass house
            return Parts(solid: [poly([(0.02, 0.40), (0.5, 0.98), (0.98, 0.40)], 0.08)], glass: [rr(0.15, 0.05, 0.70, 0.58, 0.13)],
                         marks: [rr(0.43, 0.05, 0.14, 0.26, 0.05)])
        case "chart.pie":       // a glass disc with a solid slice coming out of it
            let slice = NSBezierPath()
            slice.move(to: NSPoint(x: 0.50, y: 0.50))
            slice.appendArc(withCenter: NSPoint(x: 0.50, y: 0.50), radius: 0.46, startAngle: 0, endAngle: 90)
            slice.close()
            return Parts(solid: [slice], glass: [dot(0.44, 0.44, 0.40)])
        case "internaldrive", "externaldrive", "network", "externaldrive.badge.xmark":      // a glass drive on a solid base
            return Parts(solid: [rr(0.10, 0.08, 0.80, 0.52, 0.14)], glass: [rr(0.04, 0.32, 0.92, 0.50, 0.15)], marks: [dot(0.74, 0.20, 0.05)])
        case "trash":       // a solid lid on a glass bin
            return Parts(solid: [rr(0.06, 0.62, 0.88, 0.18, 0.08), rr(0.36, 0.74, 0.28, 0.18, 0.07)],
                         glass: [poly([(0.16, 0.80), (0.84, 0.80), (0.75, 0.04), (0.25, 0.04)], 0.09)],
                         marks: [rr(0.39, 0.22, 0.055, 0.36, 0.027), rr(0.555, 0.22, 0.055, 0.36, 0.027)])
        case "cloud":       // a solid sun behind a glass cloud
            return Parts(solid: [dot(0.62, 0.60, 0.30)], glass: [rr(0.04, 0.12, 0.88, 0.40, 0.2), dot(0.36, 0.48, 0.22), dot(0.60, 0.46, 0.17)])
        default:
            return nil
        }
    }

    /// Filo: the same two shapes as the logo draws things, coral behind and white in front, each with the black outline.
    private static func drawOutlined(_ parts: Parts, in rect: NSRect) {
        let line = max(rect.width * 0.085, 1.3)
        let room = rect.insetBy(dx: line / 2, dy: line / 2)
        func layer(_ paths: [NSBezierPath], _ fill: NSColor) {
            let whole = paths.map { path -> NSBezierPath in
                let copy = path.copy() as! NSBezierPath
                var t = AffineTransform(translationByX: room.minX, byY: room.minY)
                t.scale(room.width)
                copy.transform(using: t)
                copy.lineWidth = line * 2 * 0.62
                copy.lineJoinStyle = .round
                return copy
            }
            // Outlines first, then the insides, so shapes that touch read as one.
            Filo.ink.setStroke()
            whole.forEach { $0.stroke() }
            fill.setFill()
            whole.forEach { $0.fill() }
        }
        layer(parts.solid, Filo.coral)
        layer(parts.glass, Filo.white)
        Filo.ink.setFill()
        for mark in parts.marks {
            let copy = mark.copy() as! NSBezierPath
            var t = AffineTransform(translationByX: room.minX, byY: room.minY)
            t.scale(room.width)
            copy.transform(using: t)
            copy.fill()
        }
    }

    private static func draw(_ parts: Parts, in rect: NSRect, solid: NSColor) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let s = rect.width
        func scaled(_ path: NSBezierPath, dx: CGFloat = 0, dy: CGFloat = 0) -> NSBezierPath {
            let copy = path.copy() as! NSBezierPath
            var t = AffineTransform(translationByX: dx, byY: dy)
            t.scale(s)
            copy.transform(using: t)
            return copy
        }
        // The solid part.
        solid.setFill()
        parts.solid.forEach { scaled($0).fill() }
        // The glass part: what is under it goes, and comes back blurred.
        let glass = NSBezierPath()
        parts.glass.forEach { glass.append(scaled($0)) }
        glass.windingRule = .nonZero
        NSGraphicsContext.saveGraphicsState()
        glass.addClip()
        cg.clear(rect)
        (solid.blended(withFraction: 0.8, of: .white) ?? solid).withAlphaComponent(0.42).setFill()
        rect.fill()
        // Blur: the solid shapes again, many times, faint and a little off their place.
        solid.withAlphaComponent(0.1).setFill()
        for (reach, count) in [(0.1, 12), (0.055, 8), (0.0, 2)] as [(CGFloat, Int)] {
            for i in 0..<count {
                let angle = CGFloat(i) / CGFloat(count) * 2 * .pi
                parts.solid.forEach { scaled($0, dx: cos(angle) * reach * s, dy: sin(angle) * reach * s).fill() }
            }
        }
        // Light on the glass, from above.
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)])?.draw(in: rect, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        if parts.glass.count == 1 {
            let rim = scaled(parts.glass[0])
            rim.lineWidth = 0.8
            NSColor.white.withAlphaComponent(0.55).setStroke()
            rim.stroke()
        }
        NSColor.white.withAlphaComponent(0.96).setFill()
        parts.marks.forEach { scaled($0).fill() }
    }
}

/// Behind everything in a theme of its own: in Night Glass the frost darkened to a plain night, in Filo warm white paper.
final class NightSky: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        (AppTheme.isFilo ? Filo.paper : NSColor(srgbRed: 0.055, green: 0.055, blue: 0.065, alpha: 0.86)).setFill()
        bounds.fill()
    }
}

private extension NSBezierPath {
    /// The same path for Core Graphics (`cgPath` itself needs macOS 14).
    var cgOutline: CGPath {
        let path = CGMutablePath()
        var p = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &p) {
            case .moveTo: path.move(to: p[0])
            case .lineTo: path.addLine(to: p[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: p[2], control1: p[0], control2: p[1])
            case .quadraticCurveTo: path.addQuadCurve(to: p[1], control: p[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}
