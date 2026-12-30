import AppKit
import UniformTypeIdentifiers

/// A folder in the preview pane: what is in it, as small pictures, and how much of each kind.
/// A click on something goes there. The same tiles as in the file grid, so the theme's folders,
/// thumbnails, tags and cloud files are treated alike.
final class FolderPreview: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    /// A folder was clicked, or a file (then with the folder it is in).
    var onOpen: (_ folder: String, _ file: String?) -> Void = { _, _ in }

    private(set) var path: String?
    private var listing: ListingHandle?
    private var count = 0
    private var showHidden = false, readsDisk = true, packed = false
    private var labelSize: CGFloat = 10
    private var generation = 0
    private lazy var watcher = FolderWatcher { [weak self] in self?.read() }

    private let summary = UI.label("", size: 11, color: .secondaryLabelColor)
    private let scroll = NSScrollView()
    private let grid = PeekGrid()
    private let layoutGrid = NSCollectionViewFlowLayout()
    /// Nothing in it, or nothing that may be looked at: the folder itself and a few words.
    private let icon = NSImageView()
    private let words = UI.label("", size: 12, color: .secondaryLabelColor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        summary.lineBreakMode = .byTruncatingTail
        words.alignment = .center
        icon.imageScaling = .scaleProportionallyUpOrDown
        layoutGrid.minimumInteritemSpacing = 0
        layoutGrid.minimumLineSpacing = 4
        layoutGrid.sectionInset = NSEdgeInsets(top: 2, left: Self.side, bottom: 8, right: Self.side)
        grid.collectionViewLayout = layoutGrid
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = false
        grid.backgroundColors = [.clear]
        grid.register(GridTile.self, forItemWithIdentifier: GridTile.id)
        grid.onClick = { [weak self] in self?.open($0) }
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for v in [summary, scroll, icon, words] as [NSView] { addSubview(v) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(iconsLoaded(_:)), name: Icons.loaded, object: nil)
        center.addObserver(self, selector: #selector(themeChanged), name: AppTheme.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let side: CGFloat = 6

    // MARK: Reading

    /// `packed`: in an archive, where nothing is on the disk to be watched or to make thumbnails from.
    func load(_ path: String, showHidden: Bool, readsDisk: Bool, packed: Bool, labelSize: CGFloat) {
        let same = path == self.path
        self.path = path
        self.showHidden = showHidden
        self.readsDisk = readsDisk
        self.packed = packed
        self.labelSize = min(labelSize, 12)
        if !same {
            listing = nil
            count = 0
            summary.stringValue = ""
            say(nil)
            grid.reloadData()
            scroll.contentView.scroll(to: .zero)
        }
        watcher.watch(packed ? nil : path)
        read()
    }

    func clear() {
        generation += 1
        watcher.watch(nil)
        path = nil
        listing = nil
        count = 0
        grid.reloadData()
    }

    private func read() {
        guard let path else { return }
        generation += 1
        let gen = generation, hidden = showHidden
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try listDir(path: path, showHidden: hidden, backend: .bulk) }
            let listing = try? result.get()
            if let listing {
                let sort = Sorting.choice(for: path)
                if sort.field != .name || sort.descending { listing.setView(field: sort.field, descending: sort.descending, query: "") }
            }
            let text = listing.map(Self.summary)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                self.listing = listing
                self.count = listing.map { Int($0.count()) } ?? 0
                self.summary.stringValue = text ?? ""
                self.say(listing == nil ? "FiloFinder may not look into this folder" : self.count == 0 ? "This folder is empty" : nil)
                self.grid.reloadData()
                self.needsLayout = true
            }
        }
    }

    /// "12 items · 3 folders, 8 pictures, 1 PDF": the three largest groups, and how many are left.
    private static func summary(_ listing: ListingHandle) -> String {
        let total = Int(listing.count())
        guard total > 0 else { return "" }
        var found: [String: Int] = [:]
        for i in 0..<listing.count() { if let row = listing.row(index: i) { found[kind(row), default: 0] += 1 } }
        let sorted = found.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        // One left over is named: that is no longer than counting it.
        let shown = sorted.count > 4 ? 3 : sorted.count
        var parts = sorted.prefix(shown).map { counted($0.value, $0.key) }
        let rest = sorted.dropFirst(shown).reduce(0) { $0 + $1.value }
        if rest > 0 { parts.append("\(rest.formatted()) more") }
        return "\(total.formatted()) \(total == 1 ? "item" : "items") · " + parts.joined(separator: ", ")
    }

    private static func counted(_ n: Int, _ kind: String) -> String {
        "\(n.formatted()) " + (n == 1 || kind == "music" ? kind : kind + "s")
    }

    private static func kind(_ row: EntryRow) -> String {
        switch row.kind {
        case .folder: return "folder"
        case .package: return row.name.hasSuffix(".app") ? "app" : "file"
        case .symlink: return "link"
        case .other: return "file"
        case .file: break
        }
        if isImageName(name: row.name) { return "picture" }
        guard let type = UTType(filenameExtension: (row.name as NSString).pathExtension.lowercased()) else { return "file" }
        if type.conforms(to: .movie) { return "video" }
        if type.conforms(to: .audio) { return "sound" }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return "archive" }
        if [.text, .compositeContent, .spreadsheet, .presentation, .epub].contains(where: type.conforms(to:)) { return "document" }
        return "file"
    }

    private func say(_ text: String?) {
        words.stringValue = text ?? ""
        words.isHidden = text == nil
        icon.isHidden = text == nil
        scroll.isHidden = text != nil
        if text != nil, let path { icon.image = Self.folderIcon(path) }
    }

    /// The folder as the theme draws it.
    private static func folderIcon(_ path: String) -> NSImage {
        AppTheme.isStyled ? GlassFolder.image(for: path) : NSWorkspace.shared.icon(for: .folder)
    }

    // MARK: Tiles

    private var cell: CGFloat = 90

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, top: CGFloat = 20
        summary.frame = NSRect(x: 8, y: h - top, width: max(0, w - 16), height: 16)
        scroll.frame = NSRect(x: 0, y: 0, width: w, height: max(0, h - top - 2))
        let room = scroll.contentSize.width - 2 * Self.side
        if room > 0 {
            let columns = max(2, (room / 100).rounded(.down))
            cell = (room / columns).rounded(.down)
            let size = NSSize(width: cell, height: (cell * 0.75 + 6 + GridTile.labelHeight(labelSize) + (AppTheme.isStyled ? 12 : 0)).rounded())
            if layoutGrid.itemSize != size {
                layoutGrid.itemSize = size
                grid.reloadData()
            }
        }
        let side = min(96, max(0, h - 60))
        icon.frame = NSRect(x: ((w - side) / 2).rounded(), y: ((h - side) / 2 + 12).rounded(), width: side, height: side)
        words.frame = NSRect(x: 8, y: icon.frame.minY - 26, width: max(0, w - 16), height: 18)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: GridTile.id, for: indexPath) as! GridTile
        guard let path, let row = listing?.row(index: UInt32(indexPath.item)) else { return tile }
        tile.labelSize = labelSize
        tile.configure(entry: row, path: (path as NSString).appendingPathComponent(row.name), cell: cell, previewing: false, readsDisk: readsDisk, packed: packed)
        tile.onPlay = { [weak self] in self?.open(indexPath.item) }
        tile.setPlayback(nil)
        tile.setHovered(grid.hovered == indexPath.item)
        tile.view.toolTip = row.kind == .folder ? "Open “\(row.name)”" : "Show “\(row.name)” in this folder"
        return tile
    }

    private func open(_ index: Int) {
        guard let path, index < count, let row = listing?.row(index: UInt32(index)) else { return }
        if row.kind == .folder { onOpen((path as NSString).appendingPathComponent(row.name), nil) } else { onOpen(path, row.name) }
    }

    @objc private func iconsLoaded(_ note: Notification) {
        guard path != nil, let paths = note.object as? Set<String> else { return }
        for case let tile as GridTile in grid.visibleItems() where paths.contains(tile.path) { tile.iconLoaded() }
    }

    @objc private func themeChanged() {
        guard path != nil else { return }
        if !icon.isHidden, let path { icon.image = Self.folderIcon(path) }
        needsLayout = true
        grid.reloadData()
    }

    #if DEBUG
    var debugSummary: String { summary.stringValue }
    var debugWords: String { words.isHidden ? "" : words.stringValue }
    var debugNames: [String] { (0..<count).compactMap { listing?.row(index: UInt32($0))?.name } }
    var debugTiles: [GridTile] { grid.visibleItems().compactMap { $0 as? GridTile } }
    /// Where to click for `name`: the middle of its picture.
    func debugPoint(_ name: String) -> (NSView, NSPoint)? {
        guard let tile = debugTiles.first(where: { ($0.path as NSString).lastPathComponent == name }) else { return nil }
        return (tile.view, NSPoint(x: tile.view.bounds.midX, y: tile.view.bounds.height - cell * 0.375))
    }
    /// No tile runs out of the pane at the side.
    var debugFits: Bool { !debugTiles.isEmpty && debugTiles.allSatisfy { let f = $0.view.convert($0.view.bounds, to: self); return f.minX >= 0 && f.maxX <= bounds.width } }
    #endif
}

/// The grid in a folder's preview: a click on something is enough, there is nothing to select.
private final class PeekGrid: NSCollectionView {
    var onClick: (Int) -> Void = { _ in }
    private(set) var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            for (i, on) in [(oldValue, false), (hovered, true)] {
                if let i, let tile = item(at: IndexPath(item: i, section: 0)) as? GridTile { tile.setHovered(on) }
            }
        }
    }
    private var pressed: Int?
    private var tracking: NSTrackingArea?

    /// The item under the pointer: its picture or its name, not the clear space round them.
    private func index(_ event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        // From the layout: `indexPathForItem(at:)` asks what is hit there, and that is always the grid.
        guard visibleRect.contains(point), let place = collectionViewLayout?.layoutAttributesForElements(in: NSRect(origin: point, size: NSSize(width: 1, height: 1)))
                .first(where: { $0.frame.contains(point) }), let i = place.indexPath?.item,
              let tile = item(at: IndexPath(item: i, section: 0)) as? GridTile, tile.covers(convert(point, to: tile.view)) else { return nil }
        return i
    }

    /// The tiles are only looked at: every click is the grid's.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override var acceptsFirstResponder: Bool { false } // the arrow keys stay with the files
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { hovered = index(event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func scrollWheel(with event: NSEvent) { hovered = nil; super.scrollWheel(with: event) }

    override func mouseDown(with event: NSEvent) { pressed = index(event) }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if let pressed, pressed == index(event) { onClick(pressed) }
    }
    override func reloadData() { hovered = nil; super.reloadData() }
}
