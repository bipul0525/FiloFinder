import AppKit

/// Folder tree sidebar ("EXPLORER", captools layout) covering the whole Mac:
/// Favorites + Locations (startup disk and mounted drives). Every folder
/// expands lazily. Uses the sidebar vibrancy material.
final class TreeSidebar: NSVisualEffectView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Node {
        let path: String
        let name: String
        let symbol: String
        let isGroup: Bool
        var children: [Node]?
        /// A background listing of this folder's subfolders is under way.
        var loading = false
        /// A long list of folders is cut short until asked for in full; `more` is the row that asks.
        var showAll = false
        var more: Node?
        /// Not a folder on disk: a tag's results or a saved search.
        var isVirtual: Bool {
            path.hasPrefix("more:") || path.hasPrefix("tag:") || path.hasPrefix("smart:") || path.hasPrefix("drive:") || path == "storage:" || path.hasPrefix("cloud:")
        }
        /// The cloud account this row stands for, if any.
        var cloudID: String? { path.hasPrefix("cloud:") && path != "cloud:add" ? String(path.dropFirst(6)) : nil }
        /// The drive this row stands for (Locations), if any.
        var driveID: String?
        /// First few images inside (folder previews); nil until looked up.
        var previews: [String]?
        /// Whether a folder can be made in it (looked up off the main thread the first time the
        /// pointer rests on its row); nil until then.
        var writable: Bool?
        init(path: String, name: String, symbol: String = "folder", isGroup: Bool = false, children: [Node]? = nil) {
            self.path = path
            self.name = name
            self.symbol = symbol
            self.isGroup = isGroup
            self.children = children
        }
    }

    private unowned let fm: FileManagerWindowController
    private let outline = TreeOutlineView()
    private let firstScroll = NSScrollView()
    /// The place (a row of Favorites or Locations) the open folder is shown under.
    private var anchor: Node?
    /// The anchor came from a click in the tree, so the open folder stays under it even where a
    /// Favorite also holds it (a folder clicked under Macintosh HD does not jump to Favorites).
    private var anchorChosen = false
    /// The folder the tree was last opened down to. The tree opens a folder once, when it is
    /// gone to; after that, what is open is left as the user has it (a refresh never re-opens it).
    private var shownPath: String?
    /// The open place's row, kept at the top of the list while its folders are scrolled through.
    private let pinned = PinnedPlace()
    private weak var pinnedNode: Node?
    private let backdrop = BackdropView(inSidebar: true)
    private let shade = NSView()
    private func debugNode(_ path: String) -> Node? {
        func find(_ nodes: [Node]) -> Node? {
            for n in nodes { if !n.isGroup, n.path == path { return n }; if let hit = find(n.children ?? []) { return hit } }
            return nil
        }
        return find(groups)
    }
    func debugSection(_ name: String, open: Bool) {
        guard let g = groups.first(where: { $0.name == name }) else { return }
        if open { outline.expandItem(g) } else { outline.collapseItem(g) }
    }
    func debugSectionOpen(_ name: String) -> Bool { groups.first { $0.name == name }.map { outline.isItemExpanded($0) } ?? false }
    func debugRebuild() { buildGroups(); update() }
    private func debugCell(_ path: String) -> TreeCell? {
        guard let n = debugNode(path) else { return nil }
        let row = outline.row(forItem: n)
        if row >= 0 { return outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? TreeCell }
        return nil
    }
    #if DEBUG
    func debugHover(_ path: String) { debugCell(path)?.debugHover() }
    func debugAddShown(_ path: String) -> Bool? { debugCell(path)?.debugAddShown }
    #endif
    func debugCollapse(_ path: String) { if let n = debugNode(path) { outline.collapseItem(n) } }
    func debugExpand(_ path: String) { if let n = debugNode(path) { outline.expandItem(n) } }
    func debugIsExpanded(_ path: String) -> Bool { debugNode(path).map { outline.isItemExpanded($0) } ?? false }
    /// A place's row, as a click on it.
    func debugPick(_ path: String) {
        guard let n = groups.lazy.flatMap({ $0.children ?? [] }).first(where: { $0.path == path }) else { return }
        let row = outline.row(forItem: n)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }
    /// The row for `path` shown under `place`, as a click on it.
    func debugPick(_ path: String, under place: String) {
        for row in 0..<outline.numberOfRows {
            guard let n = outline.item(atRow: row) as? Node, n.path == path, chain(from: n).last?.path == place else { continue }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            return
        }
    }
    var debugSelected: String? { (outline.item(atRow: outline.selectedRow) as? Node)?.path }
    var debugAnchor: String? { anchor?.path }
    var debugBackdropOn: Bool { !backdrop.isHidden }
    private var groups: [Node] = []
    private var isSyncing = false

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        material = .sidebar
        blendingMode = .behindWindow
        state = .followsWindowActiveState

        let title = UI.label("EXPLORER", size: 10, weight: .semibold, color: .secondaryLabelColor)
        let refresh = HoverButton(symbol: "arrow.clockwise", tooltip: "Refresh tree", target: self, action: #selector(refreshTree), size: 22, pointSize: 12)
        let newFolder = HoverButton(symbol: "folder.badge.plus", tooltip: "New Folder", target: fm,
                                      action: #selector(FileManagerWindowController.newFolder(_:)), size: 22, pointSize: 12)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let textSize = HoverButton(symbol: "textformat.size", tooltip: "Sidebar text and icon size", target: self, action: #selector(showTextSizeMenu(_:)), size: 22, pointSize: 12)
        let header = UI.hstack([title, spacer, smallerButton, largerButton, previewsButton, textSize, refresh, newFolder], spacing: 0)

        let column = NSTableColumn(identifier: .init("tree"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .small
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 16
        outline.dataSource = self
        outline.delegate = self
        outline.onSelectAll = { [weak fm] in fm?.selectAllItems(nil) }
        outline.target = self
        outline.action = #selector(rowClicked)
        outline.selectionHighlightStyle = AppTheme.isStyled ? .none : .sourceList
        outline.backgroundColor = .clear
        outline.registerForDraggedTypes([.fileURL, Packed.pasteboardType, CloudDrag.type])
        outline.draggingDestinationFeedbackStyle = .sourceList
        let scroll = firstScroll
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // Night Glass: the sidebar is as dark as the rest of the window, whatever is behind it.
        shade.wantsLayer = true
        shade.layer?.backgroundColor = Self.shadeColour.cgColor
        shade.autoresizingMask = [.width, .height]
        shade.frame = bounds
        shade.isHidden = !AppTheme.isStyled
        addSubview(shade)
        // The user's picture, if it runs behind the tree too.
        addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor), backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addSubview(header)
        addSubview(scroll)
        pinned.isHidden = true
        pinned.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pinned)
        NSLayoutConstraint.activate([
            pinned.topAnchor.constraint(equalTo: scroll.topAnchor), pinned.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            pinned.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
        ])
        pinned.onClose = { [weak self] in
            guard let self, let node = self.pinnedNode else { return }
            self.outline.animator().collapseItem(node)
            let row = self.outline.row(forItem: node)
            if row >= 0 { self.outline.scrollRowToVisible(row) }
        }
        pinned.onJump = { [weak self] in
            guard let self, let node = self.pinnedNode else { return }
            let row = self.outline.row(forItem: node)
            if row >= 0 { self.outline.scroll(NSPoint(x: 0, y: self.outline.rect(ofRow: row).minY)) }
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            self?.updatePinned()
        }
        // Which FiloFinder this is, at the very bottom: its version, and "Local build" when it was built from source.
        let build = UI.label(BuildInfo.label, size: 10.5, color: BuildInfo.localBuild == nil ? .tertiaryLabelColor : .secondaryLabelColor)
        build.lineBreakMode = .byTruncatingTail
        build.toolTip = BuildInfo.tip
        build.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        build.translatesAutoresizingMaskIntoConstraints = false
        build.setAccessibilityIdentifier("buildLabel")
        addSubview(build)
        let about = HoverButton(symbol: "info.circle", tooltip: "About FiloFinder, and a box to write to its maker", target: AboutWindow.shared,
                                action: #selector(AboutWindow.show(_:)), size: 22, pointSize: 11.5, weight: .regular)
        about.cornerRadius = 10
        about.setAccessibilityIdentifier("aboutButton")
        addSubview(about)
        NSLayoutConstraint.activate([
            about.leadingAnchor.constraint(equalTo: build.trailingAnchor, constant: 3), about.centerYAnchor.constraint(equalTo: build.centerYAnchor),
            about.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -6),
            build.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            build.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -26),
        ])

        for (b, sel) in [(previewsButton, #selector(togglePreviews)), (smallerButton, #selector(smallerPreviews)),
                         (largerButton, #selector(largerPreviews))] as [(NSButton, Selector)] {
            b.target = self
            b.action = sel
        }
        updatePreviewButtons()
        buildGroups()
        // Drives coming and going, and drives added to or taken out of the index.
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: DriveRegistry.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged), name: CloudAccounts.changed, object: nil)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.syncedFoldersMayHaveChanged() }
        outline.menuProvider = { [weak self] row in self?.menu(forRow: row) }
        // Counts arrive in the background; the theme can change while open.
        for name in [Icons.loaded, AppTheme.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if note.name == AppTheme.changed { self.shade.isHidden = !AppTheme.isStyled; self.shade.layer?.backgroundColor = Self.shadeColour.cgColor; self.isSyncing = true
                    self.outline.selectionHighlightStyle = AppTheme.isStyled ? .none : .sourceList; self.outline.reloadData(); self.isSyncing = false; self.update() }
                else if AppTheme.isStyled { self.reloadVisibleRows() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Night Glass keeps the sidebar dark, Filo paints it a step warmer than the files.
    private static var shadeColour: NSColor { AppTheme.isFilo ? Filo.blush : NSColor(srgbRed: 0.045, green: 0.045, blue: 0.055, alpha: 0.72) }

    private func buildGroups() {
        let home = Tab.home
        let fmgr = FileManager.default
        var favorites: [Node] = []
        for (folder, symbol) in [("Desktop", "menubar.dock.rectangle"), ("Documents", "doc"), ("Downloads", "arrow.down.circle"),
                                 ("Pictures", "photo"), ("Movies", "film"), ("Music", "music.note")] {
            let p = (home as NSString).appendingPathComponent(folder)
            if fmgr.fileExists(atPath: p) { favorites.append(Node(path: p, name: folder, symbol: symbol)) }
        }
        favorites.insert(Node(path: "/Applications", name: "Applications", symbol: "square.grid.3x3"), at: 0)
        // Home is last: it opens into dozens of folders, which would push the places below it away.
        favorites.append(Node(path: home, name: NSUserName(), symbol: "house"))

        var locations = [Node(path: "storage:", name: "Storage", symbol: "chart.pie", children: []),
                         Node(path: "/", name: volumeName("/"), symbol: "internaldrive")]
        let registry = DriveRegistry.shared
        for drive in registry.drives where registry.isConnected(drive.id) && drive.kind != .startup {
            let symbol = drive.kind == .network ? "network" : drive.kind == .external ? "externaldrive" : "internaldrive"
            let node = Node(path: drive.root, name: drive.name, symbol: symbol)
            node.driveID = drive.id
            locations.append(node)
        }
        // Drives in the search index that are not plugged in: still listed,
        // so what is on them can be looked up.
        for drive in registry.remembered {
            let node = Node(path: "drive:" + drive.id, name: drive.name, symbol: "externaldrive.badge.xmark", children: [])
            node.driveID = drive.id
            locations.append(node)
        }
        let trash = (Tab.home as NSString).appendingPathComponent(".Trash")
        locations.append(Node(path: trash, name: "Trash", symbol: "trash", children: []))
        let tags = Tags.colors.map { Node(path: Tags.path(for: $0.name), name: $0.name, symbol: "circle.fill", children: []) }
        // Saved searches over the disk index.
        let smart = SmartFolder.allCases.map { Node(path: "smart:" + $0.rawValue, name: $0.title, symbol: $0.symbol, children: []) }
        // Cloud accounts, and the way to connect one.
        var cloud = CloudAccounts.shared.accounts.map { Node(path: "cloud:" + $0.id, name: $0.name, symbol: "cloud", children: []) }
        if !CloudAccounts.shared.google.isEmpty { cloud.append(Node(path: "cloud:" + Google.all, name: Google.allTitle, symbol: "chart.pie", children: [])) }
        cloud += SyncedFolder.all.map { Node(path: $0.path, name: $0.name, symbol: "cloud") }
        cloud.append(Node(path: "cloud:add", name: "Add Cloud Storage…", symbol: "plus.circle", children: []))
        let before = (groups.first { $0.name == "Favorites" }?.children ?? []) + (groups.first { $0.name == "Locations" }?.children ?? [])
            + (groups.first { $0.name == "Cloud" }?.children ?? [])
        let open = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? Node }
            .filter { !$0.isGroup && outline.isItemExpanded($0) }
        groups = [
            Node(path: "", name: "Favorites", isGroup: true, children: favorites),
            Node(path: "", name: "Locations", isGroup: true, children: locations),
            Node(path: "", name: "Cloud", isGroup: true, children: cloud),
            Node(path: "", name: "Smart Folders", isGroup: true, children: smart),
            Node(path: "", name: "Tags", isGroup: true, children: tags),
        ]
        building = true
        // Places rebuilt in the new list keep what was known of them, and what was open stays open.
        var replaced: [ObjectIdentifier: Node] = [:]
        for old in before where !old.isGroup {
            guard let fresh = [favorites, locations, cloud].joined().first(where: { $0.path == old.path && !$0.isVirtual }) else { continue }
            fresh.children = old.children
            replaced[ObjectIdentifier(old)] = fresh
        }
        func current(_ n: Node) -> Node { replaced[ObjectIdentifier(n)] ?? n }
        anchor = anchor.map(current)
        autoExpanded = autoExpanded.map(current)
        outline.reloadData()
        openSections()
        // In row order, so a folder is open before the ones inside it.
        open.forEach { outline.expandItem(current($0)) }
        building = false
    }

    /// Sections the user closed stay closed, also the next time the app opens.
    private func openSections() {
        let closed = Set(UserDefaults.standard.stringArray(forKey: Self.closedKey) ?? [])
        groups.filter { !closed.contains($0.name) }.forEach { outline.expandItem($0) }
    }

    // MARK: A second click closes

    /// The click that last changed the highlighted row (it opened that folder; it does not also close it).
    private var pickingClick: Int?

    /// A click on the folder that is already highlighted closes it if it is open, and opens it
    /// if it is closed: one click to see what is inside, another to put it away.
    @objc private func rowClicked() {
        let row = outline.clickedRow
        guard row >= 0, row == outline.selectedRow, let node = outline.item(atRow: row) as? Node, !node.isGroup,
              let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown else { return }
        // Not the click that just went to it, and not one on its arrow (the arrow does its own work).
        guard event.eventNumber != pickingClick else { return }
        guard !outline.arrowFrame(atRow: row).insetBy(dx: -4, dy: 0).contains(outline.convert(event.locationInWindow, from: nil)) else { return }
        toggle(node)
    }

    private func toggle(_ node: Node) {
        guard outlineView(outline, isItemExpandable: node) else { return }
        if outline.isItemExpanded(node) { outline.animator().collapseItem(node) } else { outline.expandItem(node) }
    }

    /// Whether the highlighted row's folder is open in the tree.
    var debugSelectedOpen: Bool { outline.item(atRow: outline.selectedRow).map { outline.isItemExpanded($0) } ?? false }
    /// A click on the row for `path` while it is the highlighted one.
    func debugClickAgain(_ path: String) {
        guard let node = outline.item(atRow: outline.selectedRow) as? Node, node.path == path else { return }
        toggle(node)
    }

    // MARK: The open place stays in sight

    /// While the rows at the top of the list are folders of a place whose own row has scrolled
    /// away, that row is shown pinned there: where you are, and one click to close it.
    private func updatePinned() {
        var place: Node?
        let visible = outline.visibleRect
        let top = outline.row(at: NSPoint(x: 4, y: visible.minY + pinned.frame.height * 0.6))
        if top >= 0, let node = outline.item(atRow: top) as? Node, !node.isGroup, let root = chain(from: node).last, root !== node {
            let row = outline.row(forItem: root)
            if row >= 0, outline.isItemExpanded(root), outline.rect(ofRow: row).minY < visible.minY - 1 { place = root }
        }
        pinnedNode = place
        pinned.isHidden = place == nil
        guard let place else { return }
        pinned.show(name: place.name, icon: (AppTheme.isStyled ? GlassIcon.image(symbol: place.symbol, path: place.path, side: (TreeText.size * 1.5).rounded()) : nil)
                        ?? PlaceColor.sidebarIcon(place.symbol, path: place.path, strength: 0.8, size: TreeText.size),
                    count: AppTheme.isStyled && !isDisk(place) && !SyncedFolder.holds(place.path) ? Icons.itemCount(place.path) : nil, glass: AppTheme.isStyled)
    }

    var debugPinned: String? { pinned.isHidden ? nil : pinnedNode?.path }

    // MARK: Long branches are cut short

    /// How many folders a branch shows before "Show all".
    static let branchLimit = 8

    /// The rows under `node`: all its folders, or the first few and a row that shows the rest.
    private func rows(of node: Node) -> [Node] {
        let all = children(of: node)
        guard !node.showAll, all.count > Self.branchLimit + 2 else { return all }
        let more = node.more ?? Node(path: "more:" + node.path, name: "", symbol: "ellipsis.circle", children: [])
        node.more = more
        return Array(all.prefix(Self.branchLimit)) + [more]
    }

    /// `child` of `node` is about to be shown: if it is past the cut, the whole branch shows.
    private func uncut(_ node: Node, for child: Node) {
        guard !node.showAll, let i = node.children?.firstIndex(where: { $0 === child }), i >= Self.branchLimit else { return }
        node.showAll = true
        reloadNode(node)
    }

    func debugRows(under path: String) -> Int { debugNode(path).map { outline.numberOfChildren(ofItem: $0) } ?? -1 }
    func debugShowAll(_ path: String) {
        guard let more = debugNode(path)?.more else { return }
        let row = outline.row(forItem: more)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }

    private var building = false
    private static let closedKey = "treeClosedSections"

    func outlineViewItemDidCollapse(_ notification: Notification) {
        noteSection(notification, closed: true)
        // Closed and opened again, a long branch is short once more.
        if !isSyncing, !building, let node = notification.userInfo?["NSObject"] as? Node, !node.isGroup { node.showAll = false }
        DispatchQueue.main.async { [weak self] in self?.updatePinned() }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        noteSection(notification, closed: false)
        // A folder opened by hand closes the others beside it, so one branch shows at a level and
        // the list stays short. The branch holding the highlighted folder is never closed.
        guard !isSyncing, !building, let node = notification.userInfo?["NSObject"] as? Node, !node.isGroup else { return }
        guard let parent = outline.parent(forItem: node) as? Node else { return }
        let kept = chain(from: outline.item(atRow: outline.selectedRow) as? Node)
        let others = (parent.children ?? []).filter { other in
            other !== node && outline.isItemExpanded(other) && !kept.contains { $0 === other }
        }
        guard !others.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSyncing = true
            others.forEach { self.outline.animator().collapseItem($0) }
            self.isSyncing = false
        }
    }

    /// `node` and the folders it is shown inside, up to its place.
    private func chain(from node: Node?) -> [Node] {
        var chain: [Node] = []
        var next = node
        while let n = next, !n.isGroup {
            chain.append(n)
            next = outline.parent(forItem: n) as? Node
        }
        return chain
    }

    /// A whole disk (a row of Locations).
    private func isDisk(_ node: Node) -> Bool {
        groups.first { $0.name == "Locations" }?.children?.contains { $0 === node } == true
    }

    /// Rows under `node` changed: redraw them.
    private func reloadNode(_ node: Node) {
        guard outline.row(forItem: node) >= 0 else { return }
        // Put back as it was: this can run in the middle of `update`, which is still highlighting.
        let was = isSyncing
        isSyncing = true
        // Also takes the arrow off a folder found to hold none.
        outline.reloadItem(node, reloadChildren: true)
        isSyncing = was
    }

    private func noteSection(_ notification: Notification, closed: Bool) {
        guard !building, let node = notification.userInfo?["NSObject"] as? Node, node.isGroup else { return }
        var names = Set(UserDefaults.standard.stringArray(forKey: Self.closedKey) ?? [])
        if closed { names.insert(node.name) } else { names.remove(node.name) }
        UserDefaults.standard.set(names.sorted(), forKey: Self.closedKey)
    }

    @objc private func volumesChanged() {
        buildGroups()
        update()
    }

    /// Accounts were added, renamed or removed (not: their usage was counted).
    @objc private func cloudChanged() {
        let shown = groups.first { $0.name == "Cloud" }?.children?.compactMap { n in n.cloudID.flatMap { $0 == Google.all ? nil : $0 + n.name } } ?? []
        guard shown != CloudAccounts.shared.accounts.map({ $0.id + $0.name }) else { return }
        buildGroups()
        update()
    }

    /// Back from another app: Google's or Dropbox's may have added a folder, or taken one away.
    private func syncedFoldersMayHaveChanged() {
        let shown = groups.first { $0.name == "Cloud" }?.children?.map(\.path).filter(SyncedFolder.holds) ?? []
        guard shown != SyncedFolder.all.map(\.path) else { return }
        buildGroups()
        update()
    }

    // MARK: Drive menu

    /// Right-click on a drive: whether search covers it; forget it when it is gone.
    func menu(forRow row: Int) -> NSMenu? {
        guard let node = outline.item(atRow: row) as? Node, let id = node.driveID else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            return item
        }
        if node.path.hasPrefix("drive:") {
            _ = add("Search “\(node.name)”", #selector(searchDrive(_:)))
            menu.addItem(.separator())
            _ = add("Forget This Drive", #selector(forgetDrive(_:)))
        } else {
            _ = add("Search “\(node.name)”", #selector(searchDrive(_:)))
            _ = add("See What’s Using Space", #selector(spaceOnDrive(_:)))
            let include = add("Include in Search", #selector(toggleIndexed(_:)))
            include.state = IndexService.shared.isIndexed(id) ? .on : .off
            menu.addItem(.separator())
            _ = add("Eject", #selector(eject(_:)))
        }
        return menu
    }

    @objc private func searchDrive(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        // Searching a drive is how it gets into the index.
        if !IndexService.shared.isIndexed(id) { IndexService.shared.setIndexed(id, true) }
        fm.showSearch(drive: id)
    }

    @objc private func spaceOnDrive(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if !IndexService.shared.isIndexed(id) { IndexService.shared.setIndexed(id, true) }
        fm.showStorage(nil)
    }

    @objc private func eject(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let drive = DriveRegistry.shared.drive(id) else { return }
        let window = self.window
        Eject.eject(drive) { problem in
            guard let problem, let window else {
                UI.hud("“\(drive.name)” can be unplugged", in: window)
                return
            }
            // Naming what is in the way is the whole help: say it where it cannot be missed.
            let alert = NSAlert()
            alert.messageText = "“\(drive.name)” was not ejected"
            alert.informativeText = problem
            alert.beginSheetModal(for: window)
        }
    }

    @objc private func toggleIndexed(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        IndexService.shared.setIndexed(id, !IndexService.shared.isIndexed(id))
    }

    @objc private func forgetDrive(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        IndexService.shared.forgetDrive(id)
    }

    /// Bigger, smaller or back to the usual size, from the sidebar itself.
    @objc private func showTextSizeMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let size = TreeText.size
        func add(_ title: String, _ action: Selector, key: String, enabled: Bool) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.command, .control]
            item.target = fm
            item.isEnabled = enabled
        }
        add("Bigger", #selector(FileManagerWindowController.treeTextLarger(_:)), key: "+", enabled: size < TreeText.range.upperBound)
        add("Smaller", #selector(FileManagerWindowController.treeTextSmaller(_:)), key: "-", enabled: size > TreeText.range.lowerBound)
        menu.addItem(.separator())
        add("Usual Size", #selector(FileManagerWindowController.treeTextDefault(_:)), key: "0", enabled: size != TreeText.usual)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func refreshTree() {
        buildGroups()
        update()
    }

    // MARK: Folder previews (captools): thumbnails of a folder's first images

    private let previewsButton = HoverButton(symbol: "photo.on.rectangle", tooltip: "Show folder previews", target: nil,
                                             action: nil, size: 24, pointSize: 11.5)
    private let smallerButton = HoverButton(symbol: "minus.magnifyingglass", tooltip: "Smaller previews", target: nil,
                                            action: nil, size: 24, pointSize: 11.5)
    private let largerButton = HoverButton(symbol: "plus.magnifyingglass", tooltip: "Larger previews", target: nil,
                                           action: nil, size: 24, pointSize: 11.5)
    private let previewQueue = DispatchQueue(label: "app.filofinder.tree-previews", qos: .utility)

    private var showPreviews: Bool {
        get { UserDefaults.standard.object(forKey: "treePreviews") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "treePreviews") }
    }
    private var previewSize: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "treePreviewSize") as? Double ?? 22) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "treePreviewSize") }
    }

    private func updatePreviewButtons() {
        previewsButton.toolTip = showPreviews ? "Hide folder previews" : "Show folder previews"
        previewsButton.image = NSImage(systemSymbolName: showPreviews ? "photo.on.rectangle.angled" : "photo.on.rectangle",
                                       accessibilityDescription: previewsButton.toolTip)
        smallerButton.isHidden = !showPreviews
        largerButton.isHidden = !showPreviews
        smallerButton.isEnabled = previewSize > 16
        largerButton.isEnabled = previewSize < 48
    }

    @objc private func togglePreviews() {
        showPreviews.toggle()
        updatePreviewButtons()
        reloadVisibleRows()
    }

    @objc private func smallerPreviews() { previewSize = max(16, previewSize - 4); updatePreviewButtons(); reloadVisibleRows() }
    @objc private func largerPreviews() { previewSize = min(48, previewSize + 4); updatePreviewButtons(); reloadVisibleRows() }

    /// The network-thumbnails setting changed: look every folder up again.
    func reloadPreviews() {
        func forget(_ n: Node) { n.previews = nil; n.children?.forEach(forget) }
        groups.forEach(forget)
        reloadVisibleRows()
    }

    /// Row heights and cells change with the preview size; keep expansion.
    private func reloadVisibleRows() {
        let all = IndexSet(integersIn: 0..<outline.numberOfRows)
        outline.noteHeightOfRows(withIndexesChanged: all)
        outline.reloadData(forRowIndexes: all, columnIndexes: [0])
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let row = TreeText.rowHeight
        guard let node = item as? Node, !node.isGroup else { return row }
        return showPreviews && (node.previews?.isEmpty == false) ? max(row, previewSize + 6) : row
    }

    /// The sidebar's text size changed: rows are measured and drawn again, open folders stay open.
    func textSizeChanged() { reloadVisibleRows() }

    /// Looks up a folder's first 3 images in the background, then updates
    /// its row (only rows on screen ask, so this stays cheap).
    private func loadPreviews(for node: Node) {
        node.previews = [] // mark as in-flight
        let path = node.path
        let network = fm.networkThumbnails
        previewQueue.async { [weak self] in
            var found: [String] = []
            // Not on network drives unless asked for: it lists the whole folder.
            if !network, Volumes.isNetwork(path) {
                // No previews.
            } else if let listing = try? listDir(path: path, showHidden: false, backend: .bulk) {
                for i in 0..<listing.count() where found.count < 3 {
                    guard let r = listing.row(index: i), r.kind == .file, isImageName(name: r.name) else { continue }
                    found.append((path as NSString).appendingPathComponent(r.name))
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                node.previews = found
                guard !found.isEmpty else { return }
                let row = self.outline.row(forItem: node)
                guard row >= 0 else { return }
                self.outline.noteHeightOfRows(withIndexesChanged: [row])
                (self.outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? TreeCell)?
                    .setPreviews(found, size: self.previewSize)
            }
        }
    }

    /// Nodes this sidebar expanded to reveal the current folder; collapsed
    /// again when you leave them (folders you open yourself stay open).
    private var autoExpanded: [Node] = []

    /// Shows the open folder in the tree: under its place, open down to it, showing its own
    /// folders (captools).
    func update() {
        let path = fm.activeTab.path
        isSyncing = true
        defer { isSyncing = false; updatePinned() }
        // A cloud account covers the files: its row is lit, so it is clear which of several is open.
        if let id = fm.shownCloudAccount, let node = groups.first(where: { $0.name == "Cloud" })?.children?.first(where: { $0.cloudID == id }) {
            select(node)
            return
        }
        if Tags.tag(fromPath: path) != nil,
           let node = groups.first(where: { $0.name == "Tags" })?.children?.first(where: { $0.path == path }) {
            select(node)
            return
        }
        // The Trash is its own row. Its folder sits inside the home folder,
        // so without this the highlight would land on the Home row.
        if fm.activeTab.isTrash, let node = trashNode {
            select(node)
            return
        }
        // The place: the deepest one holding the folder (Favorites win ties), so Desktop and not the
        // home folder. A folder opened inside a place stays under it; a whole disk gives way to a
        // Favorite inside it.
        var deepest: Node?
        let places: [Node] = groups.flatMap { $0.children ?? [] }
        for n in places where !n.isGroup && !n.isVirtual && n.symbol != "trash" && isAncestorOrSelf(n.path, of: path) {
            if let best = deepest, n.path.count <= best.path.count { continue }
            deepest = n
        }
        if let held = anchor, isAncestorOrSelf(held.path, of: path),
           anchorChosen || !(isDisk(held) && deepest.map { $0 !== held && !isDisk($0) } == true) {
            // Stays where it is.
        } else {
            anchor = deepest
            anchorChosen = false
        }
        guard let place = anchor else { outline.deselectAll(nil); return }
        // The same folder can be listed twice; if the highlighted row already is the open
        // folder, it stays there.
        let current = outline.item(atRow: outline.selectedRow) as? Node
        var target = current.flatMap { $0.path == path && !$0.isVirtual && $0.symbol != "trash" ? $0 : nil }
        let arriving = shownPath != path
        if target == nil, arriving {
            let found = reveal(path, from: place)
            // Part of the way down is still being listed; `update` runs
            // again when it arrives. Until then the highlight stays put.
            guard found.complete else { return }
            target = found.node
        } else if target == nil {
            // Already shown once: only the highlight is put back, if the row is still in view.
            target = known(path, from: place)
        }
        guard let target else { outline.deselectAll(nil); return }
        guard arriving else {
            let row = outline.row(forItem: target)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
            return
        }
        shownPath = path
        // Where the row is on screen now, so folding something above it does not move it.
        let shownRow = outline.row(forItem: target)
        let held: CGFloat? = shownRow >= 0 && outline.visibleRect.intersects(outline.rect(ofRow: shownRow))
            ? outline.rect(ofRow: shownRow).minY - outline.visibleRect.minY : nil
        expand(target)
        let kept = chain(from: target)
        func stays(_ n: Node) -> Bool { kept.contains { $0 === n } }
        for n in autoExpanded.reversed() where !stays(n) { outline.collapseItem(n) }
        autoExpanded.removeAll { !stays($0) }
        let row = outline.row(forItem: target)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        if let held { outline.scroll(NSPoint(x: 0, y: outline.rect(ofRow: row).minY - held)) }
        if outline.visibleRect.height >= TreeText.rowHeight {
            outline.scrollRowToVisible(row)
        } else {
            // At launch the sidebar has no height yet, and scrolling now would put the row at the
            // very top with the places above it out of sight. Wait until it has been laid out.
            DispatchQueue.main.async { [weak outline] in
                guard let outline, outline.selectedRow >= 0 else { return }
                outline.scrollRowToVisible(outline.selectedRow)
            }
        }
    }

    private var trashNode: Node? {
        groups.lazy.flatMap { $0.children ?? [] }.first { $0.symbol == "trash" }
    }

    private var settled = false

    /// The list starts at its top the first time it has a size (it could come up
    /// scrolled to its end when it is taller than the sidebar), with the open place in view.
    override func layout() {
        super.layout()
        guard !settled, window != nil, firstScroll.frame.height > 50 else { return }
        settled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.firstScroll.contentView.scroll(to: .zero)
            self.firstScroll.reflectScrolledClipView(self.firstScroll.contentView)
            if self.outline.selectedRow >= 0 { self.outline.scrollRowToVisible(self.outline.selectedRow) }
        }
    }

    /// Highlights a row of the first column.
    private func select(_ node: Node) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    private func isAncestorOrSelf(_ a: String, of path: String) -> Bool {
        a == "/" || path == a || path.hasPrefix(a + "/")
    }

    private func expand(_ n: Node) {
        guard outlineView(outline, isItemExpandable: n), !outline.isItemExpanded(n) else { return }
        outline.expandItem(n)
        autoExpanded.append(n)
    }

    /// The row for `path` under `root`, as far as it is listed; opens nothing.
    private func known(_ path: String, from root: Node) -> Node? {
        var node = root
        let rest = root.path == "/" ? path : String(path.dropFirst(root.path.count))
        for comp in rest.split(separator: "/") {
            guard let child = node.children?.first(where: { $0.name == comp }) else { return nil }
            node = child
        }
        return node
    }

    /// Walks down to `path` from its place.
    ///
    /// Only walks through folders whose subfolders are already known. When
    /// it reaches one that isn't, it has the rest of the way listed in the
    /// background and reports `complete: false`.
    private func reveal(_ path: String, from root: Node) -> (node: Node?, complete: Bool) {
        var node = root
        let rest = root.path == "/" ? path : String(path.dropFirst(root.path.count))
        let comps = rest.split(separator: "/").map(String.init)
        for (i, comp) in comps.enumerated() {
            if node.children == nil, !loadChain(from: node, through: Array(comps[i...]), to: path) {
                return (node, false)
            }
            guard let child = node.children?.first(where: { $0.name == comp }) else { return (node, true) }
            uncut(node, for: child)
            expand(node)
            node = child
        }
        // The folder itself is about to be expanded: have its subfolders ready.
        if node.children == nil, !loadChain(from: node, through: [], to: path) {
            return (node, false)
        }
        return (node, true)
    }

    // MARK: Listing subfolders (always in the background)

    /// Concurrent, so one slow folder (a network drive, a privacy prompt)
    /// never holds up the rest of the tree.
    private let listQueue = DispatchQueue(label: "app.filofinder.tree-list", qos: .userInitiated, attributes: .concurrent)
    /// The folder `loadChain` is working towards, so repeated `update`
    /// calls don't start the same work again.
    private var chainTarget: String?
    /// Launch only: how long `update` may wait for the listings it needs,
    /// so the tree is built once, already open at the first folder, and
    /// not built collapsed and then rebuilt a moment later.
    var waitForListings: TimeInterval = 0

    private static func subfolders(_ path: String) -> [String] {
        (try? listSubfolders(path: path, showHidden: false)) ?? []
    }

    private func makeChildren(_ names: [String], of node: Node, keeping old: [Node] = []) -> [Node] {
        names.map { name in
            old.first { $0.name == name } ?? Node(path: (node.path as NSString).appendingPathComponent(name), name: name)
        }
    }

    /// Lists `node` and each folder below it on the way to `path` in one
    /// background pass, then fills them in and updates the highlight.
    /// Returns true if the listings were filled in before returning
    /// (launch only, see `waitForListings`); the caller carries on.
    @discardableResult
    private func loadChain(from node: Node, through comps: [String], to path: String) -> Bool {
        guard chainTarget != path else { return false }
        chainTarget = path
        let start = node.path
        var levels: [[String]] = []     // written by the background block before `ready` is signalled
        var filled = false              // main thread only
        let ready = DispatchSemaphore(value: 0)
        let fill = { [weak self] in
            guard let self, !filled else { return }
            filled = true
            if self.chainTarget == path { self.chainTarget = nil }
            var n = node
            for (i, names) in levels.enumerated() {
                if n.children == nil { n.children = self.makeChildren(names, of: n) }
                guard i < comps.count, let next = n.children?.first(where: { $0.name == comps[i] }) else { break }
                n = next
            }
        }
        listQueue.async { [weak self] in
            var found = [Self.subfolders(start)]
            var current = start
            for comp in comps {
                guard found[found.count - 1].contains(comp) else { break }
                current = (current as NSString).appendingPathComponent(comp)
                found.append(Self.subfolders(current))
            }
            levels = found
            ready.signal()
            DispatchQueue.main.async {
                guard !filled else { return }
                fill()
                self?.reloadKeepingHighlight(node)
            }
        }
        if waitForListings > 0, ready.wait(timeout: .now() + waitForListings) == .success {
            fill()
            reloadNode(node)
            return true
        }
        return false
    }

    /// Subfolders of a folder the user expanded by hand.
    private func loadChildren(of node: Node) {
        guard node.children == nil, !node.loading else { return }
        node.loading = true
        let path = node.path
        listQueue.async { [weak self] in
            let names = Self.subfolders(path)
            DispatchQueue.main.async {
                node.loading = false
                guard let self, node.children == nil else { return }
                node.children = self.makeChildren(names, of: node)
                self.reloadKeepingHighlight(node)
            }
        }
    }

    /// Rows were added under `node`; row numbers below it shift, so the
    /// highlight is put back on the open folder afterwards.
    private func reloadKeepingHighlight(_ node: Node) {
        reloadNode(node)
        update()
    }

    /// Re-lists every expanded folder (after copy/move/new folder), keeping
    /// existing nodes so expansion and selection survive. Only folders whose
    /// subfolders actually changed are redrawn.
    func refreshExpanded() {
        var expanded: [Node] = []
        func collect(_ n: Node) {
            guard let known = n.children else { return }
            expanded.append(n)
            for c in known where outline.isItemExpanded(c) { collect(c) }
        }
        for place in groups.flatMap({ $0.children ?? [] }) where !place.isVirtual && outline.isItemExpanded(place) { collect(place) }
        let paths = expanded.map(\.path)
        listQueue.async { [weak self] in
            let fresh = paths.map(Self.subfolders)
            DispatchQueue.main.async {
                guard let self else { return }
                for (node, names) in zip(expanded, fresh) {
                    let old = node.children ?? []
                    guard old.map(\.name) != names else { continue }
                    node.children = self.makeChildren(names, of: node, keeping: old)
                    self.reloadNode(node)
                }
                self.update()
            }
        }
    }

    /// What is known now; a folder not listed yet shows no rows until its
    /// background listing arrives.
    private func children(of node: Node) -> [Node] {
        if let c = node.children { return c }
        loadChildren(of: node)
        return []
    }

    // MARK: Outline data

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return groups.count }
        return node.isGroup ? (node.children?.count ?? 0) : rows(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return groups[index] }
        return node.isGroup ? node.children![index] : rows(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        if node.isGroup { return true }
        // Storage, the Trash, tags and the like hold no folders.
        if node.isVirtual || node.symbol == "trash" { return false }
        // Unknown until listed; the chevron disappears once found empty.
        return node.children.map { !$0.isEmpty } ?? true
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        AppTheme.isStyled ? GlassRowView() : nil
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? Node)?.isGroup == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Node)?.isGroup != true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        if node.isGroup {
            let cell = outlineView.makeView(withIdentifier: .init("group"), owner: self) as? NSTableCellView ?? makeGroupCell()
            cell.textField?.font = .systemFont(ofSize: TreeText.size - 1.5, weight: .semibold)
            cell.textField?.stringValue = node.name
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: TreeCell.id, owner: self) as? TreeCell ?? TreeCell()
        let isMore = node.path.hasPrefix("more:")
        let total = isMore ? (outlineView.parent(forItem: node) as? Node)?.children?.count ?? 0 : 0
        cell.textField?.stringValue = isMore ? "Show all \(total)" : node.name
        cell.faded = isMore
        if let tagColor = Tags.tag(fromPath: node.path).flatMap(Tags.color(named:)) {
            // Pre-coloured (non-template) dot: the sidebar style would recolour a template image.
            let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: node.name)?
                .withSymbolConfiguration(.init(pointSize: TreeText.size - 1.5, weight: .regular).applying(.init(paletteColors: [tagColor])))
            dot?.isTemplate = false
            cell.imageView?.image = dot
            cell.imageView?.contentTintColor = nil
        } else {
            // Each place has its own colour; subfolders inherit it (Downloads → green…).
            // Muted: top-level places get a soft tint; subfolders an even softer outline.
            let sub = node.symbol == "folder"
            let glassIcon = AppTheme.isStyled ? GlassIcon.image(symbol: node.symbol, path: node.path, side: (TreeText.size * 1.5).rounded()) : nil
            cell.imageView?.image = glassIcon ?? PlaceColor.sidebarIcon(node.symbol, path: node.path, strength: sub ? 0.65 : 0.8, size: TreeText.size)
            cell.imageView?.contentTintColor = nil
        }
        // New Folder only where one can be made and makes sense: not on Storage, a drive's own
        // row, the Trash, a tag, a smart folder or a cloud account, nor in a folder that is not yours.
        let inLocations = isDisk(node)
        cell.offerNewFolder(in: node.isVirtual || inLocations || node.symbol == "trash" ? nil : node.path,
                            writable: node.writable) { [weak node] in node?.writable = $0 }
        // Night Glass: a folder's item count beside it (not drives, places with no folder, or the Trash).
        cell.count = AppTheme.isStyled && !node.isVirtual && node.symbol != "trash" && !inLocations && !SyncedFolder.holds(node.path) ? Icons.itemCount(node.path) : nil
        let offline = node.path.hasPrefix("drive:")
        cell.toolTip = offline ? "Not connected · " + IndexService.shared.lastSeenText(node.driveID ?? "") : isMore ? "Show every folder here" : node.path
        if let account = node.cloudID.flatMap({ CloudAccounts.shared.account($0) }) {
            cell.toolTip = [CloudProvider.named(account.provider).title, account.owner ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") + " · drop files here to upload"
        } else if node.cloudID == Google.all {
            cell.toolTip = "How much room your Google accounts have, and what takes it · files dropped here go to the one with the most space"
        } else if node.path == "cloud:add" {
            cell.toolTip = "Connect Google Drive, Cloudflare R2, Backblaze B2, another S3 service, or a WebDAV server"
        }
        // Drives show how full they are.
        let registry = DriveRegistry.shared
        let drive = node.path == "/" ? registry.drives.first { $0.kind == .startup } : node.driveID.flatMap { registry.drive($0) }
        if let drive, drive.capacity > 0 {
            cell.usage = CGFloat(drive.used) / CGFloat(drive.capacity)
            if !offline { cell.toolTip = "\(Storage.text(drive.available)) free of \(Storage.text(drive.capacity))" }
        } else {
            cell.usage = nil
        }
        cell.offline = offline
        cell.onNewFolder = { [weak self] in self?.fm.ops.newFolder(in: node.path) }
        // Synced folders are not looked into before the user opens them (macOS asks about that).
        let previewable = showPreviews && !node.isVirtual && node.symbol != "trash" && !SyncedFolder.holds(node.path)
        cell.setPreviews(previewable ? (node.previews ?? []) : [], size: previewSize)
        if previewable && node.previews == nil { loadPreviews(for: node) }
        return cell
    }

    private func makeGroupCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = .init("group")
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        text.font = .systemFont(ofSize: 11, weight: .semibold)
        text.textColor = .secondaryLabelColor
        cell.addSubview(text)
        cell.textField = text
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // Drop files onto any sidebar folder (Desktop, a drive, a subfolder…).
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let node = item as? Node, !node.isGroup else { return [] }
        // From one cloud account to another, or down into a folder here.
        if let drag = CloudDrag.from(info) {
            guard node.cloudID.map({ $0 != drag.account.id && $0 != Google.all }) ?? !node.isVirtual, node.symbol != "trash" else { return [] }
            outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        }
        // Onto a cloud account: upload. Other rows that are not folders take nothing.
        if node.cloudID != nil {
            outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return DragDrop.paths(from: info).isEmpty ? [] : .copy
        }
        guard !node.isVirtual else { return [] }
        outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return DragDrop.operation(for: info, into: node.path)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let node = item as? Node, !node.isGroup else { return false }
        if let drag = CloudDrag.from(info) {
            if let id = node.cloudID { fm.cloudPage.copy(drag, to: id) } else { fm.cloudPage.download(drag.entries, from: drag.account, into: node.path) }
            return true
        }
        if let id = node.cloudID {
            let paths = DragDrop.paths(from: info)
            guard !paths.isEmpty else { return false }
            fm.uploadToCloud(paths, account: id)
            return true
        }
        guard !node.isVirtual else { return false }
        return DragDrop.perform(info, into: node.path, fm: fm)
    }

    /// Test hook: simulates a real mouse click on `row` (in-process events,
    /// no accessibility permission needed).
    /// Test hook: selects `row` exactly as a click does (same delegate path).
    func debugClick(row: Int) {
        outline.selectRowIndexes([row], byExtendingSelection: false)
        #if DEBUG
        FileHandle.standardError.write(Data("[tree] selected row \(row) (\((outline.item(atRow: row) as? Node)?.path ?? "?"))\n".utf8))
        #endif
    }

    #if DEBUG
    /// Test hook: every row with its path; "*" marks the highlighted one.
    func debugRows() -> String {
        return (0..<outline.numberOfRows).map { row in
            let node = outline.item(atRow: row) as? Node
            return "\(row == outline.selectedRow ? "*" : " ")\(row) \(node?.isGroup == true ? "[\(node?.name ?? "")]" : node?.path ?? "?")"
        }.joined(separator: "\n")
    }
    #endif

    func outlineViewSelectionDidChange(_ notification: Notification) {
        #if DEBUG
        FileHandle.standardError.write(Data("[tree] selectionDidChange row=\(outline.selectedRow) syncing=\(isSyncing)\n".utf8))
        #endif
        guard !isSyncing, let view = notification.object as? NSOutlineView,
              let node = view.item(atRow: view.selectedRow) as? Node, !node.isGroup else { return }
        pickingClick = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp || $0.type == .leftMouseDown ? $0.eventNumber : nil }
        if node.path.hasPrefix("more:") {
            // "Show all": the rest of the branch, and the highlight back on the open folder.
            if let parent = view.parent(forItem: node) as? Node {
                parent.showAll = true
                reloadNode(parent)
            }
            update()
            return
        }
        if node.symbol == "trash" { fm.openTrash(nil); return }
        if node.path == "storage:" {
            fm.showStorage(nil)
            update()
            return
        }
        if node.path.hasPrefix("cloud:") {
            fm.showCloud(account: node.cloudID)
            update()
            return
        }
        if node.path.hasPrefix("drive:") {
            // A drive that is not plugged in: search what is remembered of it.
            if let id = node.driveID { fm.showSearch(drive: id) }
            update()
            return
        }
        if node.path.hasPrefix("smart:") {
            // A saved search opens the search panel; the highlight goes
            // back to the folder that is actually open.
            if let smart = SmartFolder(rawValue: String(node.path.dropFirst(6))) { fm.showSmartFolder(smart) }
            update()
            return
        }
        // The folder is shown under the place it was clicked in.
        anchor = chain(from: node).last
        anchorChosen = true
        // A click on a folder opens it in the tree, also when it is the one already showing.
        shownPath = nil
        // The folder of a Google account only holds "My Drive": that is what is meant.
        fm.navigate(to: SyncedFolder.landing(node.path))
        // Already open there: navigating changes nothing, so the highlight is put right here.
        update()
    }
}

/// The sidebar's outline. ⌘A always means "select every file in the open
/// folder", including right after a folder was clicked here.
final class TreeOutlineView: NSOutlineView {
    var onSelectAll: () -> Void = {}
    /// The context menu for a row, if it has one.
    var menuProvider: (Int) -> NSMenu? = { _ in nil }
    override func selectAll(_ sender: Any?) { onSelectAll() }

    /// Only places have an arrow. A folder inside one hangs on its branch line, and a click on
    /// it opens it.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        guard let node = item(atRow: row) as? TreeSidebar.Node, !node.isGroup, level(forRow: row) >= 2 else { return super.frameOfOutlineCell(atRow: row) }
        return .zero
    }

    /// Where a row's arrow is, also for a row that does not show one.
    func arrowFrame(atRow row: Int) -> NSRect { frameOfOutlineCell(atRow: row) }

    /// Branches: a line runs down from each open folder, and curves off to each folder inside it,
    /// so what belongs to what can be seen at a glance.
    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        guard numberOfRows > 0 else { return }
        // Each open folder, with the rows of the folders directly inside it.
        var open: [(row: Int, level: Int, twigs: [Int])] = []
        var branches: [(from: Int, twigs: [Int])] = []
        for row in 0..<numberOfRows {
            let level = self.level(forRow: row)
            while let last = open.last, level <= last.level {
                open.removeLast()
                if !last.twigs.isEmpty { branches.append((last.row, last.twigs)) }
            }
            if !open.isEmpty, level == open[open.count - 1].level + 1 { open[open.count - 1].twigs.append(row) }
            if let node = item(atRow: row) as? TreeSidebar.Node, !node.isGroup, isItemExpanded(node) { open.append((row, level, [])) }
        }
        for last in open where !last.twigs.isEmpty { branches.append((last.row, last.twigs)) }
        (AppTheme.isFilo ? Filo.ink.withAlphaComponent(0.8) : NSColor.labelColor.withAlphaComponent(0.22)).setStroke()
        let bend: CGFloat = 6
        for branch in branches {
            let arrow = super.frameOfOutlineCell(atRow: branch.from)
            guard arrow.width > 0, let lastTwig = branch.twigs.last else { continue }
            let x = (arrow.midX - 0.5).rounded() + 0.5
            let top = rect(ofRow: branch.from).maxY - 2, bottom = rect(ofRow: lastTwig).midY
            guard NSRect(x: x - 1, y: top, width: bounds.width, height: bottom - top + 1).intersects(clipRect) else { continue }
            let path = NSBezierPath()
            path.lineWidth = AppTheme.isFilo ? 1.6 : 1.2
            path.lineCapStyle = .round
            path.move(to: NSPoint(x: x, y: top))
            path.line(to: NSPoint(x: x, y: bottom - bend))
            for twig in branch.twigs {
                let y = (rect(ofRow: twig).midY).rounded() + 0.5
                path.move(to: NSPoint(x: x, y: y - bend))
                path.curve(to: NSPoint(x: x + bend, y: y), controlPoint1: NSPoint(x: x, y: y - bend * 0.4), controlPoint2: NSPoint(x: x + bend * 0.4, y: y))
                // Up to the folder's icon, where its name begins.
                path.line(to: NSPoint(x: max(frameOfCell(atColumn: 0, row: twig).minX - 3, x + bend), y: y))
            }
            path.stroke()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? menuProvider(row) : nil
    }
}

/// Tree row: icon, name, folder-preview thumbnails and captools' hover-only
/// "New Folder" button.
///
/// Laid out by hand, with no constraints: a tree shows dozens of these at
/// launch and builds more with every expansion, and the constraint solver
/// was most of the cost of a row. The button and the thumbnails are only
/// created for rows that need them.
final class TreeCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("node")

    var onNewFolder: (() -> Void)?
    /// The folder the New Folder button would make a folder in (nil: no button on this row).
    private var newFolderPath: String?
    private var writable: Bool?
    private var noteWritable: ((Bool) -> Void)?
    private var hovering = false

    func offerNewFolder(in path: String?, writable: Bool?, found: @escaping (Bool) -> Void) {
        newFolderPath = path
        self.writable = writable
        noteWritable = found
        showAddButton()
    }

    private func showAddButton() {
        guard hovering, let path = newFolderPath else { addButton?.isHidden = true; return }
        guard let writable else {
            // Asked once per folder, off the main thread (a network drive can be slow to answer).
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = access(path, W_OK) == 0
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.newFolderPath == path else { return }
                    self.writable = ok
                    self.noteWritable?(ok)
                    self.showAddButton()
                }
            }
            return
        }
        guard writable else { addButton?.isHidden = true; return }
        if addButton == nil {
            let b = UI.iconButton("folder.badge.plus", "New Folder", target: self, action: #selector(add), size: 20)
            b.isBordered = false
            // Placed by `layout`, like everything else in the row.
            b.removeConstraints(b.constraints)
            b.translatesAutoresizingMaskIntoConstraints = true
            addSubview(b)
            addButton = b
            needsLayout = true
        }
        addButton?.isHidden = false
    }
    /// A drive's row: how full it is (0…1), drawn as a thin bar under the name.
    var usage: CGFloat? {
        didSet {
            guard usage != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }
    private let label = NSTextField(labelWithString: "")
    /// Night Glass: how many items the folder holds, in a small badge at the right.
    private let badge = NSTextField(labelWithString: "")
    var count: Int? {
        didSet {
            guard count != oldValue else { return }
            badge.stringValue = count.map { $0 > 999 ? "999+" : "\($0)" } ?? ""
            badge.isHidden = count == nil
            needsLayout = true
        }
    }
    private let icon = NSImageView()
    /// Made the first time the pointer enters the row.
    private var addButton: NSButton?
    private var thumbs: [TreeThumb] = []
    private var shownPreviews: [String] = []
    private var shownSize: CGFloat = 0
    private var tracking: NSTrackingArea?

    private var shownTextSize: CGFloat = 0
    private var labelHeight: CGFloat = 16
    /// Takes the sidebar's text size (it can change while the row is on screen).
    private func applyTextSize() {
        let size = TreeText.size
        guard size != shownTextSize else { return }
        shownTextSize = size
        let font = NSFont.systemFont(ofSize: size)
        label.font = font
        labelHeight = ceil(NSLayoutManager().defaultLineHeight(for: font)) + 1
        icon.symbolConfiguration = .init(pointSize: size, weight: .regular)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        label.lineBreakMode = .byTruncatingMiddle
        icon.unregisterDraggedTypes() // drops go to the outline row
        applyTextSize()
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        addSubview(label)
        badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .center
        badge.alignment = .right
        badge.textColor = .tertiaryLabelColor
        badge.isHidden = true
        addSubview(badge)
        textField = label
        imageView = icon
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Folder preview thumbnails (captools tree previews).
    func setPreviews(_ paths: [String], size: CGFloat) {
        guard paths != shownPreviews || size != shownSize else { return }
        shownPreviews = paths
        shownSize = size
        thumbs.forEach { $0.removeFromSuperview() }
        thumbs = paths.map { TreeThumb(path: $0, size: size) }
        thumbs.forEach(addSubview)
        needsLayout = true
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }

    // [icon] name ………… [thumbs] [new-folder button]
    override func layout() {
        super.layout()
        applyTextSize()
        let h = bounds.height
        func centred(_ side: CGFloat) -> CGFloat { ((h - side) / 2).rounded() }
        // Room for the symbol at this size; wide ones (a drive, a cloud) are not squeezed.
        let side = (shownTextSize * 1.5).rounded()
        icon.frame = NSRect(x: 1, y: centred(side), width: side, height: side)
        // Room for the button is kept whether or not it exists yet, so
        // nothing moves when it appears.
        var right = bounds.width - 4 - 20
        addButton?.frame = NSRect(x: right, y: centred(16), width: 20, height: 16)
        right -= 2
        if !badge.isHidden {
            // A plain number at the row's edge, where the New Folder button comes on hover.
            let w = ceil(badge.attributedStringValue.size().width) + 4
            badge.frame = NSRect(x: bounds.width - 6 - w, y: centred(14), width: w, height: 14)
            right = thumbs.isEmpty ? badge.frame.minX - 4 : min(right, badge.frame.minX - 4)
        }
        // A drive's name sits a little higher, above its bar.
        let x = 5 + side
        // The name comes first: only as many pictures as leave it whole.
        let free = right - x - ceil(label.intrinsicContentSize.width) - 4
        let fitting = min(thumbs.count, max(0, Int((free / (shownSize + 3)).rounded(.down))))
        for (i, thumb) in thumbs.enumerated() { thumb.isHidden = i >= fitting }
        for thumb in thumbs.prefix(fitting).reversed() {
            thumb.frame = NSRect(x: right - shownSize, y: centred(shownSize), width: shownSize, height: shownSize)
            right -= shownSize + 3
        }
        if fitting > 0 { right -= 3 }
        label.frame = NSRect(x: x, y: centred(labelHeight) + (usage == nil ? 0 : AppTheme.isFilo ? 3 : 2), width: max(0, right - x), height: labelHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let usage else { return }
        let track = NSRect(x: label.frame.minX + 1, y: AppTheme.isFilo ? 4 : 2, width: min(96, max(20, bounds.width - 24 - 30)), height: 2.5)
        NSColor.labelColor.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.25, yRadius: 1.25).fill()
        var fill = track
        fill.size.width = max(2.5, track.width * min(1, usage))
        // Nearly full is worth a glance.
        (usage > 0.9 ? NSColor.systemOrange : NSColor.secondaryLabelColor).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 1.25, yRadius: 1.25).fill()
    }

    @objc private func add() { onNewFolder?() }

    /// Selected row: icon and text at full strength; otherwise a soft grey icon.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            guard imageView?.image?.isTemplate != false else { return } // keep tag dots coloured
            imageView?.contentTintColor = backgroundStyle == .emphasized ? .labelColor : .secondaryLabelColor
        }
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        showAddButton()
        badge.alphaValue = newFolderPath != nil && writable != false ? 0 : 1
        applyStrength(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        addButton?.isHidden = true
        badge.alphaValue = 1
        applyStrength(animated: true)
    }

    /// A drive that is not plugged in.
    var offline = false { didSet { if offline != oldValue { applyStrength(animated: false) } } }
    /// Outside the branch in focus: quieter until the pointer comes to it.
    var faded = false { didSet { if faded != oldValue { applyStrength(animated: true) } } }

    private func applyStrength(animated: Bool) {
        let alpha: CGFloat = offline ? 0.55 : faded && !hovering ? 0.42 : 1
        guard alphaValue != alpha else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = alpha }
        } else {
            alphaValue = alpha
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
        newFolderPath = nil
        addButton?.isHidden = true
        badge.alphaValue = 1
        faded = false
    }

    #if DEBUG
    /// Test hook: what the pointer resting on this row would offer (after the lookup).
    func debugHover() { hovering = true; showAddButton() }
    var debugAddShown: Bool { addButton?.isHidden == false }
    #endif
}

/// One small folder-preview thumbnail; hovering shows a large preview.
final class TreeThumb: NSImageView {
    private let path: String
    private var popover: NSPopover?

    init(path: String, size: CGFloat) {
        self.path = path
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        unregisterDraggedTypes() // drops go to the outline row
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        setFrameSize(NSSize(width: size, height: size)) // positioned by TreeCell.layout
        toolTip = (path as NSString).lastPathComponent
        ThumbnailLoader.shared.load(path, pixels: Int(size * 2)) { [weak self] img in
            if let img { self?.image = img; return }
            // Formats ImageIO can't decode (SVG…): Quick Look renders them.
            ThumbnailLoader.shared.loadQuickLook(path, side: size, scale: 2) { self?.image = $0 }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.frame = NSRect(x: 0, y: 0, width: 224, height: 224)
        let label = NSTextField(labelWithString: (path as NSString).lastPathComponent)
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 8, y: 4, width: 224, height: 14)
        view.frame.origin = NSPoint(x: 8, y: 22)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 252))
        content.addSubview(view)
        content.addSubview(label)
        let vc = NSViewController()
        vc.view = content
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .semitransient
        p.animates = false
        p.show(relativeTo: bounds, of: self, preferredEdge: .maxX)
        popover = p
        let path = self.path
        ThumbnailLoader.shared.load(path, pixels: 448) { img in
            if let img { view.image = img; return }
            ThumbnailLoader.shared.loadQuickLook(path, side: 224, scale: 2) { view.image = $0 }
        }
    }

    override func mouseExited(with event: NSEvent) {
        popover?.close()
        popover = nil
    }
}

/// The size of the names in the sidebar: set once, kept between launches.
enum TreeText {
    static let range: ClosedRange<CGFloat> = 10...18
    static let usual: CGFloat = 12.5
    static var size: CGFloat {
        get { min(max(CGFloat(UserDefaults.standard.object(forKey: "treeTextSize") as? Double ?? 12.5), range.lowerBound), range.upperBound) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "treeTextSize") }
    }
    static var rowHeight: CGFloat { ceil(size * 1.92) }
}

/// The highlighted row in a theme of its own: a soft rounded piece of glass, or in Filo a white plate with the black outline.
final class GlassRowView: NSTableRowView {
    override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
    override var isEmphasized: Bool { get { false } set {} }

    // Drawn here, as part of the row's background: the system's own highlight is turned off in
    // Night Glass, since with the sidebar in use it paints the accent colour over the glass.
    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let r = bounds.insetBy(dx: 6, dy: 1)
        if AppTheme.isFilo {
            let plate = NSBezierPath(roundedRect: r.insetBy(dx: Filo.line / 2, dy: Filo.line / 2), xRadius: 9, yRadius: 9)
            Filo.white.setFill()
            plate.fill()
            Filo.ink.setStroke()
            plate.lineWidth = Filo.line
            plate.stroke()
            return
        }
        NSColor.white.withAlphaComponent(0.1).setFill()
        let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        path.fill()
        NSColor.white.withAlphaComponent(0.08).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// The open place's row, pinned over the top of the sidebar's list.
final class PinnedPlace: NSVisualEffectView {
    var onClose: () -> Void = {}
    var onJump: () -> Void = {}
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let shade = NSView()

    init() {
        super.init(frame: .zero)
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        shade.wantsLayer = true
        shade.autoresizingMask = [.width, .height]
        addSubview(shade)
        let close = UI.iconButton("chevron.down", "Close this folder", target: self, action: #selector(close), size: 20)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        count.textColor = .tertiaryLabelColor
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([close, icon, label, gap, count], spacing: 5)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 3), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor), line.heightAnchor.constraint(equalToConstant: 1),
        ])
        toolTip = "Back to the top of this folder"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(name: String, icon image: NSImage?, count items: Int?, glass: Bool) {
        label.stringValue = name
        label.font = .systemFont(ofSize: TreeText.size, weight: .semibold)
        icon.image = image
        count.stringValue = items.map { $0 > 999 ? "999+" : "\($0)" } ?? ""
        shade.layer?.backgroundColor = glass ? (AppTheme.isFilo ? Filo.blush : NSColor(srgbRed: 0.07, green: 0.07, blue: 0.085, alpha: 0.9)).cgColor : nil
    }

    @objc private func close() { onClose() }
    override func mouseDown(with event: NSEvent) { onJump() }
}
