import AppKit

/// FiloFinder's mark in a small form, for places where the Dock icon is
/// not in sight (each tab carries it). Drawn, not scaled down from the
/// app icon: the same blue and white split and folder, with only what
/// still reads at 16 points.
enum Brand {
    private static var cache: [Int: NSImage] = [:]

    static func mark(size: CGFloat = 16) -> NSImage {
        if let hit = cache[Int(size * 10)] { return hit }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
            let u = rect.width / 100
            let body = rect.insetBy(dx: 3 * u, dy: 3 * u)
            let shape = NSBezierPath(roundedRect: body, xRadius: 23 * u, yRadius: 23 * u)
            // Left of the slanted line is blue, right is near-white.
            let split = NSBezierPath()
            split.move(to: NSPoint(x: 0, y: 0)); split.line(to: NSPoint(x: 45 * u, y: 0))
            split.line(to: NSPoint(x: 55 * u, y: 100 * u)); split.line(to: NSPoint(x: 0, y: 100 * u)); split.close()
            NSGradient(colors: [c(244, 247, 255), c(214, 224, 250)])?.draw(in: shape, angle: -90)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip(); split.addClip()
            NSGradient(colors: [c(78, 150, 255), c(32, 86, 232)])?.draw(in: body, angle: -70)
            NSGraphicsContext.restoreGraphicsState()
            // The folder: a tab and a body, light blue on the blue side, white on the other.
            let box = NSRect(x: 21 * u, y: 27 * u, width: 58 * u, height: 38 * u)
            let folder = NSBezierPath(roundedRect: box, xRadius: 7 * u, yRadius: 7 * u)
            folder.append(NSBezierPath(roundedRect: NSRect(x: 21 * u, y: 56 * u, width: 26 * u, height: 17 * u), xRadius: 6 * u, yRadius: 6 * u))
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let shadow = NSShadow()
            shadow.shadowColor = c(20, 50, 140, 0.45)
            shadow.shadowBlurRadius = 7 * u
            shadow.shadowOffset = NSSize(width: 0, height: -2 * u)
            shadow.set()
            NSColor.white.setFill(); folder.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            folder.addClip(); split.addClip()
            NSGradient(colors: [c(196, 228, 255), c(120, 178, 255)])?.draw(in: box.insetBy(dx: 0, dy: -10 * u), angle: -90)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        cache[Int(size * 10)] = image
        return image
    }
}
