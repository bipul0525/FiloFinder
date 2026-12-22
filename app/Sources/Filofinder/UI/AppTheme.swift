import AppKit
import CoreImage

/// How the window looks. Default is the plain look and follows Light or Dark. Night Glass is
/// always dark: frosted glass over the desktop, a soft glow at the top, folders made of glass,
/// and the logo's pink as its accent.
enum AppTheme: String {
    case standard, glass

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

    // MARK: Surfaces

    private final class Surface {
        weak var view: NSVisualEffectView?
        let material: NSVisualEffectView.Material
        init(_ view: NSVisualEffectView, _ material: NSVisualEffectView.Material) { self.view = view; self.material = material }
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
        surfaces.forEach(style)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: Colours

    /// The logo's pink.
    static let brandPink = NSColor(srgbRed: 1.0, green: 0.2, blue: 0.4, alpha: 1)

    /// Selection, focus and lit buttons: the system accent, or the logo's pink in Night Glass.
    static var accent: NSColor { isGlass ? brandPink : .controlAccentColor }

    /// Night Glass is dark whatever the Mac is set to.
    static var appearance: NSAppearance? { isGlass ? NSAppearance(named: .darkAqua) : nil }

    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// Behind the files: the usual solid colour, or nothing so the glass shows.
    static var fileFill: NSColor { isGlass ? .clear : .controlBackgroundColor }

    /// A wash over the glass behind the files, so names stay readable over any desktop.
    static let fileTint = dynamic(dark: NSColor.black.withAlphaComponent(0.1), light: NSColor.white.withAlphaComponent(0.4))

    /// A raised piece of glass (the open tab, a focused pane's header).
    static let raised = dynamic(dark: NSColor.white.withAlphaComponent(0.14), light: NSColor.white.withAlphaComponent(0.55))

    /// The bright rim of a piece of glass.
    static let rim = dynamic(dark: NSColor.white.withAlphaComponent(0.22), light: NSColor.white.withAlphaComponent(0.8))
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
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let rgb = tint.usingColorSpace(.deviceRGB) ?? tint
        let key = "\(rgb.redComponent),\(rgb.greenComponent),\(rgb.blueComponent)|\(glyph ?? "")|\(dark)"
        if let hit = cache[key] { return hit }
        let image = render(tint: rgb, glyph: glyph, previews: [], dark: dark)
        cache[key] = image
        return image
    }

    /// A folder at `path` with its first pictures peeking out of the top, or nil when it holds
    /// none. Reads the disk: call it off the main thread.
    static func withPreviews(path: String, tint: NSColor, dark: Bool) -> NSImage? {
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
        return render(tint: tint, glyph: glyphs[path], previews: pictures, dark: dark)
    }

    private static func render(tint: NSColor, glyph: String?, previews: [CGImage], dark: Bool) -> NSImage {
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
            draw(tint: tint, glyph: glyph, previews: previews, dark: dark)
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
    private static func draw(tint: NSColor, glyph: String?, previews: [CGImage], dark: Bool) {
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
            let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(behind.width) / 128 * 4.5).cropped(to: source.extent)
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
            // Drawn in pixels: the snapshot is the size of the whole bitmap.
            cg.saveGState()
            cg.concatenate(cg.ctm.inverted())
            cg.setAlpha(0.6)
            cg.draw(frosted, in: CGRect(x: 0, y: 0, width: frosted.width, height: frosted.height))
            cg.restoreGState()
        }
        // Frost: bright where the light falls on it, clearer below.
        NSGradient(colors: [white.withAlphaComponent(0.26), white.withAlphaComponent(0.13), white.withAlphaComponent(0.05)],
                   atLocations: [0, 0.4, 1], colorSpace: .deviceRGB)?.draw(in: NSRect(x: 0, y: 13, width: 128, height: 67), angle: -90)
        // A place's own colour glows in the glass; any other folder has a breath of violet.
        let rgb = tint.usingColorSpace(.deviceRGB) ?? tint
        let plain = max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) - min(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) < 0.12
        let colour = plain ? NSColor(srgbRed: 0.7, green: 0.64, blue: 1, alpha: 1) : rgb
        NSGradient(colors: [colour.withAlphaComponent(plain ? 0.22 : 0.42), colour.withAlphaComponent(0)])?
            .draw(fromCenter: NSPoint(x: 40, y: plain ? 80 : 20), radius: 0, toCenter: NSPoint(x: 40, y: plain ? 80 : 20), radius: 72, options: [])
        // The lit rim, strongest along the top.
        let rim = rounded([NSPoint(x: 15.7, y: 13.7), NSPoint(x: 8.8, y: 79.3), NSPoint(x: 56.7, y: 79.3), NSPoint(x: 68.7, y: 66.3),
                           NSPoint(x: 119.2, y: 66.3), NSPoint(x: 112.3, y: 13.7)], [10.4, 8.4, 5.6, 5.6, 8.4, 10.4])
        rim.lineWidth = 1.4
        white.withAlphaComponent(0.16).setStroke()
        rim.stroke()
        NSBezierPath(rect: NSRect(x: 0, y: 58, width: 128, height: 30)).addClip()
        white.withAlphaComponent(0.42).setStroke()
        rim.stroke()
        NSGraphicsContext.restoreGraphicsState()

        if let glyph, let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .semibold).applying(.init(paletteColors: [white.withAlphaComponent(0.82)]))) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: 64 - size.width / 2, y: 38 - size.height / 2, width: size.width, height: size.height))
        }
    }
}

/// Night Glass's sky: the frost darkened to a plain night, with no colour of its own.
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
        NSColor(srgbRed: 0.055, green: 0.055, blue: 0.065, alpha: 0.86).setFill()
        bounds.fill()
    }
}
