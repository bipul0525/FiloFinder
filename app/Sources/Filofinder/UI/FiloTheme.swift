import AppKit

/// The look of FiloFinder's own logo: warm white, thick black outlines and coral. Always light,
/// since on a dark window the outline that makes the logo would be lost.
enum Filo {
    /// The outline, and what is written.
    static let ink = NSColor(srgbRed: 0.043, green: 0.035, blue: 0.039, alpha: 1)
    static let coral = NSColor(srgbRed: 0.918, green: 0.278, blue: 0.376, alpha: 1)
    /// The inside of the logo's folder.
    static let white = NSColor(srgbRed: 1, green: 0.992, blue: 0.992, alpha: 1)
    /// Behind the files, and a step warmer behind the sidebar and the top bars.
    static let paper = NSColor(srgbRed: 1, green: 0.985, blue: 0.98, alpha: 1)
    static let blush = NSColor(srgbRed: 0.995, green: 0.966, blue: 0.96, alpha: 1)
    /// The outline round controls.
    static let line: CGFloat = 1.8

    // MARK: The folder

    // Traced from the app icon, in its own pixels; the drawing fills x 10–118, y 13–113 of a 128-point square.
    private static let unit: CGFloat = 0.0992
    private static func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 10.2 + (x - 145) * unit, y: 112.5 - (y - 188) * unit) }

    /// A closed shape through `corners`, each rounded by its radius (0 = sharp).
    private static func shape(_ corners: [(x: CGFloat, y: CGFloat, r: CGFloat)]) -> NSBezierPath {
        let path = NSBezierPath(), q = corners.map { p($0.x, $0.y) }, n = corners.count
        path.move(to: NSPoint(x: (q[n - 1].x + q[0].x) / 2, y: (q[n - 1].y + q[0].y) / 2))
        for i in 0..<n {
            if corners[i].r == 0 { path.line(to: q[i]) } else { path.appendArc(from: q[i], to: q[(i + 1) % n], radius: corners[i].r * unit) }
        }
        path.close()
        return path
    }

    /// The logo's folder without its eyes, on a 128-point square: outline, coral flap, white front.
    /// A well-known folder carries its symbol where the eyes were, and a folder with pictures
    /// shows up to two of them standing in it.
    static func drawFolder(glyph: String?, previews: [CGImage]) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        for (i, picture) in previews.prefix(2).enumerated().reversed() {
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: i == 0 ? 82 : 99, yBy: i == 0 ? 94 : 89)
            t.rotate(byDegrees: i == 0 ? -3 : -13)
            t.concat()
            let card = NSRect(x: -19, y: -24, width: 38, height: 46)
            ink.setFill()
            NSBezierPath(roundedRect: card, xRadius: 8, yRadius: 8).fill()
            NSBezierPath(roundedRect: card.insetBy(dx: 3.2, dy: 3.2), xRadius: 5, yRadius: 5).addClip()
            let w = CGFloat(picture.width), h = CGFloat(picture.height), fit = max(31.6 / w, 39.6 / h)
            cg.draw(picture, in: NSRect(x: -w * fit / 2, y: -1 - h * fit / 2, width: w * fit, height: h * fit))
            NSGraphicsContext.restoreGraphicsState()
        }
        ink.setFill()
        shape([(92, 150, 250), (668, 222, 150), (772, 369, 0), (1254, 315, 235), (1190, 1092, 185), (288, 1222, 215)]).fill()
        let flap = NSBezierPath()
        flap.move(to: p(273, 523))
        flap.appendArc(from: p(205, 229), to: p(665, 288), radius: 12.5)
        flap.appendArc(from: p(665, 288), to: p(734, 430), radius: 9.5)
        flap.line(to: p(734, 430))
        flap.line(to: p(430, 432))
        flap.curve(to: p(273, 523), controlPoint1: p(365, 434), controlPoint2: p(312, 468))
        flap.close()
        coral.setFill()
        flap.fill()
        white.setFill()
        shape([(239, 513, 165), (1185, 388, 170), (1133, 1034, 130), (366, 1136, 150)]).fill()
        if let glyph, let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 25, weight: .bold).applying(.init(paletteColors: [ink]))) {
            let size = symbol.size, c = p(715, 765)
            symbol.draw(in: NSRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height))
        }
    }
}

extension AppTheme {
    static let all: [AppTheme] = [.standard, .glass, .filo]

    var title: String {
        switch self {
        case .standard: "Default"
        case .glass: "Night Glass"
        case .filo: "Filo"
        }
    }

    var about: String {
        switch self {
        case .standard: "The usual look, light or dark as your Mac is"
        case .glass: "A dark look, with folders and icons of frosted glass"
        case .filo: "A bright look drawn like FiloFinder's logo: thick black outlines and coral"
        }
    }

    /// A folder as this theme draws it, for the theme menu.
    var sample: NSImage {
        let folder: NSImage = switch self {
        case .standard: NSWorkspace.shared.icon(for: .folder)
        case .glass: GlassFolder.sample(.glass)
        case .filo: GlassFolder.sample(.filo)
        }
        return NSImage(size: NSSize(width: 26, height: 26), flipped: false) { folder.draw(in: $0); return true }
    }
}
