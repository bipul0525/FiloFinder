import AppKit

/// FiloFinder's mark in a small form, for places where the Dock icon is
/// not in sight (each tab carries it). Drawn, not scaled down from the
/// app icon: the same pink square and white folder with two eyes, with only
/// what still reads at 16 points.
enum Brand {
    private static var cache: [Int: NSImage] = [:]

    static func mark(size: CGFloat = 16) -> NSImage {
        if let hit = cache[Int(size * 10)] { return hit }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
            let u = rect.width / 100
            let body = rect.insetBy(dx: 3 * u, dy: 3 * u)
            let shape = NSBezierPath(roundedRect: body, xRadius: 23 * u, yRadius: 23 * u)
            NSGradient(colors: [c(255, 88, 118), c(246, 52, 92)])?.draw(in: shape, angle: -90)
            // The folder leans a little, as in the icon: a tab and a body, white with a dark edge.
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let lean = NSAffineTransform()
            lean.translateX(by: 50 * u, yBy: 50 * u)
            lean.rotate(byDegrees: 7)
            lean.translateX(by: -50 * u, yBy: -50 * u)
            lean.concat()
            let folder = NSBezierPath(roundedRect: NSRect(x: 21 * u, y: 25 * u, width: 60 * u, height: 40 * u), xRadius: 10 * u, yRadius: 10 * u)
            folder.append(NSBezierPath(roundedRect: NSRect(x: 21 * u, y: 50 * u, width: 30 * u, height: 26 * u), xRadius: 9 * u, yRadius: 9 * u))
            folder.windingRule = .nonZero
            c(22, 14, 18).setStroke()
            folder.lineWidth = 9 * u
            folder.lineJoinStyle = .round
            folder.stroke()
            c(252, 246, 247).setFill()
            folder.fill()
            // The two eyes, looking the same way.
            c(22, 14, 18).setFill()
            for x in [52.0, 68.0] as [CGFloat] {
                NSBezierPath(ovalIn: NSRect(x: (x - 5.5) * u, y: 36 * u, width: 11 * u, height: 14 * u)).fill()
            }
            if rect.width >= 24 {
                NSColor.white.setFill()
                for x in [50.0, 66.0] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: (x - 2) * u, y: 42 * u, width: 5 * u, height: 5 * u)).fill() }
            }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        cache[Int(size * 10)] = image
        return image
    }
}
