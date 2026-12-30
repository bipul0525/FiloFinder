import AppKit

/// The menu bar, built in code. Items target the first responder, so the
/// key window's controller handles them. Shortcuts follow captools (UI-SPEC §14).
enum MainMenu {
    private typealias FM = FileManagerWindowController

    static func build() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        let about = NSMenuItem(title: "About FiloFinder", action: #selector(AboutWindow.show(_:)), keyEquivalent: "")
        about.target = AboutWindow.shared
        appMenu.addItem(about)
        let write = NSMenuItem(title: "Send an Anonymous Message…", action: #selector(AboutWindow.write(_:)), keyEquivalent: "")
        write.target = AboutWindow.shared
        appMenu.addItem(write)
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
        let reopen = NSMenuItem(title: "Reopen Closed Tab", action: #selector(FM.reopenClosedTab(_:)), keyEquivalent: "t")
        reopen.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(reopen)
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
        file.addItem(withTitle: "Mark Up…", action: #selector(FM.markUp(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Mark Up Picture on Clipboard…", action: #selector(FM.markUpClipboard(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Transcribe…", action: #selector(FM.transcribe(_:)), keyEquivalent: "")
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
        let copyAs = NSMenuItem(title: "Copy Picture As", action: nil, keyEquivalent: "")
        copyAs.submenu = NSMenu(title: "Copy Picture As")
        for (title, format) in [("PNG", "png"), ("JPEG", "jpeg"), ("HEIC", "heic")] {
            copyAs.submenu?.addItem(withTitle: title, action: #selector(FM.copyPictureAs(_:)), keyEquivalent: "").representedObject = format
        }
        edit.addItem(copyAs)
        let copyPath = NSMenuItem(title: "Copy Path", action: #selector(FM.copyPathAction(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        edit.addItem(copyPath)
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Invert Selection", action: #selector(FM.invertSelection(_:)), keyEquivalent: "")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Find by Name…", action: #selector(FM.showSearch(_:)), keyEquivalent: "f")
        edit.addItem(withTitle: "Find by Name in This Folder…", action: #selector(FM.showFolderSearch(_:)), keyEquivalent: "p")
        let inside = NSMenuItem(title: "Find Text in Files…", action: #selector(FM.showTextSearch(_:)), keyEquivalent: "f")
        inside.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(inside)
        add(edit, titled: "Edit", to: main)

        let view = NSMenu(title: "View")
        view.addItem(withTitle: "List View", action: #selector(FM.setListView(_:)), keyEquivalent: "1")
        view.addItem(withTitle: "Grid View", action: #selector(FM.setGridView(_:)), keyEquivalent: "2")
        view.addItem(withTitle: "Column View", action: #selector(FM.setColumnView(_:)), keyEquivalent: "3")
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
        let theme = NSMenu(title: "Theme")
        theme.addItem(withTitle: "Default", action: #selector(FM.useDefaultTheme(_:)), keyEquivalent: "")
        theme.addItem(withTitle: "Night Glass", action: #selector(FM.useGlassTheme(_:)), keyEquivalent: "")
        theme.addItem(withTitle: "Filo", action: #selector(FM.useFiloTheme(_:)), keyEquivalent: "")
        let themeItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeItem.submenu = theme
        view.addItem(themeItem)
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

        explain(main)
        // Checked now: macOS adds items of its own later (Dictation, Emoji & Symbols, Writing Tools).
        unexplainedAtBuild = unexplained(main, top: true)
        return main
    }

    /// What each item does, shown when the pointer rests on it.
    static let tips: [String: String] = [
        "Send an Anonymous Message…": "Tell the person who makes FiloFinder what you think. You don’t have to say who you are",
        "About FiloFinder": "The version you are using, who made it, and a box to write to them",
        "Check for Updates…": "Looks for a newer version of FiloFinder",
        "Settings…": "Opens FiloFinder’s settings",
        "Default File Browser…": "Makes FiloFinder, or Finder again, the app that opens when another app shows a file",
        "Hide Filofinder": "Hides FiloFinder’s windows without quitting",
        "Quit Filofinder": "Closes FiloFinder",
        "New Window": "Opens another FiloFinder window",
        "New Tab": "Opens another tab in this window",
        "Open Directory…": "Chooses a folder to open",
        "New Folder": "Makes an empty folder in the folder that is open",
        "New File": "Makes an empty text file in the folder that is open",
        "Duplicate": "Makes a copy of the selected items beside them",
        "Compress": "Puts the selected items into one zip file",
        "Get Info": "Shows details of the selected items: size, dates, where they are",
        "Rename…": "Renames the selected item, or several items together",
        "Smart Rename…": "Suggests names from what is inside the files: a title, a headline, the date taken",
        "Copy Text": "Copies the text found in the selected pictures and PDFs",
        "Mark Up…": "Draw arrows, circles and text on the selected picture, hide private details, then copy it",
        "Mark Up Picture on Clipboard…": "Does the same for a picture you copied, such as a screenshot that was never saved",
        "Transcribe…": "Writes out what is said in the selected video or recording, to copy or save as subtitles",
        "Share…": "Sends the selected items with AirDrop, Mail, Messages and more",
        "Close Window": "Closes this window",
        "Undo": "Takes back the last thing you did to your files",
        "Undo History…": "Lists what can be undone; choose one to undo back to it",
        "Cut": "Marks the selected items to be moved; Paste moves them",
        "Copy": "Copies the selected items; Paste puts copies somewhere else",
        "Paste": "Puts what you copied into this folder. A copied picture, link or text becomes a new file.",
        "Copy Picture As": "Copies the selected picture itself, not the file, to paste into chats and websites",
        "Copy Path": "Copies where the selected items are on the disk, as text",
        "Select All": "Selects everything in this folder",
        "Invert Selection": "Selects what is not selected, and deselects what is",
        "Find by Name…": "Finds files and folders anywhere on the Mac by their names",
        "Find by Name in This Folder…": "The same, only in the folder that is open and the folders in it",
        "Find Text in Files…": "Finds words written inside documents, PDFs, notes and code in this folder",
        "List View": "Shows the files as a list with columns",
        "Grid View": "Shows the files as a grid of icons and previews",
        "Column View": "The folders above, the open one and what is in the selected folder, side by side. ← and → move along.",
        "Reopen Closed Tab": "Opens the tab you closed last, where it was.",
        "Zoom In": "Makes the icons bigger",
        "Zoom Out": "Makes the icons smaller",
        "Bigger Name Text": "Makes file names bigger",
        "Smaller Name Text": "Makes file names smaller",
        "Bigger Sidebar Text and Icons": "Makes the sidebar on the left bigger",
        "Smaller Sidebar Text and Icons": "Makes the sidebar on the left smaller",
        "Folder Tree": "Shows or hides the sidebar on the left",
        "Preview Pane": "Shows or hides the pane on the right, with a preview and what can be done with the file",
        "Split View": "Shows two folders side by side",
        "Show Hidden Files": "Shows or hides files whose names start with a dot",
        "Refresh": "Reads this folder from the disk again",
        "Background…": "Puts a picture or a colour behind your files",
        "Theme": "How FiloFinder looks: the usual look, Night Glass or Filo",
        "Default": "The usual look, light or dark as your Mac is",
        "Night Glass": "A dark look, with folders and icons of frosted glass",
        "Filo": "A bright look drawn like FiloFinder's logo: thick black outlines and coral",
        "Show Frame Monitor": "Shows how smoothly FiloFinder is drawing (for troubleshooting)",
        "Back": "Goes to the folder you were in before",
        "Forward": "Goes forward again after going back",
        "Enclosing Folder": "Opens the folder that holds this one",
        "Home": "Opens your home folder",
        "Go to Folder…": "Type or paste a path to open it",
        "Jump to Folder…": "Finds a folder anywhere on the Mac by name and opens it",
        "Storage": "Shows what is using the space on your disks",
        "Open in Terminal": "Opens Terminal in this folder",
        "Free Up Space…": "Finds things that are safe to remove; nothing is deleted without your review",
        "Archived Items": "Lists what you moved to another drive, and where it went",
        "Add Cloud Storage…": "Connects an S3 or WebDAV account to browse and upload",
        "Downloaded From": "Lists the websites your downloads came from",
        "Minimize": "Sends this window to the Dock",
        "Workspaces": "Saves the open tabs as a set, to open them together later",
        "PNG": "Sharp, keeps see-through areas; best for screenshots",
        "JPEG": "Smaller; best for photos, and taken by almost every website",
        "HEIC": "Smallest; some websites and older devices do not take it",
    ]

    private static func explain(_ menu: NSMenu) {
        for item in menu.items {
            if let tip = tips[item.title] { item.toolTip = tip }
            if let sub = item.submenu { explain(sub) }
        }
    }

    /// FiloFinder's own menu items that have no explanation (tests).
    private(set) static var unexplainedAtBuild: [String] = []

    private static func unexplained(_ menu: NSMenu, top: Bool = false) -> [String] {
        menu.items.flatMap { item -> [String] in
            let own = item.isSeparatorItem || item.toolTip != nil || top ? [] : [item.title]
            // Menus filled in when they open (Workspaces, Downloaded From) name their own items.
            let inside = item.submenu.map { $0.delegate == nil ? unexplained($0) : [] } ?? []
            return own + inside
        }
    }

    /// Edit → Undo. It has its own target because macOS switches off every
    /// menu item that would be handled by a window with a sheet on it, and
    /// Undo has to keep working in the Go to Folder sheet's text field.
    final class UndoRouter: NSObject, NSMenuItemValidation {
        static let shared = UndoRouter()

        private var controller: FM? {
            (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? FM
        }

        private var markup: MarkupWindowController? { NSApp.keyWindow?.windowController as? MarkupWindowController }

        /// Typing while a text field is being edited, else the last file operation.
        @objc func undo(_ sender: Any?) {
            if let editor = FM.textBeingEdited { editor.undoManager?.undo() } else if let markup { markup.undoMark() } else { controller?.ops.undo() }
        }

        func validateMenuItem(_ item: NSMenuItem) -> Bool {
            if let editor = FM.textBeingEdited {
                item.title = "Undo"
                return editor.undoManager?.canUndo ?? false
            }
            if let markup {
                item.title = "Undo"
                return markup.canvas.canUndo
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
