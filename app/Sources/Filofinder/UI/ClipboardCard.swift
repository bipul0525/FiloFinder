import AppKit

/// Shown over the foot of the file area while a copied picture (a screenshot, a picture from a
/// browser) is on the clipboard: save it as a file in the open folder, or mark it up.
///
/// It comes up in the middle, where it is seen, showing the picture itself. Left alone for a
/// few seconds it draws back to a small chip in the corner; a click on the chip brings it out
/// again. It goes away when the clipboard holds something else, or when it is closed.
final class ClipboardCard: NSVisualEffectView {
    private unowned let fm: FileManagerWindowController
    private var seen = -1
    private var timer: Timer?
    private var rest: Timer?
    private let thumb = NSImageView()
    private let saveButton = NSButton(title: "Save Here", target: nil, action: nil)
    private var extras: [NSView] = []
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
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor

        let plate = GlassPane.add(to: self)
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
        saveButton.toolTip = "Saves the copied picture as a file in the folder that is open. Choose PNG, JPEG or HEIC."
        saveButton.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        let mark = NSButton(title: "Mark Up", target: self, action: #selector(markUp))
        mark.toolTip = "Draw arrows, circles and text on the copied picture, then copy it again. Nothing is saved."
        mark.image = NSImage(systemSymbolName: "pencil.tip.crop.circle", accessibilityDescription: nil)
        for b in [saveButton, mark] {
            b.bezelStyle = .rounded
            b.controlSize = .regular
            b.font = .systemFont(ofSize: 12)
            b.imagePosition = .imageLeading
            b.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let close = UI.iconButton("xmark", "Hide this until another picture is copied", target: self, action: #selector(dismiss), size: 22)
        extras = [words, saveButton, mark, close]
        let row = NSStackView(views: [thumb, words, saveButton, mark, close])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.setCustomSpacing(12, after: words)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 44), thumb.heightAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 60),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        guard window != nil else { return }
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
        restLater()
    }

    private func hide() {
        rest?.invalidate()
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

    private func restLater() {
        rest?.invalidate()
        guard !isChip, !hovering else { return }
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
        toolTip = chip ? "A copied picture: click to save it here or mark it up" : nil
        let change = {
            self.extras.forEach { $0.isHidden = chip }
            self.middle?.isActive = !chip
            self.corner?.isActive = chip
            self.superview?.layoutSubtreeIfNeeded()
        }
        guard animated else { change(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.allowsImplicitAnimation = true
            change()
        }
    }

    /// As a chip, the whole of it is one button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isChip && hit != nil ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        guard isChip else { return }
        setChip(false, animated: true)
        restLater()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // It does not draw back from under the pointer.
    override func mouseEntered(with event: NSEvent) { hovering = true; rest?.invalidate() }
    override func mouseExited(with event: NSEvent) { hovering = false; restLater() }

    @objc private func dismiss() { hide() }

    @objc private func saveMenu() {
        let menu = NSMenu()
        for (title, format) in [("Save as PNG", "png"), ("Save as JPEG", "jpeg"), ("Save as HEIC", "heic")] {
            let item = menu.addItem(withTitle: title, action: #selector(save(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = format
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: saveButton)
    }

    @objc func save(_ sender: NSMenuItem) { fm.pastePictureAs(sender) }
    @objc private func markUp() { fm.markUpClipboard(nil) }
}
