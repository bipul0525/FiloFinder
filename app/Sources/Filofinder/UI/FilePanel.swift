import AppKit
import UniformTypeIdentifiers
import Quartz
import QuickLookThumbnailing

/// The main panel (captools MainPanel): grid or list of the active tab.
/// Both views ask the tab for visible rows only (the listing stays in Rust).
final class FilePanel: NSView {
    private unowned let fm: FileManagerWindowController
    let side: Side
    /// The tab this panel shows (left = tab-bar tab, right = split tab).
    private var tab: Tab { fm.tab(for: side) }
    let gridScroll = NSScrollView()
    let listScroll = NSScrollView()
    let grid = GridCollectionView()
    let list = ListTableView()
    private let layout = CaptoolsGridLayout()
    private let emptyLabel = UI.label("", size: 13, color: .tertiaryLabelColor)
    private let spinner = NSProgressIndicator()
    private var syncingSelection = false
    private lazy var accessView = AccessNeededView(fm: fm)
    /// Items the selection box currently covers / uncovers (not yet committed).

    init(fm: FileManagerWindowController, side: Side) {
        self.fm = fm
        self.side = side
        super.init(frame: .zero)
        buildGrid()
        buildList()
        emptyLabel.alignment = .center
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        // The user's picture, if they set one, sits behind both views.
        backdrop.onChange = { [weak self] on in self?.backdropChanged(on) }
        glassTint.wantsLayer = true
        NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.applyBackground() }
        for v in [glassTint, backdrop, gridScroll] as [NSView] {
            addSubview(v)
            pin(v)
        }
        addSubview(listScroll)
        listPins = pin(listScroll)
        addSubview(emptyLabel)
        addSubview(spinner)
        accessView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accessView)
        NSLayoutConstraint.activate([
            accessView.centerXAnchor.constraint(equalTo: centerXAnchor),
            accessView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
            accessView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
        backdrop.refresh()
        applyBackground()
        // The columns follow the width of the visible area. A change that comes while the
        // grid's own size stays put (the preview pane settling at launch) would otherwise
        // leave too few columns and empty space beside them.
        gridScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(gridAreaResized), name: NSView.frameDidChangeNotification, object: gridScroll.contentView)
        listScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listAreaResized), name: NSView.frameDidChangeNotification, object: listScroll.contentView)
        grid.onBoxSelect = { [weak self] info in self?.boxSelect(info, from: self?.grid) }
        list.onBoxSelect = { [weak self] info in self?.boxSelect(info, from: self?.list) }
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: gridScroll.contentView)
        gridScroll.contentView.postsBoundsChangedNotifications = true
        // Scrolling moves rows under a still pointer without any mouse
        // event, so the hover highlight is recomputed from the pointer.
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification,
                                               object: listScroll.contentView)
        listScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(tagColorsLoaded(_:)), name: Tags.colorsLoaded, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconsLoaded(_:)), name: Icons.loaded, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CloudBadge.changed, object: nil)
    }

    @discardableResult
    private func pin(_ v: NSView) -> [NSLayoutConstraint] {
        v.translatesAutoresizingMaskIntoConstraints = false
        let c = [v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                 v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor)]
        NSLayoutConstraint.activate(c)
        return c
    }

    // MARK: Column view

    /// The list's place when it fills the panel; in column view it is one of the columns.
    private var listPins: [NSLayoutConstraint] = []
    /// Built the first time column view is used.
    private var columns: ColumnsView?
    private var inColumns: Bool { columns.map { listScroll.isDescendant(of: $0) } ?? false }
    private var listHeader: NSTableHeaderView?
    var shownTab: Tab { tab }
    static func columnRowHeight(_ textSize: CGFloat) -> CGFloat { max(24, (ListCell.nameSize(textSize) * 1.4).rounded() + 8) }
    /// The background the columns paint, clear when a picture or glass shows behind them.
    var columnFill: NSColor { backdropOn || AppTheme.isStyled ? .clear : .controlBackgroundColor }

    /// Moves the list into the columns, or back to filling the panel.
    private func arrangeList() {
        let wanted = fm.viewMode == .columns
        columns?.isHidden = !wanted
        guard wanted != inColumns else { return }
        if wanted {
            let c = columns ?? {
                let c = ColumnsView(fm: fm, panel: self)
                addSubview(c, positioned: .above, relativeTo: gridScroll)
                pin(c)
                columns = c
                return c
            }()
            c.isHidden = false
            listHeader = list.headerView
            list.headerView = nil
            NSLayoutConstraint.deactivate(listPins)
            listScroll.translatesAutoresizingMaskIntoConstraints = true
            c.adopt(listScroll)
            layoutSubtreeIfNeeded()
        } else {
            listScroll.removeFromSuperview()
            addSubview(listScroll, positioned: .above, relativeTo: gridScroll)
            listPins = pin(listScroll)
            list.headerView = listHeader
            list.tableColumn(withIdentifier: .init("name"))?.width = 380
            columns?.empty()
            list.sizeToFit()
        }
        // Row views carry what the other view drew.
        list.reloadData()
    }

    func fitNameColumn(to width: CGFloat) {
        guard inColumns, let c = list.tableColumn(withIdentifier: .init("name")) else { return }
        let w = max(width - (fm.multiSelect ? 28 : 0) - 6, 50)
        if abs(c.width - w) > 0.5 { c.width = w }
    }

    func columnsTakeScroll(_ event: NSEvent) -> Bool { inColumns && columns?.takesScroll(event) == true }
    func stepColumn(into: Bool) -> Bool { inColumns && columns?.step(into: into) == true }

    /// A name cell of the list or of a column beside it.
    func fill(_ cell: ListCell, entry: EntryRow, path: String, inArchive: Bool) {
        cell.nameFontSize = ListCell.nameSize(fm.textSize)
        cell.path = path
        cell.tagColors = Tags.colorsFor(path)
        let icon = !inArchive && fm.loadsThumbnails(for: tab) ? Icons.icon(for: entry, path: path, pixels: 36) : Icons.icon(for: entry)
        cell.setName(displayName(entry, path: path), icon: icon, hidden: entry.hidden || fm.isCut(path))
        cell.setLeaving(fm.isLeaving(path))
        cell.setCloud(inArchive ? nil : CloudBadge.state(for: path))
        cell.setLeads(fm.viewMode == .columns && (entry.kind == .folder || !inArchive && Packed.opensLikeFolder && Packed.isArchive(path)))
    }
    #if DEBUG
    var debugColumns: ColumnsView? { inColumns ? columns : nil }
    #endif

    /// The list always shows all its columns: the name takes what the others leave. AppKit's own
    /// resizing keeps the first width when the window opens small, and Size ends up out of sight.
    @objc private func listAreaResized() {
        guard !inColumns, let name = list.tableColumn(withIdentifier: .init("name")) else { return }
        let width = listScroll.contentView.bounds.width
        guard width > 0, let last = list.tableColumns.lastIndex(where: { !$0.isHidden }) else { return }
        // Where the last column ends, as drawn: the table adds margins of its own.
        let room = max((name.width + width - list.rect(ofColumn: last).maxX).rounded(.down), 100)
        if abs(name.width - room) > 0.5 { name.width = room }
    }
    #if DEBUG
    /// How far the last column reaches past the list's edge (0 when everything is in view).
    var debugListOverhang: CGFloat {
        let last = list.tableColumns.lastIndex { !$0.isHidden } ?? 0
        return max(0, list.rect(ofColumn: last).maxX - listScroll.contentView.bounds.width)
    }
    #endif

    @objc private func gridAreaResized() {
        if abs(gridScroll.contentView.bounds.width - layout.preparedWidth) > 0.5 { layout.invalidateLayout() }
    }
    var debugGridFillsWidth: Bool {
        grid.layoutSubtreeIfNeeded()
        return abs(gridScroll.contentView.bounds.width - layout.preparedWidth) <= 0.5
    }

    private let backdrop = BackdropView()
    #if DEBUG
    var debugBackdropOn: Bool { !backdrop.isHidden && !gridScroll.drawsBackground && !listScroll.drawsBackground }
    var debugBackdropOpacity: Double { backdrop.debugOpacity }
    var debugBackdropSpansWindow: Bool { backdrop.layoutSubtreeIfNeeded(); return backdrop.debugSpansWindow }
    #endif

    /// With a picture behind, the views stop painting their own background.
    private func backdropChanged(_ on: Bool) {
        backdropOn = on
        applyBackground()
    }

    private var backdropOn = false
    /// A wash over the window's glass (Glass theme only).
    private let glassTint = NSView()
    #if DEBUG
    var debugGlassOn: Bool { !glassTint.isHidden && !gridScroll.drawsBackground }
    #endif

    /// The views paint their own background unless something shows behind them: the user's
    /// picture, or the window's glass.
    private func applyBackground() {
        let glass = AppTheme.isStyled
        let on = backdropOn || glass
        glassTint.isHidden = !AppTheme.isGlass
        glassTint.layer?.backgroundColor = AppTheme.fileTint.cgColor
        backdrop.needsDisplay = true
        let fill: NSColor = on ? .clear : .controlBackgroundColor
        grid.backgroundColors = [fill]
        gridScroll.drawsBackground = !on
        listScroll.drawsBackground = !on
        list.backgroundColor = fill
        columns?.paint(fill)
        gridScroll.needsDisplay = true
        listScroll.needsDisplay = true
    }

    /// Icons of folders and apps are read in the background; swap them in
    /// on the rows that are on screen.
    @objc private func iconsLoaded(_ note: Notification) {
        guard let paths = note.object as? Set<String> else { return }
        if inColumns { columns?.repaint() }
        if fm.viewMode == .grid {
            for case let tile as GridTile in grid.visibleItems() where paths.contains(tile.path) { tile.iconLoaded() }
        } else {
            let column = list.column(withIdentifier: .init("name"))
            guard column >= 0 else { return }
            let visible = list.rows(in: list.visibleRect)
            for row in visible.location..<NSMaxRange(visible) {
                guard let cell = list.view(atColumn: column, row: row, makeIfNecessary: false) as? ListCell,
                      paths.contains(cell.path), let icon = Icons.loadedIcon(cell.path) else { continue }
                cell.setIcon(icon)
            }
        }
    }

    @objc private func listScrolled() { list.updateHover() }

    /// How far files are on their way to the cloud was looked up: only the marks change.
    @objc private func cloudChanged(_ note: Notification) {
        // No list of paths: a folder may say something else because of what is in it.
        let paths = note.object as? Set<String>
        if inColumns { columns?.repaint() }
        if fm.viewMode == .grid {
            for case let tile as GridTile in grid.visibleItems() where paths?.contains(tile.path) ?? true { tile.setCloud(CloudBadge.state(for: tile.path)) }
        } else {
            let column = list.column(withIdentifier: .init("name"))
            guard column >= 0 else { return }
            let visible = list.rows(in: list.visibleRect)
            for row in visible.location..<NSMaxRange(visible) {
                guard let cell = list.view(atColumn: column, row: row, makeIfNecessary: false) as? ListCell, paths?.contains(cell.path) ?? true else { continue }
                cell.setCloud(CloudBadge.state(for: cell.path))
            }
        }
    }

    #if DEBUG
    /// Test hook: "name symbol" for each mark on screen.
    var debugClouds: [String] {
        if fm.viewMode == .grid { return grid.visibleItems().compactMap { ($0 as? GridTile).flatMap { t in t.debugCloud.map { (t.path as NSString).lastPathComponent + " " + $0 } } }.sorted() }
        let r = list.rows(in: list.visibleRect), column = list.column(withIdentifier: .init("name"))
        guard column >= 0 else { return [] }
        return (r.location..<NSMaxRange(r)).compactMap { (list.view(atColumn: column, row: $0, makeIfNecessary: false) as? ListCell).flatMap { c in c.debugCloud.map { (c.path as NSString).lastPathComponent + " " + $0 } } }.sorted()
    }
    #endif

    /// Tag colours are read in the background; paint them on the rows that
    /// are on screen once they arrive (rows off screen pick them up from the
    /// cache when they scroll in).
    @objc private func tagColorsLoaded(_ note: Notification) {
        guard let paths = note.object as? Set<String> else { return }
        if inColumns { columns?.repaint() }
        if fm.viewMode == .grid {
            for case let tile as GridTile in grid.visibleItems() where paths.contains(tile.path) {
                tile.setTagColors(Tags.colorsFor(tile.path))
            }
        } else {
            let column = list.column(withIdentifier: .init("name"))
            guard column >= 0 else { return }
            let visible = list.rows(in: list.visibleRect)
            for row in visible.location..<NSMaxRange(visible) {
                guard let cell = list.view(atColumn: column, row: row, makeIfNecessary: false) as? ListCell,
                      paths.contains(cell.path) else { continue }
                cell.setTagColors(Tags.colorsFor(cell.path))
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildGrid() {
        layout.zoom = fm.zoom
        layout.labelSize = fm.textSize
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.controlBackgroundColor] // Finder: white (light) / dark grey (dark)
        grid.register(GridTile.self, forItemWithIdentifier: GridTile.id)
        grid.fm = fm
        grid.side = side
        grid.registerForDraggedTypes([.fileURL, Packed.pasteboardType])
        grid.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        grid.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.drawsBackground = true
        gridScroll.backgroundColor = .controlBackgroundColor
        gridScroll.automaticallyAdjustsContentInsets = false
    }

    /// The sizes stand clear of the Preview tab at the window's edge.
    static let sizeInset: CGFloat = 20

    private func buildList() {
        let columns: [(String, String, CGFloat, SortField?)] = [
            ("check", "", 22, nil), ("name", "Name", 380, .name), ("modified", "Date Modified", 150, .modified),
            ("added", "Date Added", 150, .added), ("created", "Date Created", 150, .created),
            ("type", "Kind", 70, .kind), ("size", "Size", 80 + Self.sizeInset, .size),
        ]
        for (id, title, width, field) in columns {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            if id == "check" { c.minWidth = 22; c.maxWidth = 22 } else { c.minWidth = 50 }
            if id == "type" || id == "size" { c.headerCell.alignment = .right }
            if id == "size" {
                let edge = NSMutableParagraphStyle()
                edge.alignment = .right
                edge.tailIndent = -Self.sizeInset
                c.headerCell.attributedStringValue = NSAttributedString(string: title, attributes: [.paragraphStyle: edge, .font: c.headerCell.font ?? .systemFont(ofSize: 11), .foregroundColor: NSColor.headerTextColor])
            }
            if let field { c.sortDescriptorPrototype = NSSortDescriptor(key: field.key, ascending: !field.startsDescending) }
            c.isHidden = FilePanel.hiddenColumns.contains(id)
            list.addTableColumn(c)
        }
        list.style = .fullWidth
        list.rowHeight = 36
        list.intercellSpacing = NSSize(width: 6, height: 0)
        list.usesAlternatingRowBackgroundColors = false
        list.allowsMultipleSelection = true
        list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        list.dataSource = self
        list.delegate = self
        list.target = fm
        list.doubleAction = #selector(FileManagerWindowController.openClicked(_:))
        list.fm = fm
        list.side = side
        list.registerForDraggedTypes([.fileURL, Packed.pasteboardType])
        list.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        list.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        list.draggingDestinationFeedbackStyle = .regular
        listScroll.documentView = list
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = true
        listScroll.backgroundColor = .controlBackgroundColor
        list.backgroundColor = .controlBackgroundColor
    }

    /// Optional list columns the user has switched off (or never switched on).
    static var hiddenColumns: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "hiddenColumns") ?? ["added", "created"]) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "hiddenColumns") }
    }
    static let optionalColumns = [("modified", "Date Modified"), ("added", "Date Added"), ("created", "Date Created"),
                                  ("type", "Kind"), ("size", "Size")]

    private var settingSortIndicator = false

    /// Column visibility and the header's sort arrow for the folder shown.
    private func syncColumns() {
        for (id, _) in Self.optionalColumns {
            list.tableColumn(withIdentifier: .init(id))?.isHidden = Self.hiddenColumns.contains(id) || fm.viewMode == .columns
        }
        let sort = fm.sort(for: tab)
        let wanted = [NSSortDescriptor(key: sort.field.key, ascending: !sort.descending)]
        if list.sortDescriptors != wanted {
            settingSortIndicator = true
            list.sortDescriptors = wanted
            settingSortIndicator = false
        }
        listAreaResized()
    }

    // MARK: - Updates

    /// Full reload after navigation, filter or sort changes.
    func reload() {
        let tab = self.tab
        layout.zoom = fm.zoom
        layout.labelSize = fm.textSize
        // List rows grow with the name size (captools default: 36 pt at 12 pt text).
        let columnView = fm.viewMode == .columns
        arrangeList()
        if columnView { columns?.willReload() }
        list.rowHeight = columnView ? Self.columnRowHeight(fm.textSize) : max(28, (ListCell.nameSize(fm.textSize) * 1.4).rounded() + 20)
        gridScroll.isHidden = fm.viewMode != .grid
        listScroll.isHidden = fm.viewMode == .grid
        list.tableColumn(withIdentifier: .init("check"))?.isHidden = !fm.multiSelect
        syncColumns()
        if tab.loading && tab.listing == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        if fm.viewMode == .grid {
            layout.invalidateLayout()
            grid.reloadData()
        } else {
            list.reloadData()
        }
        let empty = tab.listing != nil && tab.rows.isEmpty
        emptyLabel.stringValue = tab.query.isEmpty ? "This folder is empty" : "No name in this folder matches the filter"
        emptyLabel.isHidden = !empty || tab.accessDenied
        accessView.isHidden = !tab.accessDenied
        if tab.accessDenied { accessView.show(for: tab) }
        if columnView { columns?.update() }
        applySelection()
        scrolled()
        list.updateHover()
    }

    /// Repaints just these display rows, where they are on screen (their
    /// size or date changed on disk; nothing was added or removed).
    func reloadRows(_ rows: [UInt32]) {
        let changed = IndexSet(rows.map(Int.init))
        if fm.viewMode == .grid {
            let visible = grid.indexPathsForVisibleItems().filter { changed.contains($0.item) }
            if !visible.isEmpty { grid.reloadItems(at: visible) }
        } else {
            let r = list.rows(in: list.visibleRect)
            let visible = changed.intersection(IndexSet(integersIn: r.location..<NSMaxRange(r)))
            if !visible.isEmpty {
                list.reloadData(forRowIndexes: visible, columnIndexes: IndexSet(integersIn: 0..<list.numberOfColumns))
            }
        }
        applySelection()
    }

    /// This pane gained or lost focus: only the toolbar's page label depends on it.
    func focusChanged() { scrolled() }

    #if DEBUG
    /// Test hook: the names on screen that are marked as on their way out.
    var debugLeaving: [String] {
        if fm.viewMode == .grid { return grid.visibleItems().compactMap { ($0 as? GridTile).flatMap { $0.debugLeaving ? ($0.path as NSString).lastPathComponent : nil } } }
        let r = list.rows(in: list.visibleRect), column = list.column(withIdentifier: .init("name"))
        guard column >= 0 else { return [] }
        return (r.location..<NSMaxRange(r)).compactMap { (list.view(atColumn: column, row: $0, makeIfNecessary: false) as? ListCell).flatMap { $0.debugLeaving ? ($0.path as NSString).lastPathComponent : nil } }
    }
    #endif

    /// Repaints visible cells (e.g. after cut marks changed).
    func reloadVisible() {
        if fm.viewMode == .grid {
            grid.reloadItems(at: grid.indexPathsForVisibleItems())
        } else {
            let r = list.rows(in: list.visibleRect)
            list.reloadData(forRowIndexes: IndexSet(integersIn: r.location..<NSMaxRange(r)),
                            columnIndexes: IndexSet(integersIn: 0..<list.numberOfColumns))
        }
        applySelection()
    }

    func scrollToTop() {
        // The top is above zero when the scroll view has an inset (the list's
        // column header); scrolling to zero would hide the first row under it.
        // The columns look after their own.
        for scroll in inColumns ? [gridScroll] : [gridScroll, listScroll] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentView.contentInsets.top))
        }
        gridScroll.reflectScrolledClipView(gridScroll.contentView)
        listScroll.reflectScrolledClipView(listScroll.contentView)
    }

    /// Pushes tab.selection (names) into the visible view.
    func applySelection() {
        let tab = self.tab
        syncingSelection = true
        defer { syncingSelection = false }
        var indexes = IndexSet()
        if !tab.selection.isEmpty, let listing = tab.listing {
            if tab.selection.count > 2000 {
                for i in 0..<tab.rows.count where tab.row(i).map({ tab.selection.contains($0.name) }) ?? false { indexes.insert(i) }
            } else {
                for name in tab.selection { if let i = listing.indexOf(name: name) { indexes.insert(Int(i)) } }
            }
        }
        if fm.viewMode == .grid {
            grid.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        } else {
            list.selectRowIndexes(indexes, byExtendingSelection: false)
            if inColumns { columns?.selectionChanged() }
        }
    }

    func selectedIndexes() -> IndexSet {
        fm.viewMode == .grid ? IndexSet(grid.selectionIndexPaths.map(\.item)) : list.selectedRowIndexes
    }

    /// Scroll position → captools "cur/total" page label.
    @objc private func scrolled() {
        let clip = gridScroll.contentView
        let pageH = max(clip.bounds.height, 1)
        let total = max(1, Int(ceil(grid.frame.height / pageH)))
        let current = min(total, Int(clip.bounds.minY / pageH) + 1)
        if fm.focused == side { fm.pageChanged(current: current, total: total) }
        grid.updateHover()
    }

    func page(_ direction: Int) {
        let scroll = fm.viewMode == .grid ? gridScroll : listScroll
        let clip = scroll.contentView
        let docH = scroll.documentView?.frame.height ?? 0
        // captools pages by (rows − 1) so one row stays visible for context.
        let step = max(clip.bounds.height - (fm.viewMode == .grid ? layout.rowHeight : list.rowHeight), 40)
        let y = min(max(0, clip.bounds.minY + CGFloat(direction) * step), max(0, docH - clip.bounds.height))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
        }
        scroll.reflectScrolledClipView(clip)
    }

    /// While a selection box is drawn, the status bar counts live (nothing floats by the pointer).
    private func boxSelect(_ info: (Int, NSPoint)?, from view: NSView?) {
        guard info != nil else { return }
        selectionChanged()
    }

    fileprivate func selectionChanged() {
        guard !syncingSelection else { return }
        let tab = self.tab
        tab.selection = Set(selectedIndexes().compactMap { tab.row($0)?.name })
        if inColumns { columns?.selectionChanged() }
        fm.focus(side)
        fm.selectionDidChange()
    }

    var focusTarget: NSView { fm.viewMode == .grid ? grid : list }

    /// Where a drop lands: the folder under the cursor if it accepts the
    /// files, otherwise the current folder.
    fileprivate func dropTarget(folderAt index: Int?, info: NSDraggingInfo) -> (item: Int?, dest: String, operation: NSDragOperation) {
        if tab.isVirtual && index == nil || tab.archive != nil { return (nil, tab.path, []) } // tag views aren't folders, and archives stay as they are
        if let index, let folder = folderPath(at: index) {
            let op = DragDrop.operation(for: info, into: folder)
            if !op.isEmpty {
                springLoad(folder)
                return (index, folder, op)
            }
        }
        springFolder = nil
        let here = tab.path
        let op = DragDrop.operation(for: info, into: here)
        DragDrop.log.debug("hover index=\(index ?? -1) folder=\(index.flatMap { self.folderPath(at: $0) } ?? "-", privacy: .public) → here op=\(op.rawValue)")
        return (nil, here, op)
    }

    // Spring-loaded folders: holding a drag over a folder for a moment opens it.
    private var springFolder: String?
    private var springSince: CFTimeInterval = 0
    static let springDelay: CFTimeInterval = 1.0

    /// Called while a drag hovers over `folder`. Returns true when it opened.
    @discardableResult
    func springLoad(_ folder: String, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        if springFolder != folder {
            springFolder = folder
            springSince = now
            return false
        }
        guard now - springSince >= Self.springDelay else { return false }
        springFolder = nil
        fm.focus(side)
        fm.navigate(to: folder)
        return true
    }

    fileprivate func acceptDrop(_ info: NSDraggingInfo, folderAt index: Int?) -> Bool {
        springFolder = nil
        let target = dropTarget(folderAt: index, info: info)
        DragDrop.log.notice("drop into \(target.dest, privacy: .public) op=\(target.operation.rawValue) items=\(DragDrop.paths(from: info).count)")
        return DragDrop.perform(info, into: target.dest, fm: fm)
    }

    fileprivate func dragItem(at index: Int) -> NSPasteboardWriting? {
        guard let e = tab.row(index) else { return nil }
        if tab.archive != nil { return Packed.Dragged(tab.fullPath(e.name), isFolder: e.kind == .folder) }
        return URL(fileURLWithPath: tab.fullPath(e.name)) as NSURL
    }

    /// Path of the folder at `index` (folders and links to folders), else nil.
    func folderPath(at index: Int) -> String? {
        guard index >= 0, let e = tab.row(index) else { return nil }
        let path = tab.fullPath(e.name)
        if e.kind == .folder { return path }
        var isDir: ObjCBool = false
        if e.kind == .symlink, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return path }
        return nil
    }
}

// MARK: - Grid

extension FilePanel {
    /// The play mark of the video in the preview pane follows it.
    func updatePlayback() {
        guard !gridScroll.isHidden else { return }
        for case let tile as GridTile in grid.visibleItems() where tile.showsPlayMark || tile.hasPlayback {
            tile.setPlayback(fm.playback(for: tile.path))
        }
    }
}

extension FilePanel: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        tab.rows.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: GridTile.id, for: indexPath) as! GridTile
        let tab = self.tab
        if let entry = tab.row(indexPath.item) {
            tile.labelSize = fm.textSize
            tile.configure(entry: entry, path: tab.fullPath(entry.name), cell: layout.cellWidth,
                           previewing: fm.previewName == entry.name, readsDisk: fm.loadsThumbnails(for: tab), packed: tab.archive != nil)
            if fm.isCut(tab.fullPath(entry.name)) { tile.view.alphaValue = 0.45 }
            tile.setLeaving(fm.isLeaving(tab.fullPath(entry.name)))
            tile.setCloud(tab.archive == nil ? CloudBadge.state(for: tile.path) : nil)
            let name = entry.name
            tile.onPlay = { [weak self] in
                guard let self else { return }
                self.fm.playVideo(name, in: self)
            }
            tile.setPlayback(fm.playback(for: tile.path))
        }
        tile.setHovered(grid.hoveredItem == indexPath.item)
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    // Deselecting (a click on empty space, ⌘-click on a selected tile) is a
    // selection change too; without this the "N selected" count went stale.
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    // Drag source: real file URLs, so drops work in Finder, Mail, Slack…
    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        true
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        dragItem(at: indexPath.item)
    }

    // Drop target: onto a folder tile = into that folder; elsewhere = this folder.
    // The target is computed from the cursor position itself rather than
    // AppKit's proposal, so a folder under the pointer always wins.
    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath ptr: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let point = collectionView.convert(info.draggingLocation, from: nil)
        let target = dropTarget(folderAt: collectionView.indexPathForItem(at: point)?.item, info: info)
        if let item = target.item {
            ptr.pointee = IndexPath(item: item, section: 0) as NSIndexPath
            op.pointee = .on
        } else {
            ptr.pointee = IndexPath(item: tab.rows.count, section: 0) as NSIndexPath
            op.pointee = .before
        }
        return target.operation
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath,
                        dropOperation: NSCollectionView.DropOperation) -> Bool {
        let point = collectionView.convert(info.draggingLocation, from: nil)
        return acceptDrop(info, folderAt: collectionView.indexPathForItem(at: point)?.item)
    }
}

// MARK: - List

extension FilePanel: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tab.rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let column = tableColumn, let entry = tab.row(index) else { return nil }
        let id = column.identifier
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ListCell ?? ListCell(id: id)
        switch id.rawValue {
        case "check":
            cell.setCheck(tableView.isRowSelected(index))
        case "name":
            fill(cell, entry: entry, path: tab.fullPath(entry.name), inArchive: tab.archive != nil)
        case "type":
            cell.setText(entry.kind == .folder ? "Folder" : (entry.name as NSString).pathExtension.uppercased())
        case "modified":
            cell.setText(FileDates.string(ms: entry.modifiedMs))
        case "added":
            cell.setText(FileDates.string(ms: entry.addedMs))
        case "created":
            cell.setText(FileDates.string(ms: entry.createdMs))
        default:
            cell.setText(entry.sizeKnown ? ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file) : "--")
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        // Reused, like cells: scrolling a big folder creates no new row views.
        let rv = tableView.makeView(withIdentifier: ListRowView.id, owner: self) as? ListRowView ?? ListRowView()
        rv.identifier = ListRowView.id
        rv.lined = fm.viewMode == .list
        rv.previewing = tab.row(row)?.name == fm.previewName
        rv.hovered = row == list.hoveredRow
        return rv
    }

    // Drag-selecting rows: live count while the mouse is still down.
    func tableViewSelectionIsChanging(_ notification: Notification) {
        guard NSEvent.pressedMouseButtons & 1 == 1, let window = list.window, list.numberOfSelectedRows > 1 else { return }
        list.onBoxSelect((list.numberOfSelectedRows, list.convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if fm.multiSelect, let col = list.tableColumn(withIdentifier: .init("check")).flatMap({ list.column(withIdentifier: $0.identifier) }) {
            let visible = list.rows(in: list.visibleRect)
            list.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [col])
        }
        selectionChanged()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !settingSortIndicator, let d = tableView.sortDescriptors.first, let field = d.key.flatMap(SortField.init(key:))
        else { return }
        fm.setSort(field, descending: !d.ascending)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        dragItem(at: row)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let point = tableView.convert(info.draggingLocation, from: nil)
        let hit = tableView.row(at: point)
        let target = dropTarget(folderAt: hit >= 0 ? hit : nil, info: info)
        // A folder row lights up; otherwise the whole list (= this folder).
        tableView.setDropRow(target.item ?? -1, dropOperation: .on)
        return target.operation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let point = tableView.convert(info.draggingLocation, from: nil)
        let hit = tableView.row(at: point)
        return acceptDrop(info, folderAt: hit >= 0 ? hit : nil)
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" ? tab.row(row)?.name : nil
    }
}

// MARK: - Shared input behaviour (captools keys, multi-select clicks, ⌘-scroll zoom)

extension NSEvent {
    /// Multi-select mode ("S"): plain clicks behave like ⌘-clicks (toggle),
    /// using AppKit's own handling so dragging keeps working.
    func addingCommand() -> NSEvent {
        NSEvent.mouseEvent(with: type, location: locationInWindow, modifierFlags: modifierFlags.union(.command),
                           timestamp: timestamp, windowNumber: windowNumber, context: nil, eventNumber: eventNumber,
                           clickCount: clickCount, pressure: pressure) ?? self
    }
}

/// The pointer in `view`'s coordinates, or nil when it is not over the
/// visible part of `view` in the key window. Asks the window (not an event),
/// so it is right at any time, including in the middle of a scroll.
func pointerLocation(in view: NSView) -> NSPoint? {
    #if DEBUG
    if let fake = DebugTests.pointerInWindow {
        let p = view.convert(fake, from: nil)
        return view.visibleRect.contains(p) ? p : nil
    }
    #endif
    guard let window = view.window, window.isKeyWindow else { return nil }
    let p = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    return view.visibleRect.contains(p) ? p : nil
}

final class ListTableView: NSTableView {
    weak var fm: FileManagerWindowController?
    var side: Side = .left

    override func keyDown(with event: NSEvent) {
        if fm?.handleKey(event) != true { super.keyDown(with: event) }
    }

    /// ⌘A goes through the controller, like every other selection change.
    override func selectAll(_ sender: Any?) { fm?.selectAllItems(sender) }

    var onBoxSelect: ((Int, NSPoint)?) -> Void = { _ in }

    override func mouseDown(with event: NSEvent) {
        fm?.focus(side)
        super.mouseDown(with: fm?.multiSelect == true ? event.addingCommand() : event)
        onBoxSelect(nil) // drag-select finished
    }

    // Hover highlight. One tracking area for the whole list (not one per
    // row), and the hovered row is always worked out from where the pointer
    // is, so it stays right while rows scroll under a still pointer.
    private(set) var hoveredRow = -1
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self)
        addTrackingArea(t)
        hoverTracking = t
    }

    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { setHoveredRow(-1) }

    func updateHover() {
        setHoveredRow(pointerLocation(in: self).map { row(at: $0) } ?? -1)
    }

    private func setHoveredRow(_ new: Int) {
        // Row views are reused, so the view at the old index may now show
        // another row; clear and set by index every time.
        if hoveredRow != new, hoveredRow >= 0, hoveredRow < numberOfRows {
            (rowView(atRow: hoveredRow, makeIfNecessary: false) as? ListRowView)?.hovered = false
        }
        hoveredRow = new
        if new >= 0, new < numberOfRows { (rowView(atRow: new, makeIfNecessary: false) as? ListRowView)?.hovered = true }
    }

    // Quick Look (Space) for the selected rows.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { fm?.quickLook.begin(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { fm?.quickLook.end(panel) }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { fm?.zoomBy(event.scrollingDeltaY > 0 ? 0.1 : -0.1); return }
        if (delegate as? FilePanel)?.columnsTakeScroll(event) == true { return }
        super.scrollWheel(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        fm?.focus(side)
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return fm?.contextMenu(onItems: row >= 0)
    }
}

final class GridCollectionView: NSCollectionView {
    weak var fm: FileManagerWindowController?
    var side: Side = .left

    override func keyDown(with event: NSEvent) {
        if fm?.handleKey(event) != true { super.keyDown(with: event) }
    }

    /// ⌘A goes through the controller, like every other selection change.
    override func selectAll(_ sender: Any?) { fm?.selectAllItems(sender) }

    /// Live box-selection feedback: (count, pointer in this view), nil = hide.
    var onBoxSelect: ((Int, NSPoint)?) -> Void = { _ in }

    // Hover highlight: same approach as the list (one tracking area, worked
    // out from the pointer, correct while scrolling).
    private(set) var hoveredItem = -1
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self)
        addTrackingArea(t)
        hoverTracking = t
    }

    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { setHoveredItem(-1) }

    /// Called while scrolling, so never `item(at:)` for a tile that may not be made yet: asked for
    /// in the middle of a scroll, the collection view then leaves that tile out and there is a hole.
    func updateHover() {
        let point = pointerLocation(in: self)
        let under = point.flatMap { (collectionViewLayout as? CaptoolsGridLayout)?.item(at: $0) }
        let on = point.map(isOnItem) ?? false
        setHoveredItem(on ? under ?? -1 : -1)
        // After a long scroll the tile under the pointer is made and laid out a moment later, and
        // only the tile knows whether the pointer is on the icon or beside it: look once more then.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(lookAgain), object: nil)
        if under != nil, !on { perform(#selector(lookAgain), with: nil, afterDelay: 0.08, inModes: [.common]) }
    }

    @objc private func lookAgain() {
        guard let point = pointerLocation(in: self), isOnItem(point) else { return }
        updateHover()
    }

    /// A tile is wider than what it shows. Only the icon and the name count as the item, as in
    /// Finder: the clear space round them is empty space (a click there deselects, a drag from
    /// there draws a selection box). The tiles let such a point through to the grid (`TileView`),
    /// which is how AppKit itself decides what a click landed on, so the same question is asked here.
    private func isOnItem(_ point: NSPoint) -> Bool {
        guard let superview else { return true }
        return hitTest(superview.convert(point, from: self)) !== self
    }

    override func indexPathForItem(at point: NSPoint) -> IndexPath? {
        guard let found = super.indexPathForItem(at: point) else { return nil }
        return isOnItem(point) ? found : nil
    }

    private func setHoveredItem(_ new: Int) {
        let count = numberOfSections > 0 ? numberOfItems(inSection: 0) : 0
        if hoveredItem != new, hoveredItem >= 0, hoveredItem < count {
            (item(at: IndexPath(item: hoveredItem, section: 0)) as? GridTile)?.setHovered(false)
        }
        hoveredItem = new
        if new >= 0, new < count { (item(at: IndexPath(item: new, section: 0)) as? GridTile)?.setHovered(true) }
    }

    override func mouseDown(with event: NSEvent) {
        fm?.focus(side)
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let ip = indexPathForItem(at: point) {
            fm?.open(index: ip.item)
            return
        }
        super.mouseDown(with: fm?.multiSelect == true ? event.addingCommand() : event)
        // AppKit's tracking loop (click or selection box) has finished.
        onBoxSelect(nil)
    }

    // Quick Look (Space) for the selected tiles.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { fm?.quickLook.begin(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { fm?.quickLook.end(panel) }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { fm?.zoomBy(event.scrollingDeltaY > 0 ? 0.1 : -0.1); return }
        super.scrollWheel(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        fm?.focus(side)
        let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let ip, !selectionIndexPaths.contains(ip) {
            let old = selectionIndexPaths
            selectionIndexPaths = [ip]
            delegate?.collectionView?(self, didSelectItemsAt: selectionIndexPaths.subtracting(old))
        }
        return fm?.contextMenu(onItems: ip != nil)
    }
}

// MARK: - Grid layout (captools lib/gridLayout.ts)

/// Fixed-size tiles computed arithmetically, so 100k items cost nothing:
/// base = 100 × zoom, gap 6, padding 8, tiles stretch to fill each row,
/// row height = cell × 0.75 + 34.
final class CaptoolsGridLayout: NSCollectionViewLayout {
    var zoom: CGFloat = 1
    /// Name text size; independent of tile zoom.
    var labelSize: CGFloat = 10
    private(set) var cellWidth: CGFloat = 100
    private(set) var rowHeight: CGFloat = 109
    private var columns = 1
    private var count = 0
    private let gap: CGFloat = 6
    private let pad: CGFloat = 8

    /// The width the columns were last worked out for.
    private(set) var preparedWidth: CGFloat = 0

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
        let width = cv.enclosingScrollView?.contentView.bounds.width ?? cv.bounds.width
        preparedWidth = width
        let base = (100 * zoom).rounded()
        let usable = max(width - pad * 2, base)
        columns = max(1, Int((width - 16 + gap) / (base + gap)))
        cellWidth = max(base, ((usable - CGFloat(columns - 1) * gap) / CGFloat(columns)).rounded(.down))
        // captools: cell × 0.75 + 34 at 10 pt labels; taller labels add room.
        rowHeight = (cellWidth * 0.75 + 20 + GridTile.labelHeight(labelSize) + (AppTheme.isStyled ? 8 : 0)).rounded()
    }

    override var collectionViewContentSize: NSSize {
        let rows = (count + columns - 1) / columns
        let width = collectionView?.enclosingScrollView?.contentView.bounds.width ?? 0
        return NSSize(width: width, height: pad * 2 + CGFloat(rows) * rowHeight + CGFloat(max(rows - 1, 0)) * gap)
    }

    private func frame(for item: Int) -> NSRect {
        let row = item / columns, col = item % columns
        return NSRect(x: pad + CGFloat(col) * (cellWidth + gap), y: pad + CGFloat(row) * (rowHeight + gap),
                      width: cellWidth, height: rowHeight)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0 else { return [] }
        let firstRow = max(0, Int((rect.minY - pad) / (rowHeight + gap)))
        let lastRow = Int((rect.maxY - pad) / (rowHeight + gap))
        let first = firstRow * columns
        let last = min(count - 1, (lastRow + 1) * columns - 1)
        guard first <= last else { return [] }
        return (first...last).map { attributes(for: $0) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(for: indexPath.item) : nil
    }

    private func attributes(for item: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: item, section: 0))
        a.frame = frame(for: item)
        return a
    }

    /// The item whose tile covers `point`, if any (pure arithmetic).
    func item(at point: NSPoint) -> Int? {
        guard point.x >= pad, point.y >= pad else { return nil }
        let col = Int((point.x - pad) / (cellWidth + gap)), row = Int((point.y - pad) / (rowHeight + gap))
        let item = row * columns + col
        return col < columns && item < count && frame(for: item).contains(point) ? item : nil
    }

    /// Drop targeting: the tile under the pointer (→ "drop on"), or the end
    /// of the list (→ drop into the current folder).
    override func layoutAttributesForDropTarget(at point: NSPoint) -> NSCollectionViewLayoutAttributes? {
        if let item = item(at: point) {
            return attributes(for: item)
        }
        let gapAttrs = NSCollectionViewLayoutAttributes(forInterItemGapBefore: IndexPath(item: count, section: 0))
        gapAttrs.frame = .zero
        return gapAttrs
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        guard let cv = collectionView else { return false }
        return abs(newBounds.width - cv.bounds.width) > 0.5
    }
}

// MARK: - Grid tile (captools FileItem grid variant)

final class GridTile: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GridTile")
    private let thumb = NSImageView()
    private let name = NSTextField(labelWithString: "")
    /// Night Glass: "12 items" under a folder's name.
    private let detail = NSTextField(labelWithString: "")
    private var isFolder = false
    private let thumbBox = NSView()
    private let backdrop = NSView()
    /// A small play mark on a video's thumbnail, which otherwise looks like a picture.
    private let playMark = PlayMark()
    /// Called when the play mark is clicked.
    var onPlay: () -> Void = {}
    private var isVideo = false
    private var isSound = false
    private var op: Operation?
    private var qlRequest: QLThumbnailGenerator.Request?
    private(set) var path = ""
    private var previewing = false
    var labelSize: CGFloat = 10
    /// Height of the thumbnail area (cell × 0.75).
    private var thumbAreaHeight: CGFloat = 75
    /// The tile width the icon was sized for.
    private var configuredCell: CGFloat = 0
    /// Side of the icon inside it; nil = fill the area (image thumbnails).
    private var thumbSide: CGFloat?

    /// Names wrap onto up to two lines, like Finder, so larger text stays readable.
    static func labelHeight(_ size: CGFloat) -> CGFloat { (size * 1.25 * 2 + 2).rounded(.up) }

    /// Filo's fine line round a page or picture; made when first needed.
    private var edge: NSView?
    private var hovered = false
    private var displayText = ""
    private var tagColors: [NSColor] = []

    // Laid out by hand, with no constraints. A grid creates a tile for
    // every visible item and reconfigures them all the time while
    // scrolling; solving constraints for each one was a large part of that.
    override func loadView() {
        let root = TileView()
        root.onLayout = { [weak self] in self?.layoutTile() }
        root.isOnItem = { [weak self] in self?.covers($0) ?? true }
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        thumbBox.wantsLayer = true
        thumbBox.layer?.cornerRadius = 8
        thumbBox.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        thumbBox.layer?.backgroundColor = NSColor.clear.cgColor // Finder: no card behind items
        thumb.imageScaling = .scaleProportionallyUpOrDown
        // NSImageView accepts file drags by default and would swallow drops
        // aimed at the folder; let them fall through to the collection view.
        thumb.unregisterDraggedTypes()
        name.font = .systemFont(ofSize: 10)
        name.textColor = .labelColor.withAlphaComponent(0.8)
        name.alignment = .center
        name.lineBreakMode = .byWordWrapping
        name.maximumNumberOfLines = 2
        name.cell?.truncatesLastVisibleLine = true
        name.usesSingleLineMode = false
        name.wantsLayer = true
        name.layer?.cornerRadius = 5
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 8
        root.addSubview(thumbBox)
        thumbBox.addSubview(backdrop)
        thumbBox.addSubview(thumb)
        playMark.isHidden = true
        playMark.toolTip = "Play in the preview pane"
        playMark.onClick = { [weak self] in self?.onPlay() }
        thumbBox.addSubview(playMark)
        root.addSubview(name)
        detail.font = .systemFont(ofSize: 10)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.isHidden = true
        root.addSubview(detail)
        view = root
        // AppKit builds the drag image (the "ghost") from these outlets.
        imageView = thumb
        textField = name
    }

    /// The thumbnail area has a fixed height (cell × 0.75) at the top; the
    /// icon is centred in it with the selection backdrop hugging it (Finder).
    /// The name sits below, centred, only as wide and tall as its text
    /// (1–2 lines), so the selection pill wraps the name.
    private func layoutTile() {
        let b = view.bounds
        // The grid can resize a tile after it was configured (the window settling at launch):
        // the icon keeps its share of the tile.
        if configuredCell > 0, abs(b.width - configuredCell) > 0.5 {
            if let side = thumbSide { thumbSide = side * b.width / configuredCell }
            thumbAreaHeight = (b.width * 0.75).rounded()
            configuredCell = b.width
        }
        thumbBox.frame = NSRect(x: 0, y: b.height - thumbAreaHeight, width: b.width, height: thumbAreaHeight)
        let room = NSSize(width: max(b.width - 6, 0), height: max(thumbAreaHeight - 6, 0))
        var size = NSSize(width: min(thumbSide ?? room.width, room.width), height: min(thumbSide ?? room.height, room.height))
        // A glass folder is drawn with clear space above and below it, so it may be as wide as
        // the tile: only that clear space runs past the icon's area.
        if isFolder, AppTheme.isStyled, let side = thumbSide { size = NSSize(width: min(side, room.width), height: min(side, room.width)) }
        thumb.frame = NSRect(x: ((b.width - size.width) / 2).rounded(), y: ((thumbAreaHeight - size.height) / 2).rounded(),
                             width: size.width, height: size.height)
        placeBackdrop()
        placePlayMark()
        let maxWidth = max(b.width - 12, 20), maxHeight = Self.labelHeight(labelSize)
        let fit = name.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: maxWidth, height: maxHeight)) ?? .zero
        let w = min(ceil(fit.width), maxWidth), h = min(ceil(fit.height), maxHeight)
        name.frame = NSRect(x: ((b.width - w) / 2).rounded(), y: thumbBox.frame.minY - 4 - h, width: w, height: h)
        if !detail.isHidden {
            let dh = ceil(detail.font?.boundingRectForFont.height ?? 13)
            detail.frame = NSRect(x: 6, y: name.frame.minY - dh, width: b.width - 12, height: dh)
        }
    }

    /// The backdrop sits behind what is drawn, not behind the whole icon area: a picture or a page
    /// is fitted into that area and leaves it clear at the sides, and a glass folder is drawn
    /// inside its picture with clear space round it. The backdrop is also what takes a click.
    private func placeBackdrop() {
        var drawn = thumb.frame
        if isFolder, AppTheme.isStyled, thumbSide != nil {
            let u = drawn.width / 128
            drawn = NSRect(x: drawn.minX + 8 * u, y: drawn.minY + 13 * u, width: 112 * u, height: 99 * u).insetBy(dx: 1, dy: 1)
        } else if thumbSide == nil, let size = thumb.image?.size, size.width > 0, size.height > 0, drawn.width > 0, drawn.height > 0 {
            let scale = min(drawn.width / size.width, drawn.height / size.height)
            let w = size.width * scale, h = size.height * scale
            drawn = NSRect(x: drawn.midX - w / 2, y: drawn.midY - h / 2, width: w, height: h)
        }
        // Filo: a white page on a white window needs an edge.
        let edged = AppTheme.isFilo && !isFolder && thumbSide == nil && thumb.image != nil
        if edged || edge != nil {
            if edge == nil {
                let e = PassiveView()
                e.wantsLayer = true
                e.layer?.borderWidth = 1
                e.layer?.cornerRadius = 3
                e.layer?.borderColor = Filo.ink.withAlphaComponent(0.22).cgColor
                thumbBox.addSubview(e, positioned: .above, relativeTo: thumb)
                edge = e
            }
            edge?.isHidden = !edged
            edge?.frame = drawn.insetBy(dx: -1, dy: -1)
        }
        let frame = drawn.insetBy(dx: -6, dy: -6).intersection(thumbBox.bounds).integral
        if frame != backdrop.frame { backdrop.frame = frame }
        placeCloud()
    }

    /// Whether a point in the tile's own view is on the item itself: its icon, its name, or the
    /// little space between them. As in Finder, the clear space round them is not the item, so a
    /// click there deselects and a drag from there draws a selection box.
    func covers(_ point: NSPoint) -> Bool {
        placeBackdrop() // a thumbnail may have arrived since the tile was laid out
        let icon = thumbBox.convert(backdrop.frame, to: view)
        let label = name.frame.insetBy(dx: -5, dy: -3)
        let between = NSRect(x: max(icon.minX, label.minX), y: label.maxY, width: min(icon.maxX, label.maxX) - max(icon.minX, label.minX),
                             height: max(icon.minY - label.maxY, 0))
        return icon.contains(point) || label.contains(point) || between.contains(point)
            || (!detail.isHidden && detail.frame.insetBy(dx: (detail.frame.width - label.width) / 2, dy: 0).contains(point))
    }

    /// The play mark sits in the middle of what is drawn. On a video only once a frame of it is there (not on a plain file icon);
    /// a song has it on its cover, and on its icon too, as most recordings have no cover.
    private func placePlayMark() {
        guard isSound || (isVideo && thumbSide == nil), thumb.image != nil, wheel == nil else {
            playMark.isHidden = true
            return
        }
        let box = thumb.frame
        var side = min(max((thumbAreaHeight * 0.34).rounded(), 20), 44)
        if let icon = thumbSide { side = min(side, max((icon * 0.62).rounded(), 18)) }
        playMark.frame = NSRect(x: (box.midX - side / 2).rounded(), y: (box.midY - side / 2).rounded(), width: side, height: side)
        playMark.isHidden = false
    }

    /// On its way out (to the Trash, to another folder): faded, with a turning wheel on it.
    func setLeaving(_ on: Bool) {
        guard on || wheel != nil else { return }
        thumb.alphaValue = on ? 0.3 : 1
        name.alphaValue = on ? 0.5 : 1
        if on {
            let w = wheel ?? LeavingWheel()
            let side: CGFloat = min(max((thumbAreaHeight * 0.36).rounded(), 22), 34)
            w.frame = NSRect(x: ((view.bounds.width - side) / 2).rounded(), y: ((thumbAreaHeight - side) / 2).rounded(), width: side, height: side)
            if w.superview == nil { thumbBox.addSubview(w) }
            wheel = w
            playMark.isHidden = true
        } else {
            wheel?.removeFromSuperview()
            wheel = nil
        }
    }
    private var wheel: LeavingWheel?
    #if DEBUG
    var debugLeaving: Bool { wheel != nil }
    var debugCloud: String? { cloud?.isHidden == false ? cloud?.symbol : nil }
    #endif

    /// In a cloud folder: whether the item is in the cloud, on a small plate at the corner of its picture.
    func setCloud(_ state: CloudSync.State?) {
        guard state != nil || cloud != nil else { return }
        let mark = cloud ?? CloudMark(plate: true)
        if mark.superview == nil { thumbBox.addSubview(mark) }
        cloud = mark
        mark.show(state, path: path, size: 11)
        placeCloud()
    }
    private var cloud: CloudMark?

    private func placeCloud() {
        guard let cloud, !cloud.isHidden else { return }
        let w: CGFloat = 24, h: CGFloat = 18, b = backdrop.frame
        cloud.frame = NSRect(x: min(b.maxX - w + 2, thumbBox.bounds.width - w - 1).rounded(), y: max(b.minY, 1).rounded(), width: w, height: h)
    }

    var showsPlayMark: Bool { !playMark.isHidden }
    var hasPlayback: Bool { playMark.playing || playMark.fraction > 0 }

    /// nil = this is not the video or song in the preview pane.
    func setPlayback(_ state: (fraction: Double, playing: Bool)?) {
        playMark.fraction = state?.fraction ?? 0
        playMark.playing = state?.playing ?? false
        playMark.toolTip = playMark.playing ? "Pause" : "Play in the preview pane"
    }

    #if DEBUG
    var debugPlayback: (Double, Bool) { (playMark.fraction, playMark.playing) }
    var debugPlayMark: Bool { !playMark.isHidden }
    var debugPlayMarkCentred: Bool { abs(playMark.frame.midX - thumb.frame.midX) <= 1 && abs(playMark.frame.midY - thumb.frame.midY) <= 1 }
    func debugClickPlay() { playMark.onClick() }
    #endif

    /// Whether a name is a video's or a sound file's, by its extension (looked up once each).
    private static var videoKinds: [String: Bool] = [:]
    private static var soundKinds: [String: Bool] = [:]
    static func isSoundName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if let known = soundKinds[ext] { return known }
        let yes = VideoPreview.isSound(name)
        soundKinds[ext] = yes
        return yes
    }

    static func isVideoName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if let known = videoKinds[ext] { return known }
        let video = UTType(filenameExtension: ext)?.conforms(to: .movie) ?? false
        videoKinds[ext] = video
        return video
    }

    /// The tile shows the item's own icon (folders, apps, links), which is
    /// read in the background and swapped in by `iconLoaded`.
    private var showsOwnIcon = false

    func iconLoaded() {
        if showsOwnIcon, let icon = Icons.loadedIcon(path) { thumb.image = icon }
        if isFolder, AppTheme.isStyled { showCount() }
    }

    private func showCount() {
        let count = isFolder && AppTheme.isStyled ? Icons.itemCount(path) : nil
        detail.stringValue = count.map(Icons.countText) ?? ""
        let hide = count == nil
        if detail.isHidden != hide { detail.isHidden = hide; view.needsLayout = true }
    }

    /// `readsDisk` false (network drive, thumbnails off): type icons only,
    /// nothing is read from the file or its folder.
    func configure(entry: EntryRow, path: String, cell: CGFloat, previewing: Bool, readsDisk: Bool = true, packed: Bool = false) {
        showsOwnIcon = false
        if name.font?.pointSize != labelSize { name.font = .systemFont(ofSize: labelSize) }
        op?.cancel()
        ThumbnailLoader.shared.cancel(qlRequest)
        qlRequest = nil
        self.path = path
        self.previewing = previewing
        isVideo = entry.kind == .file && Self.isVideoName(entry.name)
        isSound = entry.kind == .file && !packed && Self.isSoundName(entry.name)
        isFolder = entry.kind == .folder
        // Night Glass: one line of name, its count under it.
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byWordWrapping
        showCount()
        thumbAreaHeight = (cell * 0.75).rounded()
        configuredCell = cell
        // Narrow no-break spaces pad the pill (Finder) without creating a line break.
        displayText = "\u{202F}" + displayName(entry, path: path) + "\u{202F}"
        tagColors = Tags.colorsFor(path)
        view.alphaValue = entry.hidden ? 0.55 : 1
        let thumbH = cell * 0.75
        let scale = view.window?.backingScaleFactor ?? 2
        let quickLook = { [weak self] in
            guard let self else { return }
            self.qlRequest = ThumbnailLoader.shared.loadQuickLook(path, side: thumbH, scale: scale) { [weak self] image in
                guard let self, self.path == path, let image else { return }
                self.thumb.image = image
                self.setThumbSize(nil)
                self.placePlayMark()
            }
        }
        if !readsDisk {
            thumb.image = Icons.icon(for: entry)
            setThumbSize(cell * (entry.kind == .folder ? (AppTheme.isStyled ? 0.85 : 0.46) : entry.kind == .package ? 0.5 : 0.34))
            // Pictures in an archive are shown too: they come out of it one by one, as they scroll by.
            if packed, entry.kind == .file, isImageName(name: entry.name) {
                op = ThumbnailLoader.shared.load(path, pixels: Int(cell * scale)) { [weak self] image in
                    guard let self, self.path == path, let image else { return }
                    self.thumb.image = image
                    self.setThumbSize(nil)
                }
            }
        } else if entry.kind == .file, isImageName(name: entry.name) {
            let px = Int(cell * scale)
            thumb.image = Icons.icon(for: entry)
            setThumbSize(thumbH * 0.34)
            op = ThumbnailLoader.shared.load(path, pixels: px) { [weak self] image in
                guard let self, self.path == path else { return }
                guard let image else { quickLook(); return } // e.g. SVG: ImageIO can't, Quick Look can
                self.thumb.image = image
                self.setThumbSize(nil)
            }
        } else {
            showsOwnIcon = entry.kind != .file
            thumb.image = Icons.icon(for: entry, path: path, pixels: Int(cell * 0.5 * scale))
            // captools: folder icon at 46% of the tile, other files 34%.
            setThumbSize(cell * (entry.kind == .folder ? (AppTheme.isStyled ? 0.85 : 0.46) : 0.34))
            // Files get Quick Look thumbnails (PDF, video, docs…). Apps and
            // folders keep their real icon, as in Finder.
            if entry.kind == .file { quickLook() }
            else if entry.kind == .package { setThumbSize(cell * 0.5) }
        }
        updateLook()
        layoutTile()
    }

    #if DEBUG
    var debugHovered: Bool { hovered }
    #endif

    /// Set by the collection view, which tracks the pointer for all tiles.
    func setHovered(_ on: Bool) {
        guard on != hovered else { return }
        hovered = on
        updateLook()
    }

    func setTagColors(_ colors: [NSColor]) {
        guard colors != tagColors else { return }
        tagColors = colors
        updateLook()
        layoutTile() // the dots change the name's width
    }

    /// nil = fill the thumbnail area. Thumbnails arrive later, so the tile
    /// is laid out again when this changes after `configure`.
    private func setThumbSize(_ side: CGFloat?) {
        guard side != thumbSide else { return }
        thumbSide = side
        view.needsLayout = true
    }

    override var isSelected: Bool { didSet { updateLook() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateLook() } }

    private func updateLook() {
        guard let layer = view.layer else { return }
        let accent = AppTheme.accent
        // During a selection box AppKit only sets highlightState; treat it as
        // the selection the user will get on release.
        let selected = highlightState == .forSelection || (isSelected && highlightState != .forDeselection)
        name.layer?.backgroundColor = selected ? accent.cgColor : NSColor.clear.cgColor
        name.attributedStringValue = Tags.label(displayText, colors: tagColors, font: .systemFont(ofSize: labelSize),
                                                textColor: selected ? .white : .labelColor.withAlphaComponent(0.85),
                                                alignment: .center)
        if AppTheme.isStyled {
            // Night Glass and Filo: names a little smaller, regular weight. What is selected looks as it does
            // in Finder (below): a soft backdrop behind the icon, and the name on the theme's colour.
            name.attributedStringValue = Tags.label(displayText, colors: tagColors, font: .systemFont(ofSize: labelSize - 2),
                                                    textColor: selected ? .white : .labelColor, alignment: .center)
        }
        layer.cornerRadius = 8
        placeBackdrop()
        // Finder icon view: no borders and no card. State shows only as a
        // rounded backdrop behind the icon plus the blue name pill.
        layer.backgroundColor = NSColor.clear.cgColor
        layer.borderWidth = 0
        let fill: NSColor
        if highlightState == .asDropTarget {
            fill = accent.withAlphaComponent(0.3)
        } else if selected {
            fill = NSColor.labelColor.withAlphaComponent(0.14)
        } else if previewing {
            fill = NSColor.labelColor.withAlphaComponent(0.09)
        } else if hovered {
            fill = NSColor.labelColor.withAlphaComponent(0.06)
        } else {
            fill = .clear
        }
        backdrop.layer?.backgroundColor = fill.cgColor
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
        op?.cancel()
        op = nil
        ThumbnailLoader.shared.cancel(qlRequest)
        qlRequest = nil
        thumb.image = nil
        isVideo = false
        isSound = false
        playMark.isHidden = true
        setPlayback(nil)
    }
}

/// The play mark on a video or a song: a click on it plays or pauses
/// it, and does not start a drag or a selection box. The ring around it
/// fills as it goes on.
final class PlayMark: NSView {
    var onClick: () -> Void = {}
    /// Redrawn when it has moved on visibly since it was last drawn. (Compared with the last
    /// drawing, not the last value: a long video moves by very little each time.)
    var fraction: Double = 0 { didSet { if abs(fraction - drawnFraction) > 0.003 || (fraction == 0) != (drawnFraction == 0) { needsDisplay = true } } }
    private var drawnFraction: Double = 0
    var playing = false { didSet { if playing != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        drawnFraction = fraction
        let side = min(bounds.width, bounds.height)
        let line = max((side * 0.075).rounded(), 2)
        let centre = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = side / 2 - line / 2 - 0.5
        NSColor.black.withAlphaComponent(pressed ? 0.78 : 0.58).setFill()
        NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)).fill()
        // The ring: faint all the way round, white for the part that has played.
        let track = NSBezierPath()
        track.appendArc(withCenter: centre, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = line
        NSColor.white.withAlphaComponent(0.38).setStroke()
        track.stroke()
        if fraction > 0 {
            let done = NSBezierPath()
            done.appendArc(withCenter: centre, radius: radius, startAngle: 90, endAngle: 90 - CGFloat(min(fraction, 1)) * 360, clockwise: true)
            done.lineWidth = line
            done.lineCapStyle = .round
            NSColor.white.setStroke()
            done.stroke()
        }
        NSColor.white.setFill()
        let g = side * 0.17
        if playing {
            let w = g * 0.62
            for x in [centre.x - g * 0.85, centre.x + g * 0.85 - w] {
                NSBezierPath(roundedRect: NSRect(x: x, y: centre.y - g, width: w, height: g * 2), xRadius: 1, yRadius: 1).fill()
            }
        } else {
            let play = NSBezierPath()
            play.move(to: NSPoint(x: centre.x - g * 0.72, y: centre.y + g))
            play.line(to: NSPoint(x: centre.x - g * 0.72, y: centre.y - g))
            play.line(to: NSPoint(x: centre.x + g * 1.08, y: centre.y))
            play.close()
            play.fill()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        pressed = true
        // Wait for the button to come up; the click counts when it ends on the mark.
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            pressed = false
            if bounds.contains(convert(next.locationInWindow, from: nil)) { onClick() }
            break
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { playing ? "Pause" : "Play" }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

/// Root view of a grid tile: tells the tile when to place its subviews.
final class TileView: NSView {
    var onLayout: () -> Void = {}
    /// Whether a point (in this view) is on the item that is drawn, not the clear space round it.
    var isOnItem: (NSPoint) -> Bool = { _ in true }

    /// The clear space round the icon and the name belongs to the grid, not to the item:
    /// a click there deselects, and a drag from there draws a selection box.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isOnItem(superview.map { convert(point, from: $0) } ?? point) ? hit : nil
    }

    override func layout() {
        super.layout()
        onLayout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }
}

/// The turning wheel on a file that is on its way out: a ring with an opening, in the accent colour.
final class LeavingWheel: PassiveView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [track, arc] {
            l.fillColor = nil
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        setAccessibilityLabel("On its way out")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        track.strokeColor = NSColor.labelColor.withAlphaComponent(0.2).cgColor
        arc.strokeColor = AppTheme.gauge.cgColor
    }

    override func layout() {
        super.layout()
        let line = max(2, bounds.width / 10), r = bounds.insetBy(dx: line / 2 + 0.5, dy: line / 2 + 0.5)
        for l in [track, arc] {
            l.frame = bounds
            l.path = CGPath(ellipseIn: r, transform: nil)
            l.lineWidth = line
        }
        arc.strokeEnd = 0.3
        guard arc.animation(forKey: "turn") == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = 0.85
        turn.repeatCount = .infinity
        arc.add(turn, forKey: "turn")
    }
}

/// The small cloud that says where a file is: in the cloud, on its way there, or not there.
final class CloudMark: NSView {
    private let icon = NSImageView()
    private let plate: Bool
    private(set) var symbol = ""

    init(plate: Bool) {
        self.plate = plate
        super.init(frame: .zero)
        wantsLayer = true
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleNone
        icon.imageAlignment = .alignCenter
        icon.autoresizingMask = [.width, .height]
        addSubview(icon)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ state: CloudSync.State?, path: String, size: CGFloat) {
        isHidden = state == nil
        guard let state else { return }
        let look = CloudBadge.look(state, place: CloudSync.place(of: path)?.name ?? "the cloud")
        if symbol != look.symbol { icon.image = CloudBadge.image(look.symbol, size: size) }
        symbol = look.symbol
        // On its plate a mark has to stand out from a picture.
        icon.contentTintColor = plate && look.tint == .tertiaryLabelColor ? .secondaryLabelColor : look.tint
        toolTip = look.words
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(look.words)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard plate else { return }
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = (AppTheme.isFilo ? Filo.white : NSColor.windowBackgroundColor.withAlphaComponent(0.92)).cgColor
        layer?.borderWidth = AppTheme.isFilo ? 1 : 0.5
        layer?.borderColor = (AppTheme.isFilo ? Filo.ink : NSColor.labelColor.withAlphaComponent(0.18)).cgColor
    }
    override func layout() { super.layout(); icon.frame = bounds }
    // A click on it is a click on the item.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - List cells

final class ListCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let check = NSImageView()
    private lazy var nameEnd = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
    /// Column view: the mark on what opens in the next column.
    private var leads: NSImageView?
    private static let leadsImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))

    func setLeads(_ on: Bool) {
        guard on || leads != nil else { return }
        if on, leads == nil {
            let v = NSImageView(image: Self.leadsImage ?? NSImage())
            v.contentTintColor = .tertiaryLabelColor
            v.unregisterDraggedTypes()
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), v.centerYAnchor.constraint(equalTo: centerYAnchor)])
            leads = v
        }
        leads?.isHidden = !on
        placeEnd()
    }

    /// In a cloud folder: whether the item is in the cloud, at the right end of its name's column.
    private var cloud: CloudMark?
    private var cloudEnd: NSLayoutConstraint?

    func setCloud(_ state: CloudSync.State?) {
        guard state != nil || cloud != nil else { return }
        if cloud == nil {
            let v = CloudMark(plate: false)
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            let end = v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
            NSLayoutConstraint.activate([end, v.centerYAnchor.constraint(equalTo: centerYAnchor), v.widthAnchor.constraint(equalToConstant: 20), v.heightAnchor.constraint(equalToConstant: 16)])
            cloud = v
            cloudEnd = end
        }
        cloud?.show(state, path: path, size: 12)
        placeEnd()
    }

    private func placeEnd() {
        let chevron = leads?.isHidden == false, mark = cloud?.isHidden == false
        cloudEnd?.constant = chevron ? -22 : -8
        nameEnd.constant = (chevron ? -20 : -4) - (mark ? 26 : 0)
    }

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 12)
        // Outlets used by AppKit to draw the drag image for this row.
        textField = label
        if id.rawValue == "name" { imageView = icon }
        icon.unregisterDraggedTypes() // drops go to the row, not the image view
        check.unregisterDraggedTypes()
        switch id.rawValue {
        case "check":
            check.translatesAutoresizingMaskIntoConstraints = false
            addSubview(check)
            NSLayoutConstraint.activate([check.centerXAnchor.constraint(equalTo: centerXAnchor),
                                         check.centerYAnchor.constraint(equalTo: centerYAnchor)])
        case "name":
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            addSubview(label)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                nameEnd,
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        default:
            label.alignment = .right
            label.textColor = .secondaryLabelColor
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: identifier?.rawValue == "size" ? -6 - FilePanel.sizeInset : -6),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// List names are one point larger than grid labels (captools 12 vs 10).
    static func nameSize(_ textSize: CGFloat) -> CGFloat { textSize + 2 }

    var nameFontSize: CGFloat = 12 {
        didSet { if label.font?.pointSize != nameFontSize { label.font = .systemFont(ofSize: nameFontSize) } }
    }

    var tagColors: [NSColor] = []
    /// Full path of the row this cell shows (name column only).
    var path = ""
    private var nameText = ""

    func setName(_ name: String, icon image: NSImage, hidden: Bool) {
        nameText = name
        label.attributedStringValue = Tags.label(name, colors: tagColors, font: .systemFont(ofSize: nameFontSize),
                                                 textColor: .labelColor, alignment: .left)
        icon.image = image
        alphaValue = hidden ? 0.55 : 1
    }

    /// On its way out (to the Trash, to another folder): the wheel turns where its icon was.
    func setLeaving(_ on: Bool) {
        guard on || wheel != nil else { return }
        icon.isHidden = on
        label.alphaValue = on ? 0.5 : 1
        if on, wheel == nil {
            let w = LeavingWheel()
            w.translatesAutoresizingMaskIntoConstraints = false
            addSubview(w)
            NSLayoutConstraint.activate([w.centerXAnchor.constraint(equalTo: icon.centerXAnchor), w.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
                                         w.widthAnchor.constraint(equalToConstant: 16), w.heightAnchor.constraint(equalToConstant: 16)])
            wheel = w
        } else if !on {
            wheel?.removeFromSuperview()
            wheel = nil
        }
    }
    private var wheel: LeavingWheel?
    #if DEBUG
    var debugLeaving: Bool { wheel != nil }
    var debugCloud: String? { cloud?.isHidden == false ? cloud?.symbol : nil }
    #endif

    /// The item's own icon, which arrived after the row was drawn.
    func setIcon(_ image: NSImage) { icon.image = image }

    /// Tag colours that arrived after the row was drawn.
    func setTagColors(_ colors: [NSColor]) {
        guard colors != tagColors else { return }
        tagColors = colors
        label.attributedStringValue = Tags.label(nameText, colors: colors, font: .systemFont(ofSize: nameFontSize),
                                                 textColor: .labelColor, alignment: .left)
    }

    func setText(_ text: String) { label.stringValue = text }

    func setCheck(_ on: Bool) {
        check.image = NSImage(systemSymbolName: on ? "checkmark.square.fill" : "square", accessibilityDescription: on ? "Selected" : "Not selected")
        check.contentTintColor = on ? AppTheme.accent : .tertiaryLabelColor
    }
}

/// captools list row: 6 px accent edge when selected, yellow when previewing.
final class ListRowView: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("ListRow")

    var previewing = false {
        didSet { if previewing != oldValue { needsDisplay = true } }
    }
    /// Set by the table, which tracks the pointer for all rows.
    var hovered = false {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    /// The way to the open folder, in the columns above it: marked, but not the selection.
    var quiet = false
    /// A line between rows (not in the columns).
    var lined = true { didSet { if lined != oldValue { needsDisplay = true } } }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if quiet {
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            bounds.fill()
            return
        }
        // Rows selected one under the other read as one block, rounded at its ends.
        let r: CGFloat = 6, box = bounds.insetBy(dx: 5, dy: 0)
        var tall = box
        if isPreviousRowSelected { tall.origin.y -= r; tall.size.height += r }
        if isNextRowSelected { tall.size.height += r }
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        AppTheme.accent.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: tall, xRadius: r, yRadius: r).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if previewing && !isSelected {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            bounds.fill()
        } else if hovered && !isSelected {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            bounds.fill()
        }
        guard lined else { return }
        (AppTheme.isFilo ? Filo.ink.withAlphaComponent(0.1) : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// The name as Finder shows it: no ".app", localized folder names, and the
/// user's "Show all filename extensions" setting. Operations always use the
/// real name.
func displayName(_ entry: EntryRow, path: String) -> String {
    if entry.kind == .file { return (path as NSString).lastPathComponent }
    // Asking the system reads the disk, and this runs for every folder row
    // drawn; the answer only changes with the name (and so the path).
    if let hit = displayNames.object(forKey: path as NSString) { return hit as String }
    let name = FileManager.default.displayName(atPath: path)
    displayNames.setObject(name as NSString, forKey: path as NSString)
    return name
}

private let displayNames: NSCache<NSString, NSString> = {
    let c = NSCache<NSString, NSString>()
    c.countLimit = 20000
    return c
}()

/// Shown in place of a folder macOS won't let us read (Trash, Mail, other
/// users' folders…): what's needed and a one-click way to allow it.
final class AccessNeededView: NSView {
    private unowned let fm: FileManagerWindowController
    private let title = UI.label("", size: 15, weight: .semibold, color: .labelColor)
    private let body = UI.label("", size: 12, color: .secondaryLabelColor)
    private var path = ""

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 44, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        title.alignment = .center
        body.alignment = .center
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 4
        body.preferredMaxLayoutWidth = 420
        let settings = NSButton(title: "Open Privacy Settings", target: self, action: #selector(openSettings))
        settings.bezelStyle = .rounded
        settings.keyEquivalent = "\r"
        let finder = NSButton(title: "Open in Finder", target: self, action: #selector(openFinder))
        finder.bezelStyle = .rounded
        let retry = NSButton(title: "Try Again", target: self, action: #selector(retry))
        retry.bezelStyle = .rounded
        let buttons = UI.hstack([finder, retry, settings], spacing: 10)
        let stack = NSStackView(views: [icon, title, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: body)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(for tab: Tab) {
        path = tab.path
        let name = tab.isTrash ? "the Trash" : "“\(tab.name)”"
        title.stringValue = "Filofinder needs permission to show \(name)"
        body.stringValue = "macOS protects this location. In System Settings → Privacy & Security → Full Disk Access, "
            + "turn on Filofinder, then click Try Again. Filofinder only reads folders you open."
    }

    @objc private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openFinder() { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    @objc private func retry() { fm.refresh(nil) }
}
