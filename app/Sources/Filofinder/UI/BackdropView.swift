import AppKit

/// The user's picture behind a file list. It stays still while the files
/// scroll over it.
final class BackdropView: NSView {
    private let picture = CALayer()
    private var observer: NSObjectProtocol?
    private var resizeObserver: NSObjectProtocol?
    /// The folder tree's copy: nothing under the picture (the sidebar's own
    /// material shows through), and hidden unless the picture covers the sidebar.
    private let inSidebar: Bool

    init(inSidebar: Bool = false) {
        self.inSidebar = inSidebar
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        layer?.addSublayer(picture)
        translatesAutoresizingMaskIntoConstraints = false
        observer = NotificationCenter.default.addObserver(forName: Backdrop.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        guard let window else { return }
        // The picture spans the window, so a view whose own size did not change still has to move its slice.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            self?.needsLayout = true
        }
        needsLayout = true
    }

    /// Where the whole picture sits, in this view's coordinates: the
    /// window's content when it runs behind the sidebar too (each view
    /// shows its own slice, so it reads as one picture), else this view.
    private var pictureFrame: CGRect {
        guard Backdrop.shared.coversSidebar, let canvas = window?.contentView else { return bounds }
        return convert(canvas.bounds, from: canvas)
    }
    var debugSpansWindow: Bool { picture.frame.width > bounds.width + 1 }

    /// Called when the picture, its blur or its strength changes.
    var onChange: (Bool) -> Void = { _ in }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = pictureFrame
        CATransaction.commit()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        // The usual background stays under the picture: at low strength the list looks almost as it always did.
        layer?.backgroundColor = inSidebar || AppTheme.isStyled ? nil : NSColor.controlBackgroundColor.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var debugOpacity: Double { Double(picture.opacity) }

    func refresh() {
        let backdrop = Backdrop.shared
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = backdrop.rendered
        picture.opacity = Float(backdrop.strength)
        picture.frame = pictureFrame
        CATransaction.commit()
        isHidden = backdrop.rendered == nil || (inSidebar && !backdrop.coversSidebar)
        onChange(!isHidden)
    }
}

/// The small window where the backdrop is chosen and tuned.
final class BackdropPanel: NSObject {
    static let shared = BackdropPanel()
    private var panel: NSPanel?
    private let preview = DropImageView()
    private let sidebar = NSButton(checkboxWithTitle: "Also behind the folder tree", target: nil, action: nil)
    private let blur = NSSlider(value: 14, minValue: 0, maxValue: 40, target: nil, action: nil)
    private let strength = NSSlider(value: 35, minValue: 5, maxValue: 100, target: nil, action: nil)
    private let blurValue = UI.label("", size: 11, color: .secondaryLabelColor)
    private let strengthValue = UI.label("", size: 11, color: .secondaryLabelColor)
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let hint = UI.label("", size: 11, color: .tertiaryLabelColor)

    func show(near window: NSWindow?) {
        if panel == nil { build() }
        sync()
        guard let panel else { return }
        if !panel.isVisible, let w = window {
            panel.setFrameOrigin(NSPoint(x: w.frame.midX - panel.frame.width / 2, y: w.frame.midY - panel.frame.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 410), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
        p.title = "Background"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 8
        preview.layer?.masksToBounds = true
        preview.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        preview.translatesAutoresizingMaskIntoConstraints = false

        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        let choose = button("Choose Picture…", #selector(choose))
        let paste = button("Paste", #selector(paste))
        paste.toolTip = "Use the picture on the clipboard"
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(remove)
        let buttons = UI.hstack([choose, paste, removeButton], spacing: 8)

        for s in [blur, strength] {
            s.target = self
            s.action = #selector(slid(_:))
            s.isContinuous = true
            s.controlSize = .small
        }
        func row(_ title: String, _ slider: NSSlider, _ value: NSTextField) -> NSView {
            let name = UI.label(title, size: 12, color: .labelColor)
            name.widthAnchor.constraint(equalToConstant: 64).isActive = true
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            value.widthAnchor.constraint(equalToConstant: 38).isActive = true
            return UI.hstack([name, slider, value], spacing: 8)
        }
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        hint.preferredMaxLayoutWidth = 300
        sidebar.target = self
        sidebar.action = #selector(sidebarToggled)
        sidebar.font = .systemFont(ofSize: 12)
        preview.onDrop = { [weak self] url in
            if !Backdrop.shared.set(file: url.path) { UI.hud("That file could not be read as a picture", in: self?.panel) }
        }
        let stack = NSStackView(views: [preview, buttons, row("Blur", blur, blurValue), row("Strength", strength, strengthValue), sidebar, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        p.contentView?.addSubview(stack)
        if let content = p.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
                preview.widthAnchor.constraint(equalTo: stack.widthAnchor), preview.heightAnchor.constraint(equalToConstant: 168),
            ])
            for v in stack.arrangedSubviews.dropFirst(2).prefix(2) { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        }
        NotificationCenter.default.addObserver(forName: Backdrop.changed, object: nil, queue: .main) { [weak self] _ in self?.sync() }
        panel = p
    }

    private func sync() {
        let b = Backdrop.shared
        if let image = b.rendered ?? b.original {
            preview.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        } else {
            preview.image = nil
        }
        blur.doubleValue = b.blur
        strength.doubleValue = b.strength * 100
        blurValue.stringValue = "\(Int(b.blur.rounded()))"
        strengthValue.stringValue = "\(Int((b.strength * 100).rounded()))%"
        sidebar.state = b.coversSidebar ? .on : .off
        for c in [blur, strength, removeButton, sidebar] as [NSControl] { c.isEnabled = b.isSet }
        hint.stringValue = b.isSet ? "Shown behind your files. Lower the strength if names get hard to read."
            : "Choose a picture, drop one here, or copy one anywhere and press Paste. You can also right-click a picture and choose Use as Background."
    }

    @objc private func choose() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        open.prompt = "Use as Background"
        guard open.runModal() == .OK, let url = open.url else { return }
        if !Backdrop.shared.set(file: url.path) { UI.hud("That file could not be read as a picture", in: panel) }
    }

    @objc private func paste() {
        if !Backdrop.shared.setFromClipboard() { UI.hud("There is no picture on the clipboard", in: panel) }
    }

    @objc private func remove() { Backdrop.shared.remove() }
    @objc private func sidebarToggled() { Backdrop.shared.coversSidebar = sidebar.state == .on }

    @objc private func slid(_ sender: NSSlider) {
        if sender === blur { Backdrop.shared.blur = sender.doubleValue } else { Backdrop.shared.strength = sender.doubleValue / 100 }
    }
}

/// The preview in the Background window: a picture file dropped on it becomes the background.
final class DropImageView: NSImageView {
    var onDrop: (URL) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        unregisterDraggedTypes()
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func file(_ info: NSDraggingInfo) -> URL? {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { file(sender) == nil ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { file(sender) == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = file(sender) else { return false }
        onDrop(url)
        return true
    }
}
