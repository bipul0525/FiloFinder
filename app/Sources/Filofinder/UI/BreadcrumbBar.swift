import AppKit

/// captools Breadcrumbs (UI-SPEC §5): ← → ⟳ | ⌂ › crumbs … [filter].
final class BreadcrumbBar: NSVisualEffectView {
    private unowned let fm: FileManagerWindowController
    private let backButton: NSButton
    private let forwardButton: NSButton
    private let refreshButton: NSButton
    private let crumbs = UI.hstack([], spacing: 2)
    private let crumbsClip = CrumbsClip()
    /// The path as it stands in the bar, from the disk to this folder, each with the chevron before it.
    private var trail: [(crumb: CrumbButton, chevron: NSView?)] = []
    /// Stands for the folders there is no room for, and lists them.
    private lazy var more = HoverButton(symbol: "ellipsis", tooltip: "The folders in between", target: self, action: #selector(showHidden(_:)), size: 22, pointSize: 12)
    private lazy var moreChevron = Self.chevron()
    /// In an archive: unpack all of it beside itself.
    private let extract: KeyButton
    let search: PanelSearch

    init(fm: FileManagerWindowController) {
        self.fm = fm
        backButton = HoverButton(symbol: "chevron.left", tooltip: "Back (⌘[ or ⌥←)", target: fm,
                                 action: #selector(FileManagerWindowController.goBack(_:)), size: 32, pointSize: 14, weight: .semibold)
        forwardButton = HoverButton(symbol: "chevron.right", tooltip: "Forward (⌘] or ⌥→)", target: fm,
                                    action: #selector(FileManagerWindowController.goForward(_:)), size: 32, pointSize: 14, weight: .semibold)
        refreshButton = HoverButton(symbol: "arrow.clockwise", tooltip: "Refresh (F5)", target: fm,
                                    action: #selector(FileManagerWindowController.refresh(_:)), size: 30, pointSize: 14)
        search = PanelSearch(tone: .left, width: 200)
        extract = KeyButton("Extract All", symbol: "arrow.down.doc", tip: "Unpack the whole archive into the folder it is in", height: 28,
                            target: fm, action: #selector(FileManagerWindowController.extractAll(_:)))
        super.init(frame: .zero)
        // Same material as the toolbar: toolbar, tabs and path read as one header.
        AppTheme.surface(self, material: .titlebar)
        state = .followsWindowActiveState
        search.onChange = { [weak fm] q in fm?.setQuery(q) }

        let home = HoverButton(symbol: "house", tooltip: "Home (⇧⌘H)", target: fm,
                               action: #selector(FileManagerWindowController.goHome(_:)), size: 30, pointSize: 14)
        crumbs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        crumbsClip.translatesAutoresizingMaskIntoConstraints = false
        crumbsClip.addSubview(crumbs)
        crumbsClip.setContentHuggingPriority(.init(1), for: .horizontal)
        crumbsClip.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        NSLayoutConstraint.activate([
            crumbs.leadingAnchor.constraint(equalTo: crumbsClip.leadingAnchor),
            crumbs.trailingAnchor.constraint(lessThanOrEqualTo: crumbsClip.trailingAnchor).withPriority(.init(480)),
            crumbs.centerYAnchor.constraint(equalTo: crumbsClip.centerYAnchor),
            crumbsClip.heightAnchor.constraint(equalToConstant: 24),
        ])
        crumbsClip.wantsLayer = true
        crumbsClip.layer?.masksToBounds = true
        crumbsClip.onWidth = { [weak self] _ in self?.fit() }

        for case let button as HoverButton in [refreshButton, home] { button.glassRadius = 14 }
        let nav = NavCapsule(backButton, forwardButton)
        // Find for the whole Mac, where Finder keeps its search field; the folder filter sits beside it.
        let find = SearchPill { [weak fm] in fm?.showSearch(nil) }
        extract.isHidden = true
        extract.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UI.hstack([nav, GlassPane.group([refreshButton, home], spacing: 6, above: 1), crumbsClip, extract, find, search], spacing: 6)
        row.setCustomSpacing(10, after: nav)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The whole path, also what is folded away.
    var debugCrumbs: [String] {
        trail.isEmpty ? crumbs.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSButton)?.title } : trail.map(\.crumb.title)
    }
    #if DEBUG
    /// What can be read in the bar, and whether the folder you are in is wholly in view.
    var debugShownCrumbs: [String] { trail.filter { !$0.crumb.isHidden }.map(\.crumb.title) }
    var debugLastInView: Bool {
        layoutSubtreeIfNeeded()
        guard let last = trail.last?.crumb else { return false }
        return crumbsClip.bounds.insetBy(dx: -1, dy: -4).contains(last.convert(last.bounds, to: crumbsClip))
    }
    #endif

    private static func chevron() -> NSImageView {
        let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        return chevron
    }

    /// Folds away folders in the middle until the one you are in fits.
    private func fit() {
        let room = crumbsClip.bounds.width
        guard room > 0, trail.count > 1 else { return }
        func width(_ v: NSView) -> CGFloat { ceil(v.intrinsicContentSize.width) + crumbs.spacing }
        let widths = trail.map { width($0.crumb) + ($0.chevron.map(width) ?? 0) }
        var total = widths.reduce(0, +)
        var folded = Set<Int>()
        // The disk stays longest, after the folder itself: it is where the path starts.
        for i in Array(1..<(trail.count - 1)) + [0] where total > room {
            if folded.isEmpty { total += 22 + crumbs.spacing + width(moreChevron) }
            total -= widths[i]
            folded.insert(i)
        }
        for (i, part) in trail.enumerated() {
            part.crumb.isHidden = folded.contains(i)
            part.chevron?.isHidden = folded.contains(i)
        }
        more.isHidden = folded.isEmpty
        moreChevron.isHidden = folded.isEmpty || folded.contains(0)
    }

    @objc private func showHidden(_ sender: NSButton) {
        let menu = NSMenu()
        for part in trail where part.crumb.isHidden {
            let item = NSMenuItem(title: part.crumb.title, action: #selector(openHidden(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = part.crumb.path
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func openHidden(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { fm.navigate(to: path) }
    }

    func update() {
        let tab = fm.activeTab
        backButton.isEnabled = !tab.back.isEmpty
        forwardButton.isEnabled = !tab.forward.isEmpty
        crumbs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        trail = []
        extract.isHidden = tab.archive == nil || tab.page != nil
        let pseudo: [String]? = fm.pageTitle ?? Tags.tag(fromPath: tab.path).map { ["Tags", $0] } ?? (tab.isTrash ? ["Trash"] : nil)
        if let pseudo {
            for (i, text) in pseudo.enumerated() {
                if i > 0 {
                    crumbs.addArrangedSubview(Self.chevron())
                }
                let last = i == pseudo.count - 1
                crumbs.addArrangedSubview(UI.label(text, size: 13, weight: last ? .medium : .regular,
                                                   color: last ? .labelColor : .secondaryLabelColor))
            }
            return
        }
        // Macintosh HD › Users › bipul › Downloads
        var parts: [(String, String)] = [(volumeName("/"), "/")]
        var acc = ""
        for comp in tab.path.split(separator: "/") {
            acc += "/" + comp
            parts.append((String(comp), acc))
        }
        // An archive that was in another one: its copy lies deep in the caches, which is nobody's business.
        if tab.path.hasPrefix(Packed.cache + "/") { parts.removeFirst(min(parts.count - 1, Packed.cache.split(separator: "/").count + 2)) }
        for (i, part) in parts.enumerated() {
            let chevron = i > 0 ? Self.chevron() : nil
            if let chevron { crumbs.addArrangedSubview(chevron) }
            let last = i == parts.count - 1
            let crumb = CrumbButton(title: part.0, path: part.1, last: last) { [weak fm] p in fm?.navigate(to: p) }
            // A name longer than the whole bar is shortened in its middle.
            if last { crumb.setContentCompressionResistancePriority(.init(1), for: .horizontal) }
            crumbs.addArrangedSubview(crumb)
            trail.append((crumb, chevron))
            if i == 0, parts.count > 1 {
                crumbs.addArrangedSubview(moreChevron)
                crumbs.addArrangedSubview(more)
            }
        }
        more.isHidden = true
        moreChevron.isHidden = true
        fit()
    }
}

/// The room the path has; says so when it changes.
final class CrumbsClip: NSView {
    var onWidth: (CGFloat) -> Void = { _ in }
    override func setFrameSize(_ size: NSSize) {
        let changed = abs(size.width - frame.width) > 0.5
        super.setFrameSize(size)
        if changed { onWidth(size.width) }
    }
}

private final class CrumbButton: NSButton {
    private let go: (String) -> Void
    let path: String

    init(title: String, path: String, last: Bool, go: @escaping (String) -> Void) {
        self.go = go
        self.path = path
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        font = .systemFont(ofSize: 13, weight: last ? .medium : .regular)
        contentTintColor = last ? .labelColor : .secondaryLabelColor
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: last ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .font: NSFont.systemFont(ofSize: 13, weight: last ? .medium : .regular),
        ])
        toolTip = path
        target = self
        action = #selector(click)
        lineBreakMode = .byTruncatingMiddle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func click() { go(path) }
}

/// captools PanelSearch (UI-SPEC §7): a search button that expands into a
/// filter field with a match count; stays open while a filter is active.
final class PanelSearch: NSView, NSSearchFieldDelegate {
    var onChange: ((String) -> Void)?
    private let button: NSButton
    /// The button on its piece of glass; hidden while the field is open.
    private let buttonBox: NSView
    private let field = NSSearchField()
    private let count = UI.label("", size: 10)
    private let tone: Tone
    private var widthConstraint: NSLayoutConstraint!
    private let expandedWidth: CGFloat

    init(tone: Tone, width: CGFloat) {
        self.tone = tone
        expandedWidth = width
        button = HoverButton(symbol: "line.3.horizontal.decrease", tooltip: "Filter: show only the items here whose names match", target: nil, action: nil,
                             size: 30, pointSize: 14)
        (button as? HoverButton)?.glassRadius = 14
        buttonBox = GlassPane.group([button])
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(expand)
        field.placeholderString = "Filter names here"
        field.font = .systemFont(ofSize: 11)
        field.controlSize = .small
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(changed)
        field.translatesAutoresizingMaskIntoConstraints = false
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let row = UI.hstack([buttonBox, field, count], spacing: 4)
        addSubview(row)
        // Gives way in a narrow pane: a firmer width would stretch the window.
        widthConstraint = field.widthAnchor.constraint(equalToConstant: width).withPriority(.init(490))
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthConstraint,
        ])
        collapse()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var query: String { field.stringValue }

    @objc func expand() {
        buttonBox.isHidden = true
        field.isHidden = false
        window?.makeFirstResponder(field)
    }

    private func collapse() {
        field.isHidden = true
        count.isHidden = true
        buttonBox.isHidden = false
    }

    /// Mirrors a tab's current filter (after switching tabs or navigating).
    func show(_ query: String) {
        guard field.stringValue != query else { return }
        field.stringValue = query
        if query.isEmpty { collapse() } else { buttonBox.isHidden = true; field.isHidden = false }
    }

    func clear() {
        field.stringValue = ""
        collapse()
        onChange?("")
    }

    func setMatchCount(_ n: Int?) {
        if let n, !field.stringValue.isEmpty {
            count.stringValue = n.formatted()
            count.textColor = tone.color
            count.isHidden = false
        } else {
            count.isHidden = true
        }
    }

    @objc private func changed() {
        onChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            clear()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // A live filter must never hide behind a collapsed button.
        if field.stringValue.isEmpty { collapse() }
    }
}
