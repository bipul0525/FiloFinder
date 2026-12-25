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
        openWindow(path: start)
        if #available(macOS 14.0, *) {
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
        IndexService.shared.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Clicking the Dock icon with no visible window opens one (Finder behaviour).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(path: nil) }
        return true
    }

    @objc func newWindow(_ sender: Any?) {
        openWindow(path: nil)
    }

    private func openWindow(path: String?) {
        let controller = FileManagerWindowController(path: path)
        windows.append(controller)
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
        if env["FILOFINDER_SPLIT"] == "1" { controller.toggleSplit(nil) }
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
        // Snapshot hook: FILOFINDER_OPEN_SEARCH=<text> opens the search panel
        // with that text (FILOFINDER_SEARCH_MODE=folders for folder jump).
        if let text = env["FILOFINDER_OPEN_SEARCH"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let smart = SmartFolder(rawValue: text) { controller.showSmartFolder(smart); return }
                if env["FILOFINDER_SEARCH_MODE"] == "folders" { controller.showFolderJump(nil) } else { controller.showSearch(nil) }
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
        // and opens its "photos" bucket. Use with FILOFINDER_TEST=none so the
        // Keychain is left alone.
        if let what = env["FILOFINDER_OPEN_CLOUD"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if what == "demo" {
                    let account = CloudAccount(id: "demo", name: "Work R2", provider: "r2", endpoint: "http://127.0.0.1:18790", region: "auto",
                                               key: "TESTKEY", bucket: nil)
                    CloudAccounts.shared.add(account, secret: "TESTSECRET")
                    controller.showCloud(account: "demo", folder: "photos")
                } else {
                    controller.showCloud(account: nil)
                }
            }
        }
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
        if env["FILOFINDER_OPEN_ARCHIVE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { controller.showArchive(nil) }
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
        // Test hook: FILOFINDER_SNAPSHOT=/path.png renders this window to a
        // PNG (no screen-recording permission needed), then quits.
        if let out = env["FILOFINDER_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["FILOFINDER_SNAP_DELAY"] ?? "") ?? 1.8)) {
                if let view = controller.window?.contentView?.superview ?? controller.window?.contentView,
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                if let sheet = controller.window?.attachedSheet, let view = sheet.contentView?.superview ?? sheet.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + ".sheet.png"))
                }
                let extra: NSWindow? = MarkupWindowController.open.first?.window ?? TranscriptWindowController.open.first?.window ?? FullTextPopover.current?.view.window
                if let view = extra?.contentView?.superview ?? extra?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + ".extra.png"))
                }
                MarkupWindowController.open.forEach { $0.canvas.dirty = false }
                NSApp.terminate(nil)
            }
        }
    }
    #endif
}
