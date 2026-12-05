import AppKit

/// One row of the Archive page: a suggestion (with a tick box) or an
/// archived item.
final class ArchiveCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("archive")
    let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let name = UI.label("", size: 13, color: .labelColor)
    private let place = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let size = UI.label("", size: 12, color: .labelColor)
    private let when = UI.label("", size: 10.5, color: .tertiaryLabelColor)
    var onToggle: (Bool) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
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

    @objc private func toggled() { onToggle(check.state == .on) }

    func configure(name: String, isFolder: Bool, place: String, size: Int64, when: String, checked: Bool?, dimmed: Bool) {
        let entry = EntryRow(name: name, kind: isFolder ? .folder : .file, size: UInt64(max(0, size)), modifiedMs: 0, createdMs: 0, addedMs: 0,
                             hidden: false, sizeKnown: true)
        icon.image = Icons.icon(for: entry)
        self.name.stringValue = name
        self.place.stringValue = place
        self.size.stringValue = Storage.text(size)
        self.when.stringValue = when
        check.isHidden = checked == nil
        check.state = checked == true ? .on : .off
        alphaValue = dimmed ? 0.55 : 1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds
        var x: CGFloat = 14
        if !check.isHidden {
            check.frame = NSRect(x: x, y: (b.height - 18) / 2, width: 18, height: 18)
            x += 26
        }
        icon.frame = NSRect(x: x, y: (b.height - 24) / 2, width: 24, height: 24)
        x += 34
        let right = b.width - 16
        size.frame = NSRect(x: right - 100, y: b.height / 2 - 1, width: 100, height: 15)
        when.frame = NSRect(x: right - 170, y: b.height / 2 - 15, width: 170, height: 13)
        let width = max(0, right - 180 - x)
        name.frame = NSRect(x: x, y: b.height / 2 - 1, width: width, height: 17)
        place.frame = NSRect(x: x, y: b.height / 2 - 15, width: width, height: 13)
    }
}

/// The Archive page: big things not used for months that could live on
/// another drive, and what has been moved there already (with the way
/// back). The user ticks what goes; nothing is chosen for them.
final class ArchivePage: NSView, NSTableViewDataSource, NSTableViewDelegate {
    enum Tab: Int { case suggestions, archived }

    private unowned let fm: FileManagerWindowController
    private let card = NSVisualEffectView()
    private let titleLabel = UI.label("Archive", size: 15, weight: .semibold, color: .labelColor)
    private let subtitle = UI.label("", size: 11, color: .secondaryLabelColor)
    private let tabs = NSSegmentedControl(labels: ["Suggestions", "Archived"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = SpaceTable()
    private let scroll = NSScrollView()
    private let message = SearchMessage()
    private let status = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let drivePicker = NSPopUpButton()
    private let action = NSButton(title: "Archive", target: nil, action: nil)
    private let secondary = NSButton(title: "Show on Drive", target: nil, action: nil)
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "app.filofinder.archive", qos: .userInitiated)
    private var generation = 0

    private var tab: Tab { Tab(rawValue: tabs.selectedSegment) ?? .suggestions }
    private var suggestions: [Archive.Suggestion] = []
    private var ticked = Set<String>()
    private var archived: [ArchiveEntry] = []
    private var drives: [Drive] = []
    private var loading = false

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
            guard let self, !self.isHidden, note.userInfo == nil, self.tab == .suggestions, self.suggestions.isEmpty else { return }
            self.reload(keepSuggestions: false)
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func build() {
        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.shadow = NSShadow()
        shadow.layer?.shadowOpacity = 0.35
        shadow.layer?.shadowRadius = 24
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -8)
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
        let close = UI.iconButton("xmark", "Close", target: self, action: #selector(closeClicked), size: 26)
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
        secondary.action = #selector(showOnDrive)
        status.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = UI.hstack([status, gap, drivePicker, secondary, action], spacing: 8)

        let line = NSBox()
        line.boxType = .separator
        let line2 = NSBox()
        line2.boxType = .separator
        for v in [header, line, scroll, message, line2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            shadow.topAnchor.constraint(equalTo: topAnchor, constant: 60),
            shadow.centerXAnchor.constraint(equalTo: centerXAnchor),
            shadow.widthAnchor.constraint(equalToConstant: 780).withPriority(.defaultHigh),
            shadow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -60),
            shadow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -36),
            card.leadingAnchor.constraint(equalTo: shadow.leadingAnchor), card.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            card.topAnchor.constraint(equalTo: shadow.topAnchor), card.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            header.heightAnchor.constraint(equalToConstant: 34),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: card.leadingAnchor), line.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line2.topAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
            line2.leadingAnchor.constraint(equalTo: card.leadingAnchor), line2.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -9),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
    }

    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(card.superview?.convert(event.locationInWindow, from: nil) ?? .zero) { close() }
    }

    // MARK: Opening and closing

    func open(_ tab: Tab = .suggestions) {
        tabs.selectedSegment = tab.rawValue
        isHidden = false
        window?.makeFirstResponder(table)
        if tab == .suggestions { IndexService.shared.ensureBootIndex() }
        reload(keepSuggestions: false)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        generation += 1
        window?.makeFirstResponder(fm.focusTarget)
    }

    @objc private func closeClicked() { close() }

    @objc private func tabChanged() {
        if tab == .suggestions { IndexService.shared.ensureBootIndex() }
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
        switch tab {
        case .archived:
            subtitle.stringValue = "What you moved to other drives. Bring Back returns it to where it was."
            let archive = Archive.shared
            archived = archive.current + archive.history
            table.reloadData()
            show(archived.isEmpty ? .note("Nothing archived yet", "Things you archive are listed here, with the drive they are on.") : nil)
        case .suggestions:
            subtitle.stringValue = "Big things not used for six months. Nothing moves until you choose."
            let service = IndexService.shared
            switch service.bootState {
            case .needsAccess: suggestions = []; table.reloadData(); show(.needsAccess)
            case .building(let items): suggestions = []; table.reloadData(); show(.building(items))
            case .missing, .failed: suggestions = []; table.reloadData(); show(.building(0))
            default:
                if keepSuggestions, !suggestions.isEmpty || loading {
                    // What was archived meanwhile is no longer a suggestion.
                    suggestions.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
                    ticked.formIntersection(suggestions.map(\.path))
                    table.reloadData()
                    show(suggestions.isEmpty && !loading ? .note("Nothing to suggest", "Nothing big here has been unused for six months.") : nil)
                } else {
                    loadSuggestions()
                }
            }
        }
        updateFooter()
    }

    private func loadSuggestions() {
        generation += 1
        let gen = generation
        loading = true
        show(.note("Looking for big things you have not used…", nil))
        let home = Archive.home
        queue.async { [weak self] in
            let found = Archive.suggestions(home: home)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.loading = false
                self.suggestions = found
                self.ticked = []
                self.table.reloadData()
                self.show(found.isEmpty ? .note("Nothing to suggest", "Nothing big here has been unused for six months.") : nil)
                self.updateFooter()
            }
        }
    }

    private func show(_ state: SearchMessage.State?) {
        message.state = state
        scroll.isHidden = state != nil
    }

    @objc private func updateFooter() {
        switch tab {
        case .suggestions:
            let picked = suggestions.filter { ticked.contains($0.path) }
            let bytes = picked.reduce(Int64(0)) { $0 + $1.bytes }
            let total = suggestions.reduce(Int64(0)) { $0 + $1.bytes }
            status.stringValue = suggestions.isEmpty ? "" : picked.isEmpty
                ? "\(suggestions.count.formatted()) suggestions · \(Storage.text(total))"
                : "\(picked.count.formatted()) chosen · \(Storage.text(bytes))"
            drivePicker.isHidden = drives.isEmpty
            secondary.isHidden = true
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

    private func toggleSelected() {
        guard tab == .suggestions, suggestions.indices.contains(table.selectedRow) else { return }
        setTicked(suggestions[table.selectedRow].path, !ticked.contains(suggestions[table.selectedRow].path))
        table.reloadData(forRowIndexes: [table.selectedRow], columnIndexes: [0])
    }

    private func setTicked(_ path: String, _ on: Bool) {
        if on { ticked.insert(path) } else { ticked.remove(path) }
        updateFooter()
    }

    @objc private func rowDoubleClicked() {
        if tab == .suggestions { showInFolder() } else { showOnDrive() }
    }

    @objc private func primaryAction() {
        switch tab {
        case .suggestions: archiveTicked()
        case .archived: bringBackSelected()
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
        guard tab == .suggestions, suggestions.indices.contains(table.selectedRow) else { return }
        let path = suggestions[table.selectedRow].path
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
        case .suggestions:
            guard suggestions.indices.contains(row) else { return nil }
            add("Show in Folder", #selector(showInFolder))
        case .archived:
            guard archived.indices.contains(row) else { return nil }
            if archived[row].restored == nil {
                add("Bring Back", #selector(primaryAction))
                add("Show on Drive", #selector(showOnDrive))
                menu.addItem(.separator())
            }
            add("Remove from This List", #selector(forgetSelected))
        }
        return menu
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { tab == .suggestions ? suggestions.count : archived.count }

    private static let monthYear: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return f
    }()

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ArchiveCell.id, owner: self) as? ArchiveCell ?? ArchiveCell()
        switch tab {
        case .suggestions:
            let s = suggestions[index]
            let detail = s.isFolder ? " · \(s.files.formatted()) items" : ""
            cell.configure(name: s.name, isFolder: s.isFolder, place: SearchCell.tidy((s.path as NSString).deletingLastPathComponent) + detail,
                           size: s.bytes, when: "last used " + Self.monthYear.string(from: s.lastUsed), checked: ticked.contains(s.path), dimmed: false)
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
    }
    func debugSelect(_ name: String) {
        let names = tab == .suggestions ? suggestions.map(\.name) : archived.map(\.name)
        if let i = names.firstIndex(of: name) { table.selectRowIndexes([i], byExtendingSelection: false) }
        updateFooter()
    }
    func debugShow(_ tab: Tab) { tabs.selectedSegment = tab.rawValue; tabChanged() }
    #endif
}
