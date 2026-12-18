// Builds the app icon from the artwork in app/Resources/AppIcon-source.png
// (run from the repository root: swift scripts/make-icon.swift).
// Writes app/Resources/AppIcon.icns and docs/icon.png (README and website).
//
// The artwork is a full square with its own rounded corners on black. Here it is
// cut to the macOS icon shape, given the usual margin and shadow, and its black
// corners are left out.
import AppKit

let source = NSImage(contentsOfFile: "app/Resources/AppIcon-source.png")!

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    let u = s / 1024
    // The macOS icon grid: an 824-point body in a 1024-point square.
    let rect = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 185 * u, yRadius: 185 * u)
    // The shadow under the body.
    ctx.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 20 * u
    shadow.shadowOffset = NSSize(width: 0, height: -10 * u)
    shadow.set()
    NSColor(srgbRed: 1, green: 0.31, blue: 0.43, alpha: 1).setFill()
    shape.fill()
    ctx.restoreGraphicsState()
    // The artwork, a touch larger than the body so none of its black corners show.
    ctx.saveGraphicsState()
    shape.addClip()
    source.draw(in: rect.insetBy(dx: -8 * u, dy: -8 * u), from: .zero, operation: .sourceOver, fraction: 1)
    ctx.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: "app/Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! render(512).write(to: URL(fileURLWithPath: "docs/icon.png"))
print("ok")
