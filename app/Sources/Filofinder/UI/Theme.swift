import AppKit

/// captools' panel identity colours, as macOS system colours (UI-SPEC §1).
enum Tone {
    case left, right, bin, preview

    var color: NSColor {
        switch self {
        case .left, .right: AppTheme.isFilo ? Filo.ink : AppTheme.isGlass ? AppTheme.accent : .labelColor
        case .bin: .systemPink
        case .preview: .systemYellow
        }
    }

    /// What marks the pane in use, on either side: the theme's own colour, and none in Default.
    var edge: NSColor { AppTheme.isStyled ? AppTheme.accent : .labelColor }
    /// The line round it: there to be seen, not to be looked at.
    var frame: NSColor { edge.withAlphaComponent(AppTheme.isStyled ? 0.6 : 0.24) }
}

/// Native replacements for captools' keycap buttons, separators and pills.
enum UI {
    /// captools `KEYCAP_NEUTRAL` icon button (28×28, glyph-coloured) →
    /// a native toolbar-style button with an SF Symbol.
    /// Drawn by the app, not by the system: since macOS 26 the system's own turns blue wherever it is.
    static func iconButton(_ symbol: String, _ tooltip: String, target: AnyObject?, action: Selector?, size: CGFloat = 28) -> NSButton {
        HoverButton(symbol: symbol, tooltip: tooltip, target: target, action: action, size: size)
    }

    /// Labelled pill (captools Recycle Bin pill, Clear danger pill).
    static func pillButton(_ title: String, symbol: String?, tooltip: String, target: AnyObject?, action: Selector?,
                           destructive: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: target, action: action)
        if let symbol {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
            b.imagePosition = .imageLeading
            b.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        }
        b.bezelStyle = .rounded
        b.controlSize = .regular
        b.font = .systemFont(ofSize: 11, weight: destructive ? .semibold : .regular)
        b.toolTip = tooltip
        if destructive {
            b.hasDestructiveAction = true
            b.contentTintColor = .systemRed
        }
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    /// captools 1×16 separator.
    static func separator(height: CGFloat = 16) -> NSView {
        let v = NSBox()
        v.boxType = .custom
        v.borderWidth = 0
        v.fillColor = .separatorColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: height),
        ])
        return v
    }

    static func label(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .regular,
                      color: NSColor = .secondaryLabelColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    static func hstack(_ views: [NSView], spacing: CGFloat = 4) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    /// Fixed-height bar with a background material.
    static func bar(material: NSVisualEffectView.Material, height: CGFloat) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        AppTheme.surface(v, material: material)
        v.state = .followsWindowActiveState
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    /// Bottom-of-window transient message (replaces captools' toasts).
    static func hud(_ text: String, in window: NSWindow?) {
        guard let content = window?.contentView else { return }
        let hud = NSVisualEffectView()
        hud.material = .hudWindow
        hud.state = .active
        hud.wantsLayer = true
        hud.layer?.cornerRadius = 10
        let l = label(text, size: 12, weight: .medium, color: .labelColor)
        hud.addSubview(l)
        hud.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hud)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: hud.leadingAnchor, constant: 14),
            l.trailingAnchor.constraint(equalTo: hud.trailingAnchor, constant: -14),
            l.topAnchor.constraint(equalTo: hud.topAnchor, constant: 8),
            l.bottomAnchor.constraint(equalTo: hud.bottomAnchor, constant: -8),
            hud.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hud.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -40),
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; hud.animator().alphaValue = 0 },
                                                completionHandler: { hud.removeFromSuperview() })
        }
    }
}

/// A view that lets the window be dragged by its background (unified titlebar).
class DraggableBackgroundView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Borderless icon button with a soft rounded hover/press highlight — the
/// quieter, Safari/Finder-style control used in the tab and path rows.
final class HoverButton: NSButton {
    private var hovering = false { didSet { updateLayer() } }
    var cornerRadius: CGFloat = 6
    /// The corner in Night Glass, where a button's light follows the glass round it; nil = as usual.
    var glassRadius: CGFloat?
    /// A colour of its own (an update waiting, a setting that is on); nil follows the hover.
    var tint: NSColor? { didSet { updateLayer() } }
    /// A faint round background even at rest (a page's close button).
    var resting: CGFloat = 0 { didSet { updateLayer() } }
    override var state: NSControl.StateValue { didSet { updateLayer() } }

    convenience init(symbol: String, tooltip: String, target: AnyObject?, action: Selector?, size: CGFloat = 26,
                     pointSize: CGFloat = 13, weight: NSFont.Weight = .medium) {
        self.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        symbolConfiguration = .init(pointSize: pointSize, weight: weight)
        imagePosition = .imageOnly
        isBordered = false
        self.target = target
        self.action = action
        toolTip = tooltip
        setAccessibilityLabel(tooltip)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size - 2),
        ])
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = AppTheme.isStyled ? glassRadius ?? cornerRadius : cornerRadius
        let on = state == .on && isToggle
        let fill: NSColor = !isEnabled ? .clear
            : isHighlighted ? NSColor.labelColor.withAlphaComponent(0.16)
            : on ? NSColor.labelColor.withAlphaComponent(0.13)
            : hovering ? NSColor.labelColor.withAlphaComponent(max(0.08, resting + 0.05))
            : resting > 0 ? NSColor.labelColor.withAlphaComponent(resting) : .clear
        showLit(AppTheme.isFilo && on && isEnabled)
        if AppTheme.isFilo {
            // As the logo is coloured: lit is coral, and every symbol is drawn in ink.
            layer?.backgroundColor = (on ? .clear : fill).cgColor
            contentTintColor = !isEnabled ? Filo.ink.withAlphaComponent(0.28) : on ? .white : tint ?? Filo.ink
            return
        }
        layer?.backgroundColor = fill.cgColor
        contentTintColor = !isEnabled ? .tertiaryLabelColor : tint ?? (hovering || on ? .labelColor : .secondaryLabelColor)
    }

    /// Filo's lit button: a coral pill a little smaller than the button, clear of the outline round its group.
    private var lit: CALayer?
    private func showLit(_ on: Bool) {
        if on, lit == nil {
            let l = CALayer()
            l.backgroundColor = Filo.coral.cgColor
            layer?.insertSublayer(l, at: 0)
            lit = l
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lit?.isHidden = !on
        let h = min(bounds.height, 26), w = min(bounds.width, 32)
        lit?.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        lit?.cornerRadius = h / 2
        CATransaction.commit()
    }
    override func layout() { super.layout(); if lit != nil { updateLayer() } }

    /// Stays lit while it is on (the sidebar, split view, the view mode).
    var isToggle = false { didSet { updateLayer() } }
    override var isEnabled: Bool { didSet { needsDisplay = true; updateLayer() } }
    override var isHighlighted: Bool { didSet { updateLayer() } }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// Back/Forward joined in one rounded capsule with a hairline between (Safari).
final class NavCapsule: NSView {
    init(_ left: NSButton, _ right: NSButton) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        GlassPane.add(to: self)
        let divider = NSView()
        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false
        (left as? HoverButton)?.cornerRadius = 14
        (right as? HoverButton)?.cornerRadius = 14
        let row = UI.hstack([left, divider, right], spacing: 0)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 14),
        ])
        self.divider = divider
    }

    private var divider: NSView!

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(AppTheme.isStyled ? 0 : 0.06).cgColor
        layer?.borderWidth = AppTheme.isStyled ? 0 : 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        divider.layer?.backgroundColor = (AppTheme.isGlass ? NSColor.white.withAlphaComponent(0.16) : AppTheme.isFilo ? Filo.ink.withAlphaComponent(0.25) : NSColor.separatorColor).cgColor
    }
}

/// Colour of a place, shared by the sidebar and tabs: each top-level
/// location has its own hue and everything inside it inherits it.
enum PlaceColor {
    private static let table: [(String, NSColor)] = {
        let home = Tab.home
        func h(_ p: String) -> String { (home as NSString).appendingPathComponent(p) }
        return [
            (h("Downloads"), .systemGreen), (h("Documents"), .systemCyan), (h("Desktop"), .systemTeal),
            (h("Pictures"), .systemOrange), (h("Movies"), .systemPink), (h("Music"), .systemRed),
            ("/Applications", .systemMint), (Tab.trashPath, .systemGray), (home, .systemBlue),
        ]
    }()

    /// Finished sidebar icons by place, symbol and strength. Every row of
    /// the tree asks for one, and there are only a handful of distinct ones.
    private static var sidebarIcons: [String: NSImage] = [:]

    /// The tinted icon for a tree row (see `color(for:)`, `muted`, `icon`).
    static func sidebarIcon(_ symbol: String, path: String, strength: CGFloat, size: CGFloat = 12.5) -> NSImage? {
        let place = table.filter { path == $0.0 || path.hasPrefix($0.0 + "/") }.max { $0.0.count < $1.0.count }?.0 ?? ""
        // The colours are fixed when the image is made, so light and dark get their own.
        let key = "\(symbol)|\(place)|\(strength)|\(size)|\(NSApp.effectiveAppearance.name.rawValue)"
        if let hit = sidebarIcons[key] { return hit }
        let image = icon(symbol, color: muted(color(for: path), strength: strength), size: size)
        sidebarIcons[key] = image
        return image
    }

    /// Deepest matching place wins (Downloads beats Home).
    static func color(for path: String) -> NSColor {
        table.filter { path == $0.0 || path.hasPrefix($0.0 + "/") }.max { $0.0.count < $1.0.count }?.1 ?? .systemGray
    }

    /// The place colour softened toward grey — a hint of colour, not a shout.
    /// `strength` 0 = grey, 1 = full colour.
    static func muted(_ color: NSColor, strength: CGFloat = 0.45) -> NSColor {
        // Solid grey (secondaryLabelColor is semi-transparent and washed icons out).
        let grey = NSColor.systemGray.usingColorSpace(.deviceRGB) ?? .gray
        let c = color.usingColorSpace(.deviceRGB) ?? color
        return grey.blended(withFraction: strength, of: c) ?? c
    }

    /// A solid single-colour SF Symbol in that colour, not recoloured by
    /// sidebar or selection styles.
    static func icon(_ symbol: String, color: NSColor, size: CGFloat = 12.5, weight: NSFont.Weight = .regular) -> NSImage? {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
        img?.isTemplate = false
        return img
    }
}

/// A group of toolbar buttons in one rounded capsule, as in Finder's toolbar.
final class Capsule: NSView {
    init(_ views: [NSView], spacing: CGFloat = 1) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        GlassPane.add(to: self)
        let row = UI.hstack(views, spacing: spacing)
        row.detachesHiddenViews = true
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 3), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(AppTheme.isStyled ? 0 : 0.06).cgColor
        layer?.borderWidth = AppTheme.isStyled ? 0 : 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
    }
    override func layout() { super.layout(); layer?.cornerRadius = bounds.height / 2 }
}

/// Looks like Finder's search field and opens the search panel (⌘F).
final class SearchPill: NSView {
    private let run: () -> Void
    private var hot = false { didSet { needsDisplay = true } }

    init(run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Find by name (⌘F), or the text inside files (⇧⌘F)"
        GlassPane.add(to: self)
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        let text = UI.label("Search", size: 13, color: .secondaryLabelColor)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let key = UI.label("⌘F", size: 11.5, color: .tertiaryLabelColor)
        let row = UI.hstack([icon, text, gap, key], spacing: 6)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28), widthAnchor.constraint(equalToConstant: 210),
        ])
        setContentCompressionResistancePriority(.init(700), for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Search the whole Mac")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(AppTheme.isStyled ? (hot ? 0.06 : 0) : hot ? 0.11 : 0.07).cgColor
        layer?.borderWidth = AppTheme.isStyled ? 0 : 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { run() } }
    override func accessibilityPerformPress() -> Bool { run(); return true }
}

extension UI {
    /// A page's close button: round, like the toolbar's.
    static func closeButton(target: AnyObject?, action: Selector?) -> NSButton {
        let b = HoverButton(symbol: "xmark", tooltip: "Close (Esc)", target: target, action: action, size: 30, pointSize: 11.5, weight: .semibold)
        b.cornerRadius = 14
        b.resting = 0.06
        return b
    }
}

/// A tick box in the theme's colour. The Default look keeps the Mac's own.
final class Tick: NSButton {
    override class var cellClass: AnyClass? { get { TickCell.self } set {} }
}

private final class TickCell: NSButtonCell {
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        guard AppTheme.isStyled, state != .off else { return super.drawImage(image, withFrame: frame, in: view) }
        let side = min(frame.width, frame.height, 14)
        let box = NSRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        AppTheme.accent.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: box.minX + side * x, y: view.isFlipped ? box.minY + side * y : box.maxY - side * y)
        }
        let mark = NSBezierPath()
        if state == .mixed {
            mark.move(to: at(0.27, 0.5)); mark.line(to: at(0.73, 0.5))
        } else {
            mark.move(to: at(0.25, 0.53)); mark.line(to: at(0.43, 0.71)); mark.line(to: at(0.75, 0.3))
        }
        mark.lineWidth = 1.8
        mark.lineCapStyle = .round
        mark.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(alpha).setStroke()
        mark.stroke()
    }
}

/// Tabs in a row. The system fills the chosen one with the Mac's accent colour; here it is a
/// plain plate, and in a theme of its own that theme's colour.
final class Segments: NSSegmentedControl {
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.paint() }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func paint() {
        selectedSegmentBezelColor = AppTheme.isStyled ? AppTheme.accent : NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.38, alpha: 1) : NSColor(white: 0.42, alpha: 1)
        }
    }
}
