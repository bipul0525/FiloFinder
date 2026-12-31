import AppKit

/// One Filofinder window: captools' File Manager layout (UI-SPEC §2).
/// Owns all state; views read it and call back into the action methods.
final class FileManagerWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, NSMenuItemValidation {
    static let zoomRange: ClosedRange<CGFloat> = 0.5...2.5

    // MARK: State

    private(set) var tabs: [Tab] = []
    /// The tab-bar tab (left pane, or the only pane).
    private(set) var leftTab: Tab
    /// The right pane's tab in split view.
    private(set) var rightTab: Tab?
    private(set) var splitMode = false
    private(set) var focused: Side = .left
    private(set) var previewName: String?

    /// The tab every action applies to: the focused pane's.
    var activeTab: Tab { tab(for: splitMode ? focused : .left) }

    func tab(for side: Side) -> Tab {
        side == .right ? (rightTab ?? leftTab) : leftTab
    }
    var multiSelect = false

    var viewMode: ViewMode {
        get { ViewMode(rawValue: UserDefaults.standard.string(forKey: "viewMode") ?? "") ?? .grid }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "viewMode") }
    }
    var zoom: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1.0) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "zoom") }
    }
    static let textSizeRange: ClosedRange<CGFloat> = 8...20
    /// Size of file/folder names, separate from icon zoom (default 10 pt, captools).
    var textSize: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "textSize") as? Double ?? 10) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "textSize") }
    }
    var showTree: Bool {
        get { UserDefaults.standard.object(forKey: "showTree") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showTree") }
    }
    /// Thumbnails and custom icons for files on network drives. Off by
    /// default: each one is a read over the network, which is what makes
    /// browsing a NAS slow.
    var networkThumbnails: Bool {
        get { UserDefaults.standard.bool(forKey: "networkThumbnails") }
        set { UserDefaults.standard.set(newValue, forKey: "networkThumbnails") }
    }
    /// Whether rows of `tab` may read the disk for thumbnails and icons.
    func loadsThumbnails(for tab: Tab) -> Bool { (!tab.isNetwork || networkThumbnails) && tab.archive == nil }

    @objc func toggleNetworkThumbnails(_ sender: Any?) {
        networkThumbnails.toggle()
        leftPane.panel.reload()
        if splitMode { rightPane.panel.reload() }
        tree.reloadPreviews()
    }

    var showPreview: Bool {
        get { UserDefaults.standard.bool(forKey: "showPreview") }
        set { UserDefaults.standard.set(newValue, forKey: "showPreview") }
    }
    private var showHidden = false
    var hiddenShown: Bool { showHidden }

    /// The sort order of the folder a tab shows (remembered per folder).
    func sort(for tab: Tab) -> Sorting.Choice { Sorting.choice(for: tab.path) }

    // MARK: Views

    private var toolbar: ToolbarView!
    private var tabBar: TabBarView!
    private var breadcrumbs: BreadcrumbBar!
    private var tree: TreeSidebar!
    private let glassBase = NSVisualEffectView()
    private let nightSky = NightSky()
    #if DEBUG
    var debugGlassOn: Bool { !glassBase.isHidden && leftPane.panel.debugGlassOn }
    #endif
    var debugTree: TreeSidebar { tree }
    /// A copied picture, while there is one: save it here or mark it up.
    private(set) lazy var clipboardCard = ClipboardCard(fm: self)
    /// What is being done to files in this window, and the card that shows it.
    let work = WorkList()
    private(set) lazy var workCard = WorkCard(fm: self)
    private var leftPane: PaneView!
    // The right pane and the preview pane are built the first time they are
    // shown. Most launches never show them, and every view built before the
    // first frame is paid for in launch time.
    private var rightPaneIfBuilt: PaneView?
    private var rightPane: PaneView {
        if let pane = rightPaneIfBuilt { return pane }
        let pane = PaneView(fm: self, side: .right)
        pane.isHidden = true
        panes.addArrangedSubview(pane)
        rightPaneIfBuilt = pane
        return pane
    }
    private let panes = TintSplitView()
    /// The focused pane's file view.
    private var panel: FilePanel { (splitMode && focused == .right ? rightPane : leftPane).panel }
    private var previewIfBuilt: PreviewPaneView?
    private var preview: PreviewPaneView {
        if let pane = previewIfBuilt { return pane }
        let pane = PreviewPaneView(fm: self)
        pane.isHidden = true
        split.addArrangedSubview(pane)
        split.setHoldingPriority(.init(250), forSubviewAt: split.arrangedSubviews.count - 1)
        previewIfBuilt = pane
        return pane
    }
    private(set) lazy var ops = FileOps(fm: self)
    /// Live refresh for the folder shown in each pane.
    private var appearanceObservation: NSKeyValueObservation?
    private lazy var leftWatcher = FolderWatcher { [weak self] in self?.externalChange(.left) }
    private lazy var rightWatcher = FolderWatcher { [weak self] in self?.externalChange(.right) }
    private(set) lazy var quickLook = QuickLookController(fm: self)
    private var activity: String?
    private let split = TintSplitView()
    private static let toolbarHeight: CGFloat = 48
    private var trafficLights: TrafficLights?
    private let frameMonitor = FrameMonitor()
    private var frameText = ""

    init(path: String?, restoring session: SessionWindow? = nil) {
        let pinned = Self.loadPinnedTabs()
        // The tabs from last time are only names until they are looked at: twenty of them cost
        // what one does. The one in front is read now, so it has to be there.
        let earlier = (session?.tabs ?? []).map { place in
            let t = Tab(path: place.path)
            t.back = place.back
            return t
        }
        var open = pinned + earlier
        var front = session.flatMap { open.indices.contains($0.front) ? open[$0.front] : nil } ?? Tab(path: path ?? Tab.home)
        if session != nil, !Packed.exists(front.path) {
            open.removeAll { $0 === front && !$0.isPinned }
            front = Tab(path: Tab.home)
        }
        if !open.contains(where: { $0 === front }) { open.append(front) }
        leftTab = front
        tabs = open
        if let split = session?.split, (session?.tabs.count).map({ split < pinned.count + $0 }) == true {
            let other = (pinned + earlier)[split]
            if other !== front, open.contains(where: { $0 === other }) { rightTab = other }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed // captools has its own tab bar
        window.minSize = NSSize(width: 900, height: 480)
        window.setFrameAutosaveName("FilofinderMain")
        if window.frame.origin == .zero { window.center() }
        // A window that was once stretched wider than its screen (0.5.0 did that in split view) comes back whole.
        if let seen = window.screen?.visibleFrame, window.frame.width > seen.width {
            window.setFrame(NSRect(x: seen.minX, y: window.frame.minY, width: seen.width, height: window.frame.height), display: false)
        }
        super.init(window: window)
        window.delegate = self
        Perf.mark("window created")
        // The first folder is read while the views are being built, and
        // applied before the window is shown when it is ready in time
        // (it nearly always is), so the window opens with its files in place.
        let showFirstListing = load(leftTab)
        buildLayout()
        Perf.mark("layout built")
        tree.waitForListings = 0.03
        showFirstListing(0.05)
        if leftTab.listing == nil { refreshAll() }
        tree.waitForListings = 0
        Perf.mark("first refresh")
        trafficLights = TrafficLights(window: window, barHeight: Self.toolbarHeight)
        if session != nil {
            if session?.split != nil, rightTab != nil { toggleSplit(nil) }
            dropGoneTabs(earlier.filter { $0 !== front })
        }
    }

    // MARK: Tabs from last time

    /// Folders that are not there any more lose their tab. Asked off the main thread: one on a
    /// drive that does not answer must not hold up the window.
    private func dropGoneTabs(_ restored: [Tab]) {
        guard !restored.isEmpty else { return }
        let paths = restored.map(\.path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let gone = Set(paths.filter { !Packed.exists($0) })
            guard !gone.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                for t in restored where gone.contains(t.path) && t !== self.leftTab && t !== self.rightTab { self.tabs.removeAll { $0 === t } }
                self.refreshAll()
            }
        }
    }

    /// What it takes to have this window again. Tag views are left out: they are searches, not places.
    var session: SessionWindow {
        let kept = tabs.filter { !$0.isVirtual }
        func index(_ tab: Tab?) -> Int? { kept.firstIndex { $0 === tab } }
        return SessionWindow(tabs: kept.filter { !$0.isPinned }.map { .init(path: $0.path, back: $0.back.filter { !Tab.isPage($0) }.suffix(12)) },
                             front: index(leftTab) ?? 0, split: splitMode ? index(rightTab) : nil)
    }

    /// Tabs closed in this window, the last one first.
    private var closedTabs: [Tab] = []

    @objc func reopenClosedTab(_ sender: Any?) {
        guard let tab = closedTabs.popLast() else { NSSound.beep(); return }
        tabs.append(tab)
        tab.listing = nil
        switchTo(tab)
    }

    /// In an archive: unpack all of it into the folder it is in.
    @objc func extractAll(_ sender: Any?) {
        if let archive = activeTab.archive { ops.extract(archive) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        toolbar = Perf.measure("build toolbar") { ToolbarView(fm: self) }
        tabBar = TabBarView(fm: self)
        breadcrumbs = Perf.measure("build breadcrumbs") { BreadcrumbBar(fm: self) }
        tree = Perf.measure("build tree") { TreeSidebar(fm: self) }
        leftPane = Perf.measure("build file pane") { PaneView(fm: self, side: .left) }
        panes.isVertical = true
        panes.dividerStyle = .thick
        panes.hairline = true
        panes.delegate = self
        panes.addArrangedSubview(leftPane)

        let top = UI.bar(material: .titlebar, height: Self.toolbarHeight)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(toolbar)
        pin(toolbar, to: top)

        split.isVertical = true
        split.dividerStyle = .thin
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_PAINT_DIVIDERS"] != nil {
            split.tint = .systemRed
            panes.tint = .systemBlue
        }
        #endif
        split.delegate = self
        split.addArrangedSubview(tree)
        split.addArrangedSubview(panes)
        split.setHoldingPriority(.init(260), forSubviewAt: 0)
        split.setHoldingPriority(.init(200), forSubviewAt: 1)

        let body = NSView()
        split.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(split)
        pin(split, to: body)

        let line = NSBox()
        line.boxType = .separator
        tabBar.heightAnchor.constraint(equalToConstant: 36).isActive = true
        breadcrumbs.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let column = NSStackView(views: [top, tabBar, breadcrumbs, line, body])
        column.orientation = .vertical
        column.spacing = 0
        column.distribution = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        for v in column.arrangedSubviews {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        body.setContentHuggingPriority(.init(1), for: .vertical)
        // Glass theme: one sheet of frosted glass under everything.
        glassBase.material = AppTheme.glassMaterial
        glassBase.blendingMode = .behindWindow
        glassBase.state = .active
        glassBase.translatesAutoresizingMaskIntoConstraints = false
        glassBase.isHidden = !AppTheme.isGlass
        content.addSubview(glassBase)
        pin(glassBase, to: content)
        nightSky.translatesAutoresizingMaskIntoConstraints = false
        nightSky.isHidden = !AppTheme.isStyled
        content.addSubview(nightSky)
        pin(nightSky, to: content)
        window?.appearance = AppTheme.appearance
        NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.glassBase.isHidden = !AppTheme.isGlass
            self.nightSky.isHidden = !AppTheme.isStyled
            self.nightSky.needsDisplay = true
            self.window?.appearance = AppTheme.appearance
            self.appearanceChanged()
        }
        content.addSubview(column)
        pin(column, to: content)

        // A copied picture, while there is one: offered over the foot of the file area.
        content.addSubview(clipboardCard)
        let middle = clipboardCard.centerXAnchor.constraint(equalTo: panes.centerXAnchor)
        let corner = clipboardCard.trailingAnchor.constraint(equalTo: panes.trailingAnchor, constant: -18)
        let fits = clipboardCard.widthAnchor.constraint(lessThanOrEqualTo: panes.widthAnchor, constant: -24)
        fits.priority = .defaultHigh
        clipboardCard.middle = middle
        clipboardCard.corner = corner
        NSLayoutConstraint.activate([middle, fits, clipboardCard.bottomAnchor.constraint(equalTo: panes.bottomAnchor, constant: -40)])
        content.addSubview(workCard)
        let foot = workCard.bottomAnchor.constraint(equalTo: panes.bottomAnchor, constant: -40)
        workCard.foot = foot
        NSLayoutConstraint.activate([foot, workCard.centerXAnchor.constraint(equalTo: panes.centerXAnchor),
                                     workCard.widthAnchor.constraint(lessThanOrEqualTo: panes.widthAnchor, constant: -24)])

        // Light/Dark switch: colours baked into layers and labels must be
        // rebuilt right away, not on the next relaunch.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.appearanceChanged() }
        }

        NotificationCenter.default.addObserver(forName: Updater.changed, object: nil, queue: .main) { [weak self] _ in
            self?.toolbar.update()
        }

        // Something changed deeper down: the sizes of the folders on screen follow.
        NotificationCenter.default.addObserver(forName: IndexService.changed, object: nil, queue: .main) { [weak self] note in
            self?.indexChanged(paths: note.userInfo?["paths"] as? [String])
            Icons.recheckFolders()
        }

        // Tags changed (context menu): refresh dots everywhere.
        NotificationCenter.default.addObserver(forName: Tags.changed, object: nil, queue: .main) { [weak self] _ in
            Tags.clearCache()
            guard let self else { return }
            self.leftPane.panel.reloadVisible()
            if self.splitMode { self.rightPane.panel.reloadVisible() }
            if self.activeTab.isVirtual { self.refresh(nil) }
        }

        // A file reached the cloud, or did not.
        NotificationCenter.default.addObserver(forName: UploadWatch.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            CloudBadge.recheck()
            NotificationCenter.default.post(name: CloudBadge.changed, object: nil)
            self.updateStatus()
        }

        frameMonitor.onReport = { [weak self] r in
            self?.frameText = String(format: "%.0f fps @ %.0f Hz · dropped %d", r.fps, r.refreshHz, r.dropped)
            self?.updateStatus()
        }

        // The old AppKit autosave stored a 0-width tree after split view hid it.
        UserDefaults.standard.removeObject(forKey: "NSSplitView Subview Frames FilofinderSplit")
    }

    // Side panel widths are remembered by us, only while visible, so hiding
    // a panel (split view) can never save it as 0 px wide.
    private var treeWidth: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "treeWidth") as? Double ?? 220) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "treeWidth") }
    }
    private var previewWidth: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "previewWidth") as? Double ?? 400) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "previewWidth") }
    }
    private var restoringWidths = false
    private var panelsLaidOutFor: [Bool]?

    /// Gives visible side panels their remembered width (captools defaults:
    /// tree 220, preview 400) whenever they appear.
    private func restoreSideWidths() {
        // Only when a panel has appeared or gone: that is the only time the
        // widths can be off, and finding out means laying the window out on
        // the spot, which is far too slow to do on every folder change.
        let shown = [tree.isHidden, previewIfBuilt?.isHidden ?? true, splitMode]
        guard shown != panelsLaidOutFor else { return }
        panelsLaidOutFor = shown
        restoringWidths = true
        defer { restoringWidths = false }
        split.layoutSubtreeIfNeeded()
        // Preview first. A panel that has just been added starts with the
        // whole width, leaving the file panes none, and the tree's divider
        // cannot move while there is nothing next to it to take room from.
        if let preview = previewIfBuilt, !preview.isHidden, preview.frame.width < 200 || abs(preview.frame.width - previewWidth) > 1 {
            split.setPosition(split.bounds.width - min(max(previewWidth, 200), 700) - split.dividerThickness, ofDividerAt: 1)
        }
        if !tree.isHidden, tree.frame.width < 80 || abs(tree.frame.width - sidebarWidth) > 1 {
            split.setPosition(sidebarWidth, ofDividerAt: 0)
        }
    }

    private var sidebarWidth: CGFloat { min(max(treeWidth, 80), 540) }

    /// A page takes the whole file area: under the tabs and the path bar,
    /// beside the folder tree (which stays, so another place is one click
    /// away). Its top is the tree's top, so the two line up at any width.
    private func pinPage(_ page: NSView) {
        guard let content = window?.contentView else { return }
        content.addSubview(page)
        // The left edge follows the tree's width by hand: a constraint to
        // the split view's pane would let the page push the divider.
        let leading = page.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: pageInset)
        pageLeading.append(leading)
        NSLayoutConstraint.activate([
            leading, page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.topAnchor.constraint(equalTo: split.topAnchor), page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    /// What the path bar says while a page covers the files (nil: a folder is showing).
    var pageTitle: [String]? {
        if storageBuilt, !storagePage.isHidden { return ["Storage"] }
        if archiveBuilt, !archivePage.isHidden { return ["Free Up Space"] }
        if cloudBuilt, !cloudPage.isHidden { return ["Cloud"] + (cloudPage.shownTitle.map { [$0] } ?? []) }
        return nil
    }
    /// The cloud account on screen, if one is.
    var shownCloudAccount: String? { cloudBuilt && !cloudPage.isHidden ? cloudPage.shownID : nil }
    /// A page opened, closed or changed what it shows.
    func pageChanged() {
        guard !applyingPage else { return }
        notePage()
        pageRefresh()
    }

    // A page belongs to the tab it was opened in: it is a place in that tab's history, so Back
    // leaves it, Forward returns to it, and other tabs keep showing their folders.
    private var applyingPage = false
    /// The page on screen, as a place (nil: the files are showing).
    private var visiblePage: String? {
        if storageBuilt, !storagePage.isHidden { return storagePage.location }
        if archiveBuilt, !archivePage.isHidden { return Tab.freeUpPage }
        if cloudBuilt, !cloudPage.isHidden {
            return cloudPage.shownID.map { [Tab.cloudPage, $0].joined(separator: Tab.pageSeparator) } ?? Tab.cloudPage
        }
        return nil
    }
    /// The pages changed on their own (a click inside one, its close button): the tab went there.
    private func notePage() {
        let tab = activeTab, now = visiblePage
        guard now != tab.page else { return }
        tab.back.append(tab.page ?? tab.path)
        tab.forward.removeAll()
        tab.page = now
    }
    private func pageRefresh() {
        breadcrumbs.update()
        tabBar.update()
        toolbar.update()
        tree.update()
        window?.title = activeTab.name
    }
    /// Several pages open and close in `body`: count it as one step.
    private func changingPage(_ body: () -> Void) {
        if applyingPage { body(); return }
        applyingPage = true
        body()
        applyingPage = false
        notePage()
        pageRefresh()
    }
    /// Puts on screen what the tab says (after Back, Forward or a change of tab).
    private func showPage(_ page: String?) {
        applyingPage = true
        defer { applyingPage = false }
        let parts = page?.components(separatedBy: Tab.pageSeparator) ?? []
        let kind = parts.first
        if kind != Tab.storagePage, storageBuilt { storagePage.close() }
        if kind != Tab.freeUpPage, archiveBuilt { archivePage.close() }
        if kind != Tab.cloudPage, cloudBuilt { cloudPage.close() }
        if kind != nil { searchPanel.close() }
        switch kind {
        case Tab.storagePage:
            if parts.count == 3 { storagePage.open(place: parts[1], path: parts[2]) } else { storagePage.open() }
        case Tab.freeUpPage:
            if archivePage.isHidden { archivePage.open() }
        case Tab.cloudPage:
            if parts.count == 2 { cloudPage.open(account: parts[1]) } else { cloudPage.openForm() }
        default: break
        }
        // What could not be shown (a drive or account that is gone) is not kept as the place.
        activeTab.page = visiblePage
        pageRefresh()
    }
    /// Back and Forward: a folder or a page.
    private func move(_ tab: Tab, to place: String, done: @escaping () -> Void) {
        if Tab.isPage(place) {
            done()
            tab.page = place
            refreshAll()
        } else if tab.page != nil, place == tab.path, tab.listing != nil {
            done()
            tab.page = nil
            refreshAll()
        } else {
            go(tab, to: place) {
                done()
                tab.page = nil
            }
        }
    }
    var debugCrumbs: [String] { breadcrumbs.debugCrumbs }
    var debugPathBar: BreadcrumbBar { breadcrumbs }

    private var pageLeading: [NSLayoutConstraint] = []
    /// Where the file area starts, from the window's left edge.
    private var pageInset: CGFloat {
        guard let content = window?.contentView else { return 0 }
        return max(0, panes.convert(panes.bounds, to: content).minX)
    }

    /// Closes whichever page is open (going to a folder shows the files again).
    func closePages() {
        changingPage {
            if storageBuilt { storagePage.close() }
            if archiveBuilt { archivePage.close() }
            if cloudBuilt { cloudPage.close() }
        }
    }
    private var storageBuilt = false, archiveBuilt = false, cloudBuilt = false
    var pageIsOpen: Bool {
        (storageBuilt && !storagePage.isHidden) || (archiveBuilt && !archivePage.isHidden) || (cloudBuilt && !cloudPage.isHidden)
    }

    private func pin(_ v: NSView, to parent: NSView) {
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: parent.leadingAnchor), v.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            v.topAnchor.constraint(equalTo: parent.topAnchor), v.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    /// No divider next to a hidden panel. (AppKit would otherwise keep
    /// drawing it at the hidden panel's old edge — the "ghost line" left
    /// behind after closing the folder tree.)
    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        let views = splitView.arrangedSubviews
        guard dividerIndex + 1 < views.count else { return true }
        return views[dividerIndex].isHidden || views[dividerIndex + 1].isHidden
    }

    // Tree 80–540, preview 200–700; split panes at least 20% each (captools limits), and wide enough to work in.
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        if splitView === panes { return max(splitView.bounds.width * 0.2, 280) }
        return index == 0 ? 80 : max(proposed, splitView.bounds.width - 700)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        if splitView === panes { return min(splitView.bounds.width * 0.8, splitView.bounds.width - 280) }
        return index == 0 ? 540 : min(proposed, splitView.bounds.width - 200)
    }

    // MARK: Refresh

    private func appearanceChanged() {
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            refreshAll()
            leftPane.panel.reloadVisible()
            if splitMode { rightPane.panel.reloadVisible() }
            window?.contentView?.needsDisplay = true
            window?.contentView?.subviews.forEach { $0.needsDisplay = true }
        }
        trafficLights?.place()
    }

    /// Something outside Filofinder changed a visible folder: re-list it,
    /// keeping the selection (skipped while our own job is running — it
    /// refreshes when done).
    private func externalChange(_ side: Side) {
        // Not while the pane is on its way to another folder: a refresh of
        // the old one would cancel that.
        guard !ops.busy, side == .left || splitMode, !tab(for: side).loading else { return }
        load(tab(for: side), keepSelection: true, quiet: true)
    }

    private func updateWatchers() {
        leftWatcher.watch(leftTab.isVirtual || leftTab.accessDenied ? nil : leftTab.diskFolder)
        rightWatcher.watch(splitMode && !(rightTab?.isVirtual ?? true) ? rightTab?.diskFolder : nil)
    }

    /// Shows or hides the panels for the current mode.
    private func showPanels() {
        tabBar.isHidden = splitMode
        breadcrumbs.isHidden = splitMode
        tree.isHidden = splitMode || !showTree
        if showPreview && !splitMode { preview.isHidden = false } else { previewIfBuilt?.isHidden = true }
        if splitMode { rightPane.isHidden = false } else { rightPaneIfBuilt?.isHidden = true }
        split.adjustSubviews()
        panes.adjustSubviews()
    }

    func refreshAll() {
        if !applyingPage, activeTab.page != visiblePage { showPage(activeTab.page) }
        updateWatchers()
        // captools: split view hides the tab bar, breadcrumbs, tree and
        // preview pane; each pane gets its own header and status bar.
        showPanels()
        // Content first, layout second: the views below only note that
        // they need new rows, and the one layout pass that follows creates
        // them. The other way round, the first layout builds rows that
        // the reload then throws away.
        toolbar.update()
        if !splitMode {
            tabBar.update()
            breadcrumbs.update()
            breadcrumbs.search.show(leftTab.query)
        }
        if showTree && !splitMode { tree.update() }
        leftPane.update()
        if splitMode { rightPane.update() }
        if showPreview && !splitMode { preview.update() }
        Perf.measure("first layout") { restoreSideWidths() }
        updateStatus()
        window?.title = activeTab.name
        window?.representedURL = URL(fileURLWithPath: activeTab.archive ?? activeTab.path)
        NotificationCenter.default.post(name: Sessions.changed, object: self)
    }

    private func updateStatus() {
        let notes = [showHidden ? "Hidden files shown" : "", frameText].filter { !$0.isEmpty }.joined(separator: " · ")
        leftPane.footer.update(tab: leftTab, note: (focused == .left ? activity : nil) ?? notes, tone: .left)
        if splitMode, let r = rightTab {
            rightPane.footer.update(tab: r, note: (focused == .right ? activity : nil) ?? "", tone: .right)
        }
        breadcrumbs.search.setMatchCount(leftTab.listing.map { Int($0.count()) })
        // With something selected and the preview pane closed, a tab at the edge offers it.
        leftPane.showPreviewTab(!showPreview && !splitMode && leftTab.page == nil && !leftTab.selection.isEmpty)
    }

    /// The Preview tab at the edge of the files.
    func openPreview() {
        guard !showPreview else { return }
        togglePreview(nil)
    }

    func debugTreeClick(row: Int) { tree.debugClick(row: row) }

    #if DEBUG
    func debugTreeRows() -> String { tree.debugRows() }
    var debugToolbar: ToolbarView { toolbar }
    var debugPanel: FilePanel { panel }
    var debugTransfersShown: Bool { toolbar.debugTransfersShown }
    func debugOpenTab(_ path: String) { let t = Tab(path: path); tabs.append(t); switchTo(t) }
    var debugSelectedText: String? { leftPane.footer.debugSelectedText }
    var debugInspector: PreviewPaneView { preview }
    func debugPane(_ side: Side) -> PaneView { side == .left ? leftPane : rightPane }
    var debugPanes: NSSplitView { panes }
    var debugPreviewTab: Bool { leftPane.previewTabShown }
    var debugSelectedSize: String { leftPane.footer.debugSelectedSize }
    func debugRefreshStatus() { updateStatus() }

    func debugDumpLayout() -> String {
        func f(_ v: NSView) -> String { "\(type(of: v)) hidden=\(v.isHidden) frame=\(v.frame)" }
        var out = "split: \(split.frame) divider=\(split.dividerThickness)\n"
        for v in split.subviews { out += "  split.sub \(f(v))\n" }
        for v in panes.subviews { out += "  panes.sub \(f(v))\n" }
        return out
    }
    #endif

    /// A pane's frame in window coordinates (the toolbar aligns to it).
    func paneFrameInWindow(_ side: Side) -> NSRect? {
        guard let pane: NSView = side == .right ? rightPaneIfBuilt : leftPane, !pane.isHidden, pane.window != nil else { return nil }
        return pane.convert(pane.bounds, to: nil)
    }

    /// Divider drags and window resizes move the panes; keep the cluster aligned.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        toolbar?.positionCluster(animated: false)
        let inset = pageInset
        for c in pageLeading where c.constant != inset { c.constant = inset }
        // Remember widths the user sets by dragging (visible panels only).
        // Not before they have been given back once either: until then the panels only share the window equally.
        guard (notification.object as? NSSplitView) === split, !restoringWidths, panelsLaidOutFor != nil else { return }
        if let tree, !tree.isHidden, tree.frame.width >= 80 {
            treeWidth = tree.frame.width
        }
        if let preview = previewIfBuilt, !preview.isHidden, preview.frame.width >= 200 { previewWidth = preview.frame.width }
    }

    /// Makes `side` the target of toolbar and keyboard actions (the pointer
    /// in the pane, a click, or Tab). Only the panes' chrome changes; the file lists are
    /// left alone, so focusing mid-click never rebuilds what was clicked.
    func focus(_ side: Side) {
        let side = splitMode ? side : .left
        guard side != focused else { return }
        focused = side
        toolbar.update()
        leftPane.updateFocus()
        if splitMode { rightPane.updateFocus() }
        updateStatus()
        quickLook.selectionChanged()
        window?.title = activeTab.name
    }

    /// The pointer has come to rest in a pane. Not while a name or a filter is being typed: that would end it.
    func pointerRested(in side: Side) {
        guard splitMode, side != focused, let window, window.attachedSheet == nil, !(window.firstResponder is NSText) else { return }
        focus(side)
        window.makeFirstResponder(focusTarget)
    }

    var focusTarget: NSView { panel.focusTarget }

    func selectionDidChange() {
        if showPreview { syncPreviewToSelection() } else { considerAutoPreview(clicked: AutoPreview.isPlainClick(NSApp.currentEvent)) }
        quickLook.selectionChanged()
        toolbar.update()
        updateStatus()
    }

    func pageChanged(current: Int, total: Int) {
        toolbar.updatePage(current: current, total: total)
    }

    // MARK: Loading

    /// What the background half of `load` hands back to the main thread.
    private final class Loaded {
        var result: Result<ListingHandle, Error>?
        /// Quiet refreshes: how the new listing differs from the one on screen.
        var change: ListingChange?
        var isNetwork = false
        /// Signalled once the fields above are final.
        let ready = DispatchSemaphore(value: 0)
        /// Main thread only: the result has been applied (or dropped).
        var delivered = false
        /// Folder sizes were filled in from the disk index.
        var sized = false
    }

    /// Lists `path` (default: the tab's folder) off the main thread. A newer
    /// request bumps `generation`, so a slow older listing never overwrites
    /// a newer one. The current folder stays on screen until the new one is
    /// ready (Finder behaviour); `onSuccess` runs only if the new folder opened.
    ///
    /// `quiet` is for refreshes nobody asked for (the folder changed on
    /// disk): no spinner, and only what actually changed is redrawn. If
    /// nothing a row shows is different, nothing is touched at all.
    ///
    /// Returns a function that waits up to the given time for the listing
    /// and applies it right there on the main thread. Launch uses it so the
    /// first window appears with its files already in place.
    @discardableResult
    private func load(_ tab: Tab, path target: String? = nil, keepSelection: Bool = false, quiet: Bool = false,
                      onSuccess: (() -> Void)? = nil) -> (TimeInterval) -> Void {
        let path = target ?? tab.path
        tab.generation += 1
        let gen = tab.generation
        let started = CACurrentMediaTime()
        let sort = Sorting.choice(for: (path as NSString).standardizingPath)
        let hidden = showHidden, field = sort.field, desc = sort.descending, query = target == nil ? tab.query : ""
        let shown = quiet && target == nil ? tab.listing : nil
        if !quiet {
            tab.loading = true
            // A slow open is almost always macOS checking privacy permission
            // (Desktop, Documents, Downloads, drives). Say so instead of looking frozen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, tab.loading, tab.generation == gen, self.pane(showing: tab) != nil else { return }
                let name = (path as NSString).lastPathComponent
                self.setActivity("Opening “\(name)”… if macOS is asking for permission, click Allow")
            }
        }
        let loaded = Loaded()
        let deliver = { [weak self] in
            guard !loaded.delivered, let result = loaded.result else { return }
            loaded.delivered = true
            guard let self, gen == tab.generation else { return }
            if !loaded.sized, path.hasPrefix("/"), IndexService.shared.hasIndex, let listing = try? result.get() {
                // The index was busy while the folder was read: ask again, off the main thread.
                DispatchQueue.main.async { [weak self] in
                    if tab.listing === listing { self?.refreshSizes(tab, listing) }
                }
            }
            self.finishLoad(tab, path: path, isNavigation: target != nil, result: result, change: loaded.change, shown: shown,
                            isNetwork: loaded.isNetwork, view: (field, desc, query), keepSelection: keepSelection,
                            started: started, onSuccess: onSuccess)
        }
        DispatchQueue.global(qos: .userInteractive).async {
            let result = Result { () -> ListingHandle in
                // Tag tabs list Spotlight results instead of a folder.
                let l = try Tags.tag(fromPath: path).map { listPaths(paths: Tags.search($0), title: path, showHidden: hidden) }
                    ?? listDir(path: path, showHidden: hidden, backend: .bulk)
                // How much each folder holds, when the disk index knows.
                // Opening a folder never waits for the index: if it is busy
                // this instant, the sizes follow a moment later.
                if path.hasPrefix("/") { loaded.sized = IndexService.shared.fillSizes(l, wait: false) != 0 }
                if field != .name || desc || !query.isEmpty { l.setView(field: field, descending: desc, query: query) }
                return l
            }
            if let shown, let fresh = try? result.get() { loaded.change = fresh.changesFrom(old: shown) }
            if path.hasPrefix("/") { loaded.isNetwork = Volumes.isNetwork(path) }
            loaded.result = result
            Perf.mark("listing read")
            loaded.ready.signal()
            DispatchQueue.main.async(execute: deliver)
        }
        return { timeout in
            if loaded.ready.wait(timeout: .now() + timeout) == .success { deliver() }
        }
    }

    private func finishLoad(_ tab: Tab, path: String, isNavigation: Bool, result: Result<ListingHandle, Error>,
                            change: ListingChange?, shown: ListingHandle?, isNetwork: Bool,
                            view: (field: SortField, descending: Bool, query: String), keepSelection: Bool,
                            started: CFTimeInterval, onSuccess: (() -> Void)?) {
        tab.loading = false
        if CloudSync.place(of: path) != nil { CloudBadge.recheck() }
        if activity?.hasPrefix("Opening “") == true { setActivity(nil) }
        switch result {
        case .success(let listing):
            // The sort or filter changed while this was being read: bring
            // the listing up to date, and don't trust a comparison made
            // against the old order.
            var change = change
            let query = isNavigation ? "" : tab.query
            let sort = Sorting.choice(for: listing.path())
            if view.field != sort.field || view.descending != sort.descending || view.query != query {
                listing.setView(field: sort.field, descending: sort.descending, query: query)
                change = nil
            }
            // A quiet refresh of the listing that is still on screen.
            if let change, let shown, tab.listing === shown, !tab.accessDenied {
                Perf.mark("quiet refresh of \((path as NSString).lastPathComponent): \(change)")
                switch change {
                case .none:
                    return
                case .rows(let rows):
                    tab.listing = listing
                    tab.resetRows()
                    pane(showing: tab)?.panel.reloadRows(rows)
                    updateStatus()
                    // A file that changed keeps its name: the preview draws it again.
                    if showPreview && !splitMode { preview.update() }
                    return
                case .structure:
                    Icons.recheckFolders()
                    tab.listing = listing
                    tab.resetRows()
                    dropGone(tab)
                    Tags.clearCache()
                    if let pane = pane(showing: tab) {
                        pane.panel.reload()
                        toolbar.update()
                        updateStatus()
                        if showPreview && !splitMode { preview.update() }
                        quickLook.selectionChanged()
                    }
                    return
                }
            }
            Tags.clearCache()
            Icons.recheckFolders()
            tab.accessDenied = false
            tab.isNetwork = isNetwork
            if !keepSelection { tab.selection = [] }
            if isNavigation {
                tab.query = ""
                Recents.note(listing.path())
            }
            onSuccess?()
            tab.listing = listing
            tab.path = listing.path()
            tab.resetRows()
            dropGone(tab)
            let s = listing.stats()
            tab.timing = String(format: "list %.0f ms · sort %.0f ms · %.0f ms total",
                                 Double(s.listMicros) / 1000, Double(s.sortMicros) / 1000,
                                 (CACurrentMediaTime() - started) * 1000)
            if let pane = pane(showing: tab) {
                if !keepSelection { pane.panel.scrollToTop() }
                refreshAll()
                Perf.firstListingShown()
            }
        case .failure(let error):
            let denied = "\(error)".contains("not permitted") || "\(error)".contains("Permission denied")
            if denied {
                // Open the folder anyway and explain in place (Finder
                // does the same), instead of silently staying put.
                onSuccess?()
                tab.path = path
                tab.listing = nil
                tab.rows = []
                tab.selection = []
                tab.accessDenied = true
                tab.timing = ""
            } else {
                UI.hud("⚠︎ \(error)", in: window)
                NSSound.beep()
            }
            refreshAll()
        }
    }

    /// Names that are no longer in the folder (trashed, moved, renamed elsewhere)
    /// leave the selection, so nothing says "1 selected" for a file that is gone.
    private func dropGone(_ tab: Tab) {
        guard !tab.selection.isEmpty, let listing = tab.listing else { return }
        tab.selection = tab.selection.filter { listing.indexOf(name: $0) != nil }
        // The file in the preview pane was renamed: the pane goes on with it under its new name.
        if showPreview, !splitMode, tab === activeTab, let shown = previewName, listing.indexOf(name: shown) == nil, tab.selection.count == 1 { previewName = tab.selection.first }
    }

    /// The pane currently displaying `tab`, if any.
    private func pane(showing tab: Tab) -> PaneView? {
        if tab === leftTab { return leftPane }
        if splitMode, tab === rightTab { return rightPane }
        return nil
    }

    func navigate(to path: String) {
        let tab = activeTab
        let target = (path as NSString).standardizingPath
        if let page = tab.page {
            // Leaving a page for a folder: the page is the place to come back to.
            tab.back.append(page)
            tab.forward.removeAll()
            tab.page = nil
            if target == tab.path { refreshAll() } else { go(tab, to: target) {} }
            return
        }
        guard target != tab.path else { return }
        let from = tab.path
        go(tab, to: target) {
            tab.back.append(from)
            tab.forward.removeAll()
        }
    }

    /// Opens `folder` in this tab, on one of its files.
    func open(_ folder: String, on name: String) {
        let tab = activeTab, from = tab.path
        go(tab, to: folder) { [weak self] in
            tab.back.append(from)
            tab.forward.removeAll()
            tab.selection = [name]
            self?.previewName = name
            DispatchQueue.main.async {
                guard let self, self.activeTab === tab, let i = tab.listing?.indexOf(name: name) else { return }
                if self.viewMode == .grid { self.panel.grid.scrollToItems(at: [IndexPath(item: Int(i), section: 0)], scrollPosition: .nearestHorizontalEdge) }
                else { self.panel.list.scrollRowToVisible(Int(i)) }
            }
        }
    }

    private func go(_ tab: Tab, to path: String, onSuccess: @escaping () -> Void) {
        load(tab, path: path) { [weak self] in
            self?.previewName = nil
            onSuccess()
        }
    }

    // MARK: Tabs

    func switchTo(_ tab: Tab) {
        guard tab !== leftTab else { return }
        if tab === rightTab { rightTab = leftTab } // never show one tab twice
        leftTab = tab
        focused = .left
        previewName = nil
        if tab.listing == nil { load(tab) }
        leftPane.panel.scrollToTop()
        refreshAll()
    }

    /// Split-panel tab picker: show `tab` in `side` (swaps if it's on the other side).
    func assign(_ tab: Tab, to side: Side) {
        focused = side
        if side == .left {
            if tab === rightTab { rightTab = leftTab }
            leftTab = tab
        } else {
            if tab === leftTab { leftTab = rightTab ?? leftTab }
            rightTab = tab
        }
        if tab.listing == nil { load(tab) }
        refreshAll()
    }

    /// "Show in Finder" from other apps (when Filofinder is the default file
    /// browser): open the enclosing folder in a new tab with the items selected.
    func reveal(_ paths: [String]) {
        guard let first = paths.first else { return }
        let parent = (first as NSString).deletingLastPathComponent
        let tab = Tab(path: parent.isEmpty ? "/" : parent)
        tab.selection = Set(paths.filter { ($0 as NSString).deletingLastPathComponent == parent }
            .map { ($0 as NSString).lastPathComponent })
        tabs.append(tab)
        if tab === rightTab { rightTab = leftTab }
        leftTab = tab
        focused = .left
        previewName = nil
        load(tab, keepSelection: true)
        refreshAll()
    }

    /// ⌥⌘C: the selected items' paths, or the current folder's when nothing is selected.
    @objc func copyPathAction(_ sender: Any?) {
        guard !activeTab.isVirtual || !selectedPaths().isEmpty else { NSSound.beep(); return }
        let paths = selectedPaths().isEmpty ? [activeTab.path] : selectedPaths()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        UI.hud(paths.count == 1 ? "Path copied" : "\(paths.count) paths copied", in: window)
    }

    @objc func newTab(_ sender: Any?) {
        let tab = Tab()
        tabs.append(tab)
        switchTo(tab)
    }

    // MARK: Pinned tabs

    private static let pinnedKey = "pinnedTabs"

    private static func loadPinnedTabs() -> [Tab] {
        (UserDefaults.standard.stringArray(forKey: pinnedKey) ?? [])
            .filter(Packed.exists)
            .map { let t = Tab(path: $0); t.pinnedPath = $0; return t }
    }

    private func savePinnedTabs() {
        UserDefaults.standard.set(tabs.compactMap(\.pinnedPath), forKey: Self.pinnedKey)
    }

    func canPin(_ tab: Tab) -> Bool { !tab.isVirtual }

    /// Pin at the tab's current folder (pinned tabs sit first), or unpin.
    func togglePin(_ tab: Tab) {
        tab.pinnedPath = tab.isPinned ? nil : tab.path
        tabs = tabs.filter(\.isPinned) + tabs.filter { !$0.isPinned }
        savePinnedTabs()
        refreshAll()
    }

    func close(_ tab: Tab) {
        guard !tab.isPinned, tabs.count > 1, let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: i)
        noteClosed([tab])
        if tab === rightTab { rightTab = nil; splitMode = false; focused = .left }
        if tab === leftTab {
            leftTab = tabs[min(i, tabs.count - 1)]
            if leftTab === rightTab { rightTab = nil; splitMode = false; focused = .left }
            previewName = nil
        }
        if leftTab.listing == nil { load(leftTab) }
        refreshAll()
    }

    private func noteClosed(_ gone: [Tab]) {
        closedTabs += gone.filter { !$0.isVirtual }
        if closedTabs.count > 20 { closedTabs.removeFirst(closedTabs.count - 20) }
    }

    func duplicate(_ tab: Tab) {
        let copy = tab.duplicate()
        tabs.insert(copy, at: (tabs.firstIndex(where: { $0 === tab }) ?? tabs.count - 1) + 1)
        switchTo(copy)
    }

    func closeOthers(than tab: Tab) {
        noteClosed(tabs.filter { !$0.isPinned && $0 !== tab })
        tabs = tabs.filter { $0.isPinned || $0 === tab }
        rightTab = nil
        splitMode = false
        focused = .left
        if tab !== leftTab { switchTo(tab) }
        refreshAll()
    }

    func closeTabsRight(of tab: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        let removed = tabs[(i + 1)...].filter { !$0.isPinned }
        tabs.removeAll { t in removed.contains { $0 === t } }
        noteClosed(removed)
        if let r = rightTab, removed.contains(where: { $0 === r }) { rightTab = nil; splitMode = false; focused = .left }
        if removed.contains(where: { $0 === leftTab }) { switchTo(tab) }
        refreshAll()
    }

    // MARK: Toolbar actions

    @objc func toggleTree(_ sender: Any?) {
        showTree.toggle()
        refreshAll()
    }

    @objc func openDirectory(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: activeTab.path)
        panel.prompt = "Go"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.navigate(to: url.path)
        }
    }

    @objc func openZip(_ sender: Any?) { notYet("ZIP browsing arrives in v0.2") }
    /// ⌘M. Opens a second pane with another open tab, or a duplicate of the
    /// current tab when it's the only one (captools behaviour).
    @objc func toggleSplit(_ sender: Any?) {
        if splitMode {
            splitMode = false
            focused = .left
        } else {
            let other: Tab
            if let r = rightTab, tabs.contains(where: { $0 === r }), r !== leftTab {
                other = r
            } else if let t = tabs.first(where: { $0 !== leftTab }) {
                other = t
            } else {
                other = leftTab.duplicate()
                tabs.append(other)
            }
            rightTab = other
            splitMode = true
            if other.listing == nil { load(other) }
        }
        refreshAll()
        if splitMode {
            DispatchQueue.main.async { self.panes.setPosition(self.panes.bounds.width / 2, ofDividerAt: 0) }
        }
    }

    /// Close button in a split header: closing the left pane promotes the
    /// right one; closing the right pane leaves split view.
    func closePane(_ side: Side) {
        guard splitMode else { return }
        if side == .left, let r = rightTab { leftTab = r }
        splitMode = false
        focused = .left
        refreshAll()
    }
    var showsHidden: Bool { showHidden }

    /// The real macOS Trash. Listing it needs Full Disk Access; without it,
    /// Finder's Trash window opens instead.
    @objc func openTrash(_ sender: Any?) {
        // Always in-app. Without Full Disk Access the panel explains how to
        // allow it instead of throwing the user over to Finder.
        navigate(to: Tab.trashPath)
    }
    @objc func redoAction(_ sender: Any?) { notYet("Redo arrives in a later build") }
    /// Compress the selection into one ZIP next to it.
    @objc func createZip(_ sender: Any?) {
        guard changesAllowed(), let paths = requireSelection() else { return }
        let dest = activeTab.isVirtual ? (paths[0] as NSString).deletingLastPathComponent : activeTab.path
        ops.compress(paths, into: dest)
    }

    // MARK: File operations (FileOps → Rust core)

    /// Full paths of the selected items, in display order.
    func selectedPaths() -> [String] {
        let tab = activeTab
        return panel.selectedIndexes().compactMap { tab.row($0).map { tab.fullPath($0.name) } }
    }

    private func requireSelection() -> [String]? {
        let paths = selectedPaths()
        if paths.isEmpty { NSSound.beep(); return nil }
        return paths
    }

    /// Tag results aren't a folder: nothing can be created or pasted there.
    private func requireRealFolder() -> Bool {
        guard changesAllowed() else { return false }
        guard activeTab.isVirtual else { return true }
        UI.hud("This is a tag view — open a folder to add items", in: window)
        return false
    }

    /// Nothing can be added to an archive, or changed in it.
    private func changesAllowed() -> Bool {
        guard activeTab.archive != nil else { return true }
        UI.hud("Archives can be looked into, not changed. Take out what you need first.", in: window)
        return false
    }

    @objc func newFolder(_ sender: Any?) { if requireRealFolder() { ops.newFolder(in: activeTab.path) } }
    @objc func newFile(_ sender: Any?) { if requireRealFolder() { ops.newFile(in: activeTab.path) } }
    @objc func openInTerminal(_ sender: Any?) { if requireRealFolder() { ContextMenuBuilder.terminal(at: activeTab.path) } }
    @objc func copyItems(_ sender: Any?) { if let p = requireSelection() { ops.copy(p); panel.reloadVisible(); toolbar.update() } }
    @objc func cutItems(_ sender: Any?) { if changesAllowed(), let p = requireSelection() { ops.cut(p); leftPane.panel.reloadVisible(); rightPaneIfBuilt?.panel.reloadVisible(); toolbar.update() } }
    @objc func pasteItems(_ sender: Any?) { if requireRealFolder() { ops.paste(into: activeTab.path) } }
    /// Edit → Paste Picture As: the copied picture becomes a file of the chosen kind.
    @objc func pastePictureAs(_ sender: NSMenuItem) {
        guard requireRealFolder(), let format = sender.representedObject as? String else { return }
        ops.pasteLoose(into: activeTab.path, format: format)
    }
    /// Copies the selected picture itself (not the file) as PNG, JPEG or HEIC, to paste where files are not taken.
    @objc func copyPictureAs(_ sender: NSMenuItem) {
        guard let format = sender.representedObject as? String, let path = selectedPaths().first else { return }
        copyPicture(path, format: format)
    }
    /// Draw on the selected picture (arrows, circles, text), then copy it.
    @objc func markUp(_ sender: Any?) {
        guard changesAllowed() else { return }
        guard let path = selectedPaths().first, Inspector.isImage(path) else { UI.hud("Select a picture to mark up", in: window); return }
        MarkupWindowController.show(path: path, from: self)
    }
    /// What is said in the selected video or recording, as text.
    @objc func transcribe(_ sender: Any?) {
        guard changesAllowed() else { return }
        guard let path = selectedPaths().first, Transcription.canTranscribe(path) else { UI.hud("Select a video or a recording to transcribe", in: window); return }
        TranscriptWindowController.show(path: path, from: self)
    }
    /// The sound of a video as a file of its own, beside it.
    func extractAudio(_ path: String, done: ((String?) -> Void)? = nil) {
        let folder = (path as NSString).deletingLastPathComponent
        let name = uniqueName(dir: folder, name: (((path as NSString).lastPathComponent as NSString).deletingPathExtension) + " sound.m4a")
        let dest = (folder as NSString).appendingPathComponent(name)
        let job = work.begin("Taking the sound out of “\((path as NSString).lastPathComponent)”", files: [path])
        Task { @MainActor [weak self] in
            var failure: String?
            do { try await Transcription.extractAudio(from: path, to: dest) } catch { failure = error.localizedDescription }
            guard let self else { return }
            self.work.end(job, saying: failure == nil ? "Made “\(name)”" : nil)
            if let failure {
                UI.hud(failure, in: self.window)
            } else {
                self.operationFinished(select: self.activeTab.path == folder ? [name] : [])
            }
            done?(failure == nil ? dest : nil)
        }
    }
    /// The same for a picture that is only on the clipboard, such as a screenshot.
    @objc func markUpClipboard(_ sender: Any?) { MarkupWindowController.showClipboard(from: self) }
    func copyPicture(_ path: String, format: String, done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = ImageClipboard.image(at: path)
            // Already in that format: it is copied as it is, with nothing lost.
            let same = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap(CGImageSourceGetType) as String? == "public.\(format)"
            let original = same ? FileManager.default.contents(atPath: path) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                if let image {
                    ImageClipboard.put(image, format: format, original: original)
                    self.clipboardCard.check()
                    if !self.clipboardCard.isOut { UI.hud("Picture copied as \(format.uppercased())", in: self.window) }
                } else {
                    UI.hud("This picture could not be read", in: self.window)
                }
                done?()
            }
        }
    }
    /// The toolbar's Undo button. (Edit → Undo goes through `MainMenu.UndoRouter`.)
    @objc func undoAction(_ sender: Any?) { ops.undo() }

    /// The text field editor that has keyboard focus, in this window or in
    /// a sheet on it (Go to Folder), if any.
    static var textBeingEdited: NSTextView? {
        (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
    }

    // The Edit menu sends the standard copy:/cut:/paste:/selectAll: (see
    // MainMenu). A focused text field takes them; otherwise they arrive here.
    @objc(copy:) func copyStandard(_ sender: Any?) { copyItems(sender) }
    @objc(cut:) func cutStandard(_ sender: Any?) { cutItems(sender) }
    @objc(paste:) func pasteStandard(_ sender: Any?) { pasteItems(sender) }
    @objc(selectAll:) func selectAllStandard(_ sender: Any?) { selectAllItems(sender) }
    @objc func moveToBin(_ sender: Any?) {
        guard changesAllowed(), let p = requireSelection() else { return }
        if activeTab.isTrash { ops.deletePermanently(p) } else { ops.moveToTrash(p) }
    }
    @objc func deletePermanently(_ sender: Any?) { if changesAllowed(), let p = requireSelection() { ops.deletePermanently(p) } }
    @objc func duplicateItems(_ sender: Any?) { if changesAllowed(), let p = requireSelection() { ops.duplicate(p) } }
    @objc func renameItem(_ sender: Any?) {
        guard changesAllowed() else { return }
        let paths = selectedPaths()
        guard paths.count == 1 else { NSSound.beep(); return }
        ops.rename(paths[0])
    }

    // MARK: Info, renaming, sharing, text

    /// ⌘I: what there is to know about the selection (or the open folder).
    @objc func getInfo(_ sender: Any?) {
        let paths = selectedPaths()
        InfoPanel.shared.show(paths.isEmpty && !activeTab.isVirtual ? [activeTab.path] : paths, near: window)
    }

    /// Rename several items by a rule (one item: the ordinary rename).
    @objc func renameItems(_ sender: Any?) {
        guard changesAllowed() else { return }
        let paths = selectedPaths()
        if paths.count == 1 { ops.rename(paths[0]); return }
        guard paths.count > 1 else { NSSound.beep(); return }
        rename(paths, smart: false)
    }

    func rename(_ paths: [String], smart: Bool) {
        renameSheet = RenameSheet.show(paths, smart: smart, fm: self)
    }

    /// Names suggested from what is in the files.
    @objc func smartRename(_ sender: Any?) {
        guard changesAllowed() else { return }
        let paths = selectedPaths()
        guard !paths.isEmpty else { NSSound.beep(); return }
        rename(paths, smart: true)
    }

    private(set) weak var renameSheet: RenameSheet?

    /// The system's share menu (AirDrop, Mail, Messages…) for the selection.
    @objc func shareSelection(_ sender: Any?) {
        guard changesAllowed() else { return }
        let urls = selectedPaths().map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty, let view = window?.contentView else { NSSound.beep(); return }
        let anchor = (sender as? NSView) ?? view
        let rect = sender is NSView ? anchor.bounds : NSRect(x: view.bounds.midX, y: view.bounds.maxY - 60, width: 1, height: 1)
        NSSharingServicePicker(items: urls).show(relativeTo: rect, of: anchor, preferredEdge: .minY)
    }

    /// Copies the text found in the selected pictures and PDFs.
    @objc func copyText(_ sender: Any?) { copyText(from: selectedPaths()) }

    func copyText(from paths: [String], done: ((String) -> Void)? = nil) {
        let readable = paths.filter(TextReader.canRead)
        guard !readable.isEmpty else { UI.hud("Text can be copied from pictures and PDFs", in: window); return }
        let job = work.begin("Reading the text in \(readable.count == 1 ? "“\((readable[0] as NSString).lastPathComponent)”" : "\(readable.count) items")", files: readable)
        TextReader.explainWait(while: { [weak self] in self?.work.active.contains { $0 === job } ?? false }) { job.now(TextReader.firstTime) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = readable.map { TextReader.lines(in: $0).joined(separator: "\n") }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            DispatchQueue.main.async {
                guard let self else { return }
                if text.isEmpty {
                    self.work.end(job, saying: "No text was found")
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    let lines = text.split(whereSeparator: \.isNewline).count
                    self.work.end(job, saying: "Copied \(lines) \(lines == 1 ? "line" : "lines") of text")
                }
                done?(text)
            }
        }
    }

    /// ⌥⌘Z: what can be undone, newest first; choosing one undoes back to it.
    @objc func showUndoHistory(_ sender: Any?) {
        let menu = NSMenu()
        let stack = ops.undoStack
        if stack.isEmpty {
            menu.addItem(withTitle: "Nothing to undo", action: nil, keyEquivalent: "")
        } else {
            menu.addItem(withTitle: "Undo back to…", action: nil, keyEquivalent: "").isEnabled = false
            for (i, entry) in stack.reversed().enumerated() {
                let item = menu.addItem(withTitle: entry.title, action: #selector(undoBack(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i + 1
            }
        }
        guard let view = window?.contentView else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX - 80, y: view.bounds.maxY - 50), in: view)
    }

    @objc private func undoBack(_ sender: NSMenuItem) { ops.undo(steps: sender.tag) }

    // MARK: Workspaces

    /// The tabs open now, under a name.
    func saveWorkspace(named name: String) {
        let paths = tabs.filter { !$0.isVirtual }.map(\.path)
        let active = tabs.filter { !$0.isVirtual }.firstIndex { $0 === leftTab } ?? 0
        Workspaces.save(Workspace(name: name, tabs: paths, active: active, split: splitMode ? rightTab?.path : nil))
    }

    /// Replaces the open tabs (pinned ones stay) with a workspace's.
    func openWorkspace(_ workspace: Workspace) {
        let live = workspace.tabs.filter { FileManager.default.fileExists(atPath: $0) }
        guard !live.isEmpty else { UI.hud("The folders of “\(workspace.name)” are not there any more", in: window); return }
        if splitMode { toggleSplit(nil) }
        let pinned = tabs.filter(\.isPinned)
        let fresh = live.map { Tab(path: $0) }
        tabs = pinned + fresh
        let wanted = workspace.tabs.indices.contains(workspace.active) ? workspace.tabs[workspace.active] : live[0]
        switchTo(fresh.first { $0.path == wanted } ?? fresh[0])
        UI.hud("Workspace “\(workspace.name)”", in: window)
    }

    @objc func saveWorkspaceAction(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Save these tabs as a workspace"
        let field = NSTextField(string: (activeTab.path as NSString).lastPathComponent)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { self?.saveWorkspace(named: name) }
        }
    }

    @objc func openWorkspaceAction(_ sender: NSMenuItem) {
        if let w = Workspaces.all.first(where: { $0.name == sender.title }) { openWorkspace(w) }
    }

    @objc func removeWorkspaceAction(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { Workspaces.remove(name) }
    }

    @objc func downloadedFromAction(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? String else { return }
        searchPanel.open(mode: .search, scope: .thisMac, text: "from:" + host, sort: .date)
    }

    /// Paths currently cut (shown faded, like Windows Explorer).
    func isCut(_ path: String) -> Bool {
        ops.cutPaths.contains(path)
    }

    /// On its way to the Trash or to another folder: shown faded, with a turning wheel.
    func isLeaving(_ path: String) -> Bool { ops.leaving.contains(path) }

    /// Draws the files on screen again, in both panes, after how they are marked has changed.
    func repaintFiles() {
        leftPane.panel.reloadVisible()
        rightPaneIfBuilt?.panel.reloadVisible()
    }

    func setActivity(_ text: String?) {
        activity = text
        toolbar.update()
        updateStatus()
    }

    /// After any operation: re-list the folder and select what just landed.
    func operationFinished(select names: [String]) {
        if !names.isEmpty { activeTab.selection = Set(names) }
        load(activeTab, keepSelection: true)
        // The other pane may show the source or destination folder.
        if splitMode { load(tab(for: focused.other), keepSelection: true) }
        tree.refreshExpanded()
        toolbar.update()
    }

    private func notYet(_ message: String) {
        UI.hud(message, in: window)
    }

    @objc func toggleMultiSelect(_ sender: Any?) {
        multiSelect.toggle()
        refreshAll()
    }

    @objc func selectAllItems(_ sender: Any?) {
        let tab = activeTab
        tab.selection = Set((0..<tab.rows.count).compactMap { tab.row($0)?.name })
        panel.applySelection()
        selectionDidChange()
    }

    @objc func invertSelection(_ sender: Any?) {
        let tab = activeTab
        let all = Set((0..<tab.rows.count).compactMap { tab.row($0)?.name })
        tab.selection = all.subtracting(tab.selection)
        panel.applySelection()
        selectionDidChange()
    }

    @objc func setListView(_ sender: Any?) {
        viewMode = .list
        refreshAll()
    }

    @objc func setGridView(_ sender: Any?) {
        viewMode = .grid
        refreshAll()
    }

    @objc func setColumnView(_ sender: Any?) {
        viewMode = .columns
        refreshAll()
    }

    /// Column view: opens `folder` with `name` selected there (or its first item), as one move.
    func step(to folder: String, selecting name: String?, orFirst: Bool = false, then: (() -> Void)? = nil) {
        let tab = activeTab
        let settle = { [weak self] in
            guard let self else { return }
            if orFirst, tab.selection.isEmpty, let first = tab.row(0)?.name { tab.selection = [first] }
            self.panel.applySelection()
            if let name = tab.selection.first, let i = tab.listing?.indexOf(name: name) { self.panel.list.scrollRowToVisible(Int(i)) }
            self.window?.makeFirstResponder(self.focusTarget)
            self.selectionDidChange()
            then?()
        }
        guard folder != tab.path else {
            tab.selection = name.map { [$0] } ?? []
            settle()
            return
        }
        let from = tab.path
        go(tab, to: folder) {
            tab.back.append(from)
            tab.forward.removeAll()
            tab.selection = name.map { [$0] } ?? []
            DispatchQueue.main.async(execute: settle)
        }
    }

    @objc func zoomOut(_ sender: Any?) { zoomBy(-0.2) }
    @objc func zoomIn(_ sender: Any?) { zoomBy(0.2) }

    func zoomBy(_ delta: CGFloat) {
        let z = min(max(zoom + delta, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        guard abs(z - zoom) > 0.001 else { return }
        zoom = (z * 10).rounded() / 10
        leftPane.panel.reload()
        if splitMode { rightPane.panel.reload() }
        toolbar.update()
    }

    @objc func textSmaller(_ sender: Any?) { textSizeBy(-1) }
    @objc func treeTextSmaller(_ sender: Any?) { treeTextSizeBy(-1) }
    @objc func treeTextLarger(_ sender: Any?) { treeTextSizeBy(1) }
    @objc func treeTextDefault(_ sender: Any?) {
        TreeText.size = TreeText.usual
        tree.textSizeChanged()
        UI.hud("Sidebar text: usual size", in: window)
    }

    /// The names in the sidebar, separately from the names of the files. Remembered.
    private func treeTextSizeBy(_ delta: CGFloat) {
        // The default sits on a half point; steps land on whole ones.
        let from = TreeText.size
        let to = min(max(delta > 0 ? floor(from) + 1 : ceil(from) - 1, TreeText.range.lowerBound), TreeText.range.upperBound)
        guard to != from else { NSSound.beep(); return }
        TreeText.size = to
        tree.textSizeChanged()
        UI.hud("Sidebar text: \(Int(to)) pt", in: window)
    }
    @objc func textLarger(_ sender: Any?) { textSizeBy(1) }

    private func textSizeBy(_ delta: CGFloat) {
        let t = min(max(textSize + delta, Self.textSizeRange.lowerBound), Self.textSizeRange.upperBound)
        guard t != textSize else { NSSound.beep(); return }
        textSize = t
        leftPane.panel.reload()
        if splitMode { rightPane.panel.reload() }
        toolbar.update()
        UI.hud("Name text: \(Int(t)) pt", in: window)
    }

    @objc func pageUpAction(_ sender: Any?) { panel.page(-1) }
    @objc func pageDownAction(_ sender: Any?) { panel.page(1) }

    /// One plain click on a picture or video opens the preview pane, when it is closed.
    /// It waits out the double-click time first, so the files do not move under a second
    /// click, and it does nothing for several items, in split view, or once the pane has
    /// been closed by hand (until the app is opened again).
    func considerAutoPreview(clicked: Bool, after delay: TimeInterval = NSEvent.doubleClickInterval + 0.05) {
        autoPreviewWork?.cancel()
        autoPreviewWork = nil
        let tab = activeTab
        guard clicked, AutoPreview.enabled, !AutoPreview.closedByHand, !showPreview, !splitMode, tab.page == nil,
              tab.selection.count == 1, let name = tab.selection.first, AutoPreview.wants(name) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.showPreview, !self.splitMode, self.activeTab === tab, tab.selection == [name] else { return }
            self.showPreview = true
            AutoPreview.openedByItself = true
            self.syncPreviewToSelection()
            self.refreshAll()
        }
        autoPreviewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private var autoPreviewWork: DispatchWorkItem?

    /// ⌘P: opens the preview pane, and closes it.
    @objc func togglePreview(_ sender: Any?) {
        // Closed by hand: it is not opened again without being asked.
        if showPreview, let say = AutoPreview.noteClosedByHand() { UI.hud(say, in: window) }
        if !showPreview { AutoPreview.openedByItself = false }
        showPreview.toggle()
        if showPreview { syncPreviewToSelection() } else { previewName = nil; previewIfBuilt?.stop() }
        refreshAll()
    }

    // MARK: Navigation actions

    @objc func goBack(_ sender: Any?) {
        let tab = activeTab
        guard let previous = tab.back.last else { return }
        let from = tab.page ?? tab.path
        move(tab, to: previous) {
            tab.back.removeLast()
            tab.forward.append(from)
        }
    }

    @objc func goForward(_ sender: Any?) {
        let tab = activeTab
        guard let next = tab.forward.last else { return }
        let from = tab.page ?? tab.path
        move(tab, to: next) {
            tab.forward.removeLast()
            tab.back.append(from)
        }
    }

    @objc func goUp(_ sender: Any?) {
        guard let parent = activeTab.listing?.parent() else { return }
        navigate(to: parent)
    }

    @objc func goHome(_ sender: Any?) {
        navigate(to: Tab.home)
    }

    @objc func refresh(_ sender: Any?) {
        load(activeTab, keepSelection: true)
    }

    @objc func reload(_ sender: Any?) { refresh(sender) }

    @objc func toggleHidden(_ sender: Any?) {
        showHidden.toggle()
        refresh(nil)
        if splitMode { load(tab(for: focused.other), keepSelection: true) }
        toolbar.update()
    }

    @objc func focusPath(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Go to Folder"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = activeTab.path
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            guard let place = TypedPath.find(TypedPath.readings(field.stringValue)), place.there else {
                UI.hud("There is nothing at this path", in: self?.window)
                return
            }
            // A file is shown in its folder.
            if TypedPath.isFolder(place.path) { self?.navigate(to: place.path) } else { self?.reveal([place.path]) }
        }
    }

    // MARK: Search

    private(set) lazy var searchPanel: SearchPanel = {
        let panel = SearchPanel(fm: self)
        if let content = window?.contentView {
            content.addSubview(panel)
            pin(panel, to: content)
        }
        return panel
    }()

    private(set) lazy var storagePage: StoragePage = {
        let page = StoragePage(fm: self)
        pinPage(page)
        storageBuilt = true
        return page
    }()

    private(set) lazy var archivePage: ArchivePage = {
        let page = ArchivePage(fm: self)
        pinPage(page)
        archiveBuilt = true
        return page
    }()

    /// Big things not used for months, and what was moved to other drives.
    @objc func showArchive(_ sender: Any?) {
        searchPanel.close()
        changingPage {
            storagePage.close()
            if cloudBuilt { cloudPage.close() }
            archivePage.open(Archive.shared.current.isEmpty || (sender as? NSMenuItem)?.tag != 1 ? .overview : .archived)
        }
    }

    private(set) lazy var cloudPage: CloudPage = {
        let page = CloudPage(fm: self)
        pinPage(page)
        cloudBuilt = true
        return page
    }()

    /// Opens a cloud account (nil: the form for connecting a new one).
    func showCloud(account id: String?, folder: String? = nil) {
        searchPanel.close()
        changingPage {
            storagePage.close()
            archivePage.close()
            if let id { cloudPage.open(account: id, folder: folder) } else { cloudPage.openForm() }
        }
    }

    @objc func addCloudAccount(_ sender: Any?) { showCloud(account: nil) }

    /// Uploads files to an account: into the folder last open in it.
    func uploadToCloud(_ paths: [String], account id: String) {
        if id == Google.all { uploadToRoomiest(paths); return }
        guard let account = CloudAccounts.shared.account(id) else { return }
        // An account that lists buckets needs one chosen first.
        if !account.takesFiles {
            showCloud(account: id)
            UI.hud("Open a bucket in “\(account.name)” first: uploads then go to the folder last open", in: window)
            return
        }
        let where_ = account.inbox.isEmpty ? account.name : (account.inbox as NSString).lastPathComponent
        CloudOps.upload(paths, to: account, folder: account.inbox) { [weak self] job in
            guard let self else { return }
            switch job.state {
            case .done: UI.hud("Uploaded to “\(where_)” in “\(account.name)”", in: self.window)
            case .failed: self.ops.showCloudErrors(job.result.errors)
            default: break
            }
            if !self.cloudPage.isHidden, self.cloudPage.account?.id == id { self.cloudPage.reload() }
        }
    }

    /// Uploads files to whichever Google account has the most room.
    private func uploadToRoomiest(_ paths: [String]) {
        CloudAccounts.shared.roomiest(for: paths) { [weak self] account, needed, most in
            guard let self else { return }
            if let account {
                self.uploadToCloud(paths, account: account.id)
            } else if let most {
                UI.hud("No Google account has room for \(Storage.text(needed)). The most free is \(Storage.text(most)).", in: self.window)
            } else {
                UI.hud("None of your Google accounts answered. Open one to see why.", in: self.window)
            }
        }
    }

    /// ⇧⌘S: every place files live, and how full each is.
    @objc func showStorage(_ sender: Any?) {
        searchPanel.close()
        changingPage {
            if archiveBuilt { archivePage.close() }
            if cloudBuilt { cloudPage.close() }
            storagePage.open()
        }
    }

    /// What is using the space on one drive (its index id), or in one folder of it.
    func showSpace(drive id: String, path: String? = nil) {
        searchPanel.close()
        changingPage {
            if archiveBuilt { archivePage.close() }
            if cloudBuilt { cloudPage.close() }
            storagePage.open(place: id, path: path)
        }
    }

    /// Whether the Space view can show a folder (its drive is in the index).
    func canShowSpace(_ folder: String) -> Bool {
        IndexService.shared.covers(folder)
    }

    /// What is using the space inside a folder.
    func showSpace(folder: String) {
        let service = IndexService.shared
        let drive = DriveRegistry.shared.drive(containing: folder)
        let id = drive.map { $0.kind == .startup ? service.boot.id : $0.id } ?? service.boot.id
        showSpace(drive: id, path: folder)
    }

    /// ⌘F: search every indexed drive.
    @objc func showSearch(_ sender: Any?) { searchPanel.open(mode: .search) }

    /// ⌥⌘P: search inside the folder that is open.
    @objc func showFolderSearch(_ sender: Any?) {
        searchPanel.open(mode: .search, scope: activeTab.isVirtual ? nil : .folder(activeTab.diskFolder))
    }

    /// ⇧⌘F: words written inside the files of the open folder.
    @objc func showTextSearch(_ sender: Any?) { searchPanel.open(mode: .text) }

    /// Search one drive (also one that is not connected: its index is kept).
    func showSearch(drive id: String) { searchPanel.open(mode: .search, scope: .volume(id)) }

    /// A saved search from the sidebar.
    func showSmartFolder(_ smart: SmartFolder) {
        searchPanel.open(mode: .search, scope: .thisMac, text: smart.query.text, sort: smart.query.sort)
    }

    /// ⇧⌘J: type part of a folder's name and go there.
    @objc func showFolderJump(_ sender: Any?) { searchPanel.open(mode: .folders) }

    /// The picture behind the files: choose, paste, blur, strength.
    @objc func useDefaultTheme(_ sender: Any?) { AppTheme.chosen = .standard }
    @objc func useGlassTheme(_ sender: Any?) { AppTheme.chosen = .glass }
    @objc func useFiloTheme(_ sender: Any?) { AppTheme.chosen = .filo }

    @objc func showBackdropPanel(_ sender: Any?) { BackdropPanel.shared.show(near: window) }

    @objc func toggleFrameMonitor(_ sender: Any?) {
        if frameText.isEmpty {
            frameText = "measuring…"
            frameMonitor.start(on: panel)
        } else {
            frameMonitor.stop()
            frameText = ""
        }
        updateStatus()
    }

    // MARK: Filter & sort

    func setQuery(_ query: String) {
        let tab = activeTab
        guard let listing = tab.listing, query != tab.query else { return }
        tab.query = query
        let order = sort(for: tab)
        listing.setView(field: order.field, descending: order.descending, query: query)
        tab.resetRows()
        pane(showing: tab)?.update()
        updateStatus()
    }

    // MARK: Folder sizes

    /// The disk index changed. `paths`: the folders in which files changed;
    /// nil when the index itself became available.
    private func indexChanged(paths: [String]?) {
        for tab in [leftTab, splitMode ? rightTab : nil].compactMap({ $0 }) {
            guard let listing = tab.listing, tab.path.hasPrefix("/"), !tab.isVirtual else { continue }
            if let paths {
                // Only sizes that are on screen (the list's Size column) or decide the order matter.
                guard viewMode == .list || sort(for: tab).field == .size else { continue }
                let inside = tab.path == "/" ? "/" : tab.path + "/"
                guard paths.contains(where: { $0.hasPrefix(inside) || $0 == "/" }) else { continue }
            } else if listing.hasFolderSizes() {
                continue
            }
            refreshSizes(tab, listing)
        }
    }

    private func refreshSizes(_ tab: Tab, _ listing: ListingHandle) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard IndexService.shared.fillSizes(listing, wait: true) == 2 else { return }
            DispatchQueue.main.async {
                guard let self, tab.listing === listing else { return }
                let order = self.sort(for: tab)
                if order.field == .size {
                    // The order depends on the sizes.
                    listing.setView(field: order.field, descending: order.descending, query: tab.query)
                    tab.resetRows()
                    self.pane(showing: tab)?.panel.reload()
                } else {
                    tab.resetRows()
                    // Only the list shows sizes; the grid has nothing to redraw.
                    if self.viewMode == .list { self.pane(showing: tab)?.panel.reloadVisible() }
                }
                if !tab.selection.isEmpty { self.updateStatus() }
            }
        }
    }

    func setSort(_ field: SortField, descending: Bool) {
        Sorting.set(.init(field: field, descending: descending), for: activeTab.path)
        guard let listing = activeTab.listing else { return }
        listing.setView(field: field, descending: descending, query: activeTab.query)
        activeTab.resetRows()
        pane(showing: activeTab)?.panel.reload()
    }

    // MARK: Opening

    @objc func openClicked(_ sender: Any?) {
        guard let table = sender as? NSTableView, table.clickedRow >= 0 else { return }
        open(index: table.clickedRow)
    }

    func open(index: Int) {
        let tab = activeTab
        guard let entry = tab.row(index) else { return }
        let path = tab.fullPath(entry.name)
        var isDir: ObjCBool = false
        let folderLike = entry.kind == .folder
            || (entry.kind == .symlink && FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue)
        if folderLike {
            navigate(to: path)
        } else if tab.archive != nil {
            openPacked([path])
        } else if Packed.isArchive(path) {
            openArchive(path)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }

    /// An archive on the disk: looked into, or unpacked beside itself (Settings).
    private func openArchive(_ path: String) {
        if Packed.opensLikeFolder { navigate(to: path) } else { ops.extract(path) }
    }

    /// Files in an archive: real copies are opened. An archive in the archive is looked into.
    private func openPacked(_ paths: [String]) {
        Packed.copies(of: paths, fm: self, title: "Opening") { [weak self] real in
            for path in real {
                if Packed.isArchive(path) { self?.navigate(to: path) } else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            }
        }
    }

    private func openSelection() {
        let indexes = panel.selectedIndexes()
        guard let first = indexes.first else { return }
        if let entry = activeTab.row(first), entry.kind == .folder || indexes.count == 1 {
            open(index: first)
        } else {
            for i in indexes { open(index: i) }
        }
    }

    // MARK: Preview

    private func syncPreviewToSelection() {
        previewName = panel.selectedIndexes().first.flatMap { activeTab.row($0)?.name }
        preview.update()
    }

    /// The play mark on a video or a song: the preview pane opens on it and it starts playing.
    /// In split view there is no preview pane: it opens in its own app.
    func playVideo(_ name: String, in source: FilePanel) {
        let tab = self.tab(for: source.side)
        let path = tab.fullPath(name)
        tab.selection = [name]
        source.applySelection()
        guard !splitMode else {
            selectionDidChange()
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        if !showPreview {
            showPreview = true
            refreshAll()
        }
        previewName = name
        preview.play(path)
        selectionDidChange()
    }

    /// How far the video in the preview pane has got, for the play mark on its thumbnail.
    func playback(for path: String) -> (fraction: Double, playing: Bool)? {
        guard showPreview, !splitMode else { return nil }
        return previewIfBuilt?.playback(for: path)
    }

    /// The video in the preview pane started, stopped or moved on.
    func playbackChanged() {
        leftPane.panel.updatePlayback()
    }

    func stepPreview(_ delta: Int) {
        let tab = activeTab
        guard !tab.rows.isEmpty else { return }
        let current = previewName.flatMap { tab.listing?.indexOf(name: $0) }.map(Int.init) ?? -1
        let next = (current + delta + tab.rows.count) % tab.rows.count
        guard let name = tab.row(next)?.name else { return }
        tab.selection = [name]
        previewName = name
        panel.applySelection()
        if viewMode == .grid {
            panel.grid.scrollToItems(at: [IndexPath(item: next, section: 0)], scrollPosition: .nearestHorizontalEdge)
        } else {
            panel.list.scrollRowToVisible(next)
        }
        preview.update()
        quickLook.selectionChanged()
        updateStatus()
    }

    // MARK: Keyboard (captools shortcuts, UI-SPEC §14)

    func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let chars = event.charactersIgnoringModifiers ?? ""
        // With a page open, keys are not for the files underneath: Esc closes it, the rest wait.
        if pageIsOpen {
            if event.keyCode == 53 { closePages(); return true }
            return mods.isEmpty
        }
        switch (event.keyCode, mods) {
        case (36, []), (76, []): openSelection(); return true                      // Return
        case (51, []), (117, []): moveToBin(nil); return true                       // ⌫ / Del
        case (51, [.command]), (117, [.command]): deletePermanently(nil); return true
        case (123, [.option]): goBack(nil); return true                             // ⌥←
        case (124, [.option]): goForward(nil); return true                          // ⌥→
        case (24, [.command, .control]), (24, [.command, .control, .shift]): treeTextLarger(nil); return true   // ⌃⌘+ (and ⌃⌘=)
        case (27, [.command, .control]): treeTextSmaller(nil); return true          // ⌃⌘-
        case (29, [.command, .control]): treeTextDefault(nil); return true          // ⌃⌘0
        case (124, []) where viewMode == .columns: return panel.stepColumn(into: true)     // → into the folder
        case (123, []) where viewMode == .columns: return panel.stepColumn(into: false)    // ← out of it
        case (126, [.command]): goUp(nil); return true                              // ⌘↑
        case (125, [.command]): openSelection(); return true                        // ⌘↓
        case (96, []): refresh(nil); return true                                    // F5
        case (120, []): renameItem(nil); return true                                // F2
        case (53, []): activeTab.selection = []; panel.applySelection(); selectionDidChange(); return true // Esc
        case (49, []): quickLook.toggle(); return true                              // Space = Quick Look
        case (48, []) where splitMode:                                              // ⇥ = other pane
            focus(focused.other)
            window?.makeFirstResponder(panel.focusTarget)
            return true
        case (121, []): panel.page(1); return true                                  // Page Down
        case (116, []): panel.page(-1); return true                                 // Page Up
        default: break
        }
        if mods.isEmpty, chars == "s" { toggleMultiSelect(nil); return true }
        return false
    }

    private lazy var contextMenus = ContextMenuBuilder(fm: self)

    /// Right-click: Finder's item menu when over items, else the folder menu.
    func contextMenu(onItems: Bool) -> NSMenu {
        let paths = selectedPaths()
        return onItems && !paths.isEmpty ? contextMenus.itemMenu(for: paths) : contextMenus.backgroundMenu()
    }

    var currentSort: SortField { sort(for: activeTab).field }

    @objc func sortMenuChosen(_ sender: NSMenuItem) {
        guard SortField.allCases.indices.contains(sender.tag) else { return }
        let field = SortField.allCases[sender.tag]
        // Choosing the current field again flips its direction.
        let current = sort(for: activeTab)
        setSort(field, descending: current.field == field ? !current.descending : field.startsDescending)
    }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard FilePanel.optionalColumns.indices.contains(sender.tag) else { return }
        let id = FilePanel.optionalColumns[sender.tag].0
        var hidden = FilePanel.hiddenColumns
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
        FilePanel.hiddenColumns = hidden
        leftPane.panel.reload()
        rightPaneIfBuilt?.panel.reload()
    }

    /// Opens files with their default app; a single folder opens in place.
    func openPaths(_ paths: [String]) {
        var isDir: ObjCBool = false
        if paths.count == 1, FileManager.default.fileExists(atPath: paths[0], isDirectory: &isDir), isDir.boolValue,
           (paths[0] as NSString).pathExtension != "app" {
            navigate(to: paths[0])
            return
        }
        if activeTab.archive != nil {
            if paths.count == 1, activeTab.listing?.indexOf(name: (paths[0] as NSString).lastPathComponent).flatMap({ activeTab.row(Int($0)) })?.kind == .folder {
                navigate(to: paths[0])
            } else { openPacked(paths) }
            return
        }
        for p in paths {
            if !Packed.isArchive(p) { NSWorkspace.shared.open(URL(fileURLWithPath: p)) } else if paths.count == 1 { openArchive(p) } else { ops.extract(p) }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if activeTab.archive != nil, let action = item.action, Self.changing.contains(action) { return false }
        if item.action == #selector(reopenClosedTab(_:)) { return !closedTabs.isEmpty }
        switch item.action {
        case #selector(toggleHidden(_:)): item.state = showHidden ? .on : .off
        case #selector(useDefaultTheme(_:)): item.state = AppTheme.chosen == .standard ? .on : .off
        case #selector(useGlassTheme(_:)): item.state = AppTheme.chosen == .glass ? .on : .off
        case #selector(useFiloTheme(_:)): item.state = AppTheme.chosen == .filo ? .on : .off
        case #selector(toggleFrameMonitor(_:)): item.state = frameText.isEmpty ? .off : .on
        case #selector(toggleNetworkThumbnails(_:)): item.state = networkThumbnails ? .on : .off
        case #selector(toggleTree(_:)): item.state = showTree ? .on : .off; return !splitMode
        case #selector(toggleSplit(_:)): item.state = splitMode ? .on : .off
        case #selector(togglePreview(_:)): item.state = showPreview ? .on : .off; return !splitMode // two panes leave it no room
        case #selector(setListView(_:)): item.state = viewMode == .list ? .on : .off
        case #selector(setColumnView(_:)): item.state = viewMode == .columns ? .on : .off
        case #selector(setGridView(_:)): item.state = viewMode == .grid ? .on : .off
        case #selector(pasteItems(_:)), #selector(pasteStandard(_:)): return ops.canPaste && !ops.busy
        case #selector(pastePictureAs(_:)): return ops.holdsPicture && !ops.busy && !activeTab.isVirtual
        case #selector(markUp(_:)): return activeTab.selection.count == 1 && selectedPaths().first.map(Inspector.isImage) == true
        case #selector(transcribe(_:)): return activeTab.selection.count == 1 && selectedPaths().first.map(Transcription.canTranscribe) == true
        case #selector(markUpClipboard(_:)): return ops.holdsPicture
        case #selector(copyPictureAs(_:)): return activeTab.selection.count == 1 && selectedPaths().first.map(Inspector.isImage) == true
        case #selector(undoAction(_:)): return ops.canUndo
        case #selector(redoAction(_:)): return false
        case #selector(copyItems(_:)), #selector(cutItems(_:)), #selector(copyStandard(_:)), #selector(cutStandard(_:)),
             #selector(moveToBin(_:)),
             #selector(deletePermanently(_:)), #selector(duplicateItems(_:)), #selector(createZip(_:)):
            return !activeTab.selection.isEmpty && !ops.busy
        case #selector(renameItem(_:)): return activeTab.selection.count == 1 && !ops.busy
        case #selector(goBack(_:)): return !activeTab.back.isEmpty
        case #selector(goForward(_:)): return !activeTab.forward.isEmpty
        default: break
        }
        return true
    }

    /// What cannot be done in an archive.
    private static let changing: Set<Selector> = [
        #selector(newFolder(_:)), #selector(newFile(_:)), #selector(openInTerminal(_:)), #selector(cutItems(_:)), #selector(cutStandard(_:)),
        #selector(pasteItems(_:)), #selector(pasteStandard(_:)), #selector(pastePictureAs(_:)), #selector(moveToBin(_:)), #selector(deletePermanently(_:)),
        #selector(duplicateItems(_:)), #selector(createZip(_:)), #selector(renameItem(_:)), #selector(renameItems(_:)), #selector(smartRename(_:)),
        #selector(markUp(_:)), #selector(transcribe(_:)), #selector(shareSelection(_:)), #selector(copyText(_:) as (FileManagerWindowController) -> (Any?) -> Void),
        #selector(copyPictureAs(_:)),
    ]

    func windowDidBecomeKey(_ notification: Notification) {
        window?.makeFirstResponder(panel.focusTarget)
    }

    func windowWillClose(_ notification: Notification) {
        // The last window takes the app with it: its tabs are remembered while it is still here.
        (NSApp.delegate as? AppDelegate)?.saveSession(closing: self)
        frameMonitor.stop()
    }
}

/// NSSplitView that never draws a divider beside a hidden panel. AppKit
/// otherwise keeps painting it at the hidden panel's old edge — the "ghost
/// line" left after closing the folder tree. (Tint is for debug probes.)
final class TintSplitView: NSSplitView {
    var tint: NSColor?
    /// A thin line in the middle of a wide divider, in place of the system's dot.
    var hairline = false
    override var dividerColor: NSColor { tint ?? super.dividerColor }

    override func drawDivider(in rect: NSRect) {
        let views = arrangedSubviews
        for i in 0..<max(views.count - 1, 0) {
            guard views[i].isHidden || views[i + 1].isHidden else { continue }
            let (start, end) = isVertical ? (rect.minX, rect.maxX) : (rect.minY, rect.maxY)
            let before = isVertical ? views[i].frame.maxX : views[i].frame.maxY
            let after = isVertical ? views[i + 1].frame.minX : views[i + 1].frame.minY
            if abs(before - start) < 1.5 || abs(after - end) < 1.5 { return }
        }
        guard hairline, tint == nil else { super.drawDivider(in: rect); return }
        NSColor.separatorColor.setFill()
        NSRect(x: rect.midX.rounded(.down), y: rect.minY, width: 1, height: rect.height).fill()
    }
}
