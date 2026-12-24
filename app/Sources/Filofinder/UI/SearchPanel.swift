import AppKit
import Quartz

/// Saved searches shown in the sidebar.
enum SmartFolder: String, CaseIterable {
    case screenshots, large, recent

    var title: String {
        switch self {
        case .screenshots: "Screenshots"
        case .large: "Large & Old"
        case .recent: "Recent Downloads"
        }
    }

    var symbol: String {
        switch self {
        case .screenshots: "camera.viewfinder"
        case .large: "archivebox"
        case .recent: "clock.arrow.circlepath"
        }
    }

    /// What is typed into the search field, and how results are ordered.
    var query: (text: String, sort: SearchSort) {
        switch self {
        case .screenshots: ("screenshot kind:image", .date)
        case .large: ("size:>500mb older than 6 months", .size)
        case .recent: ("in downloads this month", .date)
        }
    }
}

/// Search across the whole Mac (⌘F), and "jump to folder" (⇧⌘J).
///
/// A card over the window: one field, a scope menu, the results. Results
/// come from the disk index, so every keystroke answers in a few
/// milliseconds, and files on drives that are not connected are listed too
/// (dimmed, with where they are).
final class SearchPanel: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, QLPreviewPanelDataSource {
    enum Mode {
        case search, folders
    }

    enum Scope: Equatable {
        case everywhere, thisMac, volume(String), folder(String)
    }

    private unowned let fm: FileManagerWindowController
    private(set) var mode: Mode = .search
    private var scope: Scope = .everywhere
    private let card = NSView()
    /// The usual material behind the card's contents; Night Glass has Liquid Glass there instead.
    private let plain = NSVisualEffectView()
    private var scopeBox: NSView!
    private var lines: [NSBox] = []
    private let field = NSTextField()
    private let scopeButton = NSPopUpButton()
    private let chips = NSStackView()
    private let table = SearchTable()
    private let scroll = NSScrollView()
    private let status = UI.label("", size: 11, color: .secondaryLabelColor)
    private let hints = UI.label("", size: 11, color: .tertiaryLabelColor)
    private let message = SearchMessage()
    private var rows: [SearchRow] = []
    private var generation = 0
    private let queue = DispatchQueue(label: "app.filofinder.search", qos: .userInitiated)
    private var folderAtOpen = ""
    /// Order for a saved search (plain searches are ordered by relevance).
    private var presetSort: SearchSort?
    private var observers: [NSObjectProtocol] = []

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
        observers.append(NotificationCenter.default.addObserver(forName: IndexService.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            // A drive came, went, or joined the index: the scope menu names them.
            let drives = IndexService.shared.otherVolumes().map { "\($0.id)\($0.online)" }.joined()
            if drives != self.scopeSignature { self.rebuildScopes() }
            self.search()
        })
        observers.append(NotificationCenter.default.addObserver(forName: Icons.loaded, object: nil, queue: .main) { [weak self] note in
            guard let self, !self.isHidden, let paths = note.object as? Set<String> else { return }
            let visible = self.table.rows(in: self.table.visibleRect)
            for row in visible.location..<NSMaxRange(visible) where row < self.rows.count && paths.contains(Self.path(of: self.rows[row])) {
                (self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SearchCell)?.setIcon(Icons.loadedIcon(Self.path(of: self.rows[row])))
            }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Layout

    private func build() {
        plain.material = .popover
        plain.blendingMode = .withinWindow
        plain.state = .active
        plain.autoresizingMask = [.width, .height]
        card.addSubview(plain)
        let pane = GlassPane.add(to: card)
        pane.radius = Self.glassCorner
        pane.wash = NSColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 0.55)
        card.wantsLayer = true
        card.layer?.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        // The shadow sits on a wrapper: the card clips to its rounded corners.
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.shadow = NSShadow()
        shadow.layer?.shadowOpacity = 0.35
        shadow.layer?.shadowRadius = 24
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -8)
        shadow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadow)
        shadow.addSubview(card)

        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        glass.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        glass.contentTintColor = .secondaryLabelColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.init(1), for: .horizontal)
        field.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        scopeButton.isBordered = false
        scopeButton.controlSize = .small
        scopeButton.font = .systemFont(ofSize: 11.5)
        scopeButton.target = self
        scopeButton.action = #selector(scopeChosen)
        scopeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let scopeBox = NSView()
        scopeBox.wantsLayer = true
        scopeBox.layer?.cornerRadius = 13
        scopeBox.translatesAutoresizingMaskIntoConstraints = false
        scopeButton.translatesAutoresizingMaskIntoConstraints = false
        scopeBox.addSubview(scopeButton)
        NSLayoutConstraint.activate([
            scopeButton.leadingAnchor.constraint(equalTo: scopeBox.leadingAnchor, constant: 5),
            scopeButton.trailingAnchor.constraint(equalTo: scopeBox.trailingAnchor, constant: -3),
            scopeButton.centerYAnchor.constraint(equalTo: scopeBox.centerYAnchor), scopeBox.heightAnchor.constraint(equalToConstant: 26),
        ])
        self.scopeBox = scopeBox
        let top = UI.hstack([glass, field, scopeBox], spacing: 10)

        chips.orientation = .horizontal
        chips.spacing = 6
        chips.alignment = .centerY

        let column = NSTableColumn(identifier: .init("result"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 44
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.owner = self
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let line = NSBox(), line2 = NSBox()
        for l in [line, line2] {
            l.boxType = .custom
            l.borderWidth = 0
            l.heightAnchor.constraint(equalToConstant: 1).isActive = true
        }
        lines = [line, line2]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = UI.hstack([status, spacer, hints], spacing: 8)

        for v in [top, chips, line, scroll, message, line2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            shadow.topAnchor.constraint(equalTo: topAnchor, constant: 70),
            shadow.centerXAnchor.constraint(equalTo: centerXAnchor),
            shadow.widthAnchor.constraint(equalToConstant: 720).withPriority(.defaultHigh),
            shadow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -80),
            shadow.heightAnchor.constraint(equalToConstant: 500).withPriority(.defaultHigh),
            shadow.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -40),
            card.leadingAnchor.constraint(equalTo: shadow.leadingAnchor), card.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            card.topAnchor.constraint(equalTo: shadow.topAnchor), card.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),

            top.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            top.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            top.heightAnchor.constraint(equalToConstant: 30),
            chips.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 42),
            chips.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            line.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: card.leadingAnchor), line.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line2.topAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
            line2.leadingAnchor.constraint(equalTo: card.leadingAnchor), line2.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -7),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
        ])
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        applyTheme()
        observers.append(NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.applyTheme() })
    }

    static let glassCorner: CGFloat = 24

    /// Night Glass: one piece of Liquid Glass, rounder, with the scope on a soft pill.
    private func applyTheme() {
        // Filo has its white plate with the black outline there.
        let glass = AppTheme.isStyled
        let soft: NSColor = AppTheme.isFilo ? Filo.ink : .white
        plain.isHidden = glass
        card.layer?.cornerRadius = glass ? Self.glassCorner : 12
        card.layer?.borderWidth = glass ? 0 : 1
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        scopeBox.layer?.backgroundColor = soft.withAlphaComponent(glass ? 0.1 : 0).cgColor
        lines.forEach { $0.fillColor = glass ? soft.withAlphaComponent(AppTheme.isFilo ? 0.16 : 0.1) : .separatorColor }
        hints.textColor = glass ? .secondaryLabelColor : .tertiaryLabelColor
        table.reloadData()
    }

    // A click outside the card closes the panel.
    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(card.superview?.convert(event.locationInWindow, from: nil) ?? .zero) { close() }
    }

    // MARK: Open / close

    func open(mode: Mode, scope: Scope? = nil, text: String = "", sort: SearchSort? = nil) {
        self.mode = mode
        presetSort = sort
        folderAtOpen = fm.activeTab.isVirtual ? "" : fm.activeTab.path
        self.scope = scope ?? .everywhere
        field.placeholderString = mode == .folders ? "Jump to a folder" : "Search"
        hints.stringValue = mode == .folders ? "↩ Open   esc Close" : "↩ Open   ⌘↩ Show in Folder   ⌥⌘C Copy Path"
        field.stringValue = text
        rebuildScopes()
        isHidden = false
        window?.makeFirstResponder(field)
        // Searching one other drive does not need the Mac's own index.
        if otherDriveScope == nil { IndexService.shared.ensureBootIndex() }
        search()
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        generation += 1
        rows = []
        table.reloadData()
        window?.makeFirstResponder(fm.focusTarget)
    }

    private var scopeSignature = ""
    /// Rows found by what is in the picture: path → the word that matched.
    private var photoHits: [String: String] = [:]

    private func rebuildScopes() {
        scopeSignature = IndexService.shared.otherVolumes().map { "\($0.id)\($0.online)" }.joined()
        // A drive that was forgotten cannot stay the scope.
        if case .volume(let id) = scope, id != IndexService.shared.boot.id, DriveRegistry.shared.drive(id)?.indexed != true { scope = .everywhere }
        scopeButton.removeAllItems()
        var items: [(String, Scope)] = [("Everywhere", .everywhere), ("This Mac", .thisMac)]
        for drive in IndexService.shared.otherVolumes() {
            items.append((drive.name + (drive.online ? "" : " (not connected)"), .volume(drive.id)))
        }
        // A drive whose first walk is still under way.
        if let id = otherDriveScope, !items.contains(where: { $0.1 == .volume(id) }) {
            items.append((IndexService.shared.volumeName(id), .volume(id)))
        }
        if !folderAtOpen.isEmpty { items.append(("In “\((folderAtOpen as NSString).lastPathComponent)”", .folder(folderAtOpen))) }
        for (title, scope) in items {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = scope
            scopeButton.menu?.addItem(item)
            if scope == self.scope { scopeButton.select(item) }
        }
        // Finding pictures by what is in them: off until asked for.
        scopeButton.menu?.addItem(.separator())
        let photos = NSMenuItem(title: "Search Inside Pictures", action: nil, keyEquivalent: "")
        photos.representedObject = "photos:toggle"
        photos.state = PhotoIndex.shared.isEnabled ? .on : .off
        photos.toolTip = "Pictures are looked at on this Mac, once each. Nothing is downloaded or sent anywhere."
        scopeButton.menu?.addItem(photos)
        // Drives that are plugged in but not searched yet.
        let registry = DriveRegistry.shared
        let addable = registry.drives.filter { registry.isConnected($0.id) && $0.kind != .startup && !$0.indexed }
        if !addable.isEmpty { scopeButton.menu?.addItem(.separator()) }
        for drive in addable {
            let item = NSMenuItem(title: "Include “\(drive.name)” in Search", action: nil, keyEquivalent: "")
            item.representedObject = drive.id
            scopeButton.menu?.addItem(item)
        }
    }

    @objc private func scopeChosen() {
        if scopeButton.selectedItem?.representedObject as? String == "photos:toggle" {
            let on = !PhotoIndex.shared.isEnabled
            PhotoIndex.shared.setEnabled(on)
            UI.hud(on ? "Looking at your pictures on this Mac. They become findable as it goes." : "Searching inside pictures is off; what was read is forgotten", in: window)
            rebuildScopes()
            search()
            return
        }
        if let id = scopeButton.selectedItem?.representedObject as? String {
            // "Include … in Search": start indexing the drive; the scope stays as it was.
            IndexService.shared.setIndexed(id, true)
            rebuildScopes()
            return
        }
        if let s = scopeButton.selectedItem?.representedObject as? Scope { scope = s }
        search()
    }

    // MARK: Searching

    func controlTextDidChange(_ obj: Notification) {
        presetSort = nil // typing leaves the saved search
        search()
    }

    /// Test hook and presets: types `text` into the field.
    func setText(_ text: String) {
        field.stringValue = text
        search()
    }

    /// The drive being searched, when the scope is one drive other than the Mac's.
    private var otherDriveScope: String? {
        if case .volume(let id) = scope, id != IndexService.shared.boot.id { return id }
        return nil
    }

    private func search() {
        generation += 1
        let gen = generation
        let service = IndexService.shared
        if let id = otherDriveScope {
            // First walk of a drive: nothing to search yet.
            if case .building(let items) = service.states[id], !service.store.volumes().contains(where: { $0.id == id }) {
                show(.reading(service.volumeName(id), items))
                return
            }
        } else {
            switch service.bootState {
        case .needsAccess:
            show(.needsAccess)
            return
        case .missing, .building, .failed:
            if case .building(let items) = service.bootState {
                show(.building(items))
            } else if case .failed(let why) = service.bootState {
                show(.note("The index could not be built", why))
            } else {
                show(.building(0))
            }
            return
        default: break
            }
        }
        let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            rows = []
            table.reloadData()
            setChips([])
            status.stringValue = ""
            show(.note(mode == .folders ? "Type part of a folder’s name" : "Type a name, or try “pdfs in downloads this month”", nil))
            return
        }
        let now = UInt32(Date().timeIntervalSince1970)
        let parsed = parseSearch(text: typed, home: Tab.home, now: now, tzOffset: Int32(TimeZone.current.secondsFromGMT()))
        var query = SearchQuery(text: parsed.text, foldersOnly: parsed.foldersOnly || mode == .folders, filesOnly: false,
                                classes: parsed.classes, exts: parsed.exts, minSize: parsed.minSize, maxSize: parsed.maxSize,
                                after: parsed.after, before: parsed.before, under: parsed.under, volumes: [],
                                skipBuried: mode == .folders || presetSort != nil, sort: presetSort, limit: 300, boost: Recents.all,
                                home: Tab.home, now: now)
        switch scope {
        case .everywhere: break
        case .thisMac: query.volumes = [service.boot.id]
        case .volume(let id): query.volumes = [id]
        case .folder(let path): if query.under.isEmpty { query.under = path }
        }
        let from = parsed.from
        let store = service.store
        let scopeNow = scope
        queue.async { [weak self] in
            var results = store.search(query: query)
            if !from.isEmpty, results.rows.isEmpty, query.text.isEmpty {
                // Only "from <site>" was typed: everything downloaded from there.
                results.rows = DownloadSources.paths(matching: from).prefix(300).compactMap { path in
                    var info = stat()
                    guard lstat(path, &info) == 0 else { return nil }
                    let isDir = (info.st_mode & S_IFMT) == S_IFDIR
                    return SearchRow(name: (path as NSString).lastPathComponent, parent: (path as NSString).deletingLastPathComponent,
                                     size: UInt64(max(0, info.st_size)), modified: UInt32(max(0, info.st_mtimespec.tv_sec)), isFolder: isDir,
                                     isPackage: false, hidden: false, dataless: false, class: 0, volumeId: "", online: true)
                }
                results.rows.sort { $0.modified > $1.modified }
                results.total = UInt64(results.rows.count)
            } else if !from.isEmpty {
                // "from whatsapp": keep what Spotlight says was downloaded from there.
                let sources = Set(DownloadSources.paths(matching: from))
                results.rows = results.rows.filter { sources.contains(Self.path(of: $0)) }
                results.total = UInt64(results.rows.count)
            }
            // Pictures found by what is in them (when that is turned on) come after the names.
            var photos: [String: String] = [:]
            if PhotoIndex.shared.isEnabled, parsed.chips.isEmpty, from.isEmpty, case .everywhere = scopeNow {
                let named = Set(results.rows.map { Self.path(of: $0) })
                for hit in PhotoIndex.shared.search(typed.split(separator: " ").map(String.init)) where !named.contains(hit.path) {
                    var info = stat()
                    guard lstat(hit.path, &info) == 0 else { continue }
                    photos[hit.path] = hit.label
                    results.rows.append(SearchRow(name: (hit.path as NSString).lastPathComponent, parent: (hit.path as NSString).deletingLastPathComponent,
                                                  size: UInt64(max(0, info.st_size)), modified: UInt32(max(0, info.st_mtimespec.tv_sec)), isFolder: false,
                                                  isPackage: false, hidden: false, dataless: false, class: 1, volumeId: "", online: true))
                }
                results.total += UInt64(photos.count)
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, !self.isHidden else { return }
                self.photoHits = photos
                self.rows = results.rows
                self.table.reloadData()
                self.setChips(parsed.chips)
                if results.rows.isEmpty {
                    self.show(.note("Nothing found", "Names are searched on every indexed drive, hidden and system files included."))
                    self.status.stringValue = ""
                } else {
                    self.show(nil)
                    self.table.selectRowIndexes([0], byExtendingSelection: false)
                    self.table.scrollRowToVisible(0)
                    let shown = results.total > UInt64(results.rows.count) ? "best \(results.rows.count) of " : ""
                    let one = results.total == 1
                    let noun = results.fuzzy ? (one ? "near match" : "near matches") : (one ? "result" : "results")
                    self.status.stringValue = "\(shown)\(results.total.formatted()) \(noun) · \(String(format: "%.1f", Double(results.micros) / 1000)) ms"
                }
            }
        }
    }

    private func show(_ state: SearchMessage.State?) {
        message.state = state
        scroll.isHidden = state != nil
        if state != nil {
            rows = []
            table.reloadData()
            if case .note = state {} else { status.stringValue = "" }
        }
    }

    private func setChips(_ labels: [String]) {
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for text in labels {
            let chip = Chip()
            chip.set(text, tone: .left)
            chips.addArrangedSubview(chip)
        }
    }

    // MARK: Table

    static func path(of row: SearchRow) -> String {
        row.parent == "/" ? "/" + row.name : row.parent + "/" + row.name
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: SearchCell.id, owner: self) as? SearchCell ?? SearchCell()
        cell.configure(rows[index], terms: field.stringValue)
        if let label = photoHits[Self.path(of: rows[index])] { cell.markPhoto(label) }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: SearchRowView.id, owner: self) as? SearchRowView ?? SearchRowView()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        rows[row].online ? URL(fileURLWithPath: Self.path(of: rows[row])) as NSURL : nil
    }

    private var selected: SearchRow? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.insertNewline(_:)): openSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let next = min(max(table.selectedRow + delta, 0), rows.count - 1)
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    /// ⌘↩, ⌥⌘C and ⌘Y while the field has the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isHidden else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch (event.keyCode, mods) {
        case (36, [.command]), (76, [.command]): showInFolder(); return true
        case (8, [.command, .option]): copyPath(); return true
        case (16, [.command]): toggleQuickLook(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Actions

    @objc func openSelected() {
        guard let row = selected else { return }
        guard row.online else {
            UI.hud("Connect “\(IndexService.shared.volumeName(row.volumeId))” to open this", in: window)
            return
        }
        let path = Self.path(of: row)
        close()
        if row.isFolder && !row.isPackage {
            fm.navigate(to: path)
        } else if mode == .folders {
            fm.navigate(to: row.parent)
        } else {
            fm.openPaths([path])
        }
    }

    @objc func showInFolder() {
        guard let row = selected else { return }
        guard row.online else {
            UI.hud("Connect “\(IndexService.shared.volumeName(row.volumeId))” to show this", in: window)
            return
        }
        close()
        fm.reveal([Self.path(of: row)])
    }

    @objc func copyPath() {
        guard let row = selected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.path(of: row), forType: .string)
        UI.hud("Path copied", in: window)
    }

    @objc private func trashSelected() {
        guard let row = selected, row.online else { return }
        fm.ops.moveToTrash([Self.path(of: row)])
    }

    fileprivate func menu(forRow row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else { return nil }
        table.selectRowIndexes([row], byExtendingSelection: false)
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        let online = rows[row].online
        add("Open", #selector(openSelected), enabled: online)
        add("Show in Folder", #selector(showInFolder), enabled: online)
        add("Copy Path", #selector(copyPath))
        menu.addItem(.separator())
        add("Quick Look", #selector(toggleQuickLook), enabled: online)
        add("Move to Trash", #selector(trashSelected), enabled: online)
        return menu
    }

    // MARK: Quick Look

    @objc fileprivate func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared(), selected?.online == true else { return }
        if panel.isVisible { panel.orderOut(nil) } else {
            window?.makeFirstResponder(table)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selected?.online == true ? 1 : 0 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        selected.map { URL(fileURLWithPath: Self.path(of: $0)) as NSURL }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().reloadData() }
    }

    #if DEBUG
    var debugRows: [SearchRow] { rows }
    var debugChips: [String] { chips.arrangedSubviews.count == 0 ? [] : chips.arrangedSubviews.map { ($0 as? Chip)?.debugText ?? "" } }
    var debugMessage: String { message.debugText }
    var debugStatus: String { status.stringValue }
    #endif
}

/// The results table: right-click menus, Quick Look, and keys when it has focus.
final class SearchTable: NSTableView {
    weak var owner: SearchPanel?

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: owner?.openSelected()
        case 53: owner?.close()
        case 49: owner?.toggleQuickLook()
        default: super.keyDown(with: event)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = owner }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }
}

final class SearchRowView: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("SearchRow")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func drawSelection(in dirtyRect: NSRect) {
        // Night Glass: a soft light on the glass, as in the sidebar.
        let glass = AppTheme.isStyled
        (AppTheme.isGlass ? NSColor.white.withAlphaComponent(0.13) : AppTheme.accent.withAlphaComponent(0.22)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: glass ? 8 : 6, dy: 1), xRadius: glass ? 12 : 7, yRadius: glass ? 12 : 7).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// One result: icon · name over location · size and date at the right.
/// Laid out by hand (no constraints), like the other row types.
final class SearchCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("SearchCell")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let place = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let badge = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingMiddle
        place.font = .systemFont(ofSize: 11)
        place.textColor = .secondaryLabelColor
        place.lineBreakMode = .byTruncatingHead
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        badge.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        badge.contentTintColor = .secondaryLabelColor
        icon.unregisterDraggedTypes()
        for v in [icon, name, place, detail, badge] as [NSView] { addSubview(v) }
        imageView = icon
        textField = name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Found by what is in the picture, not by its name.
    func markPhoto(_ label: String) {
        badge.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Found in the picture")
        badge.toolTip = "Found by what is in the picture: \(label)"
        place.stringValue = "shows “\(label)” · " + place.stringValue
        needsLayout = true
    }

    func setIcon(_ image: NSImage?) {
        if let image { icon.image = image }
    }

    func configure(_ row: SearchRow, terms: String) {
        let path = SearchPanel.path(of: row)
        let kind: EntryKind = row.isPackage ? .package : row.isFolder ? .folder : .file
        let entry = EntryRow(name: row.name, kind: kind, size: row.size, modifiedMs: Int64(row.modified) * 1000, createdMs: 0, addedMs: 0,
                             hidden: row.hidden, sizeKnown: true)
        icon.image = row.online ? Icons.icon(for: entry, path: path, pixels: 56) : Icons.icon(for: entry)
        name.attributedStringValue = Self.highlighted(row.name, terms: terms)
        let service = IndexService.shared
        if row.online {
            place.stringValue = Self.tidy(row.parent)
            badge.image = row.dataless ? NSImage(systemSymbolName: "icloud", accessibilityDescription: "Only in the cloud") : nil
            badge.toolTip = row.dataless ? "Only in the cloud: downloads when opened" : nil
        } else {
            // "Backup SSD › Photos/Goa trip · last seen 3 days ago"
            let root = DriveRegistry.shared.drive(row.volumeId)?.root ?? ""
            let inside = !root.isEmpty && row.parent.hasPrefix(root) ? String(row.parent.dropFirst(root.count).drop { $0 == "/" }) : row.parent
            place.stringValue = service.volumeName(row.volumeId) + (inside.isEmpty ? "" : " › " + inside) + " · " + service.lastSeenText(row.volumeId)
            badge.image = NSImage(systemSymbolName: "externaldrive.badge.xmark", accessibilityDescription: "Not connected")
            badge.toolTip = "On a drive that is not connected"
        }
        let size = row.isFolder && row.size == 0 ? "" : ByteCountFormatter.string(fromByteCount: Int64(row.size), countStyle: .file)
        detail.stringValue = [size, FileDates.short(seconds: row.modified)].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        alphaValue = row.online ? (row.hidden ? 0.6 : 1) : 0.5
        needsLayout = true
    }

    /// "/Users/me/Documents" → "~/Documents"
    static func tidy(_ path: String) -> String {
        path == Tab.home ? "~" : path.hasPrefix(Tab.home + "/") ? "~" + path.dropFirst(Tab.home.count) : path
    }

    /// The name with the typed words in semibold.
    static func highlighted(_ name: String, terms: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        let ns = name as NSString
        for term in terms.split(separator: " ") where !term.contains(":") {
            let r = ns.range(of: String(term), options: .caseInsensitive)
            if r.location != NSNotFound { s.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: r) }
        }
        return s
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds
        icon.frame = NSRect(x: 16, y: (b.height - 28) / 2, width: 28, height: 28)
        let detailWidth = min(ceil(detail.intrinsicContentSize.width) + 6, 220)
        detail.frame = NSRect(x: b.width - 16 - detailWidth, y: (b.height - 14) / 2, width: detailWidth, height: 14)
        let left: CGFloat = 54
        let right = detail.frame.minX - 12
        let badgeWidth: CGFloat = badge.image == nil ? 0 : 16
        name.frame = NSRect(x: left, y: b.height / 2 - 1, width: max(0, right - left), height: 17)
        badge.frame = NSRect(x: left, y: b.height / 2 - 17, width: badgeWidth, height: 14)
        place.frame = NSRect(x: left + (badgeWidth > 0 ? badgeWidth + 3 : 0), y: b.height / 2 - 17, width: max(0, right - left - badgeWidth - 3), height: 14)
    }
}

/// What the panel shows in place of results: a hint, indexing progress, or
/// how to grant access.
final class SearchMessage: NSView {
    enum State {
        case note(String, String?)
        case building(UInt64)
        /// A drive is being read for the first time: its name, items so far.
        case reading(String, UInt64)
        case needsAccess
    }

    private let icon = NSImageView()
    private let title = UI.label("", size: 13, weight: .medium, color: .secondaryLabelColor)
    private let body = UI.label("", size: 11.5, color: .tertiaryLabelColor)
    private let spinner = NSProgressIndicator()
    private let button = NSButton(title: "Open Privacy Settings", target: nil, action: nil)

    var state: State? {
        didSet { apply() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        icon.symbolConfiguration = .init(pointSize: 30, weight: .light)
        icon.contentTintColor = .tertiaryLabelColor
        title.alignment = .center
        body.alignment = .center
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 3
        body.preferredMaxLayoutWidth = 420
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(openSettings)
        let stack = NSStackView(views: [icon, spinner, title, body, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func apply() {
        isHidden = state == nil
        button.isHidden = true
        icon.isHidden = true
        spinner.stopAnimation(nil)
        switch state {
        case .note(let t, let b):
            title.stringValue = t
            body.stringValue = b ?? ""
        case .building(let items):
            spinner.startAnimation(nil)
            title.stringValue = items == 0 ? "Getting this Mac ready to search…" : "Getting this Mac ready to search… \(items.formatted()) items"
            body.stringValue = "This happens once and takes under a minute. After that, searches are instant."
        case .reading(let name, let items):
            spinner.startAnimation(nil)
            title.stringValue = items == 0 ? "Reading “\(name)”…" : "Reading “\(name)”… \(items.formatted()) items"
            body.stringValue = "Its files stay searchable after you unplug it."
        case .needsAccess:
            icon.isHidden = false
            icon.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
            title.stringValue = "Searching the whole Mac needs Full Disk Access"
            body.stringValue = "In System Settings → Privacy & Security → Full Disk Access, turn on Filofinder. Nothing leaves your Mac."
            button.isHidden = false
        case nil: break
        }
        body.isHidden = body.stringValue.isEmpty
    }

    @objc private func openSettings() { NSWorkspace.shared.open(DiskAccess.settingsURL) }

    #if DEBUG
    var debugText: String { isHidden ? "" : title.stringValue }
    #endif
}

/// Where downloads came from (macOS records the address on each download).
enum DownloadSources {
    /// Paths of files whose recorded source contains `text`. Blocking.
    /// The sites things in `folder` were downloaded from, most files first.
    /// Asks Spotlight: blocking.
    static func sites(in folder: String, limit: Int = 15) -> [(host: String, count: Int)] {
        guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemWhereFroms == \"*\"" as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [folder] as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var counts: [String: Int] = [:]
        for i in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if let from = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String], let host = FileInfo.site(from) { counts[host, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map { ($0.key, $0.value) }
    }

    static func paths(matching text: String) -> [String] {
        let escaped = text.replacingOccurrences(of: "\"", with: "\\\"")
        guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemWhereFroms == \"*\(escaped)*\"cd" as CFString, nil, nil),
              MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var out: [String] = []
        for i in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if let path = MDItemCopyAttribute(item, kMDItemPath) as? String { out.append(path) }
        }
        return out
    }
}
