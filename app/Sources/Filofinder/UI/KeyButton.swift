import AppKit

/// A button with a face, made of what the theme's other controls are made of:
///
/// - Default: a soft plate with a hairline round it, like the groups in the toolbar.
/// - Night Glass: a drop of clear glass whose edge catches the light.
/// - Filo: a key drawn in ink, standing on its own side. It goes down when pressed.
///
/// In the preview pane only what does something has a face; what is there to be read lies on
/// the pane itself, so the two are never mistaken for one another.
final class KeyButton: NSButton {
    /// `main` is the one thing this kind of file is mostly opened for; at most one in a group.
    enum Role { case plain, main }
    /// Two keys joined into one are each rounded on their outer side only.
    enum Joint { case none, left, right }

    private let symbol: NSImage?
    /// What is written on it; can change while it is on screen.
    var word: String { didSet { if word != oldValue { title = word; setAccessibilityLabel(word); invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private let role: Role
    private let joint: Joint
    private let opensMenu: Bool
    private let small: Bool
    private var observer: NSObjectProtocol?

    /// 0 = up, 1 = pressed down. Animated.
    @objc dynamic var travel: CGFloat = 0 { didSet { needsDisplay = true } }
    /// 0 = at rest, 1 = under the pointer. Animated.
    @objc dynamic var glow: CGFloat = 0 { didSet { needsDisplay = true } }

    /// `title` may be empty: a key with only a picture. `height` counts the side too.
    init(_ title: String, symbol: String?, tip: String, role: Role = .plain, joint: Joint = .none, opensMenu: Bool = false,
         height: CGFloat = 34, width: CGFloat? = nil, target: AnyObject?, action: Selector?) {
        self.symbol = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        word = title
        self.role = role
        self.joint = joint
        self.opensMenu = opensMenu
        small = height < 30
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        toolTip = tip
        setAccessibilityLabel(title.isEmpty ? tip : title)
        setAccessibilityHelp(tip)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        if let width {
            widthAnchor.constraint(equalToConstant: width).isActive = true
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
        } else {
            setContentCompressionResistancePriority(.init(1), for: .horizontal)
        }
        // The colours are read as it draws, so a new theme only needs it drawn again.
        observer = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// The button of a page or a sheet: as wide as its words, and never squeezed.
    static func action(_ title: String, main: Bool = false, target: AnyObject? = nil, action: Selector? = nil) -> KeyButton {
        let b = KeyButton(title, symbol: nil, tip: "", role: main ? .main : .plain, height: 28, target: target, action: action)
        b.toolTip = nil
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    override var title: String { didSet { if word != title { word = title } } }

    /// As wide as its words, for a key that is not stretched to fill a row.
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(parts().width) + (small ? 20 : 26), height: NSView.noIntrinsicMetric)
    }

    // MARK: Moving

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "travel" || key == "glow" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    private func animate(_ seconds: Double, _ timing: CAMediaTimingFunction, _ change: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : seconds
            context.timingFunction = timing
            change()
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted {
                // Down at once: a key that lags behind the finger feels broken.
                animate(0.04, CAMediaTimingFunction(name: .easeOut)) { self.animator().travel = 1 }
            } else {
                // Up with a little too much swing, then level.
                animate(0.26, CAMediaTimingFunction(controlPoints: 0.34, 1.7, 0.64, 1)) { self.animator().travel = 0 }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { animate(0.12, CAMediaTimingFunction(name: .easeOut)) { self.animator().glow = 1 } }
    override func mouseExited(with event: NSEvent) { animate(0.2, CAMediaTimingFunction(name: .easeOut)) { self.animator().glow = 0 } }

    // MARK: Drawing

    private struct Look {
        var top: NSColor, foot: NSColor, ink: NSColor, icon: NSColor
        /// The line round it: one colour, or light that runs from the top to the foot.
        var edge: [NSColor], line: CGFloat = 1
        /// Filo's key stands this high on a side of its own.
        var depth: CGFloat = 0, side: NSColor = .clear
        /// A thin shadow under it (Default, in light).
        var shadow: NSColor?
    }

    private func look() -> Look {
        func mix(_ a: NSColor, _ b: NSColor, _ f: CGFloat) -> NSColor { a.usingColorSpace(.sRGB)?.blended(withFraction: f, of: b) ?? a }
        func white(_ a: CGFloat) -> NSColor { NSColor.white.withAlphaComponent(a) }
        func black(_ a: CGFloat) -> NSColor { NSColor.black.withAlphaComponent(a) }
        let g = max(0, min(1, glow)), t = max(0, min(1, travel)), main = role == .main
        if AppTheme.isFilo {
            let cap = main ? mix(Filo.coral, .white, 0.14 * g) : mix(Filo.white, Filo.coral, 0.13 * g)
            return Look(top: cap, foot: cap, ink: main ? .white : Filo.ink, icon: main ? .white : Filo.ink,
                        edge: [Filo.ink], line: 1.6, depth: 3, side: Filo.ink)
        }
        if AppTheme.isGlass {
            // The same light as on the edge of the glass in the toolbar, a little stronger on something this small.
            let lift = 0.07 * g + 0.1 * t
            let rim = [white(0.5 + lift), white(0.14), white(0.08), white(0.26 + lift)]
            return main
                ? Look(top: mix(AppTheme.accent, .white, 0.2 + lift).withAlphaComponent(0.9), foot: AppTheme.accent.withAlphaComponent(0.62 + lift), ink: .white, icon: .white, edge: rim)
                : Look(top: white(0.17 + lift), foot: white(0.07 + lift), ink: .white, icon: white(0.92), edge: rim)
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // The main one is a step deeper with a heavier word: no colour, like everything else in this theme's bars.
        if dark {
            let face = white((main ? 0.2 : 0.11) + 0.05 * g + 0.07 * t)
            return Look(top: face, foot: face, ink: white(main ? 1 : 0.92), icon: white(main ? 0.95 : 0.8), edge: [white(main ? 0.16 : 0.1)])
        }
        let face = mix(mix(main ? mix(.white, .black, 0.1) : .white, .black, 0.035 * g), .black, 0.09 * t)
        return Look(top: face, foot: face, ink: black(0.85), icon: black(0.68), edge: [black(0.13)], shadow: black(0.1))
    }

    private func shape(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
        guard joint != .none else { return NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
        let inner: CGFloat = AppTheme.isFilo ? 2 : 0
        let left = joint == .left ? radius : inner, right = joint == .right ? radius : inner
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.midX, y: r.minY))
        path.appendArc(from: NSPoint(x: r.maxX, y: r.minY), to: NSPoint(x: r.maxX, y: r.maxY), radius: right)
        path.appendArc(from: NSPoint(x: r.maxX, y: r.maxY), to: NSPoint(x: r.minX, y: r.maxY), radius: right)
        path.appendArc(from: NSPoint(x: r.minX, y: r.maxY), to: NSPoint(x: r.minX, y: r.minY), radius: left)
        path.appendArc(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.maxX, y: r.minY), radius: left)
        path.close()
        return path
    }

    /// `NSBezierPath.cgPath`, which macOS 13 does not have.
    private func outline(_ path: NSBezierPath) -> CGPath {
        let out = CGMutablePath()
        var p = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<path.elementCount {
            switch path.element(at: i, associatedPoints: &p) {
            case .moveTo: out.move(to: p[0])
            case .lineTo: out.addLine(to: p[0])
            case .closePath: out.closeSubpath()
            default: out.addCurve(to: p[2], control1: p[0], control2: p[1])
            }
        }
        return out
    }

    /// Round ends where the theme's own groups of buttons have them; a tall Default button is a plate.
    private func radius(_ height: CGFloat) -> CGFloat { AppTheme.isStyled || small ? height / 2 : 9 }

    private var font12: NSFont { .systemFont(ofSize: small ? 11 : 12, weight: AppTheme.isFilo || role == .main ? .semibold : .medium) }

    private func parts() -> (icon: NSSize, text: NSSize, mark: NSSize, width: CGFloat) {
        let icon = symbol?.withSymbolConfiguration(iconSize)?.size ?? .zero
        let text = word.isEmpty ? .zero : (word as NSString).size(withAttributes: [.font: font12])
        let mark = opensMenu && !word.isEmpty ? NSSize(width: 8, height: 5) : .zero
        let gaps = (icon.width > 0 && text.width > 0 ? 6 : 0) + (mark.width > 0 ? 5 : 0)
        return (icon, text, mark, icon.width + text.width + mark.width + CGFloat(gaps))
    }

    private var iconSize: NSImage.SymbolConfiguration { .init(pointSize: small ? 11 : 13, weight: .semibold) }

    override func draw(_ dirtyRect: NSRect) {
        let look = look(), half = look.line / 2, depth = look.depth
        let whole = bounds.insetBy(dx: half, dy: half)
        let press = max(0, min(1, travel))
        // Filo's key goes down; the others have no height to lose and give a little instead.
        var cap = NSRect(x: whole.minX, y: whole.minY + (depth > 0 ? travel * (depth - 0.5) : 0), width: whole.width,
                         height: whole.height - (depth > 0 ? depth : look.shadow == nil ? 0 : 1))
        if depth == 0, joint == .none { cap = cap.insetBy(dx: press, dy: press * 0.75) }
        let radius = radius(whole.height - depth)
        NSGraphicsContext.saveGraphicsState()
        if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.45) }

        if depth > 0 {
            let body = shape(NSRect(x: whole.minX, y: cap.minY, width: whole.width, height: whole.maxY - cap.minY), radius)
            look.side.setFill()
            body.fill()
            look.side.setStroke()
            body.lineWidth = look.line
            body.stroke()
        } else if let shadow = look.shadow {
            shadow.setFill()
            shape(cap.offsetBy(dx: 0, dy: 1), radius).fill()
        }
        let top = shape(cap, radius)
        NSGradient(starting: look.top, ending: look.foot)?.draw(in: top, angle: isFlipped ? 90 : -90)
        if look.edge.count == 1 {
            look.edge[0].setStroke()
            top.lineWidth = look.line
            top.stroke()
        } else if let context = NSGraphicsContext.current?.cgContext {
            // The light round the edge: a gradient, seen only through the line.
            context.saveGState()
            context.addPath(outline(top))
            context.setLineWidth(look.line)
            context.replacePathWithStrokedPath()
            context.clip()
            NSGradient(colors: look.edge, atLocations: [0, 0.35, 0.7, 1], colorSpace: .sRGB)?.draw(in: cap.insetBy(dx: -1, dy: -1), angle: isFlipped ? 90 : -90)
            context.restoreGState()
        }

        // The picture and the word ride on the cap. A picture alone is all there is to read, so it is as dark as a word.
        // When it is narrow the picture gives way first, then the word.
        var (icon, text, mark, width) = parts()
        let room = cap.width - 12
        if width > room, text.width > 0, icon.width > 0 { width -= icon.width + 6; icon = .zero }
        if width > room { text.width -= width - room; width = room }
        var x = (cap.midX - width / 2).rounded()
        if icon.width > 0, let image = symbol?.withSymbolConfiguration(iconSize.applying(.init(paletteColors: [word.isEmpty ? look.ink : look.icon]))) {
            image.draw(in: NSRect(x: x, y: (cap.midY - icon.height / 2).rounded(), width: icon.width, height: icon.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += icon.width + 6
        }
        if text.width > 0 {
            NSAttributedString(string: word, attributes: [.font: font12, .foregroundColor: look.ink])
                .draw(with: NSRect(x: x, y: cap.midY - text.height / 2 - 0.5, width: ceil(text.width) + 1, height: text.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            x += text.width + 5
        }
        if mark.width > 0 {
            let v = NSBezierPath()
            v.move(to: NSPoint(x: x + 1, y: cap.midY - 1.5))
            v.line(to: NSPoint(x: x + 4, y: cap.midY + 1.5))
            v.line(to: NSPoint(x: x + 7, y: cap.midY - 1.5))
            v.lineWidth = 1.6
            v.lineCapStyle = .round
            v.lineJoinStyle = .round
            look.ink.withAlphaComponent(0.6).setStroke()
            v.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape(bounds, radius(bounds.height)).fill() }

    /// Two keys side by side that read as one with two halves.
    static func pair(_ left: KeyButton, _ right: KeyButton) -> NSStackView {
        let row = UI.hstack([left, right], spacing: -1)
        row.distribution = .fill
        return row
    }
}
