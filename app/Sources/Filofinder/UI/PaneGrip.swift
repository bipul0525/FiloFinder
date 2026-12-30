import AppKit

/// The line between two parts of a pane, one above the other: drag it to give one more room,
/// double-click it to put it back.
final class PaneGrip: NSView {
    static let thickness: CGFloat = 13
    var onStart: () -> Void = {}
    /// How far down the pointer has gone since the drag began.
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onReset: () -> Void = {}

    private var from: CGFloat?
    private var moved = false
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag to make the preview taller or shorter. Double-click to put it back."
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Preview height")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = 40, height: CGFloat = 4
        let bar = NSRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
        NSColor.labelColor.withAlphaComponent(hovered || from != nil ? 0.5 : 0.22).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset(); return }
        from = event.locationInWindow.y
        moved = false
        onStart()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from else { return }
        moved = true
        onDrag(from - event.locationInWindow.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard from != nil else { return }
        from = nil
        needsDisplay = true
        if moved { onEnd() }
    }
}
