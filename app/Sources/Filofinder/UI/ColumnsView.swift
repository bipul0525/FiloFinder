import AppKit

/// Column view: the folders above the open one, the open folder itself, and what is in the
/// folder selected there, side by side.
///
/// The column in the middle is the panel's own list, so renaming, dragging, menus, tags and
/// keys work in it as they do in the list view. The others are light: they keep a listing in
/// Rust and ask it for the rows on screen. Moving along the columns reuses what is already read.
final class ColumnsView: NSView {
    private unowned let fm: FileManagerWindowController
    private unowned let panel: FilePanel
    private let scroll = NSScrollView()
    private let strip = FlippedView()
    /// The list of the open folder.
    private var active: NSScrollView { panel.listScroll }
    private var above: [SideColumn] = []
    private var next: SideColumn?
    private var edges: [ColumnEdge] = []

    /// What the middle column shows now: its folder, and the listing that goes with it.
    private var shown: (path: String, listing: ListingHandle, sort: Sorting.Choice, hidden: Bool)?
    /// How far each folder was scrolled, so that it stays put when it moves to another column.
    private var offsets: [String: CGFloat] = [:]

    static let widths: ClosedRange<CGFloat> = 140...600
    static var width: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "columnWidth") as? Double ?? 230) }
        set { UserDefaults.standard.set(Double(min(max(newValue, widths.lowerBound), widths.upperBound)), forKey: "columnWidth") }
    }

    init(fm: FileManagerWindowController, panel: FilePanel) {
        self.fm = fm
        self.panel = panel
        super.init(frame: .zero)
        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        paint(panel.columnFill)
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The panel's list becomes the column of the open folder.
    func adopt(_ list: NSScrollView) {
        list.removeFromSuperview()
        strip.addSubview(list)
        shown = nil
    }

    /// Another view took over: nothing is kept or watched meanwhile.
    func empty() {
        for c in above + [next].compactMap({ $0 }) { spare(c) }
        above = []
        next = nil
        shown = nil
        offsets = [:]
    }

    // MARK: Which folders

    /// The folders above `path`, the topmost first. In the home folder they start there,
    /// on another drive at the drive, elsewhere at the top of the disk.
    static func above(_ path: String) -> [String] {
        guard path.hasPrefix("/"), path != Tab.trashPath, path != Tab.home else { return [] }
        var top = "/"
        if path.hasPrefix(Tab.home + "/") {
            top = Tab.home
        } else if path.hasPrefix("/Volumes/") {
            top = "/Volumes/" + (path.dropFirst(9).split(separator: "/").first.map(String.init) ?? "")
        }
        var out: [String] = [], at = path
        while at != top, at != "/" {
            at = (at as NSString).deletingLastPathComponent
            out.append(at)
        }
        return out.reversed()
    }

    /// The folder (or ZIP) selected in the open folder, if it is the only thing selected.
    private var wanted: String? {
        let tab = panel.shownTab
        guard tab.selection.count == 1, let name = tab.selection.first,
              let i = tab.listing?.indexOf(name: name), let entry = tab.row(Int(i)) else { return nil }
        if let folder = panel.folderPath(at: Int(i)) { return folder }
        // Archives other than ZIP have to be read through to be listed: too much for a mere selection.
        let path = tab.fullPath(entry.name)
        return tab.archive == nil && Packed.opensLikeFolder && Packed.isArchive(path) && path.lowercased().hasSuffix(".zip") ? path : nil
    }

    // MARK: Updates

    /// Before the list shows other rows: remember how far it was scrolled.
    func willReload() {
        if let shown { offsets[shown.path] = active.contentView.bounds.minY }
    }

    /// The open folder, its order or its contents changed.
    func update() {
        let tab = panel.shownTab
        let came = shown.map { $0.path != tab.path } ?? true
        let folders = Self.above(tab.path)
        // Columns that are still wanted stay; the one that was open or looked into is taken over.
        var have = Dictionary(above.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        if let next { have[next.path] = next }
        let inside = folders + [tab.path]
        above = folders.enumerated().map { i, path in
            let column = have.removeValue(forKey: path) ?? {
                let c = make(path)
                if let shown, shown.path == path { c.take(shown.listing, sort: shown.sort, hidden: shown.hidden, offset: offsets[path] ?? 0) }
                return c
            }()
            column.marked = (inside[i + 1] as NSString).lastPathComponent
            column.refresh(bySelection: false)
            return column
        }
        next = nil
        if came, let from = have[tab.path] { offsets[tab.path] = from.offset }
        let gone = Set(have.values.map(ObjectIdentifier.init))
        for case let c as SideColumn in strip.subviews where gone.contains(ObjectIdentifier(c)) { spare(c) }

        shown = tab.listing.map { (tab.path, $0, fm.sort(for: tab), fm.hiddenShown) }
        if offsets.count > 200 { offsets = offsets.filter { inside.contains($0.key) } }
        place()
        if came {
            let top = -active.contentView.contentInsets.top
            active.layoutSubtreeIfNeeded()
            panel.list.tile()
            active.contentView.scroll(to: NSPoint(x: 0, y: max(offsets[tab.path] ?? top, top)))
            active.reflectScrolledClipView(active.contentView)
        }
        selectionChanged()
        reveal(animated: false)
    }

    /// What is selected in the open folder changed: the last column follows.
    func selectionChanged() {
        let path = wanted
        guard next?.path != path else { return }
        if let next { spare(next) }
        next = path.map(make)
        next?.refresh(bySelection: true)
        place()
        if next != nil { reveal(animated: true) }
    }

    /// Columns that left the screen are used again for the next folder.
    private var spares: [SideColumn] = []
    private func spare(_ c: SideColumn) {
        c.removeFromSuperview()
        c.clear()
        if spares.count < 3 { spares.append(c) }
    }

    private func make(_ path: String) -> SideColumn {
        let c = spares.popLast() ?? SideColumn(fm: fm, panel: panel)
        c.path = path
        c.paint(panel.columnFill)
        strip.addSubview(c, positioned: .below, relativeTo: nil)
        // Its size is known before its place: rows can only be scrolled to in a column that has one.
        c.setFrameSize(NSSize(width: Self.width - 1, height: scroll.contentView.bounds.height))
        c.table.rowHeight = FilePanel.columnRowHeight(fm.textSize)
        c.layoutSubtreeIfNeeded()
        return c
    }

    func paint(_ fill: NSColor) {
        // The space after the last column is part of it.
        scroll.drawsBackground = fill != .clear
        scroll.backgroundColor = fill
        for c in above + [next].compactMap({ $0 }) + spares { c.paint(fill) }
    }
    func repaint() { for c in above + [next].compactMap({ $0 }) { c.repaint() } }

    // MARK: Layout (by hand: a column is a rectangle)

    override func layout() {
        super.layout()
        guard scroll.frame != bounds else { return }
        scroll.frame = bounds
        place()
        reveal(animated: false)
    }

    private func place() {
        let columns: [NSView] = above + [active] + [next].compactMap { $0 }
        let area = scroll.contentView.bounds.size, w = Self.width
        for (i, c) in columns.enumerated() { c.frame = NSRect(x: CGFloat(i) * w, y: 0, width: w - 1, height: area.height) }
        strip.setFrameSize(NSSize(width: max(CGFloat(columns.count) * w, area.width), height: area.height))
        while edges.count < columns.count {
            let e = ColumnEdge()
            e.onDrag = { [weak self] x, i in self?.drag(edge: i, to: x) }
            edges.append(e)
        }
        for (i, e) in edges.enumerated() {
            e.index = i
            e.frame = NSRect(x: CGFloat(i + 1) * w - 4, y: 0, width: 7, height: area.height)
            if i >= columns.count { e.removeFromSuperview() } else if e.superview == nil { strip.addSubview(e) }
        }
        panel.fitNameColumn(to: active.contentSize.width)
    }

    /// Every column is as wide as the others: the edge that is dragged stays under the pointer.
    private func drag(edge: Int, to x: CGFloat) {
        let old = Self.width
        Self.width = (x / CGFloat(edge + 1)).rounded()
        guard Self.width != old else { return }
        place()
    }

    /// Scrolls sideways, only as far as needed, to show the open folder and the one after it.
    private func reveal(animated: Bool) {
        let clip = scroll.contentView, w = Self.width
        let right = CGFloat(above.count + 1 + (next == nil ? 0 : 1)) * w, left = CGFloat(above.count) * w
        var x = clip.bounds.minX
        if right > x + clip.bounds.width { x = right - clip.bounds.width }
        if left < x { x = left }
        x = min(max(x, 0), max(strip.frame.width - clip.bounds.width, 0))
        guard abs(x - clip.bounds.minX) > 0.5 else { return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.16; clip.animator().setBoundsOrigin(NSPoint(x: x, y: 0)) }
        } else {
            clip.setBoundsOrigin(NSPoint(x: x, y: 0))
        }
        scroll.reflectScrolledClipView(clip)
    }

    // A swipe goes one way: sideways it moves the columns, up and down the one under the pointer.
    private var sideways: Bool?
    /// True when the event was for the columns, not for the list it was over.
    func takesScroll(_ event: NSEvent) -> Bool {
        if event.phase == .began || event.phase == .mayBegin { sideways = nil }
        let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
        if event.phase.isEmpty, event.momentumPhase.isEmpty { sideways = dx > dy } else if sideways == nil, dx + dy > 0 { sideways = dx > dy }
        guard sideways == true else { return false }
        scroll.scrollWheel(with: event)
        return true
    }

    // MARK: Keys

    /// → into the selected folder, ← back out to the one above.
    func step(into: Bool) -> Bool {
        if into {
            guard let path = wanted else { return false }
            fm.step(to: path, selecting: nil, orFirst: true)
        } else {
            guard let last = above.last else { return false }
            fm.step(to: last.path, selecting: last.marked)
        }
        return true
    }

    #if DEBUG
    /// Test hook: every column's folder and marked row, from the left; the open one as "[name]".
    var debugColumns: [String] {
        above.map { ($0.path as NSString).lastPathComponent + ">" + ($0.marked ?? "") } + ["[\((panel.shownTab.path as NSString).lastPathComponent)]"]
            + [next].compactMap { $0 }.map { ($0.path as NSString).lastPathComponent }
    }
    var debugNext: SideColumn? { next }
    var debugAbove: [SideColumn] { above }
    var debugActiveShown: Bool {
        let f = active.frame, v = scroll.contentView.bounds
        return f.minX >= v.minX - 1 && f.maxX <= v.maxX + 1
    }
    func debugDrag(edge: Int, to x: CGFloat) { drag(edge: edge, to: x) }
    #endif
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The line between two columns, which can be dragged.
private final class ColumnEdge: NSView {
    var index = 0
    var onDrag: (CGFloat, Int) -> Void = { _, _ in }

    override func draw(_ dirtyRect: NSRect) {
        (AppTheme.isFilo ? Filo.ink.withAlphaComponent(0.25) : NSColor.separatorColor).setFill()
        NSRect(x: 3, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        guard let strip = superview else { return }
        let grip = convert(event.locationInWindow, from: nil).x - 3.5
        while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type == .leftMouseDragged {
            onDrag(strip.convert(e.locationInWindow, from: nil).x - grip, index)
        }
    }
}

/// A column beside the open folder: a folder above it, or the one selected in it.
final class SideColumn: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private unowned let fm: FileManagerWindowController
    private unowned let panel: FilePanel
    private let scroll = NSScrollView()
    fileprivate let table = SideTable()
    private let note = UI.label("", size: 12, color: .tertiaryLabelColor)
    private var listing: ListingHandle?
    private var rows: [EntryRow?] = []
    private var sort: Sorting.Choice?
    private var withHidden = false
    private var generation = 0
    private lazy var watcher = FolderWatcher { [weak self] in self?.load() }

    var path = "" {
        didSet {
            guard path != oldValue else { return }
            watcher.watch(nil)
            // In an archive it is the open column that follows changes.
            if !path.isEmpty, !Packed.isInside(path) { watcher.watch(path) }
        }
    }
    /// The row that leads on to the open folder.
    var marked: String? { didSet { if marked != oldValue { mark() } } }
    var offset: CGFloat { scroll.contentView.bounds.minY }

    init(fm: FileManagerWindowController, panel: FilePanel) {
        self.fm = fm
        self.panel = panel
        super.init(frame: .zero)
        let c = NSTableColumn(identifier: .init("name"))
        c.resizingMask = .autoresizingMask
        table.addTableColumn(c)
        table.headerView = nil
        table.style = .fullWidth
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.owner = self
        table.registerForDraggedTypes([.fileURL, Packed.pasteboardType])
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        table.setAccessibilityLabel("Folder column")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        note.alignment = .center
        note.translatesAutoresizingMaskIntoConstraints = true
        addSubview(note)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        note.frame = NSRect(x: 8, y: (bounds.height / 2 - 10).rounded(), width: max(bounds.width - 16, 0), height: 20)
    }

    func paint(_ fill: NSColor) {
        table.backgroundColor = fill
        scroll.drawsBackground = fill != .clear
        scroll.backgroundColor = fill
    }

    /// Takes over a listing that is already read, scrolled as it was.
    func take(_ listing: ListingHandle, sort: Sorting.Choice, hidden: Bool, offset: CGFloat) {
        // A filter typed into the open folder is not kept once it is left.
        guard listing.count() == listing.total() else { return }
        self.sort = sort
        self.withHidden = hidden
        pendingOffset = offset
        show(listing)
    }
    private var pendingOffset: CGFloat?

    /// Reads the folder if it is not here yet, or if its order or the hidden files changed.
    func refresh(bySelection: Bool) {
        table.rowHeight = FilePanel.columnRowHeight(fm.textSize)
        let wanted = Sorting.choice(for: path)
        if listing == nil || sort != wanted || withHidden != fm.hiddenShown { load() } else { repaint() }
    }

    func clear() {
        generation += 1
        path = ""
        marked = nil
        listing = nil
        rows = []
        pendingOffset = nil
        note.stringValue = ""
        table.reloadData()
    }

    private func load() {
        generation += 1
        let gen = generation, path = self.path, sort = Sorting.choice(for: path), hidden = fm.hiddenShown, old = listing
        guard !path.isEmpty else { return }
        let same = old != nil && self.sort == sort && self.withHidden == hidden
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () -> ListingHandle in
                let l = try listDir(path: path, showHidden: hidden, backend: .bulk)
                if sort.field == .size { _ = IndexService.shared.fillSizes(l, wait: false) }
                if sort.field != .name || sort.descending { l.setView(field: sort.field, descending: sort.descending, query: "") }
                return l
            }
            var unchanged = false
            if same, let old, let fresh = try? result.get(), case .none = fresh.changesFrom(old: old) { unchanged = true }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, !unchanged else { return }
                self.sort = sort
                self.withHidden = hidden
                switch result {
                case .success(let l): self.show(l)
                case .failure(let error):
                    self.listing = nil
                    self.rows = []
                    self.table.reloadData()
                    let denied = "\(error)".contains("not permitted") || "\(error)".contains("ermission denied")
                    self.note.stringValue = denied ? "No permission to look inside" : "Can’t be read"
                }
            }
        }
    }

    private func show(_ l: ListingHandle) {
        listing = l
        rows = Array(repeating: nil, count: Int(l.count()))
        note.stringValue = rows.isEmpty ? "Empty" : ""
        table.reloadData()
        mark()
    }

    /// The rows in this column's own area, also while the column itself is off to the side.
    private var rowsHere: NSRange { table.rows(in: scroll.contentView.bounds) }

    func repaint() {
        let r = rowsHere
        table.reloadData(forRowIndexes: IndexSet(integersIn: r.location..<NSMaxRange(r)), columnIndexes: [0])
    }

    private func mark() {
        let row = marked.flatMap { listing?.indexOf(name: $0) }.map(Int.init)
        table.selectRowIndexes(row.map { [$0] } ?? [], byExtendingSelection: false)
        guard let row else { return }
        table.tile()
        if let y = pendingOffset {
            pendingOffset = nil
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if !rowsHere.contains(row) {
            // Far down in a folder that was never scrolled: in the middle, with its neighbours.
            let y = table.rect(ofRow: row).midY - scroll.contentView.bounds.height / 2
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, table.frame.height - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    // MARK: Rows

    private func row(_ i: Int) -> EntryRow? {
        guard rows.indices.contains(i) else { return nil }
        if rows[i] == nil { rows[i] = listing?.row(index: UInt32(i)) }
        return rows[i]
    }
    private func full(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let entry = row(index) else { return nil }
        let id = NSUserInterfaceItemIdentifier("name")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ListCell ?? ListCell(id: id)
        panel.fill(cell, entry: entry, path: full(entry.name), inArchive: Packed.isInside(path))
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("SideRow")
        let v = tableView.makeView(withIdentifier: id, owner: nil) as? ListRowView ?? ListRowView()
        v.identifier = id
        v.quiet = true
        v.lined = false
        return v
    }

    // MARK: Clicks

    @objc private func clicked() {
        fm.focus(panel.side)
        fm.step(to: path, selecting: row(table.clickedRow)?.name)
    }

    @objc private func doubleClicked() {
        guard let entry = row(table.clickedRow) else { return }
        fm.focus(panel.side)
        fm.openPaths([full(entry.name)])
    }

    fileprivate func menu(at event: NSEvent) {
        let name = row(table.row(at: table.convert(event.locationInWindow, from: nil)))?.name
        fm.focus(panel.side)
        fm.step(to: path, selecting: name) { [weak fm, weak panel] in
            guard let fm, let view = panel?.window?.contentView else { return }
            fm.contextMenu(onItems: name != nil).popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
        }
    }

    fileprivate func passes(_ event: NSEvent) -> Bool { panel.columnsTakeScroll(event) }

    #if DEBUG
    var debugNames: [String] { rows.indices.compactMap { row($0)?.name } }
    var debugNote: String { note.stringValue }
    var debugPlace: String { "y \(offset) pending \(pendingOffset.map { "\($0)" } ?? "-") table \(table.frame.size) in \(scroll.contentView.bounds.size) rows \(rows.count) marked \(table.selectedRow)" }
    func debugClick(_ name: String) { fm.step(to: path, selecting: name) }
    func debugScroll(to y: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)) }
    #endif

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let e = self.row(row) else { return nil }
        if Packed.place(path) != nil { return Packed.Dragged(full(e.name), isFolder: e.kind == .folder) }
        return URL(fileURLWithPath: full(e.name)) as NSURL
    }

    /// The folder under the pointer if it takes the files, else this column's own.
    private func target(_ info: NSDraggingInfo) -> (row: Int, folder: String, op: NSDragOperation) {
        let i = table.row(at: table.convert(info.draggingLocation, from: nil))
        if let e = row(i), e.kind == .folder {
            let op = DragDrop.operation(for: info, into: full(e.name))
            if !op.isEmpty { return (i, full(e.name), op) }
        }
        return (-1, path, DragDrop.operation(for: info, into: path))
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let t = target(info)
        tableView.setDropRow(t.row, dropOperation: .on)
        return t.op
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        DragDrop.perform(info, into: target(info).folder, fm: fm)
    }
}

/// The table in a side column. Keys stay with the open folder.
private final class SideTable: NSTableView {
    weak var owner: SideColumn?
    override var acceptsFirstResponder: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(at: event)
        return nil
    }
    override func scrollWheel(with event: NSEvent) {
        if owner?.passes(event) != true { super.scrollWheel(with: event) }
    }
}
