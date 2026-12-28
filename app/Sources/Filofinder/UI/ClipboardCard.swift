import AppKit

/// Shown over the foot of the file area while a copied picture (a screenshot, a picture from a
/// browser) is on the clipboard: save it as a file in the open folder, or mark it up.
///
/// It comes up in the middle, where it is seen, showing the picture itself. Anything else that
/// is done in the window (a click, a key, scrolling, a menu) sends it to the right-hand corner at
/// once, where only FiloFinder's logo is left; so do its own ✕ and leaving it alone for a few seconds.
/// A click on the logo, and nothing else, brings it out again. It goes away when the clipboard
/// holds something else.
final class ClipboardCard: NSView {
    private unowned let fm: FileManagerWindowController
    private var seen = -1
    private var timer: Timer?
    private var rest: Timer?
    private let thumb = NSImageView()
    private let saveButton = KeyButton("Save Here", symbol: "square.and.arrow.down", tip: "Saves the copied picture as a file in the folder that is open. Choose PNG, JPEG or HEIC.",
                                       height: 28, target: nil, action: nil)
    private let row = NSStackView()
    /// What the card is drawn on. The logo in the corner stands without it.
    private let face = NSVisualEffectView()
    private let icon = NSImageView()
    private var chipSize: [NSLayoutConstraint] = []
    private var cardHeight: NSLayoutConstraint!
    /// Watches for anything else being done, only while the card is out.
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    /// When the window last came to the front: the click that brought it there is not an action in it.
    private var cameForward: TimeInterval = 0
    private var tracking: NSTrackingArea?
    private var hovering = false
    private(set) var isShown = false
    /// Drawn back to the chip in the corner.
    private(set) var isChip = false
    /// Where it sits, set by the window: in the middle while it is out, in the corner as a chip.
    var middle: NSLayoutConstraint?
    var corner: NSLayoutConstraint?
    /// How long it stays out before drawing back to the chip.
    static let restAfter: TimeInterval = 8

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = false
        face.material = .popover
        face.blendingMode = .withinWindow
        face.state = .active
        face.wantsLayer = true
        face.layer?.cornerRadius = 18
        face.layer?.masksToBounds = true
        face.layer?.borderWidth = 1
        face.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        face.autoresizingMask = [.width, .height]
        addSubview(face)

        let plate = GlassPane.add(to: face)
        plate.radius = 18
        plate.filoOnly = true

        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 9
        thumb.layer?.masksToBounds = true
        thumb.translatesAutoresizingMaskIntoConstraints = false
        let title = UI.label("Copied Picture", size: 12.5, weight: .semibold, color: .labelColor)
        let about = UI.label("On the clipboard", size: 11)
        // The title is the last thing to be cut short, and only in a very narrow window.
        title.setContentCompressionResistancePriority(.init(740), for: .horizontal)
        about.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let words = NSStackView(views: [title, about])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        words.toolTip = "A picture is on the clipboard: a screenshot, or a picture copied in another app"
        saveButton.target = self
        saveButton.action = #selector(saveMenu)
        let mark = KeyButton("Mark Up", symbol: "pencil.tip.crop.circle", tip: "Draw arrows, circles and text on the copied picture, then copy it again. Nothing is saved.",
                             height: 28, target: self, action: #selector(markUp))
        for b in [saveButton, mark] {
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        let close = UI.iconButton("xmark", "Put this aside: the logo at the right brings it back", target: self, action: #selector(putAside), size: 22)
        row.setViews([thumb, words, saveButton, mark, close], in: .leading)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.setCustomSpacing(12, after: words)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        icon.image = Self.logo
        icon.wantsLayer = true
        icon.shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.32)
            s.shadowBlurRadius = 7
            s.shadowOffset = NSSize(width: 0, height: -2)
            return s
        }()
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.isHidden = true
        addSubview(icon)
        cardHeight = heightAnchor.constraint(equalToConstant: 60)
        chipSize = [widthAnchor.constraint(equalToConstant: Self.chipSide), heightAnchor.constraint(equalToConstant: Self.chipSide)]
        NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 44), thumb.heightAnchor.constraint(equalToConstant: 44),
            cardHeight,
            // Wider than the chip, the row gives way while it is hidden.
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor).withPriority(.init(990)),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.chipSide), icon.heightAnchor.constraint(equalToConstant: Self.chipSide),
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Copied Picture")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { watch(false); return }
        observers = [
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.cameForward = ProcessInfo.processInfo.systemUptime
                self?.restLater()
            },
            NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
                if let menu = note.object as? NSMenu, menu === NSApp.mainMenu, self?.window?.isKeyWindow == true { self?.stepAside() }
            },
        ]
        check()
        // Only a counter is read each second; what is on the clipboard is looked at when it changes.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func check() {
        let count = NSPasteboard.general.changeCount
        guard count != seen else { return }
        seen = count
        let show = fm.ops.looseKind == .picture
        isShown = show
        guard show else { hide(); return }
        // Another picture: it comes out again, also if the last one was closed or had drawn back.
        showPicture()
        setChip(false, animated: false)
        if isHidden {
            isHidden = false
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; animator().alphaValue = 1 }
        }
        // (Not while the window is still being built: its first layout comes later.)
        if window?.isVisible == true { superview?.layoutSubtreeIfNeeded() }
        watch(true)
        restLater()
    }

    private func hide() {
        rest?.invalidate()
        watch(false)
        isHidden = true
        thumb.image = nil
    }

    /// The copied picture itself, small. Where the system asks before an app may read the
    /// clipboard, it is not read here (only when a button is pressed), and a plain symbol stands in.
    private func showPicture() {
        let symbol = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
        thumb.image = symbol
        thumb.contentTintColor = .secondaryLabelColor
        if #available(macOS 15.4, *) {
            let behaviour = NSPasteboard.general.accessBehavior
            guard behaviour == .default || behaviour == .alwaysAllow else { return }
        }
        guard let picture = ImageClipboard.read()?.image else { return }
        // Cut square and small: a screenshot is far larger than the 44 points it is shown at.
        let side = min(picture.width, picture.height), pixels = min(side, 132)
        guard side > 0, let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let scale = CGFloat(pixels) / CGFloat(side)
        let w = CGFloat(picture.width) * scale, h = CGFloat(picture.height) * scale
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: (CGFloat(pixels) - w) / 2, y: (CGFloat(pixels) - h) / 2, width: w, height: h))
        if let small = context.makeImage() { thumb.image = NSImage(cgImage: small, size: NSSize(width: 44, height: 44)) }
    }

    // MARK: Out in the middle, or drawn back to the corner

    static let chipSide: CGFloat = 42
    /// The app's icon without the clear margin macOS keeps round it, so nothing shows but the logo.
    private static let logo: NSImage = {
        let whole = NSApp.applicationIconImage ?? Brand.mark(size: chipSide)
        return NSImage(size: NSSize(width: chipSide, height: chipSide), flipped: false) { rect in
            let margin = whole.size.width * iconMargin
            whole.draw(in: rect, from: NSRect(origin: .zero, size: whole.size).insetBy(dx: margin, dy: margin), operation: .sourceOver, fraction: 1)
            return true
        }
    }()
    private static let iconMargin: CGFloat = 100 / 1024

    /// Under the pointer the logo grows a little, so it is clear that it can be clicked.
    private func lift(_ on: Bool) {
        guard let layer = icon.layer else { return }
        let s: CGFloat = on ? 1.1 : 1
        // About its middle, wherever AppKit put the layer's anchor.
        let a = layer.anchorPoint, dx = (0.5 - a.x) * Self.chipSide * (1 - s), dy = (0.5 - a.y) * Self.chipSide * (1 - s)
        layer.setAffineTransform(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: dx, ty: dy))
    }

    private func watch(_ on: Bool) {
        if !on {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        } else if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel, .magnify, .swipe]) { [weak self] event in
                self?.noticed(event)
                return event
            }
        }
    }

    /// Something was done in the window. What was done goes on as it would have; the card only gets out of the way.
    func noticed(_ event: NSEvent) {
        guard !isChip, !isHidden, let window, event.window === window || event.type == .keyDown && window.isKeyWindow else { return }
        if event.type != .keyDown {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { return }
            if ProcessInfo.processInfo.systemUptime - cameForward < 0.4 { return }
        }
        stepAside()
    }

    /// Off to the corner at once.
    func stepAside() {
        guard !isChip, !isHidden else { return }
        rest?.invalidate()
        setChip(true, animated: true)
    }

    private func restLater() {
        rest?.invalidate()
        // Its time starts when it can be seen: not while another app is in front.
        guard !isChip, !isHidden, !hovering, window?.isKeyWindow == true else { return }
        let t = Timer(timeInterval: Self.restAfter, repeats: false) { [weak self] _ in
            guard let self, !self.hovering, !self.isHidden else { return }
            self.setChip(true, animated: true)
        }
        RunLoop.main.add(t, forMode: .common)
        rest = t
    }

    func setChip(_ chip: Bool, animated: Bool) {
        guard chip != isChip else { return }
        isChip = chip
        if !isHidden { watch(!chip) }
        hovering = false
        toolTip = chip ? "A picture is on the clipboard: click to save it here or mark it up" : nil
        setAccessibilityRole(chip ? .button : .group)
        let change = {
            self.row.isHidden = chip
            self.icon.isHidden = !chip
            self.face.isHidden = chip
            self.lift(false)
            // Off before on: the two never hold at the same time.
            NSLayoutConstraint.deactivate([chip ? self.middle : self.corner].compactMap { $0 } + (chip ? [self.cardHeight] : self.chipSize))
            NSLayoutConstraint.activate([chip ? self.corner : self.middle].compactMap { $0 } + (chip ? self.chipSize : [self.cardHeight]))
            self.superview?.layoutSubtreeIfNeeded()
        }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { change(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = chip ? 0.16 : 0.24
            context.allowsImplicitAnimation = true
            change()
        }
    }

    /// As a chip, the whole of it is one button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isChip && hit != nil ? self : hit
    }

    override func mouseDown(with event: NSEvent) { comeOut() }

    private func comeOut() {
        guard isChip else { return }
        setChip(false, animated: true)
        restLater()
    }
    override func accessibilityPerformPress() -> Bool { comeOut(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // It does not draw back from under the pointer.
    override func mouseEntered(with event: NSEvent) { hovering = true; rest?.invalidate(); if isChip { lift(true) } }
    override func mouseExited(with event: NSEvent) { hovering = false; lift(false); restLater() }

    @objc private func putAside() { stepAside() }
    #if DEBUG
    func debugCross() { putAside() }
    var debugOnlyLogo: Bool { face.isHidden && row.isHidden && !icon.isHidden && layer?.backgroundColor == nil }
    #endif

    @objc private func saveMenu() {
        let menu = NSMenu()
        for (title, format) in [("Save as PNG", "png"), ("Save as JPEG", "jpeg"), ("Save as HEIC", "heic")] {
            let item = menu.addItem(withTitle: title, action: #selector(save(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = format
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: saveButton)
    }

    // Done with: it steps aside, and the picture is still there for another go.
    @objc func save(_ sender: NSMenuItem) { fm.pastePictureAs(sender); stepAside() }
    @objc private func markUp() { fm.markUpClipboard(nil); stepAside() }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
