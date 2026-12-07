import AppKit

/// The menu bar, built in code. Items target the first responder, so the
/// key window's controller handles them. Shortcuts follow captools (UI-SPEC §14).
enum MainMenu {
    private typealias FM = FileManagerWindowController

    static func build() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Filofinder", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let updates = NSMenuItem(title: "Check for Updates…", action: #selector(Updater.showUpdate(_:)), keyEquivalent: "")
        updates.target = Updater.shared
        appMenu.addItem(updates)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(SettingsWindow.show(_:)), keyEquivalent: ",")
        settings.target = SettingsWindow.shared
        appMenu.addItem(settings)
        appMenu.addItem(withTitle: "Default File Browser…", action: #selector(AppDelegate.toggleDefaultFileBrowser(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Filofinder", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Filofinder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, titled: "Filofinder", to: main)

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Window", action: #selector(AppDelegate.newWindow(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "New Tab", action: #selector(FM.newTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: "Open Directory…", action: #selector(FM.openDirectory(_:)), keyEquivalent: "o")
        file.addItem(.separator())
        file.addItem(withTitle: "New Folder", action: #selector(FM.newFolder(_:)), keyEquivalent: "")
        let newFile = NSMenuItem(title: "New File", action: #selector(FM.newFile(_:)), keyEquivalent: "n")
        newFile.keyEquivalentModifierMask = [.command, .option]
        file.addItem(newFile)
        file.addItem(withTitle: "Duplicate", action: #selector(FM.duplicateItems(_:)), keyEquivalent: "d")
        file.addItem(withTitle: "Compress", action: #selector(FM.createZip(_:)), keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: "Get Info", action: #selector(FM.getInfo(_:)), keyEquivalent: "i")
        file.addItem(withTitle: "Rename…", action: #selector(FM.renameItems(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Smart Rename…", action: #selector(FM.smartRename(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Copy Text", action: #selector(FM.copyText(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Share…", action: #selector(FM.shareSelection(_:)), keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        add(file, titled: "File", to: main)

        let edit = NSMenu(title: "Edit")
        let undo = NSMenuItem(title: "Undo", action: #selector(UndoRouter.undo(_:)), keyEquivalent: "z")
        undo.target = UndoRouter.shared
        edit.addItem(undo)
        let history = NSMenuItem(title: "Undo History…", action: #selector(FM.showUndoHistory(_:)), keyEquivalent: "z")
        history.keyEquivalentModifierMask = [.command, .option]
        edit.addItem(history)
        edit.addItem(.separator())
        // Cut, Copy, Paste and Select All send the standard actions, so a
        // text field being edited (Go to Folder, the filter) handles them
        // first. When no text field has focus they reach the window
        // controller, which applies them to files.
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let copyPath = NSMenuItem(title: "Copy Path", action: #selector(FM.copyPathAction(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        edit.addItem(copyPath)
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Invert Selection", action: #selector(FM.invertSelection(_:)), keyEquivalent: "")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Find…", action: #selector(FM.showSearch(_:)), keyEquivalent: "f")
        edit.addItem(withTitle: "Find in This Folder…", action: #selector(FM.showFolderSearch(_:)), keyEquivalent: "p")
        add(edit, titled: "Edit", to: main)

        let view = NSMenu(title: "View")
        view.addItem(withTitle: "List View", action: #selector(FM.setListView(_:)), keyEquivalent: "1")
        view.addItem(withTitle: "Grid View", action: #selector(FM.setGridView(_:)), keyEquivalent: "2")
        view.addItem(.separator())
        view.addItem(withTitle: "Zoom In", action: #selector(FM.zoomIn(_:)), keyEquivalent: "+")
        view.addItem(withTitle: "Zoom Out", action: #selector(FM.zoomOut(_:)), keyEquivalent: "-")
        let bigger = NSMenuItem(title: "Bigger Name Text", action: #selector(FM.textLarger(_:)), keyEquivalent: "+")
        bigger.keyEquivalentModifierMask = [.command, .option]
        view.addItem(bigger)
        let smaller = NSMenuItem(title: "Smaller Name Text", action: #selector(FM.textSmaller(_:)), keyEquivalent: "-")
        smaller.keyEquivalentModifierMask = [.command, .option]
        view.addItem(smaller)
        let sideBigger = NSMenuItem(title: "Bigger Sidebar Text and Icons", action: #selector(FM.treeTextLarger(_:)), keyEquivalent: "+")
        sideBigger.keyEquivalentModifierMask = [.command, .control]
        view.addItem(sideBigger)
        let sideSmaller = NSMenuItem(title: "Smaller Sidebar Text and Icons", action: #selector(FM.treeTextSmaller(_:)), keyEquivalent: "-")
        sideSmaller.keyEquivalentModifierMask = [.command, .control]
        view.addItem(sideSmaller)
        view.addItem(.separator())
        let tree = NSMenuItem(title: "Folder Tree", action: #selector(FM.toggleTree(_:)), keyEquivalent: "s")
        tree.keyEquivalentModifierMask = [.command, .control]
        view.addItem(tree)
        let preview = NSMenuItem(title: "Preview Pane", action: #selector(FM.togglePreview(_:)), keyEquivalent: "p")
        preview.keyEquivalentModifierMask = [.command, .option]
        view.addItem(preview)
        let splitItem = NSMenuItem(title: "Split View", action: #selector(FM.toggleSplit(_:)), keyEquivalent: "m")
        view.addItem(splitItem)
        view.addItem(.separator())
        let hidden = NSMenuItem(title: "Show Hidden Files", action: #selector(FM.toggleHidden(_:)), keyEquivalent: ".")
        hidden.keyEquivalentModifierMask = [.command, .shift]
        view.addItem(hidden)
        view.addItem(withTitle: "Refresh", action: #selector(FM.refresh(_:)), keyEquivalent: "r")
        view.addItem(.separator())
        view.addItem(withTitle: "Background…", action: #selector(FM.showBackdropPanel(_:)), keyEquivalent: "")
        view.addItem(.separator())
        let fps = NSMenuItem(title: "Show Frame Monitor", action: #selector(FM.toggleFrameMonitor(_:)), keyEquivalent: "f")
        fps.keyEquivalentModifierMask = [.command, .option]
        view.addItem(fps)
        add(view, titled: "View", to: main)

        let go = NSMenu(title: "Go")
        go.addItem(withTitle: "Back", action: #selector(FM.goBack(_:)), keyEquivalent: "[")
        go.addItem(withTitle: "Forward", action: #selector(FM.goForward(_:)), keyEquivalent: "]")
        go.addItem(withTitle: "Enclosing Folder", action: #selector(FM.goUp(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        let home = NSMenuItem(title: "Home", action: #selector(FM.goHome(_:)), keyEquivalent: "h")
        home.keyEquivalentModifierMask = [.command, .shift]
        go.addItem(home)
        let goto = NSMenuItem(title: "Go to Folder…", action: #selector(FM.focusPath(_:)), keyEquivalent: "g")
        goto.keyEquivalentModifierMask = [.command, .shift]
        go.addItem(goto)
        let jump = NSMenuItem(title: "Jump to Folder…", action: #selector(FM.showFolderJump(_:)), keyEquivalent: "j")
        jump.keyEquivalentModifierMask = [.command, .shift]
        go.addItem(jump)
        go.addItem(.separator())
        let storage = NSMenuItem(title: "Storage", action: #selector(FM.showStorage(_:)), keyEquivalent: "s")
        storage.keyEquivalentModifierMask = [.command, .shift]
        go.addItem(storage)
        let term = NSMenuItem(title: "Open in Terminal", action: #selector(FM.openInTerminal(_:)), keyEquivalent: "t")
        term.keyEquivalentModifierMask = [.command, .option]
        go.addItem(term)
        go.addItem(.separator())
        go.addItem(withTitle: "Free Up Space…", action: #selector(FM.showArchive(_:)), keyEquivalent: "")
        let archived = NSMenuItem(title: "Archived Items", action: #selector(FM.showArchive(_:)), keyEquivalent: "")
        archived.tag = 1
        go.addItem(archived)
        go.addItem(withTitle: "Add Cloud Storage…", action: #selector(FM.addCloudAccount(_:)), keyEquivalent: "")
        go.addItem(.separator())
        let from = NSMenuItem(title: "Downloaded From", action: nil, keyEquivalent: "")
        from.submenu = NSMenu(title: "Downloaded From")
        from.submenu?.delegate = DynamicMenus.shared
        go.addItem(from)
        add(go, titled: "Go", to: main)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.items.last?.keyEquivalentModifierMask = [.command, .control]
        window.addItem(.separator())
        let spaces = NSMenuItem(title: "Workspaces", action: nil, keyEquivalent: "")
        spaces.submenu = NSMenu(title: "Workspaces")
        spaces.submenu?.delegate = DynamicMenus.shared
        window.addItem(spaces)
        add(window, titled: "Window", to: main)
        NSApp.windowsMenu = window

        return main
    }

    /// Edit → Undo. It has its own target because macOS switches off every
    /// menu item that would be handled by a window with a sheet on it, and
    /// Undo has to keep working in the Go to Folder sheet's text field.
    final class UndoRouter: NSObject, NSMenuItemValidation {
        static let shared = UndoRouter()

        private var controller: FM? {
            (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? FM
        }

        /// Typing while a text field is being edited, else the last file operation.
        @objc func undo(_ sender: Any?) {
            if let editor = FM.textBeingEdited { editor.undoManager?.undo() } else { controller?.ops.undo() }
        }

        func validateMenuItem(_ item: NSMenuItem) -> Bool {
            if let editor = FM.textBeingEdited {
                item.title = "Undo"
                return editor.undoManager?.canUndo ?? false
            }
            item.title = controller?.ops.undoTitle.map { "Undo \($0)" } ?? "Undo"
            return controller?.ops.canUndo ?? false
        }
    }

    private static func add(_ submenu: NSMenu, titled title: String, to main: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        main.addItem(item)
    }
}

/// Menus whose items are only known when they are opened.
final class DynamicMenus: NSObject, NSMenuDelegate {
    static let shared = DynamicMenus()
    typealias FM = FileManagerWindowController

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Workspaces" {
            menu.addItem(withTitle: "Save Tabs as Workspace…", action: #selector(FM.saveWorkspaceAction(_:)), keyEquivalent: "")
            let all = Workspaces.all
            if !all.isEmpty { menu.addItem(.separator()) }
            for w in all {
                let item = menu.addItem(withTitle: w.name, action: #selector(FM.openWorkspaceAction(_:)), keyEquivalent: "")
                item.toolTip = w.tabs.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            }
            if !all.isEmpty {
                menu.addItem(.separator())
                let remove = NSMenuItem(title: "Remove", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for w in all {
                    sub.addItem(withTitle: w.name, action: #selector(FM.removeWorkspaceAction(_:)), keyEquivalent: "").representedObject = w.name
                }
                remove.submenu = sub
                menu.addItem(remove)
            }
        } else {
            // Where the things in Downloads came from.
            let sites = DownloadSources.sites(in: Tab.home + "/Downloads")
            if sites.isEmpty { menu.addItem(withTitle: "Nothing in Downloads says where it came from", action: nil, keyEquivalent: "") }
            for (host, count) in sites {
                let item = menu.addItem(withTitle: "\(host)  (\(count))", action: #selector(FM.downloadedFromAction(_:)), keyEquivalent: "")
                item.representedObject = host
            }
        }
    }
}
