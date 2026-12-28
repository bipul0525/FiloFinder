import AppKit

/// One row of the Archive page: a suggestion (with a tick box) or an
/// archived item.
final class ArchiveCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("archive")
    let check = Tick(checkboxWithTitle: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let name = UI.label("", size: 13, color: .labelColor)
    private let place = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let size = UI.label("", size: 12, color: .labelColor)
    private let when = UI.label("", size: 10.5, color: .tertiaryLabelColor)
    var onToggle: (Bool) -> Void = { _ in }
    /// Opens and closes the list of what an item is made of.
    private let chevron = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Show what is in it") ?? NSImage(), target: nil, action: nil)
    var onExpand: () -> Void = {}
    private var indent: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        chevron.isBordered = false
        chevron.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.target = self
        chevron.action = #selector(expandClicked)
        addSubview(chevron)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.alignment = .right
        when.alignment = .right
        place.lineBreakMode = .byTruncatingMiddle
        check.target = self
        check.action = #selector(toggled)
        for v in [check, icon, name, place, size, when] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Partly ticked: a click ticks all of it.
    @objc private func toggled() {
        if check.state == .mixed { check.state = .on }
        onToggle(check.state == .on)
    }
    @objc private func expandClicked() { onExpand() }

    /// `open`: whether the list under it is showing; nil when it has none. `part`: a line of such a list.
    func configure(name: String, isFolder: Bool, place: String, size: Int64, when: String, checked: Bool?, dimmed: Bool,
                   partly: Bool = false, open: Bool? = nil, part: Bool = false, room: Bool = false) {
        indent = part ? 48 : room ? 20 : 0
        chevron.isHidden = open == nil
        chevron.image = NSImage(systemSymbolName: open == true ? "chevron.down" : "chevron.right", accessibilityDescription: open == true ? "Hide what is in it" : "Show what is in it")
        self.name.font = .systemFont(ofSize: part ? 12 : 13)
        toolTip = part ? place : nil
        let entry = EntryRow(name: name, kind: isFolder ? .folder : .file, size: UInt64(max(0, size)), modifiedMs: 0, createdMs: 0, addedMs: 0,
                             hidden: false, sizeKnown: true)
        icon.image = Icons.icon(for: entry)
        self.name.stringValue = name
        self.place.stringValue = place
        self.size.stringValue = Storage.text(size)
        self.when.stringValue = when
        check.isHidden = checked == nil
        check.allowsMixedState = partly
        check.state = partly ? .mixed : checked == true ? .on : .off
        alphaValue = dimmed ? 0.55 : 1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds
        var x: CGFloat = 14 + indent
        chevron.frame = NSRect(x: 10, y: (b.height - 20) / 2, width: 20, height: 20)
        if !check.isHidden {
            check.frame = NSRect(x: x, y: (b.height - 18) / 2, width: 18, height: 18)
            x += 26
        }
        icon.frame = NSRect(x: x, y: (b.height - 24) / 2, width: 24, height: 24)
        x += 34
        let right = b.width - 16
        size.frame = NSRect(x: right - 100, y: b.height / 2 - 1, width: 100, height: 15)
        when.frame = NSRect(x: right - 200, y: b.height / 2 - 15, width: 200, height: 13)
        let width = max(0, right - 212 - x)
        if when.stringValue.isEmpty { size.frame.origin.y = (b.height - 15) / 2 }
        name.frame = NSRect(x: x, y: b.height / 2 - 1, width: width, height: 17)
        place.frame = NSRect(x: x, y: b.height / 2 - 15, width: width, height: 13)
    }
}

/// The line above each kind of thing in Clean Up: what the kind means, and a way to tick all of it.
final class ArchiveHeading: NSTableCellView {
    private let title = UI.label("", size: 12, weight: .semibold, color: .labelColor)
    private let about = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let all = NSButton(title: "", target: nil, action: nil)
    private var run: () -> Void = {}

    init(title: String, about: String, all word: String?, run: @escaping () -> Void) {
        super.init(frame: .zero)
        self.title.stringValue = title
        self.about.stringValue = about
        self.run = run
        all.title = word ?? ""
        all.isHidden = word == nil
        all.isBordered = false
        all.font = .systemFont(ofSize: 11.5, weight: .medium)
        all.contentTintColor = .labelColor
        all.target = self
        all.action = #selector(clicked)
        self.title.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.about.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        self.about.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([self.title, self.about, all], spacing: 8)
        row.alignment = .firstBaseline
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    @objc private func clicked() { run() }
}

/// The Archive page: big things not used for months that could live on
/// another drive, and what has been moved there already (with the way
/// back). The user ticks what goes; nothing is chosen for them.
/// One way of getting space back, on the first page of Free Up Space:
/// what it is, what it costs you, how much, and where to go.
final class FreeCard: NSView {
    private let run: (() -> Void)?
    let title: String
    let bytes: Int64
    private var hot = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    /// `amount`: said in place of the size when it is not known yet.
    /// `button`: what clicking does, read out by VoiceOver; nil when there is nowhere to go.
    init(symbol: String, title: String, tag: String, detail: String, bytes: Int64, amount: String?,
         button: String?, run: @escaping () -> Void) {
        self.run = button == nil ? nil : run
        self.title = title
        self.bytes = bytes
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        let known = amount == nil && bytes > 0
        let quiet = bytes == 0 && amount == nil

        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 17, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        let name = UI.label(title, size: 13, weight: .medium, color: .labelColor)
        let kind = UI.label(tag, size: 11.5, color: .tertiaryLabelColor)
        let top = UI.hstack([name, kind], spacing: 8)
        top.alignment = .firstBaseline
        let about = UI.label(detail, size: 12, color: .secondaryLabelColor)
        about.lineBreakMode = .byWordWrapping
        about.maximumNumberOfLines = 2
        about.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        about.setContentHuggingPriority(.init(1), for: .horizontal)
        let text = NSStackView(views: [top, about])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setContentHuggingPriority(.init(1), for: .horizontal)

        let size = UI.label(amount ?? (bytes > 0 ? Storage.text(bytes) : "Nothing"), size: 13, color: known ? .labelColor : .secondaryLabelColor)
        if known { size.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium) }
        size.alignment = .right
        size.setContentHuggingPriority(.required, for: .horizontal)
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
        arrow.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        arrow.contentTintColor = .tertiaryLabelColor
        arrow.translatesAutoresizingMaskIntoConstraints = false
        arrow.alphaValue = button == nil ? 0 : 1

        let row = UI.hstack([icon, text, size, arrow], spacing: 12)
        row.alignment = .centerY
        // The words take what is left, so every row's size sits in one column.
        row.distribution = .fill
        row.setCustomSpacing(8, after: size)
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 24), arrow.widthAnchor.constraint(equalToConstant: 9),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 11), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
        ])
        for v in [icon, text, size] as [NSView] { v.alphaValue = quiet ? 0.5 : 1 }
        if let button {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("\(title), \(size.stringValue)")
            setAccessibilityHelp(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let shade: CGFloat = run == nil ? 0 : pressed ? 0.09 : hot ? 0.05 : 0
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(shade).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = run != nil }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = pressed
        pressed = false
        if was, inside { run?() }
    }
    override func accessibilityPerformPress() -> Bool { run?(); return run != nil }
}

/// The rows of the first page in one quiet box, a hairline between each.
final class FreeList: NSView {
    let cards: [FreeCard]

    init(_ cards: [FreeCard]) {
        self.cards = cards
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (i, card) in cards.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                line.translatesAutoresizingMaskIntoConstraints = false
                let holder = NSView()
                holder.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(line)
                stack.addArrangedSubview(holder)
                NSLayoutConstraint.activate([
                    holder.heightAnchor.constraint(equalToConstant: 1), holder.widthAnchor.constraint(equalTo: stack.widthAnchor),
                    line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 50), line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                ])
            }
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
    }
}

final class ArchivePage: NSView, NSTableViewDataSource, NSTableViewDelegate {
    override func viewDidHide() { super.viewDidHide(); fm.pageChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); fm.pageChanged() }

    enum Tab: Int { case overview, suggestions, cleanup, duplicates, archived }

    private unowned let fm: FileManagerWindowController
    private let card = NSVisualEffectView()
    private let titleLabel = UI.label("Free Up Space", size: 15, weight: .semibold, color: .labelColor)
    private let subtitle = UI.label("", size: 11, color: .secondaryLabelColor)
    private let tabs = Segments(labels: ["Overview", "Not Used", "Clean Up", "Duplicates", "Archived"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = SpaceTable()
    private let scroll = NSScrollView()
    private let message = SearchMessage()
    private let status = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let drivePicker = NSPopUpButton()
    private let action = KeyButton.action("Archive", main: true)
    private let secondary = KeyButton.action("Show on Drive")
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "app.filofinder.archive", qos: .userInitiated)
    private var generation = 0

    private let overview = NSScrollView()
    private let overviewStack = NSStackView()
    private var trashBytes: Int64 = 0
    private var neededBytes: Int64 = 0
    private var overviewLoaded = false

    private var tab: Tab { Tab(rawValue: tabs.selectedSegment) ?? .overview }
    /// Which list of things not used the second tab shows.
    private var kind: Archive.Suggestion.Kind = .file
    private var lists: [Archive.Suggestion.Kind: [Archive.Suggestion]] = [:]
    private var suggestions: [Archive.Suggestion] {
        get { lists[kind] ?? [] }
        set { lists[kind] = newValue }
    }
    private let kinds = Segments(labels: ["Files", "Downloads", "Apps", "Build Folders", "Device Backups"], trackingMode: .selectOne, target: nil, action: nil)
    private let period = NSPopUpButton()
    private var kindBar: NSView?
    private var kindBarHeight: NSLayoutConstraint?
    private var nothingNote: SearchMessage.State {
        let long = Archive.words(Archive.months)
        switch kind {
        case .file: return .note("Nothing to suggest", "Nothing big here has been unused for \(long).")
        case .download: return .note("No forgotten downloads", "Everything in Downloads was used in the last \(Self.span).")
        case .app: return .note("No unused apps", "Every app here was opened in the last \(Self.span).")
        case .project: return .note("No idle build folders", "Every code project here changed in the last \(Self.span), or has nothing built in it.")
        case .backup: return .note("No device backups", "There are no iPhone or iPad backups on this Mac.")
        }
    }
    /// "six months", "year": what follows "in the last".
    private static var span: String { let w = Archive.words(Archive.months); return w.hasPrefix("a ") ? String(w.dropFirst(2)) : w }

    /// The lines of Clean Up: a heading for each kind of thing, its items, and what an opened item is made of.
    private enum Line: Equatable { case heading(Cleanup.Tier), item(Int), part(Int, Int) }
    private var lines: [Line] = []
    private var opened = Set<String>()
    private func layLines() {
        lines = []
        var tier: Cleanup.Tier?
        for (i, item) in cleanup.enumerated() {
            if item.tier != tier { tier = item.tier; lines.append(.heading(item.tier)) }
            lines.append(.item(i))
            if opened.contains(item.id) { lines += item.parts.indices.map { .part(i, $0) } }
        }
    }
    private func toggleOpen(_ item: Cleanup.Item) {
        let row = table.selectedRow
        if opened.remove(item.id) == nil { opened.insert(item.id) }
        layLines()
        table.reloadData()
        if row >= 0, row < lines.count { table.selectRowIndexes([row], byExtendingSelection: false) }
    }
    /// The items as far as they are ticked.
    private var pickedItems: [Cleanup.Item] { cleanup.compactMap { $0.only(ticked) } }
    private var ticked = Set<String>()
    private var archived: [ArchiveEntry] = []
    private var drives: [Drive] = []
    private var loading = false
    private var cleanup: [Cleanup.Item] = [] { didSet { layLines() } }
    private var duplicates: [DuplicateGroup] = []
    private var scan: TransferControl?
    private var scanned: UInt64 = 0
    private var scanDone = false

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: Archive.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            self.reload(keepSuggestions: true)
        })
        observers.append(center.addObserver(forName: DriveRegistry.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            self.reload(keepSuggestions: true)
        })
        observers.append(center.addObserver(forName: IndexService.changed, object: nil, queue: .main) { [weak self] note in
            // The Mac's index became ready (or needs access): the suggestions can be worked out.
            guard let self, !self.isHidden, note.userInfo == nil, self.tab != .archived, !self.scroll.isHidden == false else { return }
            self.reload(keepSuggestions: false)
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func build() {
        AppTheme.surface(card, material: .windowBackground)
        card.state = .active
        card.wantsLayer = true
        card.layer?.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadow)
        shadow.addSubview(card)

        let titles = NSStackView(views: [titleLabel, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 0
        titles.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        tabs.selectedSegment = 0
        tabs.controlSize = .small
        tabs.target = self
        tabs.action = #selector(tabChanged)
        let close = UI.closeButton(target: self, action: #selector(closeClicked))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([titles, spacer, tabs, close], spacing: 10)

        let column = NSTableColumn(identifier: .init("archive"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 42
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)
        table.onOpen = { [weak self] in self?.toggleSelected() }
        table.onClose = { [weak self] in self?.close() }
        table.onUp = { [weak self] in self?.closeSelected() }
        table.onCopy = { [weak self] in self?.copyPath() }
        table.menuProvider = { [weak self] row in self?.menu(forRow: row) }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        drivePicker.controlSize = .small
        drivePicker.font = .systemFont(ofSize: 11.5)
        drivePicker.target = self
        drivePicker.action = #selector(updateFooter)
        action.bezelStyle = .rounded
        action.keyEquivalent = "\r"
        action.target = self
        action.action = #selector(primaryAction)
        secondary.bezelStyle = .rounded
        secondary.target = self
        secondary.action = #selector(secondaryAction)
        kinds.selectedSegment = 0
        kinds.controlSize = .small
        kinds.target = self
        kinds.action = #selector(kindChanged)
        period.controlSize = .small
        period.font = .systemFont(ofSize: 11.5)
        period.target = self
        period.action = #selector(periodChanged)
        period.toolTip = "How long without a sign of use counts as not used"
        for m in Archive.periods {
            period.addItem(withTitle: "for \(Archive.words(m))")
            period.lastItem?.tag = m
        }
        let kindGap = NSView()
        kindGap.setContentHuggingPriority(.init(1), for: .horizontal)
        let kindRow = UI.hstack([kinds, kindGap, UI.label("Not used", size: 11.5), period], spacing: 6)
        let kindHolder = NSView()
        kindHolder.addSubview(kindRow)
        kindBar = kindHolder
        status.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = UI.hstack([status, gap, drivePicker, secondary, action], spacing: 8)

        let line = NSBox()
        line.boxType = .separator
        let line2 = NSBox()
        line2.boxType = .separator
        overviewStack.orientation = .vertical
        overviewStack.alignment = .leading
        overviewStack.spacing = 10
        overviewStack.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 18, right: 22)
        overviewStack.translatesAutoresizingMaskIntoConstraints = false
        let flipped = Flipped()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(overviewStack)
        overview.documentView = flipped
        overview.drawsBackground = false
        overview.hasVerticalScroller = true
        overview.autohidesScrollers = true
        overview.isHidden = true
        self.footerLine = line2
        self.footerRow = footer

        for v in [header, line, kindHolder, scroll, overview, message, line2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // A full page over the file area, not a floating card.
            shadow.topAnchor.constraint(equalTo: topAnchor), shadow.bottomAnchor.constraint(equalTo: bottomAnchor),
            shadow.leadingAnchor.constraint(equalTo: leadingAnchor), shadow.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.leadingAnchor.constraint(equalTo: shadow.leadingAnchor), card.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            card.topAnchor.constraint(equalTo: shadow.topAnchor), card.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            header.heightAnchor.constraint(equalToConstant: 34),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: card.leadingAnchor), line.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            kindHolder.topAnchor.constraint(equalTo: line.bottomAnchor),
            kindHolder.leadingAnchor.constraint(equalTo: card.leadingAnchor), kindHolder.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            kindRow.leadingAnchor.constraint(equalTo: kindHolder.leadingAnchor, constant: 14), kindRow.trailingAnchor.constraint(equalTo: kindHolder.trailingAnchor, constant: -14),
            kindRow.bottomAnchor.constraint(equalTo: kindHolder.bottomAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: kindHolder.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line2.topAnchor),
            overview.topAnchor.constraint(equalTo: line.bottomAnchor), overview.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            overview.leadingAnchor.constraint(equalTo: card.leadingAnchor), overview.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            flipped.leadingAnchor.constraint(equalTo: overview.contentView.leadingAnchor),
            flipped.trailingAnchor.constraint(equalTo: overview.contentView.trailingAnchor),
            flipped.topAnchor.constraint(equalTo: overview.contentView.topAnchor),
            overviewStack.leadingAnchor.constraint(equalTo: flipped.leadingAnchor), overviewStack.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            overviewStack.topAnchor.constraint(equalTo: flipped.topAnchor), overviewStack.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
            line2.leadingAnchor.constraint(equalTo: card.leadingAnchor), line2.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -9),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        kindBarHeight = kindHolder.heightAnchor.constraint(equalToConstant: 0)
        kindBarHeight?.isActive = true
    }

    @objc private func kindChanged() { go(.suggestions, kind: Archive.Suggestion.Kind(rawValue: kinds.selectedSegment) ?? .file) }

    @objc private func periodChanged() {
        guard let months = period.selectedItem?.tag, months != Archive.months else { return }
        Archive.months = months
        lists = [:]
        overviewLoaded = false
        ticked = []
        reload(keepSuggestions: false)
    }

    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }
    private var footerLine: NSView?
    private var footerRow: NSView?

    // Clicks on the page stay on the page (the files are underneath).
    override func mouseDown(with event: NSEvent) {}

    // MARK: Opening and closing

    func open(_ tab: Tab = .overview) {
        tabs.selectedSegment = tab.rawValue
        isHidden = false
        window?.makeFirstResponder(table)
        if tab != .archived { IndexService.shared.ensureBootIndex() }
        reload(keepSuggestions: false)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        scan?.cancel()
        generation += 1
        window?.makeFirstResponder(fm.focusTarget)
    }

    @objc private func closeClicked() { close() }

    @objc private func tabChanged() {
        // Clicking the tab itself always means old files.
        if !goingToKind { kind = .file }
        if tab != .archived { IndexService.shared.ensureBootIndex() }
        if tab != .duplicates && tab != .overview { scan?.cancel() }
        ticked = []
        table.deselectAll(nil)
        reload(keepSuggestions: true)
    }

    // MARK: Content

    private func reload(keepSuggestions: Bool) {
        drives = Archive.destinations()
        let chosen = drivePicker.selectedItem?.representedObject as? String
        drivePicker.removeAllItems()
        for drive in drives {
            drivePicker.addItem(withTitle: "to “\(drive.name)” · \(Storage.text(drive.available)) free")
            drivePicker.lastItem?.representedObject = drive.id
            if drive.id == chosen { drivePicker.select(drivePicker.lastItem) }
        }
        let onOverview = tab == .overview
        overview.isHidden = !onOverview
        footerLine?.isHidden = onOverview
        footerRow?.isHidden = onOverview
        kindBar?.isHidden = tab != .suggestions
        kindBarHeight?.constant = tab == .suggestions ? 34 : 0
        kinds.selectedSegment = kind.rawValue
        period.selectItem(withTag: Archive.months)
        period.isEnabled = kind != .backup
        switch tab {
        case .overview:
            subtitle.stringValue = "What can go, and what it costs you. Nothing is removed until you choose."
            scroll.isHidden = true
            switch IndexService.shared.bootState {
            case .needsAccess: overview.isHidden = true; show(.needsAccess)
            case .building(let items): overview.isHidden = true; show(.building(items))
            case .missing, .failed: overview.isHidden = true; show(.building(0))
            default:
                message.state = nil
                if overviewLoaded { rebuildOverview() }
                loadOverview()
            }
        case .archived:
            subtitle.stringValue = "What you moved to other drives. Bring Back returns it to where it was."
            let archive = Archive.shared
            archived = archive.current + archive.history
            table.reloadData()
            show(archived.isEmpty ? .note("Nothing archived yet", "Things you archive are listed here, with the drive they are on.") : nil)
        case .cleanup, .duplicates:
            let service = IndexService.shared
            subtitle.stringValue = tab == .cleanup ? "Tick what should go. It moves to the Trash, so you can still put it back."
                : "The same file kept more than once. Sharing storage keeps every copy and frees the space."
            switch service.bootState {
            case .needsAccess: table.reloadData(); show(.needsAccess)
            case .building(let items): table.reloadData(); show(.building(items))
            case .missing, .failed: table.reloadData(); show(.building(0))
            default:
                if tab == .cleanup { loadCleanup() } else if duplicates.isEmpty && !scanDone && scan == nil { loadDuplicates() } else { showDuplicates() }
            }
        case .suggestions:
            let long = Archive.words(Archive.months)
            switch kind {
            case .file: subtitle.stringValue = "Big things with no sign of use for \(long). Nothing moves until you choose."
            case .download: subtitle.stringValue = "Things you downloaded and have not used for \(long)."
            case .app: subtitle.stringValue = "Apps you have not opened for \(long). An app can be downloaded again; its settings stay."
            case .project: subtitle.stringValue = "node_modules, target and the like in projects that have not changed for \(long). Building makes them again."
            case .backup: subtitle.stringValue = "Backups of iPhones and iPads kept on this Mac. Keep the newest of a device you still use."
            }
            let service = IndexService.shared
            switch service.bootState {
            case .needsAccess: suggestions = []; table.reloadData(); show(.needsAccess)
            case .building(let items): suggestions = []; table.reloadData(); show(.building(items))
            case .missing, .failed: suggestions = []; table.reloadData(); show(.building(0))
            default:
                if keepSuggestions, lists[kind] != nil || (loading && loadingKind == kind) {
                    // What was archived meanwhile is no longer a suggestion.
                    suggestions.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
                    ticked.formIntersection(suggestions.map(\.path))
                    table.reloadData()
                    show(suggestions.isEmpty && !loading ? nothingNote : nil)
                } else {
                    loadSuggestions()
                }
            }
        }
        updateFooter()
    }

    private var loadingKind: Archive.Suggestion.Kind?
    private func loadSuggestions() {
        generation += 1
        let gen = generation
        loading = true
        loadingKind = kind
        show(.note(kind == .file ? "Looking for big things you have not used…" : "Looking…", nil))
        let home = Archive.home
        let kind = self.kind
        queue.async { [weak self] in
            let found = Unused.list(kind, home: home)
            DispatchQueue.main.async {
                guard let self, gen == self.generation, kind == self.kind else { return }
                self.loading = false
                self.suggestions = found
                self.ticked = []
                self.table.reloadData()
                self.show(found.isEmpty ? self.nothingNote : nil)
                self.updateFooter()
            }
        }
    }

    /// Adds up each way of getting space back, for the first page.
    private func loadOverview() {
        generation += 1
        let gen = generation
        if !overviewLoaded { show(.note("Adding up what can go…", nil)); overview.isHidden = true }
        let home = Archive.home
        let real = home == FileManager.default.homeDirectoryForCurrentUser.path
        queue.async { [weak self] in
            let clear = Cleanup.items(home: home, minBytes: real ? 1_000_000 : 1)
            // Each list asks the disk about its own things: side by side takes as long as the slowest.
            let kinds = Archive.Suggestion.Kind.allCases
            var lists: [Archive.Suggestion.Kind: [Archive.Suggestion]] = [:]
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: kinds.count) { i in
                let found = Unused.list(kinds[i], home: home)
                lock.withLock { lists[kinds[i]] = found }
            }
            let store = IndexService.shared.store
            let trash = Int64(store.folderSize(path: home + "/.Trash")?.disk ?? 0)
            let needed = real ? ["/System", "/Library", "/private", "/usr", "/bin", "/sbin", "/Applications"]
                .reduce(Int64(0)) { $0 + Int64(store.folderSize(path: $1)?.disk ?? 0) } : 0
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.tab == .overview else { return }
                self.cleanup = clear
                self.lists = lists
                self.trashBytes = trash
                self.neededBytes = needed
                self.overviewLoaded = true
                self.message.state = nil
                self.overview.isHidden = false
                self.rebuildOverview()
            }
        }
    }

    private var goingToKind = false
    private func go(_ to: Tab, kind: Archive.Suggestion.Kind = .file, showing tier: Cleanup.Tier? = nil) {
        self.kind = kind
        tabs.selectedSegment = to.rawValue
        goingToKind = true
        tabChanged()
        goingToKind = false
        if let tier, let row = lines.firstIndex(of: .heading(tier)) {
            layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(table.rect(ofRow: row).minY, max(0, table.bounds.height - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func rebuildOverview() {
        overviewStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let clear = cleanup.filter { $0.tier == .safe }.reduce(Int64(0)) { $0 + $1.bytes }
        let look = cleanup.filter { $0.tier == .look }
        let lookBytes = look.reduce(Int64(0)) { $0 + $1.bytes }
        func bytes(_ kind: Archive.Suggestion.Kind) -> Int64 { (lists[kind] ?? []).reduce(0) { $0 + $1.bytes } }
        func many(_ kind: Archive.Suggestion.Kind, _ one: String, _ more: String) -> String {
            let n = lists[kind]?.count ?? 0
            return "\(n.formatted()) \(n == 1 ? one : more)"
        }
        let long = Archive.words(Archive.months)
        let dups = Int64(duplicates.reduce(UInt64(0)) { $0 + $1.reclaim })
        let total = clear + lookBytes + dups + trashBytes + Archive.Suggestion.Kind.allCases.reduce(0) { $0 + bytes($1) }
        func full(_ v: NSView) {
            overviewStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: overviewStack.widthAnchor, constant: -44).isActive = true
        }

        // The one number, then how it is made up.
        let amount = UI.label(Storage.text(total), size: 30, weight: .semibold, color: .labelColor)
        amount.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        let caption = UI.label(total > 0 ? "could be freed on this Mac" + (clear > 0 && clear < total ? ", \(Storage.text(clear)) of it safe to clear right away" : "") : "Nothing worth clearing was found", size: 13, color: .secondaryLabelColor)
        let head = UI.hstack(total > 0 ? [amount, caption] : [caption], spacing: 8)
        head.alignment = .firstBaseline
        overviewStack.addArrangedSubview(head)
        overviewStack.setCustomSpacing(14, after: head)

        var cards: [FreeCard] = [
            FreeCard(symbol: "checkmark.shield", title: "Safe to clear", tag: "No risk",
                     detail: "Caches, logs and build leftovers. Apps make them again when they need them; nothing of yours is lost.",
                     bytes: clear, amount: nil, button: clear > 0 ? "Review" : nil) { [weak self] in self?.go(.cleanup) },
            FreeCard(symbol: "eye", title: "Worth a look", tag: "Look first",
                     detail: look.isEmpty ? "Old installers, and what removed apps left behind." : look.map(\.title).joined(separator: ", ") + ".",
                     bytes: lookBytes, amount: nil, button: lookBytes > 0 ? "Review" : nil) { [weak self] in self?.go(.cleanup, showing: .look) },
            FreeCard(symbol: "trash", title: "Already in the Trash", tag: "You threw these away",
                     detail: "Things you deleted still take space until the Trash is emptied.",
                     bytes: trashBytes, amount: nil, button: trashBytes > 0 ? "Open Trash" : nil) { [weak self] in
                self?.fm.openTrash(nil)
            },
            FreeCard(symbol: "doc.on.doc", title: "Duplicates", tag: "Every copy stays",
                     detail: "The same file kept more than once. Sharing storage keeps each copy where it is and stores the bytes once.",
                     bytes: dups, amount: scanDone ? nil : "Not checked yet",
                     button: scanDone ? (dups > 0 ? "Review" : nil) : "Check") { [weak self] in self?.go(.duplicates) },
            FreeCard(symbol: "clock.arrow.circlepath", title: "Big and not used for \(long)", tag: "Yours, you decide",
                     detail: bytes(.file) == 0 ? "Your own files and folders of 50 MB or more." : "\(many(.file, "file or folder", "files and folders")) of your own. Move them to another drive, and FiloFinder remembers where each one went, or to the Trash.",
                     bytes: bytes(.file), amount: nil, button: "Review") { [weak self] in self?.go(.suggestions) },
        ]
        // These appear only when there is something to show.
        func add(_ kind: Archive.Suggestion.Kind, _ symbol: String, _ title: String, _ tag: String, _ detail: String) {
            guard bytes(kind) > 0 else { return }
            cards.append(FreeCard(symbol: symbol, title: title, tag: tag, detail: detail, bytes: bytes(kind), amount: nil, button: "Review") { [weak self] in self?.go(.suggestions, kind: kind) })
        }
        add(.download, "arrow.down.circle", "Downloads not used for \(long)", "Yours, you decide",
            "\(many(.download, "thing", "things")) you downloaded and did not go back to.")
        add(.app, "app.dashed", "Apps not opened for \(long)", "Yours, you decide",
            "\(many(.app, "app", "apps")). An app can be downloaded again; check that anything it made is saved elsewhere.")
        add(.project, "hammer", "Build folders of idle projects", "Made again by building",
            "\(many(.project, "folder", "folders")) like node_modules and target, in projects that have not changed for \(long). Your code is not touched.")
        add(.backup, "iphone", "iPhone and iPad backups", "Check before removing",
            "\(many(.backup, "backup", "backups")) kept on this Mac. An old backup of a device you no longer have, or one that also backs up to iCloud, can go.")
        let list = FreeList(cards)
        full(list)

        if neededBytes > 0 {
            let note = UI.label("Left alone: macOS and your apps (\(Storage.text(neededBytes))) are needed, and your documents, photos and projects in use are never suggested.",
                                size: 11.5, color: .tertiaryLabelColor)
            note.lineBreakMode = .byWordWrapping
            note.maximumNumberOfLines = 2
            overviewStack.setCustomSpacing(12, after: list)
            full(note)
        }
    }

    private func loadCleanup() {
        generation += 1
        let gen = generation
        if cleanup.isEmpty { show(.note("Looking…", nil)) }
        let home = Archive.home
        queue.async { [weak self] in
            let found = Cleanup.items(home: home, minBytes: home == FileManager.default.homeDirectoryForCurrentUser.path ? 1_000_000 : 1)
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.tab == .cleanup else { return }
                self.cleanup = found
                self.ticked.formIntersection(found.flatMap(\.parts).map(\.id))
                self.table.reloadData()
                self.show(found.isEmpty ? .note("Nothing to clear", "Caches and leftovers here are already small.") : nil)
                self.updateFooter()
            }
        }
    }

    private func loadDuplicates() {
        generation += 1
        let gen = generation
        let control = TransferControl()
        scan = control
        scanned = 0
        scanDone = false
        show(.note("Comparing files…", "Files of the same size are read to see if they are the same."))
        let roots = Archive.roots(home: Archive.home)
        let store = IndexService.shared.store
        let minBytes: UInt64 = Archive.home == FileManager.default.homeDirectoryForCurrentUser.path ? 1_000_000 : 1_000
        final class Count: TransferProgress, @unchecked Sendable {
            let report: (UInt64) -> Void
            var total: UInt64 = 0
            var last = CACurrentMediaTime()
            init(_ report: @escaping (UInt64) -> Void) { self.report = report }
            func advanced(bytes: UInt64) {
                total += bytes
                let now = CACurrentMediaTime()
                if now - last > 0.3 { last = now; report(total) }
            }
        }
        let progress = Count { [weak self] total in
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.tab == .duplicates, self.scan != nil else { return }
                self.show(.note("Comparing files… \(Storage.text(Int64(total))) read", "Files of the same size are read to see if they are the same."))
            }
        }
        queue.async { [weak self] in
            let found = store.duplicates(roots: roots, minBytes: minBytes, control: control, progress: progress)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.scan = nil
                self.scanDone = !control.isCancelled()
                self.duplicates = found
                KnownDuplicates.set(found.map(\.paths))
                if self.tab == .duplicates { self.showDuplicates() }
                if self.tab == .overview, self.overviewLoaded { self.rebuildOverview() }
            }
        }
    }

    private func showDuplicates() {
        ticked.formIntersection(duplicates.map { $0.paths[0] })
        table.reloadData()
        if scan != nil {
            show(.note("Comparing files…", "Files of the same size are read to see if they are the same."))
        } else {
            show(duplicates.isEmpty ? .note("No duplicates", "No file of 1 MB or more is kept twice in your folders.") : nil)
        }
        updateFooter()
    }

    private func show(_ state: SearchMessage.State?) {
        message.state = state
        scroll.isHidden = state != nil
    }

    @objc private func updateFooter() {
        switch tab {
        case .overview:
            status.stringValue = ""
        case .cleanup:
            let picked = pickedItems
            let total = cleanup.reduce(Int64(0)) { $0 + $1.bytes }
            status.stringValue = cleanup.isEmpty ? "" : picked.isEmpty ? "\(Storage.text(total)) found"
                : "\(picked.reduce(0) { $0 + $1.parts.count }.formatted()) chosen · \(Storage.text(picked.reduce(0) { $0 + $1.bytes }))"
            drivePicker.isHidden = true
            secondary.isHidden = true
            action.title = "Move to Trash"
            action.isEnabled = !picked.isEmpty
        case .duplicates:
            let picked = duplicates.filter { ticked.contains($0.paths[0]) }
            let total = duplicates.reduce(UInt64(0)) { $0 + $1.reclaim }
            status.stringValue = duplicates.isEmpty ? "" : picked.isEmpty ? "\(duplicates.count.formatted()) sets · \(Storage.text(Int64(total))) to get back"
                : "\(picked.count.formatted()) chosen · \(Storage.text(Int64(picked.reduce(0) { $0 + $1.reclaim })))"
            drivePicker.isHidden = true
            secondary.isHidden = true
            action.title = "Share Storage"
            action.toolTip = "Every copy stays where it is; the bytes are kept once"
            action.isEnabled = !picked.isEmpty
        case .suggestions:
            let picked = suggestions.filter { ticked.contains($0.path) }
            let bytes = picked.reduce(Int64(0)) { $0 + $1.bytes }
            let total = suggestions.reduce(Int64(0)) { $0 + $1.bytes }
            status.stringValue = suggestions.isEmpty ? "" : picked.isEmpty
                ? "\(suggestions.count.formatted()) suggestions · \(Storage.text(total))"
                : "\(picked.count.formatted()) chosen · \(Storage.text(bytes))"
            if kind != .file && kind != .download {
                let what = (kind == .app ? "app" : kind == .project ? "build folder" : "backup") + (suggestions.count == 1 ? "" : "s")
                status.stringValue = suggestions.isEmpty ? "" : picked.isEmpty ? "\(suggestions.count.formatted()) \(what) · \(Storage.text(total))"
                    : "\(picked.count.formatted()) chosen · \(Storage.text(bytes))"
                drivePicker.isHidden = true
                secondary.isHidden = true
                action.title = "Move to Trash"
                action.isEnabled = !picked.isEmpty
                return
            }
            drivePicker.isHidden = drives.isEmpty
            secondary.isHidden = false
            secondary.title = "Move to Trash"
            secondary.isEnabled = !picked.isEmpty
            action.title = drives.isEmpty ? "Connect a Drive to Archive" : "Archive"
            let room = selectedDrive.map { $0.available > bytes } ?? false
            action.isEnabled = !picked.isEmpty && room
            if !picked.isEmpty, !drives.isEmpty, !room { status.stringValue += " · more than the drive has free" }
        case .archived:
            let entry = selectedEntry
            let current = archived.filter { $0.restored == nil }
            status.stringValue = current.isEmpty ? "" : "\(current.count.formatted()) archived · \(Storage.text(current.reduce(0) { $0 + $1.bytes }))"
            drivePicker.isHidden = true
            secondary.isHidden = false
            secondary.title = "Show on Drive"
            action.title = "Bring Back"
            let there = entry.flatMap { Archive.shared.location(of: $0) } != nil
            action.isEnabled = there && entry?.restored == nil
            secondary.isEnabled = there
        }
    }

    private var selectedDrive: Drive? {
        let id = drivePicker.selectedItem?.representedObject as? String
        return drives.first { $0.id == id } ?? drives.first
    }

    private var selectedEntry: ArchiveEntry? {
        tab == .archived && archived.indices.contains(table.selectedRow) ? archived[table.selectedRow] : nil
    }

    // MARK: Actions

    /// What a row is ticked by.
    private func key(_ row: Int) -> String? {
        switch tab {
        case .suggestions: return suggestions.indices.contains(row) ? suggestions[row].path : nil
        case .cleanup:
            guard lines.indices.contains(row) else { return nil }
            switch lines[row] {
            case .heading: return nil
            case .item(let i): return cleanup[i].id
            case .part(let i, let p): return cleanup[i].parts[p].id
            }
        case .duplicates: return duplicates.indices.contains(row) ? duplicates[row].paths[0] : nil
        case .archived, .overview: return nil
        }
    }

    private func toggleSelected() {
        if tab == .cleanup {
            guard lines.indices.contains(table.selectedRow) else { return }
            switch lines[table.selectedRow] {
            case .heading: return
            case .item(let i):
                // The right arrow opens; Return ticks.
                if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.keyCode == 124 { if !opened.contains(cleanup[i].id) { toggleOpen(cleanup[i]) }; return }
                tick(cleanup[i].parts, !cleanup[i].parts.allSatisfy { ticked.contains($0.id) })
            case .part(let i, let p): tick([cleanup[i].parts[p]], !ticked.contains(cleanup[i].parts[p].id))
            }
            return
        }
        guard let k = key(table.selectedRow) else { return }
        setTicked(k, !ticked.contains(k))
        table.reloadData(forRowIndexes: [table.selectedRow], columnIndexes: [0])
    }

    private func tick(_ parts: [Cleanup.Part], _ on: Bool) {
        if on { ticked.formUnion(parts.map(\.id)) } else { ticked.subtract(parts.map(\.id)) }
        table.reloadData(forRowIndexes: IndexSet(lines.indices), columnIndexes: [0])
        updateFooter()
    }

    /// ← closes the item the selected line belongs to.
    private func closeSelected() {
        guard tab == .cleanup, lines.indices.contains(table.selectedRow) else { return }
        switch lines[table.selectedRow] {
        case .item(let i), .part(let i, _):
            guard opened.contains(cleanup[i].id) else { return }
            toggleOpen(cleanup[i])
            if let row = lines.firstIndex(of: .item(i)) { table.selectRowIndexes([row], byExtendingSelection: false) }
        case .heading: break
        }
    }

    private func setTicked(_ path: String, _ on: Bool) {
        if on { ticked.insert(path) } else { ticked.remove(path) }
        updateFooter()
    }

    @objc private func rowDoubleClicked() {
        if tab == .cleanup, lines.indices.contains(table.clickedRow), case .item(let i) = lines[table.clickedRow] { toggleOpen(cleanup[i]); return }
        if tab == .archived { showOnDrive() } else { showInFolder() }
    }

    @objc private func secondaryAction() { if tab == .archived { showOnDrive() } else { trashTicked() } }

    @objc private func primaryAction() {
        switch tab {
        case .suggestions: if kind == .file || kind == .download { archiveTicked() } else { trashTicked() }
        case .cleanup: clearTicked()
        case .duplicates: shareTicked()
        case .archived: bringBackSelected()
        case .overview: break
        }
    }

    /// Moves the ticked caches and leftovers to the Trash.
    func clearTicked(done: ((Int64, [String]) -> Void)? = nil) {
        let picked = pickedItems
        guard !picked.isEmpty else { return }
        action.isEnabled = false
        status.stringValue = "Moving to the Trash…"
        let window = self.window
        let job = fm.work.begin("Moving what you ticked to the Trash", kind: .trash, files: picked.flatMap(\.paths))
        queue.async { [weak self] in
            let result = Cleanup.clear(picked, job)
            DispatchQueue.main.async {
                guard let self else { return }
                self.fm.work.end(job)
                self.ticked = []
                if result.bytes > 0 { UI.hud("Moved \(Storage.text(result.bytes)) to the Trash. Empty the Trash to free the space.", in: window) }
                StuckSheet.show(result.stuck, in: window)
                self.fm.operationFinished(select: [])
                self.overviewLoaded = false
                self.loadCleanup()
                done?(result.bytes, result.trashed)
            }
        }
    }

    /// Makes the ticked sets of copies share their storage.
    func shareTicked(done: ((UInt64) -> Void)? = nil) {
        let picked = duplicates.filter { ticked.contains($0.paths[0]) }
        guard !picked.isEmpty else { return }
        action.isEnabled = false
        status.stringValue = "Sharing storage…"
        let window = self.window
        queue.async { [weak self] in
            var freed: UInt64 = 0
            var errors: [String] = []
            for group in picked {
                do { freed += try shareStorage(paths: group.paths) } catch { errors.append("\((group.paths[0] as NSString).lastPathComponent): \(error)") }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let gone = Set(picked.map { $0.paths[0] })
                self.duplicates.removeAll { gone.contains($0.paths[0]) }
                self.ticked = []
                UI.hud("Got back \(Storage.text(Int64(freed))). Every copy is still where it was.", in: window)
                if !errors.isEmpty { self.fm.ops.showCloudErrors(errors) }
                self.showDuplicates()
                done?(freed)
            }
        }
    }

    /// Moves the ticked files, apps, build folders or backups to the Trash.
    func trashTicked(done: ((Int64, [String]) -> Void)? = nil) {
        let picked = suggestions.filter { ticked.contains($0.path) }
        guard !picked.isEmpty else { return }
        action.isEnabled = false
        secondary.isEnabled = false
        status.stringValue = "Moving to the Trash…"
        let window = self.window
        let job = fm.work.begin("Moving \(picked.count == 1 ? "“\((picked[0].path as NSString).lastPathComponent)”" : "\(picked.count) items") to the Trash", kind: .trash, files: picked.map(\.path))
        queue.async { [weak self] in
            let result = Unused.trash(picked)
            DispatchQueue.main.async {
                guard let self else { return }
                self.fm.work.end(job)
                self.ticked = []
                if result.bytes > 0 { UI.hud("Moved \(Storage.text(result.bytes)) to the Trash. Empty the Trash to free the space.", in: window) }
                StuckSheet.show(result.stuck, in: window)
                self.suggestions.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
                self.fm.operationFinished(select: [])
                self.table.reloadData()
                self.show(self.suggestions.isEmpty ? self.nothingNote : nil)
                self.updateFooter()
                done?(result.bytes, result.trashed)
            }
        }
    }

    func archiveTicked() {
        guard let drive = selectedDrive else { return }
        let paths = suggestions.filter { ticked.contains($0.path) }.map(\.path)
        guard !paths.isEmpty else { return }
        let window = self.window
        Archive.shared.archive(paths, to: drive, ops: fm.ops) { added in
            guard !added.isEmpty else { return }
            let bytes = added.reduce(Int64(0)) { $0 + $1.bytes }
            UI.hud("Archived \(Storage.text(bytes)) to “\(drive.name)”. The originals are in the Trash: empty it to free the space.", in: window)
        }
        // The list updates as each one lands (Archive.changed).
        ticked = []
        updateFooter()
    }

    func bringBackSelected() {
        guard let entry = selectedEntry else { return }
        Archive.shared.bringBack(entry, ops: fm.ops)
    }

    @objc private func showOnDrive() {
        guard let entry = selectedEntry, let path = Archive.shared.location(of: entry) else {
            if let entry = selectedEntry { UI.hud("Connect “\(entry.driveName)” to see this", in: window) }
            return
        }
        close()
        fm.reveal([path])
    }

    @objc private func showInFolder() {
        guard let path = rowPaths(table.selectedRow).first else { return }
        close()
        fm.reveal([path])
    }

    /// Where the things of a row are.
    private func rowPaths(_ row: Int) -> [String] {
        switch tab {
        case .suggestions: return suggestions.indices.contains(row) ? [suggestions[row].path] : []
        case .cleanup:
            guard lines.indices.contains(row) else { return [] }
            switch lines[row] {
            case .heading: return []
            case .item(let i): return cleanup[i].paths
            case .part(let i, let p): return cleanup[i].parts[p].paths
            }
        case .duplicates: return duplicates.indices.contains(row) ? duplicates[row].paths : []
        case .archived: return archived.indices.contains(row) ? [Archive.shared.location(of: archived[row]) ?? archived[row].original] : []
        case .overview: return []
        }
    }

    /// The path goes on the clipboard: search finds the thing again from it, and so does any other app.
    @objc private func copyPath() {
        let paths = rowPaths(table.selectedRow)
        guard !paths.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        UI.hud(paths.count == 1 ? "Path copied" : "\(paths.count) paths copied", in: window)
    }

    @objc private func showCopy(_ sender: NSMenuItem) {
        guard duplicates.indices.contains(table.selectedRow), duplicates[table.selectedRow].paths.indices.contains(sender.tag) else { return }
        let path = duplicates[table.selectedRow].paths[sender.tag]
        close()
        fm.reveal([path])
    }

    @objc private func forgetSelected() {
        if let entry = selectedEntry { Archive.shared.forget(entry) }
    }

    private func menu(forRow row: Int) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        switch tab {
        case .suggestions, .cleanup:
            guard key(row) != nil else { return nil }
            add("Show in Folder", #selector(showInFolder))
            add(rowPaths(row).count == 1 ? "Copy Path" : "Copy Paths", #selector(copyPath))
        case .duplicates:
            guard duplicates.indices.contains(row) else { return nil }
            table.selectRowIndexes([row], byExtendingSelection: false)
            for (i, path) in duplicates[row].paths.enumerated() {
                let item = menu.addItem(withTitle: "Show " + SearchCell.tidy(path), action: #selector(showCopy(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
            }
            menu.addItem(.separator())
            add("Copy Paths", #selector(copyPath))
        case .archived:
            guard archived.indices.contains(row) else { return nil }
            if archived[row].restored == nil {
                add("Bring Back", #selector(primaryAction))
                add("Show on Drive", #selector(showOnDrive))
                menu.addItem(.separator())
            }
            add("Remove from This List", #selector(forgetSelected))
        case .overview: return nil
        }
        return menu
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch tab {
        case .suggestions: return suggestions.count
        case .cleanup: return lines.count
        case .duplicates: return scan == nil ? duplicates.count : 0
        case .archived: return archived.count
        case .overview: return 0
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard tab == .cleanup, lines.indices.contains(row) else { return 42 }
        switch lines[row] {
        case .heading: return row == 0 ? 34 : 46
        case .item: return 42
        case .part: return 36
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tab == .cleanup, lines.indices.contains(row), case .heading = lines[row] { return false }
        return true
    }

    private func heading(_ tier: Cleanup.Tier) -> NSView {
        guard tier == .safe else {
            return ArchiveHeading(title: "Look first", about: "Probably of no more use, but only you can tell.", all: nil) {}
        }
        let parts = cleanup.filter { $0.tier == .safe }.flatMap(\.parts)
        let on = parts.allSatisfy { ticked.contains($0.id) }
        return ArchiveHeading(title: "Safe to clear", about: "Made again when needed. Nothing of yours is in here.", all: on ? "Choose None" : "Choose All") { [weak self] in
            self?.tick(parts, !on)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        if tab == .cleanup, case .heading(let tier) = lines[index] { return heading(tier) }
        let cell = tableView.makeView(withIdentifier: ArchiveCell.id, owner: self) as? ArchiveCell ?? ArchiveCell()
        switch tab {
        case .cleanup:
            switch lines[index] {
            case .heading: break
            case .item(let i):
                let item = cleanup[i], on = item.parts.filter { ticked.contains($0.id) }.count
                cell.configure(name: item.title, isFolder: true, place: item.detail, size: item.bytes, when: item.parts.count == 1 ? "" : "\(item.parts.count.formatted()) places",
                               checked: on == item.parts.count, dimmed: false, partly: on > 0 && on < item.parts.count, open: opened.contains(item.id), room: true)
                cell.onToggle = { [weak self] on in self?.tick(item.parts, on) }
                cell.onExpand = { [weak self] in self?.toggleOpen(item) }
            case .part(let i, let p):
                let part = cleanup[i].parts[p]
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: part.paths[0], isDirectory: &isDir)
                cell.configure(name: part.name, isFolder: isDir.boolValue, place: SearchCell.tidy(part.paths[0]) + (part.paths.count > 1 ? " and \(part.paths.count - 1) more" : ""),
                               size: part.bytes, when: part.note, checked: ticked.contains(part.id), dimmed: false, part: true)
                cell.onToggle = { [weak self] on in self?.tick([part], on) }
            }
        case .duplicates:
            let g = duplicates[index]
            let first = g.paths[0]
            let folders = Array(Set(g.paths.map { SearchCell.tidy(($0 as NSString).deletingLastPathComponent) })).sorted()
            cell.configure(name: (first as NSString).lastPathComponent, isFolder: false,
                           place: "\(g.paths.count) copies · in " + folders.prefix(3).joined(separator: ", ") + (folders.count > 3 ? "…" : ""),
                           size: Int64(g.reclaim), when: "to get back", checked: ticked.contains(first), dimmed: false)
            cell.onToggle = { [weak self] on in self?.setTicked(first, on) }
        case .suggestions:
            let s = suggestions[index]
            let detail = s.isFolder ? " · \(s.files.formatted()) items" : ""
            let folder = SearchCell.tidy((s.path as NSString).deletingLastPathComponent), date = Archive.monthYear(s.lastUsed)
            let name: String, place: String, when: String
            switch s.kind {
            case .file, .download: (name, place, when) = (s.name, folder + detail, "no sign of use since \(date)")
            case .app: (name, place, when) = ((s.name as NSString).deletingPathExtension, folder, s.note ?? "last opened \(date)")
            case .project: (name, place, when) = ("\(s.note ?? "") · \(s.name)", SearchCell.tidy(s.path), "project unchanged since \(date)")
            case .backup: (name, place, when) = (s.note ?? s.name, "Backup made through Finder", "backed up \(date)")
            }
            cell.configure(name: name, isFolder: s.isFolder, place: place, size: s.bytes, when: when, checked: ticked.contains(s.path), dimmed: false)
            cell.onToggle = { [weak self] on in self?.setTicked(s.path, on) }
        case .archived:
            let e = archived[index]
            let connected = DriveRegistry.shared.isConnected(e.driveID)
            let drive = connected ? "on “\(e.driveName)”" : "on “\(e.driveName)” · not connected"
            let from = SearchCell.tidy((e.original as NSString).deletingLastPathComponent)
            let when = e.restored.map { "brought back " + FileDates.short(seconds: UInt32($0.timeIntervalSince1970)) }
                ?? "archived " + FileDates.short(seconds: UInt32(e.archived.timeIntervalSince1970))
            cell.configure(name: e.name, isFolder: e.isFolder, place: e.restored == nil ? "\(drive) · from \(from)" : "back in \(from)",
                           size: e.bytes, when: when, checked: nil, dimmed: e.restored != nil)
        case .overview: break
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateFooter() }

    // MARK: Test hooks

    #if DEBUG
    var debugSuggestions: [Archive.Suggestion] { suggestions }
    var debugArchived: [ArchiveEntry] { archived }
    var debugStatus: String { status.stringValue }
    var debugMessage: String { message.debugText }
    var debugActionEnabled: Bool { action.isEnabled }
    var debugActionTitle: String { action.title }
    var debugLoading: Bool { loading }
    func debugTick(_ name: String) {
        if let s = suggestions.first(where: { $0.name == name }) { setTicked(s.path, true); table.reloadData() }
        if let c = cleanup.first(where: { $0.title == name }), tab == .cleanup { tick(c.parts, true) }
        if let p = cleanup.flatMap(\.parts).first(where: { $0.name == name }), tab == .cleanup { tick([p], true) }
        if let d = duplicates.first(where: { ($0.paths[0] as NSString).lastPathComponent == name }), tab == .duplicates { setTicked(d.paths[0], true); table.reloadData() }
    }
    var debugCleanup: [Cleanup.Item] { cleanup }
    var debugLines: Int { lines.count }
    func debugOpenItem(_ title: String) { if let c = cleanup.first(where: { $0.title == title }) { toggleOpen(c) } }
    func debugCopyPath(row: Int) { table.selectRowIndexes([row], byExtendingSelection: false); copyPath() }
    func debugMonths(_ months: Int) { period.selectItem(withTag: months); periodChanged() }
    var debugDuplicates: [DuplicateGroup] { duplicates }
    var debugScanning: Bool { scan != nil }
    func debugSelect(_ name: String) {
        let names = tab == .suggestions ? suggestions.map(\.name) : archived.map(\.name)
        if let i = names.firstIndex(of: name) { table.selectRowIndexes([i], byExtendingSelection: false) }
        updateFooter()
    }
    var debugOverview: [(title: String, bytes: Int64)] { overviewStack.arrangedSubviews.compactMap { $0 as? FreeList }.flatMap(\.cards).map { ($0.title, $0.bytes) } }
    func debugGo(_ kind: Archive.Suggestion.Kind) { go(.suggestions, kind: kind) }
    func debugShow(_ tab: Tab) { tabs.selectedSegment = tab.rawValue; tabChanged() }
    #endif
}
