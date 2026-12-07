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
        /// Not a folder on disk: a tag's results or a saved search.
        var isVirtual: Bool {
            path.hasPrefix("tag:") || path.hasPrefix("smart:") || path.hasPrefix("drive:") || path == "storage:" || path.hasPrefix("cloud:")
        }
        /// The cloud account this row stands for, if any.
        var cloudID: String? { path.hasPrefix("cloud:") && path != "cloud:add" ? String(path.dropFirst(6)) : nil }
        /// The drive this row stands for (Locations), if any.
        var driveID: String?
        /// First few images inside (folder previews); nil until looked up.
        var previews: [String]?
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
    private let backdrop = BackdropView(inSidebar: true)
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
    func debugExpand(_ path: String) { if let n = debugNode(path) { outline.expandItem(n) } }
    func debugIsExpanded(_ path: String) -> Bool { debugNode(path).map { outline.isItemExpanded($0) } ?? false }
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
        let refresh = UI.iconButton("arrow.clockwise", "Refresh tree", target: self, action: #selector(refreshTree), size: 22)
        let newFolder = UI.iconButton("folder.badge.plus", "New Folder", target: fm,
                                      action: #selector(FileManagerWindowController.newFolder(_:)), size: 22)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([title, spacer, smallerButton, largerButton, previewsButton, refresh, newFolder], spacing: 2)

        let column = NSTableColumn(identifier: .init("tree"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .small
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 12
        outline.dataSource = self
        outline.delegate = self
        outline.onSelectAll = { [weak fm] in fm?.selectAllItems(nil) }
        outline.backgroundColor = .clear
        outline.registerForDraggedTypes([.fileURL])
        outline.draggingDestinationFeedbackStyle = .sourceList
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // The user's picture, if it runs behind the tree too.
        addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor), backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addSubview(header)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        outline.menuProvider = { [weak self] row in self?.menu(forRow: row) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildGroups() {
        let home = Tab.home
        let fmgr = FileManager.default
        var favorites = [Node(path: home, name: NSUserName(), symbol: "house")]
        for (folder, symbol) in [("Desktop", "menubar.dock.rectangle"), ("Documents", "doc"), ("Downloads", "arrow.down.circle"),
                                 ("Pictures", "photo"), ("Movies", "film"), ("Music", "music.note")] {
            let p = (home as NSString).appendingPathComponent(folder)
            if fmgr.fileExists(atPath: p) { favorites.append(Node(path: p, name: folder, symbol: symbol)) }
        }
        favorites.insert(Node(path: "/Applications", name: "Applications", symbol: "square.grid.3x3"), at: 1)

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
        cloud.append(Node(path: "cloud:add", name: "Add Cloud Storage…", symbol: "plus.circle", children: []))
        groups = [
            Node(path: "", name: "Favorites", isGroup: true, children: favorites),
            Node(path: "", name: "Locations", isGroup: true, children: locations),
            Node(path: "", name: "Cloud", isGroup: true, children: cloud),
            Node(path: "", name: "Smart Folders", isGroup: true, children: smart),
            Node(path: "", name: "Tags", isGroup: true, children: tags),
        ]
        building = true
        outline.reloadData()
        // Sections the user closed stay closed, also the next time the app opens.
        let closed = Set(UserDefaults.standard.stringArray(forKey: Self.closedKey) ?? [])
        groups.filter { !closed.contains($0.name) }.forEach { outline.expandItem($0) }
        building = false
    }

    private var building = false
    private static let closedKey = "treeClosedSections"

    func outlineViewItemDidCollapse(_ notification: Notification) { noteSection(notification, closed: true) }

    func outlineViewItemDidExpand(_ notification: Notification) {
        noteSection(notification, closed: false)
        // A folder opened by hand closes the others beside it, so the tree shows one branch at
        // a level and stays short. The branch holding the open folder is never closed.
        guard !isSyncing, !building, let node = notification.userInfo?["NSObject"] as? Node, !node.isGroup,
              let parent = outline.parent(forItem: node) as? Node else { return }
        let here = fm.activeTab.path
        let others = (parent.children ?? []).filter { other in
            other !== node && !other.isVirtual && outline.isItemExpanded(other) && !(here == other.path || here.hasPrefix(other.path == "/" ? "/" : other.path + "/"))
        }
        guard !others.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSyncing = true
            others.forEach { self.outline.collapseItem($0) }
            self.isSyncing = false
        }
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
        let shown = groups.first { $0.name == "Cloud" }?.children?.compactMap { n in n.cloudID.map { $0 + n.name } } ?? []
        guard shown != CloudAccounts.shared.accounts.map({ $0.id + $0.name }) else { return }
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
        previewsButton.contentTintColor = showPreviews ? .controlAccentColor : nil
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

    /// captools-style: the disk tree opens down to the current folder, and
    /// that folder is expanded to show its subfolders.
    func update() {
        let path = fm.activeTab.path
        isSyncing = true
        defer { isSyncing = false }
        if Tags.tag(fromPath: path) != nil,
           let node = groups.first(where: { $0.name == "Tags" })?.children?.first(where: { $0.path == path }) {
            outline.selectRowIndexes([outline.row(forItem: node)], byExtendingSelection: false)
            return
        }
        // The Trash is its own row. Its folder sits inside the home folder,
        // so without this the highlight would land on the Home row.
        if fm.activeTab.isTrash, let node = trashNode {
            select(node)
            return
        }
        // The same folder can be listed twice (Documents under Favorites and
        // again under the home row). If the highlighted row already is the
        // open folder, it stays there; it must not jump to the other copy.
        let current = outline.item(atRow: outline.selectedRow) as? Node
        let keep = current.flatMap { !$0.isGroup && $0 !== trashNode && $0.path == path ? $0 : nil }
        for n in autoExpanded.reversed() where !isAncestorOrSelf(n.path, of: path) {
            outline.collapseItem(n)
        }
        autoExpanded.removeAll { !isAncestorOrSelf($0.path, of: path) }
        var target = keep
        if target == nil {
            let found = reveal(path)
            // Part of the way down is still being listed; `update` runs
            // again when it arrives. Until then the highlight stays put.
            guard found.complete else { return }
            target = found.node
        }
        guard let target else { outline.deselectAll(nil); return }
        expand(target)
        select(target)
    }

    private var trashNode: Node? {
        groups.lazy.flatMap { $0.children ?? [] }.first { $0.symbol == "trash" }
    }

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
        guard !outline.isItemExpanded(n) else { return }
        outline.expandItem(n)
        autoExpanded.append(n)
    }

    /// Walks down to `path` from the closest starting point: the deepest
    /// Favorite containing it (Desktop, Documents…), else its volume. This
    /// keeps the tree shallow — no Macintosh HD › Users › you › … chains.
    ///
    /// Only walks through folders whose subfolders are already known. When
    /// it reaches one that isn't, it has the rest of the way listed in the
    /// background and reports `complete: false`.
    private func reveal(_ path: String) -> (node: Node?, complete: Bool) {
        let roots = groups.flatMap { $0.children ?? [] }
            .filter { !$0.isVirtual && $0.symbol != "trash" && isAncestorOrSelf($0.path, of: path) }
        // Deepest match wins; Favorites win ties (they're listed first).
        guard var node = roots.reduce(nil as Node?, { best, n in
            guard let best else { return n }
            return n.path.count > best.path.count ? n : best
        }) else { return (nil, true) }
        let rest = node.path == "/" ? path : String(path.dropFirst(node.path.count))
        let comps = rest.split(separator: "/").map(String.init)
        for (i, comp) in comps.enumerated() {
            if node.children == nil, !loadChain(from: node, through: Array(comps[i...]), to: path) {
                return (node, false)
            }
            guard let child = node.children?.first(where: { $0.name == comp }) else { return (node, true) }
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
            outline.reloadItem(node, reloadChildren: true)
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
        isSyncing = true
        outline.reloadItem(node, reloadChildren: true)
        isSyncing = false
        update()
    }

    /// Re-lists every expanded folder (after copy/move/new folder), keeping
    /// existing nodes so expansion and selection survive. Only folders whose
    /// subfolders actually changed are redrawn.
    func refreshExpanded() {
        var expanded: [Node] = []
        func collect(_ n: Node) {
            guard let known = n.children else { return }
            if !n.isGroup, n.symbol != "trash", !n.isVirtual { expanded.append(n) }
            for c in known where outline.isItemExpanded(c) { collect(c) }
        }
        groups.forEach(collect)
        let paths = expanded.map(\.path)
        listQueue.async { [weak self] in
            let fresh = paths.map(Self.subfolders)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSyncing = true
                for (node, names) in zip(expanded, fresh) {
                    let old = node.children ?? []
                    guard old.map(\.name) != names else { continue }
                    node.children = self.makeChildren(names, of: node, keeping: old)
                    self.outline.reloadItem(node, reloadChildren: true)
                }
                self.isSyncing = false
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
        return children(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return groups[index] }
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        if node.isGroup { return true }
        // Unknown until listed; the chevron disappears once found empty.
        return node.children.map { !$0.isEmpty } ?? true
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
        cell.textField?.stringValue = node.name
        if let tagColor = Tags.tag(fromPath: node.path).flatMap(Tags.color(named:)) {
            // Pre-coloured (non-template) dot: the sidebar style would recolour a template image.
            let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: node.name)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular).applying(.init(paletteColors: [tagColor])))
            dot?.isTemplate = false
            cell.imageView?.image = dot
            cell.imageView?.contentTintColor = nil
        } else {
            // Each place has its own colour; subfolders inherit it (Downloads → green…).
            // Muted: top-level places get a soft tint; subfolders an even softer outline.
            let sub = node.symbol == "folder"
            cell.imageView?.image = PlaceColor.sidebarIcon(node.symbol, path: node.path, strength: sub ? 0.65 : 0.8)
            cell.imageView?.contentTintColor = nil
        }
        cell.canAddFolder = !node.isVirtual
        let offline = node.path.hasPrefix("drive:")
        cell.toolTip = offline ? "Not connected · " + IndexService.shared.lastSeenText(node.driveID ?? "") : node.path
        if let account = node.cloudID.flatMap({ CloudAccounts.shared.account($0) }) {
            cell.toolTip = CloudProvider.named(account.provider).title + " · drop files here to upload"
        } else if node.path == "cloud:add" {
            cell.toolTip = "Connect Cloudflare R2, Backblaze B2, another S3 service, or a WebDAV server"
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
        cell.alphaValue = offline ? 0.55 : 1
        cell.onNewFolder = { [weak self] in self?.fm.ops.newFolder(in: node.path) }
        let previewable = showPreviews && !node.isVirtual && node.symbol != "trash"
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
        (0..<outline.numberOfRows).map { row in
            let node = outline.item(atRow: row) as? Node
            return "\(row == outline.selectedRow ? "*" : " ")\(row) \(node?.isGroup == true ? "[\(node?.name ?? "")]" : node?.path ?? "?")"
        }.joined(separator: "\n")
    }
    #endif

    func outlineViewSelectionDidChange(_ notification: Notification) {
        #if DEBUG
        FileHandle.standardError.write(Data("[tree] selectionDidChange row=\(outline.selectedRow) syncing=\(isSyncing)\n".utf8))
        #endif
        guard !isSyncing, let node = outline.item(atRow: outline.selectedRow) as? Node, !node.isGroup else { return }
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
        fm.navigate(to: node.path)
    }
}

/// The sidebar's outline. ⌘A always means "select every file in the open
/// folder", including right after a folder was clicked here.
final class TreeOutlineView: NSOutlineView {
    var onSelectAll: () -> Void = {}
    /// The context menu for a row, if it has one.
    var menuProvider: (Int) -> NSMenu? = { _ in nil }
    override func selectAll(_ sender: Any?) { onSelectAll() }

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
    var canAddFolder = true {
        didSet { addButton?.isEnabled = canAddFolder }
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
        let side = (shownTextSize * 1.28).rounded()
        icon.frame = NSRect(x: 2, y: centred(side), width: side, height: side)
        // Room for the button is kept whether or not it exists yet, so
        // nothing moves when it appears.
        var right = bounds.width - 4 - 20
        addButton?.frame = NSRect(x: right, y: centred(16), width: 20, height: 16)
        right -= 2
        for thumb in thumbs.reversed() {
            thumb.frame = NSRect(x: right - shownSize, y: centred(shownSize), width: shownSize, height: shownSize)
            right -= shownSize + 3
        }
        if !thumbs.isEmpty { right -= 3 }
        // A drive's name sits a little higher, above its bar.
        let x = 7 + side
        label.frame = NSRect(x: x, y: centred(labelHeight) + (usage == nil ? 0 : 2), width: max(0, right - x), height: labelHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let usage else { return }
        let track = NSRect(x: 24, y: 2, width: min(96, max(20, bounds.width - 24 - 30)), height: 2.5)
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
        if addButton == nil {
            let b = UI.iconButton("folder.badge.plus", "New Folder", target: self, action: #selector(add), size: 20)
            b.isBordered = false
            // Placed by `layout`, like everything else in the row.
            b.removeConstraints(b.constraints)
            b.translatesAutoresizingMaskIntoConstraints = true
            b.isEnabled = canAddFolder
            addSubview(b)
            addButton = b
            needsLayout = true
        }
        addButton?.isHidden = false
    }

    override func mouseExited(with event: NSEvent) { addButton?.isHidden = true }

    override func prepareForReuse() {
        super.prepareForReuse()
        addButton?.isHidden = true
    }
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
    static var size: CGFloat {
        get { min(max(CGFloat(UserDefaults.standard.object(forKey: "treeTextSize") as? Double ?? 12.5), range.lowerBound), range.upperBound) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "treeTextSize") }
    }
    static var rowHeight: CGFloat { ceil(size * 1.92) }
}
