import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [FileManagerWindowController] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch finishes, so a reveal that launched the app is handled.
        DefaultBrowser.installRevealHandler { [weak self] paths in self?.reveal(paths) }
    }

    private var launched = false
    private var pendingReveal: [String]?

    private func reveal(_ paths: [String]) {
        guard launched else { pendingReveal = paths; return }
        let controller = windows.first { $0.window?.isVisible == true } ?? {
            openWindow(path: nil)
            return windows.last!
        }()
        controller.reveal(paths)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleDefaultFileBrowser(_ sender: Any?) {
        let on = DefaultBrowser.isDefault
        let alert = NSAlert()
        if on {
            alert.messageText = "Filofinder is your default file browser"
            alert.informativeText = "\"Show in Finder\" in other apps opens Filofinder. Switch back to Finder?"
            alert.addButton(withTitle: "Use Finder")
        } else {
            alert.messageText = "Make Filofinder the default file browser?"
            alert.informativeText = "\"Show in Finder\" and \"Show in folder\" in other apps (browser downloads, editors…) will open Filofinder instead. Finder, the Desktop and the system Open/Save windows stay as they are.\n\nOther apps pick this up after they're restarted. You can switch back here at any time."
            alert.addButton(withTitle: "Make Default")
        }
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DefaultBrowser.set(!on)
        UI.hud(on ? "Finder is the default file browser again" : "Filofinder is now the default file browser",
               in: NSApp.keyWindow)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Perf.mark("didFinishLaunching")
        NSApp.mainMenu = MainMenu.build()
        BuildInfo.markDock()
        Updater.shared.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // A moment later: opening the window comes first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { HeadCount.tick() }
        }
        IndexService.shared.start()
        Backdrop.shared.load()
        // Once a day, remember how big the main folders are, so Storage can say what grew.
        if ProcessInfo.processInfo.environment["FILOFINDER_TEST"] == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                let service = IndexService.shared
                guard case .ready = service.bootState else { return }
                let root = service.boot.root
                DispatchQueue.global(qos: .utility).async { Growth.record(root: root, home: root == "/" ? Tab.home : root) }
            }
        }
        // Pictures added since last time, if searching inside pictures is on.
        if UserDefaults.standard.bool(forKey: "photoSearch") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { PhotoIndex.shared.scan() }
        }
        Perf.mark("menu built")
        // A folder passed on the command line opens in the first tab;
        // otherwise start at the empty state, like captools.
        let start = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
        let earlier = start == nil && remembersTabs ? Sessions.load() : []
        openWindow(path: start, restoring: earlier.first)
        if NSApp.activationPolicy() == .accessory {
            // A test that stays in the background (see main.swift).
        } else if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        Perf.mark("window shown")
        Perf.afterNextCommit("first commit")
        askForDiskAccessIfNeeded()
        watchDiskAccess()
        Perf.mark("disk access checked")
        launched = true
        if let paths = pendingReveal { pendingReveal = nil; reveal(paths) }
        // The other windows from last time come behind the first, once it is up.
        if earlier.count > 1 {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for w in earlier.dropFirst().prefix(5) { self.openWindow(path: nil, restoring: w, behind: true) }
            }
        }
        if start == nil, remembersTabs {
            NotificationCenter.default.addObserver(forName: Sessions.changed, object: nil, queue: .main) { [weak self] _ in self?.saveSessionSoon() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 40) { Packed.clearOldCopies() }
        // What was on its way to a cloud when the app was closed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            UploadWatch.shared.resume()
            CloudOps.resumeOpened()
        }
    }

    // MARK: Tabs from last time

    /// Not in tests, and not for a window that was opened on a folder from Terminal.
    private var remembersTabs: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["FILOFINDER_TEST"] == nil && env["FILOFINDER_SNAPSHOT"] == nil
            && !CommandLine.arguments.dropFirst().contains { !$0.hasPrefix("-") }
    }
    private var saveWaiting = false

    /// A moment after the last change: going through ten folders writes once.
    private func saveSessionSoon() {
        guard !saveWaiting else { return }
        saveWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.saveWaiting = false
            self?.saveSession()
        }
    }

    /// `closing` is about to go: its tabs count only when it is the last window.
    func saveSession(closing: FileManagerWindowController? = nil) {
        guard launched, remembersTabs else { return }
        let open = windows.filter { $0.window?.isVisible == true || $0.window?.isMiniaturized == true }
        let kept = open.count > 1 ? open.filter { $0 !== closing } : open
        // The window in front comes first, so it is the first one back.
        let order = NSApp.orderedWindows
        Sessions.save(kept.sorted { a, b in (order.firstIndex { $0 === a.window } ?? .max) < (order.firstIndex { $0 === b.window } ?? .max) }.map(\.session))
    }

    private var accessSheet: DiskAccessSheet?
    private var hadDiskAccess = false

    /// Access switched on in System Settings at any time, not only from the welcome sheet, is
    /// noticed when the app comes to the front: folders that were refused are read again.
    private func watchDiskAccess() {
        hadDiskAccess = DiskAccess.isGranted
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Icons.recheckFolders()
            guard let self, !self.hadDiskAccess, DiskAccess.isGranted else { return }
            self.hadDiskAccess = true
            // The welcome sheet, when it is up, says so itself.
            guard self.accessSheet?.window?.sheetParent == nil else { return }
            for controller in self.windows {
                controller.refresh(nil)
                UI.hud("Full Disk Access is on — every folder is available", in: controller.window)
            }
        }
    }

    /// Filofinder browses the whole disk, so ask for Full Disk Access up front.
    private func askForDiskAccessIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard !DiskAccess.isGranted, !DiskAccess.dontAskAgain, !DiskAccess.askedLately, env["FILOFINDER_SNAPSHOT"] == nil, env["FILOFINDER_EDIT_TARGETS"] == nil, env["FILOFINDER_TEST"] == nil,
              let main = windows.first, let window = main.window else { return }
        let sheet = DiskAccessSheet()
        sheet.onGranted = { [weak main] in
            UI.hud("Full Disk Access is on — every folder is available", in: main?.window)
            main?.refresh(nil)
        }
        accessSheet = sheet
        DispatchQueue.main.async { sheet.present(on: window) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_TEST"] != nil { DebugTests.closedEarly() }
        #endif
        saveSession()
        IndexService.shared.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting (or closing the last window) in the middle of a copy would cut it off without a word.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A cloud file saved a second ago in another app is sent first.
        CloudOps.checkOpened(window: nil)
        let jobs = windows.flatMap(\.work.active).map(\.title) + Transfers.shared.active.map(\.title)
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_SNAPSHOT"] != nil { return .terminateNow }
        #endif
        guard let first = jobs.first else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = jobs.count == 1 ? "Something is still being done" : "\(jobs.count) things are still being done"
        alert.informativeText = first + (jobs.count > 1 ? ", and \(jobs.count - 1) more" : "") + ". Quitting now stops it: what is done stays done, and nothing that was not finished is lost."
        alert.addButton(withTitle: "Keep Going")
        alert.addButton(withTitle: "Quit Anyway")
        guard alert.runModal() == .alertSecondButtonReturn else {
            // The last window was closed, not the app quit: it comes back, so the job can be seen.
            if !windows.contains(where: { $0.window?.isVisible == true }) { windows.last?.window?.makeKeyAndOrderFront(nil) }
            return .terminateCancel
        }
        return .terminateNow
    }

    /// Clicking the Dock icon with no visible window opens one (Finder behaviour).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(path: nil) }
        return true
    }

    @objc func newWindow(_ sender: Any?) {
        openWindow(path: nil)
    }

    private func openWindow(path: String?, restoring: SessionWindow? = nil, behind: Bool = false) {
        let controller = FileManagerWindowController(path: path, restoring: restoring)
        windows.append(controller)
        if behind {
            if let front = windows.first?.window { controller.window?.order(.below, relativeTo: front.windowNumber) }
            return
        }
        #if DEBUG
        if NSApp.activationPolicy() == .accessory {
            if let f = controller.window?.frame { FileHandle.standardError.write(Data("[window] opened \(Int(f.width)) wide\n".utf8)) }
            // On a second display when there is one, out of the way of whoever is working.
            if let other = NSScreen.screens.dropFirst().first?.visibleFrame, let window = controller.window {
                window.setFrame(NSRect(x: other.minX + 40, y: other.minY + 40, width: min(1240, other.width - 80), height: min(780, other.height - 80)), display: false)
            }
            // FILOFINDER_FRONT=1 as well, for a test of the menu keys: they only work in the app in front.
            if ProcessInfo.processInfo.environment["FILOFINDER_FRONT"] != nil {
                NSApp.setActivationPolicy(.regular)
                controller.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                controller.window?.orderBack(nil)
            }
            installTestHooks(controller)
            return
        }
        #endif
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        #if DEBUG
        installTestHooks(controller)
        #endif
    }

    #if DEBUG
    /// Development-only hooks used for automated checks (not in release builds).
    private func installTestHooks(_ controller: FileManagerWindowController) {
        // FILOFINDER_SPLIT=1 opens straight into split view.
        let env = ProcessInfo.processInfo.environment
        // FILOFINDER_LIGHT=1 draws in Light, whatever the Mac is set to.
        if env["FILOFINDER_LIGHT"] == "1" { NSApp.appearance = NSAppearance(named: .aqua) }
        if env["FILOFINDER_SPLIT"] == "1" { controller.toggleSplit(nil) }
        // Snapshot hook: FILOFINDER_SPLIT_RIGHT=<folder> opens it in the right pane; the left one stays in use.
        if let folder = env["FILOFINDER_SPLIT_RIGHT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { controller.focus(.right); controller.navigate(to: folder); controller.focus(.left) }
        }
        if env["FILOFINDER_FOCUS"] == "right" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { controller.focus(.right) }
        }
        // Test hook: FILOFINDER_TREE_CLICK=<row> clicks a sidebar row.
        if let row = env["FILOFINDER_TREE_CLICK"].flatMap(Int.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.debugTreeClick(row: row) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                FileHandle.standardError.write(Data("[tree] now showing \(controller.activeTab.path)\n".utf8))
            }
        }
        // FILOFINDER_TOGGLE_TREE=N toggles the folder tree N times.
        if let n = env["FILOFINDER_TOGGLE_TREE"].flatMap(Int.init) {
            for i in 0..<n {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(i) * 0.4) { controller.toggleTree(nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                FileHandle.standardError.write(Data(controller.debugDumpLayout().utf8))
            }
        }
        // FILOFINDER_FLIP_APPEARANCE=dark|light switches appearance while running.
        if let mode = env["FILOFINDER_FLIP_APPEARANCE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            }
        }
        if env["FILOFINDER_SELECT_ALL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { controller.selectAllItems(nil) }
        }
        // Test hook: FILOFINDER_TREE_SEQ="4,12" clicks sidebar rows one
        // after another and prints the tree (path per row, * = highlighted)
        // after each folder has opened.
        if let seq = env["FILOFINDER_TREE_SEQ"] {
            for (i, row) in seq.split(separator: ",").compactMap({ Int($0) }).enumerated() {
                let at = 1.0 + Double(i) * 1.2
                DispatchQueue.main.asyncAfter(deadline: .now() + at) { if row >= 0 { controller.debugTreeClick(row: row) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + at + 0.9) {
                    FileHandle.standardError.write(Data("[tree] after row \(row): \(controller.activeTab.path)\n\(controller.debugTreeRows())\n".utf8))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(seq.split(separator: ",").count) * 1.2) { exit(0) }
        }
        // Test hook: FILOFINDER_EDIT_TARGETS=1 prints which object the Edit
        // menu's actions would reach, with the file list focused and then
        // with the Go to Folder sheet open.
        if env["FILOFINDER_EDIT_TARGETS"] == "1" {
            let report = { (label: String) in
                let line = ["copy:", "cut:", "paste:", "selectAll:", "undoAction:"].map { name -> String in
                    let target = NSApp.target(forAction: Selector(name))
                    return "\(name)\(target.map { "\(type(of: $0))" } ?? "nil")"
                }.joined(separator: "  ")
                let key = NSApp.keyWindow.map { "\(type(of: $0)) first=\($0.firstResponder.map { "\(type(of: $0))" } ?? "nil")" } ?? "none"
                FileHandle.standardError.write(Data("[edit] \(label) (key window: \(key)): \(line)\n".utf8))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.activate(ignoringOtherApps: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { report("file list"); controller.focusPath(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { report("Go to Folder"); exit(0) }
        }
        DebugTests.install(controller, env: env)
        DebugFilm.install(controller, env: env)
        // Snapshot hook: FILOFINDER_OPEN_SEARCH=<text> opens the search panel
        // with that text (FILOFINDER_SEARCH_MODE=folders or text for the other two).
        if let text = env["FILOFINDER_OPEN_SEARCH"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let smart = SmartFolder(rawValue: text) { controller.showSmartFolder(smart); return }
                switch env["FILOFINDER_SEARCH_MODE"] {
                case "folders": controller.showFolderJump(nil)
                case "text": controller.showTextSearch(nil)
                default: controller.showSearch(nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { controller.searchPanel.setText(text) }
            }
        }
        // Snapshot hook: FILOFINDER_SWITCH_THEME=<theme> changes the look after three seconds
        // (FILOFINDER_SLOW=<times> slows it down); the saved choice stays.
        if let theme = AppTheme(rawValue: env["FILOFINDER_SWITCH_THEME"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                AppTheme.debugSwitch(to: theme, slow: Double(env["FILOFINDER_SLOW"] ?? "") ?? 1)
            }
        }
        // Snapshot hook: FILOFINDER_OPEN_STORAGE=1 opens the Storage page;
        // =<folder> opens the Space view there.
        if let what = env["FILOFINDER_OPEN_STORAGE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                if what.hasPrefix("/") {
                    controller.showSpace(drive: IndexService.shared.boot.id, path: what)
                } else {
                    controller.showStorage(nil)
                }
            }
        }
        // Snapshot hook: FILOFINDER_OPEN_CLOUD=form opens the form for a new
        // cloud account; =demo connects the mock server (scripts/mock_cloud.py)
        // and opens its "photos" bucket; =gdrive opens the "Work" folder of its Google Drive. Use with FILOFINDER_TEST=none so the
        // Keychain is left alone.
        if let what = env["FILOFINDER_OPEN_CLOUD"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if what == "demo" {
                    let account = CloudAccount(id: "demo", name: "Work R2", provider: "r2", endpoint: "http://127.0.0.1:18790", region: "auto",
                                               key: "TESTKEY", bucket: nil)
                    CloudAccounts.shared.add(account, secret: "TESTSECRET")
                    controller.showCloud(account: "demo", folder: "photos")
                } else if what == "gdrive" || what == "gdrive-top" {
                    let account = CloudAccount(id: "demo", name: "Google Drive", provider: "gdrive", endpoint: "http://127.0.0.1:18792", region: "",
                                               key: "TESTCLIENT", bucket: nil, owner: "someone@example.com")
                    CloudAccounts.shared.add(account, secret: "TESTCLIENTSECRET\nTESTREFRESH")
                    controller.showCloud(account: "demo", folder: what == "gdrive" ? "Work" : "")
                } else if what == "google" {
                    for (id, client) in [("one", "TESTCLIENT"), ("two", "TESTCOMPANY")] {
                        let owner = id == "one" ? "someone@example.com" : "boss@company.example"
                        CloudAccounts.shared.add(CloudAccount(id: id, name: owner, provider: "gdrive", endpoint: "http://127.0.0.1:18792", region: "", key: client,
                                                              bucket: nil, owner: owner), secret: "TESTCLIENTSECRET\nTESTREFRESH" + (id == "one" ? "" : "2"))
                    }
                    controller.showCloud(account: Google.all)
                } else {
                    controller.showCloud(account: nil)
                    if let way = CloudPage.Way.offered.first(where: { "\($0)" == what }) { controller.cloudPage.debugWay(way) }
                }
            }
        }
        // Snapshot hook: FILOFINDER_SNAP_WIDTH=<points> makes the window that wide (never less than it can be).
        if let w = env["FILOFINDER_SNAP_WIDTH"].flatMap(Double.init), let window = controller.window {
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: max(w, window.minSize.width), height: window.frame.height)), display: true)
        }
        // Snapshot hook: FILOFINDER_FULLBAR=1 draws the toolbar as it is in full screen.
        if env["FILOFINDER_FULLBAR"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { controller.debugToolbar.setFullScreen(true) } }
        // Snapshot hook: FILOFINDER_BACKDROP=<picture> puts it behind the files.
        if let picture = env["FILOFINDER_BACKDROP"] { Backdrop.shared.set(file: picture) }
        // Snapshot hook: FILOFINDER_SELECT=<file name in the open folder> selects it, with the preview pane closed.
        if let name = env["FILOFINDER_SELECT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if controller.showPreview { controller.togglePreview(nil) }
                controller.activeTab.selection = [name]
                controller.debugPanel.applySelection()
                controller.selectionDidChange()
            }
        }
        // Snapshot hook: FILOFINDER_ASIDE=1 puts the copied-picture card aside, as any click would.
        // With FILOFINDER_SNAPSHOT: copies what is selected, for a picture of the card. The clipboard is put back.
        if env["FILOFINDER_COPY"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { DebugTests.borrowClipboard(); controller.copyItems(nil) } }
        if env["FILOFINDER_ASIDE"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { controller.clipboardCard.stepAside() } }
        // Snapshot hook: FILOFINDER_INSPECT=<file name in the open folder> selects it with the inspector pane open.
        if let name = env["FILOFINDER_INSPECT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if !controller.showPreview { controller.togglePreview(nil) }
                controller.activeTab.selection = [name]
                controller.debugPanel.applySelection()
                controller.selectionDidChange()
            }
        }
        // Snapshot hook: FILOFINDER_SMART_RENAME=1 opens Smart Rename on everything in the folder;
        // the sheet is written beside the window's picture, as <snapshot>.sheet.png.
        if env["FILOFINDER_SMART_RENAME"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let tab = controller.activeTab
                let paths = (0..<tab.rows.count).compactMap { tab.row($0)?.name }.map(tab.fullPath)
                controller.rename(paths, smart: true)
                // =print also writes the whole plan out, to read what a real folder gets.
                if env["FILOFINDER_SMART_RENAME"] == "print" {
                    DispatchQueue.global().async {
                        for c in SmartRename.plan(paths) {
                            FileHandle.standardError.write(Data("[plan] \(c.old) → \(c.new == c.old ? "—" : c.new) [\(c.reason)]\(c.unsure ? " (unticked)" : "")\n".utf8))
                        }
                    }
                }
            }
        }
        // Snapshot hook: FILOFINDER_ASK_DELETE=<file name in the open folder> asks whether to delete it for good.
        if let name = env["FILOFINDER_ASK_DELETE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.ops.deletePermanently([controller.activeTab.fullPath(name)]) }
        }
        // Snapshot hook: FILOFINDER_STUCK=<names in the open folder, comma-separated> shows them as
        // items that couldn't go to the Trash.
        if let names = env["FILOFINDER_STUCK"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let items = names.split(separator: ",").map {
                    StuckItem(path: String($0).hasPrefix("/") ? String($0) : controller.activeTab.fullPath(String($0)),
                              error: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError))
                }
                StuckSheet.show(items, in: controller.window)
            }
        }
        // Test hook: FILOFINDER_ASK_FINDER=<path> asks Finder directly to show it (the way
        // used when FiloFinder is the default file browser) and prints the outcome.
        if let path = env["FILOFINDER_ASK_FINDER"] {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
                let error = Finder.askFinder([URL(fileURLWithPath: path)])
                FileHandle.standardError.write(Data("[finder] \(error.map { "\($0)" } ?? "shown")\n".utf8))
            }
        }
        // Snapshot hook: FILOFINDER_OPEN_ARCHIVE=1 opens the Archive page.
        // =cleanup opens Clean Up with its first item open; =file, download, app, project or backup that list of Not Used.
        if let what = env["FILOFINDER_OPEN_ARCHIVE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                controller.showArchive(nil)
                let kinds: [String: Archive.Suggestion.Kind] = ["file": .file, "download": .download, "app": .app, "project": .project, "backup": .backup]
                if let kind = kinds[what] { controller.archivePage.debugGo(kind) }
                if what == "cleanup" {
                    controller.archivePage.debugShow(.cleanup)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        controller.archivePage.debugOpenItem("App caches")
                        controller.archivePage.debugTick(controller.archivePage.debugCleanup.first?.parts.first?.name ?? "")
                    }
                }
            }
        }
        // Snapshot hook: FILOFINDER_OPEN_ABOUT=1 opens the About window (its picture is taken instead of the main window's).
        if env["FILOFINDER_OPEN_ABOUT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { AboutWindow.shared.show(nil) }
        }
        // Test hook: FILOFINDER_HITTEST="x,y;x,y" (window points, origin
        // bottom-left) prints which view a click at each point would reach.
        if let spec = env["FILOFINDER_HITTEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let frame = controller.window?.contentView?.superview else { return }
                for pair in spec.split(separator: ";") {
                    let xy = pair.split(separator: ",").compactMap { Double($0) }
                    guard xy.count == 2 else { continue }
                    var view = frame.hitTest(NSPoint(x: xy[0], y: xy[1]))
                    var chain: [String] = []
                    while let v = view, chain.count < 4 { chain.append("\(type(of: v))"); view = v.superview }
                    FileHandle.standardError.write(Data("[hit] \(pair) → \(chain.joined(separator: " < "))\n".utf8))
                }
            }
        }
        // Snapshot hook: FILOFINDER_MARKUP=<picture in the open folder> opens it in Mark Up with a few marks on it;
        // FILOFINDER_TRANSCRIBE=<recording in the open folder> opens its Transcript window and transcribes it as English.
        // Their windows are written beside the main window's picture, as <snapshot>.extra.png.
        if let name = env["FILOFINDER_MARKUP"] {
            MarkupWindowController.show(path: controller.activeTab.fullPath(name), from: controller)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let canvas = MarkupWindowController.open.first?.canvas else { return }
                let (w, h) = (CGFloat(canvas.base.width), CGFloat(canvas.base.height))
                canvas.debugDraw(.rect, from: CGPoint(x: w * 0.08, y: h * 0.12), to: CGPoint(x: w * 0.42, y: h * 0.36))
                canvas.debugDraw(.arrow, from: CGPoint(x: w * 0.7, y: h * 0.8), to: CGPoint(x: w * 0.46, y: h * 0.4))
                canvas.debugDraw(.number, from: CGPoint(x: w * 0.06, y: h * 0.1), to: .zero)
                canvas.debugDraw(.text, from: CGPoint(x: w * 0.6, y: h * 0.82), to: .zero, text: "Change this")
                canvas.debugDraw(.ellipse, from: CGPoint(x: w * 0.6, y: h * 0.1), to: CGPoint(x: w * 0.9, y: h * 0.4))
                canvas.debugDraw(.blur, from: CGPoint(x: w * 0.05, y: h * 0.45), to: CGPoint(x: w * 0.5, y: h * 0.6))
            }
        }
        if let name = env["FILOFINDER_TRANSCRIBE"] {
            TranscriptWindowController.show(path: controller.activeTab.fullPath(name), from: controller)
            Task { @MainActor in
                if let english = await Transcription.languages().first(where: { $0.id == "en_US" }) { TranscriptWindowController.open.first?.start(english) }
            }
        }
        // Test hook: FILOFINDER_WORK=trash|done shows the card over the files, for a picture. "trash" stops before anything is moved.
        if let kind = env["FILOFINDER_WORK"] {
            FileOps.debugSlow = 60
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if kind == "trash" { controller.ops.performMoveToTrash(controller.selectedPaths()); return }
                let job = controller.work.begin("x", kind: .trash)
                controller.work.end(job, .init(text: "Moved 2 items to the Trash", kind: .trash, undo: true, stopped: false))
            }
        }
        // Test hook: FILOFINDER_SNAPSHOT=/path.png renders this window to a
        // PNG (no screen-recording permission needed), then quits.
        // FILOFINDER_SNAP_SCALE=2 makes the window's picture twice as sharp, on any display.
        // With FILOFINDER_LOOK_ACTIVE=1 a window in the background is drawn as the one in front.
        if env["FILOFINDER_LOOK_ACTIVE"] != nil {
            let last = (Double(env["FILOFINDER_SNAP_DELAY"] ?? "") ?? 1.8) - 0.4
            for t in [1, last] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { controller.window?.becomeKey(); controller.window?.becomeMain() } }
        }
        if let out = env["FILOFINDER_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["FILOFINDER_SNAP_DELAY"] ?? "") ?? 1.8)) { controller.debugInspector.debugMarkdown.debugBake {
                if let view = controller.window?.contentView?.superview ?? controller.window?.contentView,
                   let rep = env["FILOFINDER_SNAP_SCALE"].flatMap(Double.init).flatMap({ scale -> NSBitmapImageRep? in
                       let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                       rep?.size = view.bounds.size
                       return rep
                   }) ?? view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                if let sheet = controller.window?.attachedSheet, let view = sheet.contentView?.superview ?? sheet.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + ".sheet.png"))
                }
                let extra: NSWindow? = MarkupWindowController.open.first?.window ?? TranscriptWindowController.open.first?.window ?? FullTextPopover.current?.view.window ?? (env["FILOFINDER_OPEN_ABOUT"] != nil ? AboutWindow.shared.debugWindow : nil)
                if let view = extra?.contentView?.superview ?? extra?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + ".extra.png"))
                }
                MarkupWindowController.open.forEach { $0.canvas.dirty = false }
                DebugTests.giveBack()
                NSApp.terminate(nil)
            } }
        }
    }
    #endif
}
