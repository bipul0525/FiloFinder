import AppKit

/// The focus ring is drawn over the whole pane, so it must never take
/// clicks, scrolling or drags away from the views below it.
private final class PaneRingView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One side of the window: [header (split only)] / file panel / status bar.
/// In split view the pane in use has a soft frame round it. A pane is in use once
/// the pointer rests in it, when it is clicked, or with Tab.
final class PaneView: NSView {
    let side: Side
    /// Split view only, so it is built the first time split view is used.
    private var header: PanelHeader?
    private let column = NSStackView()
    let panel: FilePanel
    let footer = StatusBarView()
    private unowned let fm: FileManagerWindowController
    private let ring = PaneRingView()
    /// The frame round the pane in use stands a little inside it, with soft corners.
    static let inset: CGFloat = 3, corner: CGFloat = 10

    init(fm: FileManagerWindowController, side: Side) {
        self.fm = fm
        self.side = side
        panel = FilePanel(fm: fm, side: side)
        super.init(frame: .zero)
        footer.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(panel)
        column.addArrangedSubview(footer)
        column.orientation = .vertical
        column.spacing = 0
        column.distribution = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        for v in column.arrangedSubviews {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        footer.heightAnchor.constraint(equalToConstant: 24).isActive = true
        panel.setContentHuggingPriority(.init(1), for: .vertical)
        addSubview(column)

        ring.wantsLayer = true
        ring.layer?.borderWidth = 1.5
        ring.layer?.cornerRadius = Self.corner
        ring.layer?.cornerCurve = .continuous
        ring.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ring)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor),
            ring.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset), ring.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            ring.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset), ring.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Built the first time it is wanted: a tab at the right edge that opens the preview pane.
    private var previewTab: PreviewTab?
    var previewTabShown: Bool { previewTab?.isHidden == false }

    func showPreviewTab(_ show: Bool) {
        guard show || previewTab != nil else { return }
        let tab = previewTab ?? {
            let t = PreviewTab { [weak self] in self?.fm.openPreview() }
            addSubview(t, positioned: .above, relativeTo: column)
            // Beside a scroll bar that is always there, not on top of it.
            let inset: CGFloat = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            NSLayoutConstraint.activate([
                t.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                t.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
            ])
            previewTab = t
            return t
        }()
        tab.isHidden = !show
    }

    func update() {
        updateFocus()
        panel.reload()
    }

    /// Header, ring and page label only. Used when focus moves between
    /// panes, which must not reload either file list.
    func updateFocus() {
        let split = fm.splitMode
        if split {
            let header = self.header ?? makeHeader()
            header.isHidden = false
            header.update()
        } else {
            header?.isHidden = true
        }
        ring.isHidden = !(split && fm.focused == side)
        effectiveAppearance.performAsCurrentDrawingAppearance { ring.layer?.borderColor = side.tone.frame.cgColor }
        panel.focusChanged()
    }

    // MARK: The pointer

    private var tracking: NSTrackingArea?
    private var resting: Timer?
    private var lastY: CGFloat = 0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard fm.splitMode else { return }
        pointerCame()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        resting?.invalidate()
    }

    /// The pane follows a tenth of a second later, and not while the pointer is on its way up: from the other
    /// pane to the buttons at the top it may cross this one, and those buttons must go on meaning that pane.
    private func pointerCame() {
        resting?.invalidate()
        lastY = NSEvent.mouseLocation.y
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let y = NSEvent.mouseLocation.y
            defer { self.lastY = y }
            guard y - self.lastY < 6, NSEvent.pressedMouseButtons == 0 else { return }
            timer.invalidate()
            self.fm.pointerRested(in: self.side)
        }
        RunLoop.main.add(timer, forMode: .common)
        resting = timer
    }

    #if DEBUG
    func debugPointerCame() { pointerCame() }
    var debugHeader: PanelHeader? { header }
    var debugRing: CGColor? { ring.isHidden ? nil : ring.layer?.borderColor }
    #endif

    private func makeHeader() -> PanelHeader {
        let header = PanelHeader(fm: fm, side: side)
        header.translatesAutoresizingMaskIntoConstraints = false
        column.insertArrangedSubview(header, at: 0)
        NSLayoutConstraint.activate([
            header.widthAnchor.constraint(equalTo: column.widthAnchor),
            header.heightAnchor.constraint(equalToConstant: 42),
        ])
        self.header = header
        return header
    }

    /// Clicks on the pane's own chrome (status bar, empty header space).
    /// The file views and header controls focus the pane themselves.
    override func mouseDown(with event: NSEvent) {
        if fm.splitMode { fm.focus(side) }
        super.mouseDown(with: event)
    }
}

/// The top of a pane in split view: back and forward · refresh · the path · filter · which tab · close.
/// Made of what the window's own bars are made of, so it follows the theme as they do.
final class PanelHeader: NSVisualEffectView {
    private unowned let fm: FileManagerWindowController
    private let side: Side
    /// Lighter while the pane is the one in use.
    private let wash = PassiveView()
    private let nav: NavCapsule
    private let backButton: NSButton
    private let forwardButton: NSButton
    private let refreshBox: NSView
    private let folder = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
    private let crumbs = UI.hstack([], spacing: 2)
    private let crumbsClip = CrumbsClip()
    let search: PanelSearch
    private let tabPicker = NSPopUpButton()
    private let pickerBox = PlateBox()
    private var row: NSStackView!

    init(fm: FileManagerWindowController, side: Side) {
        self.fm = fm
        self.side = side
        backButton = UI.iconButton("chevron.left", "Back", target: nil, action: nil, size: 28)
        forwardButton = UI.iconButton("chevron.right", "Forward", target: nil, action: nil, size: 28)
        nav = NavCapsule(backButton, forwardButton)
        let refreshButton = UI.iconButton("arrow.clockwise", side == .left ? "Refresh" : "Refresh right panel", target: nil, action: nil, size: 28)
        (refreshButton as? HoverButton)?.glassRadius = 13
        refreshBox = GlassPane.group([refreshButton])
        let closeButton = UI.iconButton("xmark", "Close this panel", target: nil, action: nil, size: 24)
        search = PanelSearch(tone: side.tone, width: 150)
        super.init(frame: .zero)
        AppTheme.surface(self, material: .titlebar)
        wash.wantsLayer = true
        // The top of the frame round the pane, filled.
        wash.layer?.cornerRadius = PaneView.corner
        wash.layer?.cornerCurve = .continuous
        wash.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        wash.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wash)

        for (b, sel) in [(backButton, #selector(back)), (forwardButton, #selector(forward)),
                         (refreshButton, #selector(refresh)), (closeButton, #selector(closePane))] {
            b.target = self
            b.action = sel
        }
        search.onChange = { [weak self] q in
            guard let self else { return }
            self.fm.focus(self.side)
            self.fm.setQuery(q)
        }
        tabPicker.isBordered = false
        tabPicker.controlSize = .small
        tabPicker.font = .systemFont(ofSize: 11)
        tabPicker.target = self
        tabPicker.action = #selector(pickTab)
        tabPicker.toolTip = side == .left ? "Switch left panel tab" : "Switch right panel tab"
        tabPicker.translatesAutoresizingMaskIntoConstraints = false
        tabPicker.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        pickerBox.addSubview(tabPicker)

        folder.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        crumbsClip.translatesAutoresizingMaskIntoConstraints = false
        crumbsClip.addSubview(crumbs)
        crumbsClip.wantsLayer = true
        crumbsClip.layer?.masksToBounds = true
        crumbsClip.setContentHuggingPriority(.init(1), for: .horizontal)
        crumbsClip.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        crumbsClip.onWidth = { [weak self] _ in self?.foldCrumbs() }
        row = UI.hstack([nav, refreshBox, folder, crumbsClip, search, pickerBox, closeButton], spacing: 6)
        addSubview(row)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            tabPicker.leadingAnchor.constraint(equalTo: pickerBox.leadingAnchor, constant: 6),
            tabPicker.trailingAnchor.constraint(equalTo: pickerBox.trailingAnchor, constant: -6),
            tabPicker.centerYAnchor.constraint(equalTo: pickerBox.centerYAnchor),
            pickerBox.heightAnchor.constraint(equalToConstant: 26),
            pickerBox.widthAnchor.constraint(lessThanOrEqualToConstant: 150),
            crumbs.leadingAnchor.constraint(equalTo: crumbsClip.leadingAnchor),
            crumbs.centerYAnchor.constraint(equalTo: crumbsClip.centerYAnchor),
            crumbsClip.heightAnchor.constraint(equalToConstant: 24),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            // Below 500, where a window holds its size: a full header must never stretch it.
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).withPriority(.init(495)),
            row.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            wash.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PaneView.inset), wash.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PaneView.inset),
            wash.topAnchor.constraint(equalTo: topAnchor, constant: PaneView.inset), wash.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PaneView.inset), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PaneView.inset),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// In a narrow pane the path and the close button stay longest.
    private func fitWidth() {
        let width = bounds.width
        let hide = [(pickerBox as NSView, width < 420 || fm.tabs.count < 2), (refreshBox, width < 330), (folder, width < 330), (nav, width < 230)]
        for (view, hidden) in hide where view.isHidden != hidden { view.isHidden = hidden }
    }

    override func layout() {
        fitWidth()
        super.layout()
    }

    /// Leaves out folders after the "…" until the one the pane shows fits.
    private func foldCrumbs() {
        let parts = crumbs.arrangedSubviews, room = crumbsClip.bounds.width
        guard room > 0, let last = parts.last else { return }
        parts.forEach { $0.isHidden = false }
        func width(_ v: NSView) -> CGFloat { ceil(v.intrinsicContentSize.width) + crumbs.spacing }
        var total = parts.map(width).reduce(0, +)
        // Each with the chevron after it: from the second on, and the first ("…") only when that is not enough.
        for i in Array(stride(from: 2, to: parts.count - 1, by: 2)) + [0] where total > room && parts[i] !== last {
            for v in [parts[i], parts[i + 1]] {
                v.isHidden = true
                total -= width(v)
            }
        }
    }

    private func paint() {
        let focused = fm.focused == side
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let lit: NSColor = AppTheme.isFilo ? Filo.white : NSColor.white.withAlphaComponent(dark ? 0.07 : 0.8)
            wash.layer?.backgroundColor = (focused ? lit : .clear).cgColor
        }
        folder.contentTintColor = focused ? side.tone.edge : .secondaryLabelColor
        row.alphaValue = focused ? 1 : 0.7
        pickerBox.needsDisplay = true
        nav.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    func update() {
        let tab = fm.tab(for: side)
        backButton.isEnabled = !tab.back.isEmpty
        forwardButton.isEnabled = !tab.forward.isEmpty
        search.show(tab.query)
        search.setMatchCount(tab.listing.map { Int($0.count()) })

        crumbs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let comps = tab.path.split(separator: "/").map(String.init)
        var acc = ""
        var parts: [(String, String)] = [(volumeName("/"), "/")]
        for c in comps { acc += "/" + c; parts.append((c, acc)) }
        // Compact: keep the last few crumbs, like captools' 11 pt header crumbs.
        let shown = parts.count > 4 ? [("…", parts[parts.count - 4].1)] + parts.suffix(3) : parts
        for (i, part) in shown.enumerated() {
            if i > 0 {
                let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
                chevron.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
                chevron.contentTintColor = .tertiaryLabelColor
                crumbs.addArrangedSubview(chevron)
            }
            let last = i == shown.count - 1
            let b = NSButton(title: part.0, target: self, action: #selector(crumbClicked(_:)))
            b.isBordered = false
            b.identifier = NSUserInterfaceItemIdentifier(part.1)
            b.toolTip = part.1
            b.attributedTitle = NSAttributedString(string: part.0, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: last ? .semibold : .regular),
                .foregroundColor: last ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ])
            crumbs.addArrangedSubview(b)
        }

        tabPicker.removeAllItems()
        // Added as menu items directly: addItem(withTitle:) drops duplicate
        // titles, and two tabs can show folders with the same name.
        for (i, t) in fm.tabs.enumerated() {
            let item = NSMenuItem(title: t.name, action: nil, keyEquivalent: "")
            item.tag = i
            item.toolTip = t.path
            tabPicker.menu?.addItem(item)
        }
        if let i = fm.tabs.firstIndex(where: { $0 === tab }) { tabPicker.selectItem(at: i) }
        fitWidth()
        foldCrumbs()
        paint()
    }

    #if DEBUG
    var debugFill: CGColor? { wash.layer?.backgroundColor }
    var debugFolderTint: NSColor? { folder.contentTintColor }
    /// Everything in the header lies inside it, and the open folder's name can be read.
    var debugFits: Bool {
        layoutSubtreeIfNeeded()
        let shown = row.arrangedSubviews.filter { !$0.isHidden }
        guard let last = crumbs.arrangedSubviews.last, !last.isHidden, pickerBox.isHidden || pickerBox.frame.width > 40 else { return false }
        // One chevron between two folders, and none at either end.
        let path = crumbs.arrangedSubviews.filter { !$0.isHidden }
        guard path.enumerated().allSatisfy({ ($0.offset % 2 == 1) == ($0.element is NSImageView) }) else { return false }
        return shown.allSatisfy { bounds.insetBy(dx: -1, dy: -1).contains($0.convert($0.bounds, to: self)) }
    }
    #endif

    private func act(_ action: () -> Void) {
        fm.focus(side)
        action()
    }

    @objc private func back() { act { fm.goBack(nil) } }
    @objc private func forward() { act { fm.goForward(nil) } }
    @objc private func refresh() { act { fm.refresh(nil) } }
    @objc private func closePane() { fm.closePane(side) }
    @objc private func crumbClicked(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        act { fm.navigate(to: path) }
    }
    @objc private func pickTab() {
        guard let i = tabPicker.selectedItem?.tag, i < fm.tabs.count else { return }
        fm.assign(fm.tabs[i], to: side)
    }
}

/// A pill for a control that has no frame of its own: the theme's glass or outline, a faint plate in Default.
private final class PlateBox: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        GlassPane.add(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(AppTheme.isStyled ? 0 : 0.06).cgColor
        layer?.borderWidth = AppTheme.isStyled ? 0 : 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        priority = p
        return self
    }
}

/// A small tab at the right edge of the files, shown while something is selected and the
/// preview pane is closed. It says what it opens, and a click opens it.
final class PreviewTab: NSView {
    private let onClick: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 96).isActive = true
        toolTip = "Show the preview pane (⌘P): a larger view of the selected file, what there is to know about it, and what can be done with it"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Show Preview Pane")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            pressed = false
            if bounds.contains(convert(next.locationInWindow, from: nil)) { onClick() }
            break
        }
    }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }

    override func draw(_ dirtyRect: NSRect) {
        // Rounded on the side that faces the files, flat against the edge.
        let r: CGFloat = 8, b = bounds
        let plate = NSBezierPath()
        plate.move(to: NSPoint(x: b.maxX, y: b.minY))
        plate.line(to: NSPoint(x: b.minX + r, y: b.minY))
        plate.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.minY + r), radius: r, startAngle: 270, endAngle: 180, clockwise: true)
        plate.line(to: NSPoint(x: b.minX, y: b.maxY - r))
        plate.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.maxY - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
        plate.line(to: NSPoint(x: b.maxX, y: b.maxY))
        plate.close()
        NSColor.windowBackgroundColor.setFill()
        plate.fill()
        NSColor.labelColor.withAlphaComponent(pressed ? 0.26 : hovered ? 0.18 : 0.1).setFill()
        plate.fill()
        NSColor.labelColor.withAlphaComponent(hovered ? 0.26 : 0.16).setStroke()
        plate.lineWidth = 1
        if AppTheme.isFilo {
            // The white plate and black outline every control has there.
            (hovered || pressed ? Filo.blush : Filo.white).setFill()
            plate.fill()
            Filo.ink.setStroke()
            plate.lineWidth = Filo.line * 2 // half of it falls outside the view
        }
        plate.stroke()
        let tint: NSColor = hovered ? .labelColor : .secondaryLabelColor
        // The word reads from bottom to top, with an arrow above it that points the way the pane opens.
        let text = NSAttributedString(string: "Preview", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor])
        let size = text.size()
        NSGraphicsContext.saveGraphicsState()
        let turn = NSAffineTransform()
        turn.translateX(by: b.midX, yBy: b.midY - 7)
        turn.rotate(byDegrees: 90)
        turn.concat()
        text.draw(at: NSPoint(x: -size.width / 2, y: -size.height / 2))
        NSGraphicsContext.restoreGraphicsState()
        if let arrow = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [tint]))) {
            arrow.draw(in: NSRect(x: (b.midX - arrow.size.width / 2).rounded(), y: b.maxY - 10 - arrow.size.height, width: arrow.size.width, height: arrow.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
