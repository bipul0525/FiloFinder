import AppKit

/// captools Toolbar (UI-SPEC §3), same controls in the same order.
/// It sits in the unified titlebar, right of the window buttons.
final class ToolbarView: DraggableBackgroundView {
    private unowned let fm: FileManagerWindowController

    // Left zone
    private var treeButton: NSButton!
    private var zipButton: NSButton!
    private var splitButton: NSButton!
    private var optionsButton: NSButton!
    private var themeButton: NSButton!
    private var trashButton: NSButton!
    // Action cluster
    private let cluster = ActionCluster()
    private var leftZone: NSView!
    /// In full screen macOS takes the window's three buttons away. FiloFinder's logo has their
    /// corner then, with a menu of what is otherwise in the menu bar, which is out of sight too.
    private var logoButton: HoverButton!
    private var leftLeading: NSLayoutConstraint!
    private var screenObservers: [NSObjectProtocol] = []
    private var previewCapsule: NSView!
    private var textGroup: NSStackView!
    private var trailingZone: NSStackView!
    private var clusterLeading: NSLayoutConstraint!
    private var lastFocus: Side?
    private var newFolderButton: NSButton!
    private var multiButton: NSButton!
    private var selectAllButton: NSButton!
    private var copyButton: NSButton!
    private var cutButton: NSButton!
    private var pasteButton: NSButton!
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var binActionButton: NSButton!
    private var deleteButton: NSButton!
    // View controls
    private var viewControls: NSStackView!
    private var listButton: NSButton!
    private var gridButton: NSButton!
    private var columnsButton: NSButton!
    private var zoomOutButton: NSButton!
    private var zoomInButton: NSButton!
    private var textSmallerButton: NSButton!
    private var textLargerButton: NSButton!
    private var pageGroup: NSStackView!
    private var pageLabel: NSTextField!
    private var previewGroup: NSStackView!
    private var previewButton: NSButton!
    private var zipGroup: NSStackView!
    private var zoomGroup: NSStackView!
    private var createZipButton: NSButton!
    private var updateButton: NSButton!
    private var transfersButton: TransfersButton!
    private var transfersObserver: NSObjectProtocol?, uploadsObserver: NSObjectProtocol?
    /// When a transfer became active; the button waits a moment so quick ones never flash it.
    private var transfersSince: CFTimeInterval = 0

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func b(_ symbol: String, _ tip: String, _ action: Selector, toggle: Bool = false) -> NSButton {
        Self.barButton(symbol, tip, target: fm, action: action, toggle: toggle)
    }

    /// A toolbar button: no frame of its own (its group's capsule is the frame), lit while on.
    private static func barButton(_ symbol: String, _ tip: String, target: AnyObject?, action: Selector?, toggle: Bool = false) -> NSButton {
        let button = HoverButton(symbol: symbol, tooltip: tip, target: target, action: action, size: 32, pointSize: 15)
        button.setButtonType(toggle ? .pushOnPushOff : .momentaryPushIn)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.isToggle = toggle
        button.cornerRadius = 13
        button.glassRadius = 15
        return button
    }

    private func build() {
        treeButton = b("sidebar.left", "Toggle Folder Tree", #selector(FileManagerWindowController.toggleTree(_:)), toggle: true)
        zipButton = b("archivebox", "Open & browse a ZIP file", #selector(FileManagerWindowController.openZip(_:)))
        splitButton = b("rectangle.split.2x1", "Split View (⌘M)", #selector(FileManagerWindowController.toggleSplit(_:)), toggle: true)
        let left = Capsule([treeButton, splitButton])
        leftZone = left
        // The floating cluster must never squash these buttons.
        left.setContentCompressionResistancePriority(.required, for: .horizontal)

        newFolderButton = b("folder.badge.plus", "New Folder", #selector(FileManagerWindowController.newFolder(_:)))
        multiButton = b("square", "Enable multi-select (S)", #selector(FileManagerWindowController.toggleMultiSelect(_:)), toggle: true)
        selectAllButton = b("checklist", "Select All (⌘A)", #selector(FileManagerWindowController.selectAllItems(_:)))
        copyButton = b("doc.on.doc", "Copy (⌘C)", #selector(FileManagerWindowController.copyItems(_:)))
        cutButton = b("scissors", "Cut (⌘X)", #selector(FileManagerWindowController.cutItems(_:)))
        pasteButton = b("doc.on.clipboard", "Paste (⌘V)", #selector(FileManagerWindowController.pasteItems(_:)))
        undoButton = b("arrow.uturn.backward", "Undo (⌘Z)", #selector(FileManagerWindowController.undoAction(_:)))
        redoButton = b("arrow.uturn.forward", "Redo (⇧⌘Z)", #selector(FileManagerWindowController.redoAction(_:)))
        binActionButton = b("trash", "Move to Recycle Bin (Del)", #selector(FileManagerWindowController.moveToBin(_:)))
        deleteButton = b("xmark.bin", "Delete permanently (⌘Del)", #selector(FileManagerWindowController.deletePermanently(_:)))
        cluster.setViews([
            newFolderButton, UI.separator(),
            multiButton, selectAllButton, UI.separator(),
            copyButton, cutButton, pasteButton, UI.separator(),
            undoButton, redoButton, UI.separator(),
            binActionButton, deleteButton,
        ])

        listButton = b("list.bullet", "List View", #selector(FileManagerWindowController.setListView(_:)), toggle: true)
        gridButton = b("square.grid.2x2", "Grid View", #selector(FileManagerWindowController.setGridView(_:)), toggle: true)
        columnsButton = b("rectangle.split.3x1", "Column View", #selector(FileManagerWindowController.setColumnView(_:)), toggle: true)
        zoomOutButton = b("minus.magnifyingglass", "Zoom Out", #selector(FileManagerWindowController.zoomOut(_:)))
        zoomInButton = b("plus.magnifyingglass", "Zoom In", #selector(FileManagerWindowController.zoomIn(_:)))
        pageLabel = UI.label("1/1", size: 10)
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        pageGroup = UI.hstack([UI.separator(),
                               b("chevron.up", "Page Up", #selector(FileManagerWindowController.pageUpAction(_:))),
                               pageLabel,
                               b("chevron.down", "Page Down", #selector(FileManagerWindowController.pageDownAction(_:)))])
        previewButton = b("sidebar.right", "Show Preview Pane (⌘P)", #selector(FileManagerWindowController.togglePreview(_:)), toggle: true)
        previewGroup = UI.hstack([previewButton])
        createZipButton = b("doc.zipper", "Create ZIP from selected files", #selector(FileManagerWindowController.createZip(_:)))
        zipGroup = UI.hstack([UI.separator(), createZipButton])
        textSmallerButton = b("textformat.size.smaller", "Smaller Name Text (⌥⌘−)", #selector(FileManagerWindowController.textSmaller(_:)))
        textLargerButton = b("textformat.size.larger", "Larger Name Text (⌥⌘+)", #selector(FileManagerWindowController.textLarger(_:)))
        textGroup = UI.hstack([UI.separator(), textSmallerButton, textLargerButton])
        zoomGroup = UI.hstack([UI.separator(), zoomOutButton, zoomInButton])
        viewControls = UI.hstack([listButton, gridButton, columnsButton, zoomGroup,
                                  textGroup, pageGroup, zipGroup])

        fitWidth()

        // Mac app, not a browser tool: no "Clear storage" button and no private
        // recycle bin — deletes go to the real macOS Trash (with Put Back).
        // View settings live in one menu (Finder-style "View Options"); the
        // preview pane is a panel toggle at the far right, mirroring the
        // folder-tree toggle at the far left.
        optionsButton = Self.barButton("slider.horizontal.3", "View Options", target: self, action: #selector(showViewOptions(_:)))
        themeButton = Self.barButton("paintpalette", "Theme", target: self, action: #selector(showThemes(_:)))
        // In colour and on its own, so it is found at a glance among the plain buttons.
        themeButton.image = NSImage(systemSymbolName: "paintpalette.fill", accessibilityDescription: "Theme")
        themeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            .applying(.preferringMulticolor())
        updateButton = Self.barButton("arrow.down.circle.fill", "Update available", target: Updater.shared,
                                      action: #selector(Updater.showUpdate(_:)))
        (updateButton as? HoverButton)?.tint = AppTheme.accent
        updateButton.isHidden = true
        trashButton = b("trash.circle", "Open Trash", #selector(FileManagerWindowController.openTrash(_:)))
        transfersButton = TransfersButton(target: self, action: #selector(showTransfers(_:)))
        transfersButton.isHidden = true
        transfersObserver = NotificationCenter.default.addObserver(forName: Transfers.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateTransfers()
        }
        uploadsObserver = NotificationCenter.default.addObserver(forName: UploadWatch.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateTransfers()
        }
        previewCapsule = Capsule([previewGroup])
        let trailing = UI.hstack([transfersButton, updateButton, Capsule([viewControls]), Capsule([optionsButton, trashButton]), Capsule([themeButton]), previewCapsule], spacing: 8)
        trailingZone = trailing
        logoButton = HoverButton(symbol: "folder", tooltip: "FiloFinder: storage, settings, leave full screen", target: self, action: #selector(showLogoMenu(_:)), size: 36, pointSize: 15)
        logoButton.image = Brand.mark(size: 26)
        logoButton.symbolConfiguration = nil
        logoButton.cornerRadius = 10
        logoButton.isHidden = true
        logoButton.setAccessibilityIdentifier("logoButton")
        addSubview(logoButton)
        leftLeading = left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TrafficLights.end)
        addSubview(left)
        addSubview(trailing)
        addSubview(cluster)
        // The action cluster floats: it sits above the focused pane and
        // slides when focus moves (captools "spacer A").
        clusterLeading = cluster.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            // Room for the window's close/minimise/zoom buttons, or for the logo.
            leftLeading,
            logoButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), logoButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            cluster.centerYAnchor.constraint(equalTo: centerYAnchor),
            cluster.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 10),
            cluster.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -10).withPriority(.init(900)),
            // Below 500, where a window holds its size: a wish to be further right must never stretch it.
            clusterLeading.withPriority(.init(490)),
        ])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        screenObservers.forEach(NotificationCenter.default.removeObserver)
        screenObservers = []
        guard let window else { return }
        for (name, full) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.didEnterFullScreenNotification, true),
                             (NSWindow.willExitFullScreenNotification, false), (NSWindow.didExitFullScreenNotification, false)] {
            screenObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in self?.setFullScreen(full) })
        }
        setFullScreen(window.styleMask.contains(.fullScreen))
    }

    deinit { screenObservers.forEach(NotificationCenter.default.removeObserver) }

    func setFullScreen(_ full: Bool) {
        guard logoButton.isHidden == full else { return }
        logoButton.isHidden = !full
        leftLeading.constant = full ? 10 + 36 + 8 : TrafficLights.end
        needsLayout = true
    }

    @objc private func showLogoMenu(_ sender: NSButton) {
        logoMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    func logoMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: Selector, _ target: AnyObject?, key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = target
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        typealias FM = FileManagerWindowController
        add("Storage", "chart.pie", #selector(FM.showStorage(_:)), fm)
        add("Free Up Space…", "sparkles", #selector(FM.showArchive(_:)), fm)
        add("Add Cloud Storage…", "cloud", #selector(FM.addCloudAccount(_:)), fm)
        menu.addItem(.separator())
        add("Settings…", "gearshape", #selector(SettingsWindow.show(_:)), SettingsWindow.shared, key: ",")
        add("Check for Updates…", "arrow.down.circle", #selector(Updater.showUpdate(_:)), Updater.shared)
        add("Send an Anonymous Message…", "bubble.left", #selector(AboutWindow.write(_:)), AboutWindow.shared)
        add("About FiloFinder", "info.circle", #selector(AboutWindow.show(_:)), AboutWindow.shared)
        menu.addItem(.separator())
        add("Leave Full Screen", "arrow.down.right.and.arrow.up.left", #selector(NSWindow.toggleFullScreen(_:)), window)
        return menu
    }

    override func layout() {
        super.layout()
        fitWidth()
        positionCluster(animated: false)
    }

    /// In a narrow window the least used groups step aside (they stay in the View menu).
    private func fitWidth() {
        guard let textGroup, let pageGroup, let zipGroup, let zoomGroup else { return }
        let width = bounds.width
        // Hidden until the width is known: shown, they would push a small window wider as it opens.
        // In split view half of it has to hold the action buttons too, over the right pane.
        let split = fm.splitMode
        let hideText = width < (split ? 1620 : 1170)
        let hideZip = split && width < 1460
        let hideZoom = split && width < 1370
        let hidePage = fm.viewMode != .grid || split || width < 1060
        if textGroup.isHidden != hideText { textGroup.isHidden = hideText }
        if pageGroup.isHidden != hidePage { pageGroup.isHidden = hidePage }
        if zipGroup.isHidden != hideZip { zipGroup.isHidden = hideZip }
        if zoomGroup.isHidden != hideZoom { zoomGroup.isHidden = hideZoom }
    }

    /// Puts the cluster over the focused pane: after the left buttons in
    /// single view or for the left pane; at the right pane's edge when the
    /// right pane is focused.
    func positionCluster(animated: Bool) {
        guard let window, let leftZone else { return }
        var x = leftZone.frame.maxX + 10
        if fm.splitMode, let paneRect = fm.paneFrameInWindow(fm.focused) {
            let paneX = convert(paneRect, from: nil).minX + 8
            // As far over the pane as there is room before the buttons on the right.
            let room = trailingZone.frame.minX - 10 - cluster.frame.width
            x = max(x, room > 0 ? min(paneX, room) : paneX)
        }
        _ = window
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_DEBUG"] != nil {
            FileHandle.standardError.write(Data("[cluster] split=\(fm.splitMode) focus=\(fm.focused) leftMax=\(leftZone.frame.maxX) pane=\(String(describing: fm.paneFrameInWindow(fm.focused))) x=\(x) const=\(clusterLeading.constant) clusterFrame=\(cluster.frame)\n".utf8))
        }
        #endif
        guard abs(clusterLeading.constant - x) > 0.5 else { return }
        // Set the final value first, then animate the frame change. Animating
        // the constraint itself let relayouts stop the slide half-way.
        clusterLeading.constant = x
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.allowsImplicitAnimation = true
                layoutSubtreeIfNeeded()
            }
        }
    }

    /// Re-reads state from the controller (enabled flags, toggles, labels).
    func update() {
        let tab = fm.activeTab
        let hasSel = !tab.selection.isEmpty
        let idle = !fm.ops.busy

        treeButton.state = fm.showTree ? .on : .off
        treeButton.image = NSImage(systemSymbolName: fm.showTree ? "sidebar.left" : "sidebar.squares.left",
                                   accessibilityDescription: "Toggle Folder Tree")
        treeButton.isEnabled = !fm.splitMode
        treeButton.toolTip = fm.splitMode ? "Folder Tree is available in full-screen view only" : "Toggle Folder Tree"
        zipButton.isEnabled = false
        zipButton.toolTip = "Open & browse a ZIP file — coming in v0.2"
        splitButton.isEnabled = true
        splitButton.state = fm.splitMode ? .on : .off
        splitButton.toolTip = fm.splitMode ? "Exit Split View (⌘M)" : "Split View (⌘M)"
        // Hidden files are being shown: a faint plate says something in there is switched on.
        (optionsButton as? HoverButton)?.resting = fm.showsHidden ? 0.1 : 0

        cluster.tone = fm.splitMode ? fm.focused.tone : .left
        cluster.marked = fm.splitMode
        let focus: Side = fm.splitMode ? fm.focused : .left
        positionCluster(animated: lastFocus != nil && lastFocus != focus)
        lastFocus = focus
        multiButton.state = fm.multiSelect ? .on : .off
        multiButton.image = NSImage(systemSymbolName: fm.multiSelect ? "checkmark.square" : "square",
                                    accessibilityDescription: "Multi-select")
        multiButton.toolTip = fm.multiSelect ? "Disable multi-select (S)" : "Enable multi-select (S)"
        // In an archive things can be copied out, and nothing can be changed.
        let fixed = tab.archive != nil
        newFolderButton.isEnabled = idle && !fixed
        for button: NSButton in [copyButton!, cutButton!, binActionButton!, deleteButton!] {
            button.isEnabled = hasSel && idle && (!fixed || button === copyButton)
        }
        pasteButton.isEnabled = fm.ops.canPaste && idle && !fixed
        undoButton.isEnabled = fm.ops.canUndo
        undoButton.toolTip = fm.ops.undoTitle.map { "Undo \($0) (⌘Z)" } ?? "Undo (⌘Z)"
        redoButton.isHidden = true // redo arrives later; no dead buttons in releases
        binActionButton.toolTip = "Move to Trash (Del)"

        listButton.state = fm.viewMode == .list ? .on : .off
        gridButton.state = fm.viewMode == .grid ? .on : .off
        columnsButton.state = fm.viewMode == .columns ? .on : .off
        zoomOutButton.isEnabled = fm.zoom > FileManagerWindowController.zoomRange.lowerBound + 0.001
        zoomInButton.isEnabled = fm.zoom < FileManagerWindowController.zoomRange.upperBound - 0.001
        textSmallerButton.isEnabled = fm.textSize > FileManagerWindowController.textSizeRange.lowerBound
        textLargerButton.isEnabled = fm.textSize < FileManagerWindowController.textSizeRange.upperBound
        fitWidth()
        previewGroup.isHidden = fm.splitMode
        previewCapsule.isHidden = fm.splitMode
        previewButton.state = fm.showPreview ? .on : .off
        previewButton.image = NSImage(systemSymbolName: "sidebar.right",
                                      accessibilityDescription: "Preview")
        previewButton.toolTip = fm.showPreview ? "Hide Preview Pane (⌘P)" : "Show Preview Pane (⌘P)"
        createZipButton.isEnabled = hasSel && idle && !fixed
        // Shown only while an update is waiting for the user's decision.
        updateButton.isHidden = Updater.shared.pendingVersion == nil
        updateButton.toolTip = Updater.shared.pendingVersion.map { "FiloFinder \($0) is available. Click to see what changed." }
    }

    /// The ring shows while something is being copied or moved (after
    /// half a second, so quick ones never flash it) and stays until a
    /// failure has been looked at.
    private func updateTransfers() {
        let transfers = Transfers.shared
        let active = !transfers.active.isEmpty
        let failed = transfers.jobs.contains { $0.state == .failed }
        // Files the cloud's own app is still sending: the ring stays, pointing up, until they are there.
        let uploads = UploadWatch.shared.active
        if active, transfersSince == 0 { transfersSince = CACurrentMediaTime() }
        if !active { transfersSince = 0 }
        let show = (active && CACurrentMediaTime() - transfersSince > 0.5) || failed || !uploads.isEmpty || transfersPopover?.isShown == true
        if transfersButton.isHidden == show { transfersButton.isHidden = !show }
        transfersButton.isUploading = !active && !uploads.isEmpty
        transfersButton.fraction = active ? transfers.fraction : uploads.isEmpty ? 1 : UploadWatch.shared.fraction
        transfersButton.toolTip = !active && !uploads.isEmpty ? uploads.map(\.title).joined(separator: "\n") : "Copies and moves"
    }

    private var transfersPopover: NSPopover?

    @objc func showTransfers(_ sender: Any?) {
        if let shown = transfersPopover, shown.isShown { shown.close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = TransfersPopover()
        transfersPopover = popover
        transfersButton.isHidden = false
        popover.show(relativeTo: transfersButton.bounds, of: transfersButton, preferredEdge: .maxY)
    }

    #if DEBUG
    var debugTransfersShown: Bool { !transfersButton.isHidden }
    /// Titles of the rows in the open transfers list, top first.
    var debugTransferTitles: [String] {
        guard let view = transfersPopover?.contentViewController?.view else { return [] }
        func walk(_ v: NSView) -> [TransferRow] { ((v as? TransferRow).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
        return walk(view).map(\.job.title)
    }
    #endif

    /// The themes, each with a folder as it draws them; one click changes the look at once.
    private var themeMenu: NSMenu {
        let menu = NSMenu()
        for (i, theme) in AppTheme.all.enumerated() {
            let item = NSMenuItem(title: theme.title, action: #selector(pickTheme(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.image = theme.sample
            item.toolTip = theme.about
            item.state = AppTheme.chosen == theme ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func showThemes(_ sender: NSButton) {
        themeMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    @objc private func pickTheme(_ sender: NSMenuItem) { AppTheme.chosen = AppTheme.all[sender.tag] }

    #if DEBUG
    var debugThemes: [String] { themeMenu.items.map { ($0.state == .on ? "✓" : "") + $0.title } }
    func debugPickTheme(_ i: Int) { pickTheme(themeMenu.items[i]) }
    #endif

    /// Finder-style View Options menu: every display setting in one place.
    @objc private func showViewOptions(_ sender: NSButton) {
        typealias FM = FileManagerWindowController
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, on: Bool? = nil, key: String = "", mods: NSEvent.ModifierFlags = [.command]) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = fm
            if let on { i.state = on ? .on : .off }
            menu.addItem(i)
        }
        item("Show Hidden Files", #selector(FM.toggleHidden(_:)), on: fm.showsHidden, key: ".", mods: [.command, .shift])
        item("Thumbnails on Network Drives", #selector(FM.toggleNetworkThumbnails(_:)), on: fm.networkThumbnails)
        menu.addItem(.separator())
        item("Folder Tree", #selector(FM.toggleTree(_:)), on: fm.showTree)
        item("Preview Pane", #selector(FM.togglePreview(_:)), on: fm.showPreview, key: "p")
        menu.addItem(.separator())
        item("Grid", #selector(FM.setGridView(_:)), on: fm.viewMode == .grid, key: "2")
        item("List", #selector(FM.setListView(_:)), on: fm.viewMode == .list, key: "1")
        item("Columns", #selector(FM.setColumnView(_:)), on: fm.viewMode == .columns, key: "3")
        menu.addItem(.separator())
        let sort = NSMenu()
        for (tag, field) in SortField.allCases.enumerated() {
            let i = NSMenuItem(title: field.title, action: #selector(FM.sortMenuChosen(_:)), keyEquivalent: "")
            i.target = fm
            i.tag = tag
            i.state = fm.currentSort == field ? .on : .off
            sort.addItem(i)
        }
        let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sortItem.submenu = sort
        menu.addItem(sortItem)
        let columns = NSMenu()
        for (tag, column) in FilePanel.optionalColumns.enumerated() {
            let i = NSMenuItem(title: column.1, action: #selector(FM.toggleColumn(_:)), keyEquivalent: "")
            i.target = fm
            i.tag = tag
            i.state = FilePanel.hiddenColumns.contains(column.0) ? .off : .on
            columns.addItem(i)
        }
        let columnsItem = NSMenuItem(title: "List Columns", action: nil, keyEquivalent: "")
        columnsItem.submenu = columns
        menu.addItem(columnsItem)
        menu.addItem(.separator())
        item("Bigger Name Text", #selector(FM.textLarger(_:)), key: "+", mods: [.command, .option])
        item("Smaller Name Text", #selector(FM.textSmaller(_:)), key: "-", mods: [.command, .option])
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    #if DEBUG
    var debugUpdateButtonShown: Bool { !updateButton.isHidden }
    #endif

    func updatePage(current: Int, total: Int) {
        let cur = NSAttributedString(string: "\(current)", attributes: [.foregroundColor: NSColor.labelColor])
        let rest = NSAttributedString(string: "/\(total)", attributes: [.foregroundColor: NSColor.tertiaryLabelColor])
        let s = NSMutableAttributedString(attributedString: cur)
        s.append(rest)
        s.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                       range: NSRange(location: 0, length: s.length))
        pageLabel.attributedStringValue = s
    }
}

/// The buttons that act on the files: a rounded group, framed in split view like the pane it acts on.
final class ActionCluster: NSView {
    private let stack = UI.hstack([], spacing: 2)
    var tone: Tone = .left { didSet { needsDisplay = true } }
    /// Split view: the cluster wears the frame of the pane it acts on.
    var marked = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        GlassPane.add(to: self)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setViews(_ views: [NSView]) {
        views.forEach(stack.addArrangedSubview)
    }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(AppTheme.isStyled ? 0 : 0.06).cgColor
        layer?.borderWidth = AppTheme.isFilo && marked ? Filo.line : marked ? 1.5 : AppTheme.isStyled ? 0 : 1
        layer?.borderColor = (marked ? (AppTheme.isFilo ? tone.edge : tone.frame) : NSColor.labelColor.withAlphaComponent(0.07)).cgColor
    }

    override func layout() { super.layout(); layer?.cornerRadius = bounds.height / 2 }

    override var wantsUpdateLayer: Bool { true }
}
