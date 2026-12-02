import AppKit

/// Work done on a background thread while AppKit starts up.
///
/// Connecting to the window server keeps the main thread busy for most of
/// the first 100 ms of a launch, and nothing of ours can run there. This
/// uses that time to draw the toolbar's and sidebar's symbols once, off
/// screen. The system keeps what it rendered, so the main thread finds them
/// ready when it builds the window a moment later (about 15–20 ms saved).
///
/// The list only has to be roughly right: a symbol missing here is simply
/// rendered on first use, as before.
enum Prewarm {
    private static let symbols = [
        "archivebox", "arrow.clockwise", "arrow.left", "arrow.right", "arrow.uturn.backward", "checklist",
        "chevron.down", "chevron.left", "chevron.right", "chevron.up", "circle.fill", "doc.on.clipboard", "doc.on.doc",
        "doc.zipper", "folder", "folder.badge.plus", "house", "internaldrive", "list.bullet", "magnifyingglass",
        "minus.magnifyingglass", "photo.on.rectangle", "pin.fill", "plus", "plus.magnifyingglass", "rectangle.split.2x1",
        "scissors", "sidebar.left", "sidebar.right", "slider.horizontal.3", "square", "square.grid.2x2", "square.grid.3x3",
        "textformat.size.larger", "textformat.size.smaller", "trash", "trash.circle", "xmark", "xmark.bin",
        "menubar.dock.rectangle", "doc", "arrow.down.circle", "photo", "film", "music.note",
    ]

    static func start() {
        DispatchQueue.global(qos: .userInteractive).async {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let box = NSRect(x: 0, y: 0, width: 32, height: 32)
            for name in symbols {
                NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))?.draw(in: box)
            }
            NSWorkspace.shared.icon(for: .folder).draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
            NSGraphicsContext.restoreGraphicsState()
            Perf.mark("prewarm done")
        }
    }
}
