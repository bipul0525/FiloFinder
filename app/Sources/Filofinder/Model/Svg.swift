import AppKit

/// SVG drawings as pictures. ImageIO, which reads every other picture here, does not know SVG:
/// the engine draws it, at any size, as sharp as asked for.
enum Svg {
    static func isSvg(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "svg" }

    /// The size the drawing says it has. Reads the file: off the main thread.
    static func size(_ path: String) -> CGSize? {
        FileManager.default.contents(atPath: path).flatMap { svgSize(data: $0) }.map { CGSize(width: CGFloat($0.width), height: CGFloat($0.height)) }
    }

    /// The longer side of a picture made from a drawing when no size was chosen: its own size, but an icon
    /// of 24 pixels would be of little use, so never less than 1024.
    static func usualSide(_ size: CGSize) -> Int { min(max(Int(max(size.width, size.height).rounded(.up)), 1024), 4096) }

    /// How many pixels a drawing of `size` has with its longer side at `side`.
    static func pixels(_ size: CGSize, side: Int) -> (w: Int, h: Int) {
        let k = CGFloat(side) / max(size.width, size.height, 0.001)
        return (max(1, Int((size.width * k).rounded())), max(1, Int((size.height * k).rounded())))
    }

    /// The drawing with its longer side at `side` pixels, or at its usual size. What it leaves clear stays clear.
    static func image(at path: String, side: Int? = nil) -> CGImage? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        guard let side = side ?? svgSize(data: data).map({ usualSide(CGSize(width: CGFloat($0.width), height: CGFloat($0.height))) }),
              let made = svgDraw(data: data, side: UInt32(side)), let provider = CGDataProvider(data: made.rgba as CFData) else { return nil }
        return CGImage(width: Int(made.width), height: Int(made.height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(made.width) * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Whether a picture with clear parts can be seen on what is behind it: a black icon is lost on a dark window.
struct Ink {
    /// Shares of what is drawn that are nearly black and nearly white. Both 0 for a picture without clear parts.
    var dark = 0.0, light = 0.0

    init(_ image: CGImage) {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return }
        let side = 48
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let p = ctx.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else { return }
        var all = 0.0, black = 0.0, white = 0.0
        for i in stride(from: 0, to: side * side * 4, by: 4) where p[i + 3] > 8 {
            let a = Double(p[i + 3])
            let bright = (0.2126 * Double(p[i]) + 0.7152 * Double(p[i + 1]) + 0.0722 * Double(p[i + 2])) / a
            all += a
            if bright < 0.28 { black += a } else if bright > 0.82 { white += a }
        }
        guard all > 0, all < Double(side * side) * 255 * 0.97 else { return }
        dark = black / all
        light = white / all
    }

    /// What to put behind the picture so that it can be seen, or nil when it can be already.
    func plate(onDark: Bool) -> NSColor? {
        if onDark { return dark > 0.35 && dark > light ? NSColor(white: 0.94, alpha: 1) : nil }
        return light > 0.6 ? NSColor(white: 0.16, alpha: 1) : nil
    }
}
