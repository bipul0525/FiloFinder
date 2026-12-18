import AppKit

/// All the text found in a picture or PDF, in a popover: it scrolls, and any
/// part of it can be selected and copied.
final class FullTextPopover: NSViewController {
    private let lines: [String]
    private let name: String
    private let textView = NSTextView()

    private static var popover: NSPopover?

    /// The one on screen, for tests.
    static var current: FullTextPopover? {
        popover?.isShown == true ? popover?.contentViewController as? FullTextPopover : nil
    }

    static func show(_ lines: [String], name: String, from anchor: NSView) {
        popover?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = FullTextPopover(lines, name: name)
        popover = p
        // A popover cannot open from a view that is scrolled out of sight.
        anchor.scrollToVisible(anchor.bounds)
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minX)
    }

    private init(_ lines: [String], name: String) {
        self.lines = lines
        self.name = name
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    var shownText: String { textView.string }
    var selectedText: String { (textView.string as NSString).substring(with: textView.selectedRange()) }
    func select(_ range: NSRange) { textView.setSelectedRange(range) }
    func copySelection() { textView.copy(nil) }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: min(460, max(200, CGFloat(lines.count) * 18 + 96))))

        let title = UI.label("Text in \(name)", size: 12, weight: .semibold, color: .labelColor)
        title.lineBreakMode = .byTruncatingMiddle

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 12.5)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = lines.joined(separator: "\n")
        textView.setAccessibilityLabel("Text found in \(name)")
        scroll.documentView = textView

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        let hint = UI.label("\(lines.count) \(lines.count == 1 ? "line" : "lines"). Select any part to copy only that.", size: 11)
        let copy = NSButton(title: "Copy All", target: self, action: #selector(copyAll))
        copy.controlSize = .small
        copy.bezelStyle = .push
        copy.translatesAutoresizingMaskIntoConstraints = false
        copy.setContentHuggingPriority(.required, for: .horizontal)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for v in [title, scroll, line, hint, copy] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -8),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: copy.topAnchor, constant: -10),
            copy.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            copy.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            hint.centerYAnchor.constraint(equalTo: copy.centerYAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: copy.leadingAnchor, constant: -10),
        ])
        view = root
    }

    @objc func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
        UI.hud("Text copied", in: view.window?.parent ?? view.window)
    }
}
