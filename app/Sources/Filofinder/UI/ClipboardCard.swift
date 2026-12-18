import AppKit

/// Shown at the bottom of the sidebar while a copied picture (a screenshot, a
/// picture from a browser) is on the clipboard: save it as a file in the open
/// folder, or mark it up. It goes away when the clipboard holds something else.
final class ClipboardCard: NSView {
    private unowned let fm: FileManagerWindowController
    private var height: NSLayoutConstraint!
    private var seen = -1
    static let shownHeight: CGFloat = 92
    private var timer: Timer?
    private let saveButton = NSButton(title: "Save Here", target: nil, action: nil)
    private(set) var isShown = false
    /// Called around a change of height, so the list above can stay where it was.
    var resizing: (_ before: Bool) -> Void = { _ in }

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        let icon = NSImageView(image: NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 19, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = UI.label("Copied Picture", size: 12, weight: .semibold, color: .labelColor)
        let about = UI.label("On the clipboard", size: 11)
        for l in [title, about] { l.setContentCompressionResistancePriority(.init(1), for: .horizontal) }
        about.toolTip = "A picture is on the clipboard: a screenshot, or a picture copied in another app"
        let words = NSStackView(views: [title, about])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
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
            b.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        }
        // Two buttons of the same width, across the whole card.
        let buttons = NSStackView(views: [saveButton, mark])
        buttons.orientation = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 6
        for v in [line, icon, words, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            height,
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            words.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 11),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: words.centerYAnchor),
            words.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            buttons.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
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
        // Only a counter is read each second; what kinds of thing are on the clipboard is
        // looked at when it changes. The picture itself is not read until a button is pressed.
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
        guard show != isShown else { return }
        isShown = show
        resizing(true)
        isHidden = !show
        height.constant = show ? Self.shownHeight : 0
        superview?.layoutSubtreeIfNeeded()
        resizing(false)
    }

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
