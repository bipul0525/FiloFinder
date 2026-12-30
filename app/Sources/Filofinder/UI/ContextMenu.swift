import AppKit

/// Finder-style context menus: one for items, one for empty space.
/// Plain titles (no icons), Finder's ordering and wording, ⌥ alternates.
final class ContextMenuBuilder: NSObject {
    private unowned let fm: FileManagerWindowController
    private var paths: [String] = []

    init(fm: FileManagerWindowController) {
        self.fm = fm
    }

    // MARK: Item menu

    func itemMenu(for paths: [String]) -> NSMenu {
        self.paths = paths
        let menu = NSMenu()
        menu.autoenablesItems = false
        let single = paths.count == 1
        let name = (paths.first.map { ($0 as NSString).lastPathComponent }) ?? ""
        let label = single ? "“\(name)”" : "\(paths.count) Items"
        let isFolder = single && isDirectory(paths[0])

        if fm.activeTab.archive != nil { return packedMenu(menu, label: label, single: single) }
        let archives = paths.allSatisfy(Packed.isArchive) && !paths.contains(where: isDirectory)
        if !archives || Packed.opensLikeFolder { add(menu, "Open", #selector(open)) }
        if archives { add(menu, "Extract Here", #selector(extractHere)) }
        // Archives, and documents and apps that are archives underneath (.docx, .jar, .iso…).
        if single, !isFolder, Packed.canLook(paths[0]), !(archives && Packed.opensLikeFolder) { add(menu, "Look Inside", #selector(lookInside)) }
        if let openWith = openWithMenu() {
            let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            item.submenu = openWith
            menu.addItem(item)
        }
        // The pane on the right, with the preview and what can be done with the file.
        if !fm.splitMode, !fm.showPreview { add(menu, "Open Preview", #selector(openPreview)) }
        menu.addItem(.separator())

        if fm.activeTab.isTrash {
            // Inside the Trash (Finder): put back or erase.
            add(menu, "Put Back", #selector(putBack)).isEnabled = paths.allSatisfy { TrashBook.original(for: $0) != nil }
            add(menu, "Delete Immediately…", #selector(deleteNow))
        } else {
            add(menu, "Move to Trash", #selector(trash))
            // Hold ⌥ (Finder): Move to Trash becomes Delete Immediately…
            let delete = add(menu, "Delete Immediately…", #selector(deleteNow))
            delete.isAlternate = true
            delete.keyEquivalentModifierMask = .option
        }
        menu.addItem(.separator())

        // Plain "Copy" and "Cut" for one item, as everywhere else on the Mac: with the name in
        // the title it read as if only the name were copied.
        add(menu, single ? "Copy" : "Copy \(label)", #selector(copyAction))
        add(menu, single ? "Cut" : "Cut \(label)", #selector(cut))
        if fm.ops.canPaste { add(menu, pasteTitle, #selector(paste)) }
        let copyPathItem = add(menu, "Copy Path", #selector(copyPath))
        copyPathItem.keyEquivalent = "c"
        copyPathItem.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(.separator())

        add(menu, single ? "Rename…" : "Rename \(paths.count) Items…", #selector(rename))
        add(menu, "Smart Rename…", #selector(smartRename))
        add(menu, "Get Info", #selector(getInfo))
        add(menu, "Duplicate", #selector(duplicate))
        add(menu, single ? "Compress" : "Compress \(label)", #selector(compress))
        add(menu, single ? "Quick Look" : "Quick Look \(label)", #selector(quickLook))
        menu.addItem(.separator())

        // Move to another drive, keeping the originals in the Trash until it is emptied.
        let drives = Archive.destinations().filter { drive in !paths.contains { $0.hasPrefix(drive.root + "/") } }
        if !drives.isEmpty, !fm.activeTab.isVirtual {
            let archive = NSMenuItem(title: "Archive to", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for drive in drives {
                let item = add(sub, drive.name, #selector(archiveTo(_:)))
                item.representedObject = drive.id
            }
            archive.submenu = sub
            menu.addItem(archive)
            menu.addItem(.separator())
        }

        // Send to a cloud account (into the folder last open in it).
        let accounts = CloudAccounts.shared.accounts
        if !accounts.isEmpty, !fm.activeTab.isVirtual {
            let upload = NSMenuItem(title: "Upload to", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (name, id) in CloudAccounts.shared.uploadTargets {
                if id == Google.all { sub.addItem(.separator()) }
                let item = add(sub, name, #selector(uploadTo(_:)))
                item.representedObject = id
            }
            upload.submenu = sub
            menu.addItem(upload)
            menu.addItem(.separator())
        }

        let tags = NSMenuItem()
        tags.view = TagStrip(paths: paths)
        menu.addItem(tags)
        menu.addItem(.separator())

        if paths.contains(where: TextReader.canRead) { add(menu, "Copy Text", #selector(copyText)) }
        if paths.count == 1, Inspector.isImage(paths[0]) {
            add(menu, "Mark Up…", #selector(markUp))
            add(menu, "Use as Background", #selector(useAsBackdrop))
        }
        if paths.count == 1, Transcription.canTranscribe(paths[0]) { add(menu, "Transcribe…", #selector(transcribe)) }
        add(menu, "Share…", #selector(share))
        // Files kept in a cloud folder can be fetched, or their local copy let go.
        if paths.contains(where: { CloudSync.place(of: $0) != nil }) {
            add(menu, "Download Now", #selector(cloudDownload))
            add(menu, "Remove Download", #selector(cloudEvict))
        }
        add(menu, "Show in Finder", #selector(showInFinder))
        if isFolder {
            add(menu, "Open in Terminal", #selector(openTerminal))
            if fm.canShowSpace(paths[0]) { add(menu, "See What’s Using Space", #selector(showSpace)) }
        }
        return menu
    }

    /// In an archive: what can be done without changing it.
    private func packedMenu(_ menu: NSMenu, label: String, single: Bool) -> NSMenu {
        add(menu, "Open", #selector(open))
        add(menu, single ? "Quick Look" : "Quick Look \(label)", #selector(quickLook))
        menu.addItem(.separator())
        add(menu, "Extract \(label)", #selector(takeOutHere)).toolTip = "Into the folder the archive is in"
        add(menu, "Extract to…", #selector(takeOutTo))
        add(menu, "Copy", #selector(copyAction))
        menu.addItem(.separator())
        add(menu, "Get Info", #selector(getInfo))
        add(menu, "Copy Path", #selector(copyPath))
        return menu
    }

    @objc private func extractHere() { for p in paths { fm.ops.extract(p) } }
    @objc private func lookInside() { if let p = paths.first { fm.navigate(to: p) } }
    @objc private func takeOutHere() { fm.ops.takeOut(paths, into: fm.activeTab.diskFolder) }
    @objc private func takeOutTo() { let paths = paths; chooseFolder { [fm] in fm.ops.takeOut(paths, into: $0) } }
    @objc private func extractAllHere() { fm.extractAll(nil) }
    @objc private func extractAllTo() { if let archive = fm.activeTab.archive { chooseFolder { [fm] in fm.ops.extract(archive, into: $0) } } }

    private func chooseFolder(_ then: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: fm.activeTab.diskFolder)
        panel.prompt = "Extract"
        guard let window = fm.window else { return }
        panel.beginSheetModal(for: window) { if $0 == .OK, let url = panel.url { then(url.path) } }
    }

    // MARK: Background menu

    func backgroundMenu() -> NSMenu {
        paths = []
        let menu = NSMenu()
        menu.autoenablesItems = false
        let packed = fm.activeTab.archive != nil
        if packed {
            add(menu, "Extract All", #selector(extractAllHere))
            add(menu, "Extract All to…", #selector(extractAllTo))
            menu.addItem(.separator())
        } else if fm.activeTab.isTrash {
            add(menu, "Empty Trash…", #selector(emptyTrash))
            menu.addItem(.separator())
        } else {
            add(menu, "New Folder", #selector(newFolder))
            add(menu, "New File", #selector(newFile))
            menu.addItem(.separator())
        }
        if fm.ops.canPaste, !packed {
            add(menu, pasteTitle, #selector(paste))
            // A copied picture: the kind of file to make of it.
            if fm.ops.looseKind == .picture, !fm.activeTab.isVirtual {
                let pasteAs = NSMenuItem(title: "Paste Picture As", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for (title, format) in [("PNG", "png"), ("JPEG", "jpeg"), ("HEIC", "heic")] {
                    add(sub, title, #selector(pastePictureAs(_:))).representedObject = format
                }
                pasteAs.submenu = sub
                menu.addItem(pasteAs)
            }
            menu.addItem(.separator())
        }
        if !fm.activeTab.isVirtual { add(menu, "Copy Folder Path", #selector(copyFolderPath)) }
        add(menu, "Select All", #selector(selectAll))
        add(menu, "Invert Selection", #selector(invert))
        menu.addItem(.separator())

        let sort = NSMenu()
        for field in SortField.allCases {
            let i = add(sort, field.title, #selector(sortBy(_:)))
            i.representedObject = field.key
            i.state = fm.currentSort == field ? .on : .off
        }
        let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sortItem.submenu = sort
        menu.addItem(sortItem)

        let view = NSMenu()
        add(view, "Grid", #selector(asGrid)).state = fm.viewMode == .grid ? .on : .off
        add(view, "List", #selector(asList)).state = fm.viewMode == .list ? .on : .off
        add(view, "Columns", #selector(asColumns)).state = fm.viewMode == .columns ? .on : .off
        let viewItem = NSMenuItem(title: "View As", action: nil, keyEquivalent: "")
        viewItem.submenu = view
        menu.addItem(viewItem)
        add(menu, "Show Hidden Files", #selector(toggleHidden)).state = fm.showsHidden ? .on : .off
        menu.addItem(.separator())
        add(menu, "Refresh", #selector(refresh))
        if !packed { add(menu, "Open in Terminal", #selector(openTerminalHere)) }
        add(menu, "Show in Finder", #selector(showFolderInFinder))
        return menu
    }

    // MARK: Helpers

    /// "Paste Picture" when a copied picture would become a file here.
    private var pasteTitle: String {
        switch fm.ops.looseKind {
        case .picture: return "Paste Picture"
        case .link: return "Paste Link as File"
        case .text: return "Paste Text as File"
        case nil: return fm.ops.cutPaths.isEmpty ? "Paste Item" + (fm.ops.pendingCount == 1 ? "" : "s") : "Move Items Here"
        }
    }

    @objc private func transcribe() { if let path = paths.first { TranscriptWindowController.show(path: path, from: fm) } }
    @objc private func markUp() { if let path = paths.first { MarkupWindowController.show(path: path, from: fm) } }

    @objc private func pastePictureAs(_ sender: NSMenuItem) {
        if let format = sender.representedObject as? String { fm.ops.pasteLoose(into: fm.activeTab.path, format: format) }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func isDirectory(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    private var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }

    private func openWithMenu() -> NSMenu? {
        guard let first = urls.first, !isDirectory(first.path) || first.pathExtension == "app" else { return nil }
        let ws = NSWorkspace.shared
        let apps = ws.urlsForApplications(toOpen: first)
        guard !apps.isEmpty else { return nil }
        let menu = NSMenu()
        let preferred = ws.urlForApplication(toOpen: first)
        let ordered = (preferred.map { [$0] } ?? []) + apps.filter { $0 != preferred }
        for (i, app) in ordered.prefix(20).enumerated() {
            var title = FileManager.default.displayName(atPath: app.path)
            if i == 0, preferred != nil { title += " (default)" }
            let item = NSMenuItem(title: title, action: #selector(openWithApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            let icon = ws.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if i == 0, preferred != nil { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Other…", action: #selector(openWithOther), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
        return menu
    }

    // MARK: Actions

    @objc private func open() { fm.openPaths(paths) }
    @objc private func trash() { fm.ops.moveToTrash(paths) }
    @objc private func putBack() { fm.ops.putBack(paths) }
    @objc private func emptyTrash() { fm.ops.emptyTrash() }
    @objc private func deleteNow() { fm.ops.deletePermanently(paths) }
    @objc private func rename() { fm.renameItems(nil) }
    @objc private func duplicate() { fm.ops.duplicate(paths) }
    @objc private func quickLook() { fm.quickLook.toggle() }
    @objc private func openPreview() { if !fm.showPreview { fm.togglePreview(nil) } }
    @objc private func copyAction() { fm.copyItems(nil) }
    @objc private func cut() { fm.cutItems(nil) }
    @objc private func paste() { fm.pasteItems(nil) }
    @objc private func newFolder() { fm.newFolder(nil) }
    @objc private func newFile() { fm.newFile(nil) }
    @objc private func selectAll() { fm.selectAllItems(nil) }
    @objc private func invert() { fm.invertSelection(nil) }
    @objc private func asGrid() { fm.setGridView(nil) }
    @objc private func asList() { fm.setListView(nil) }
    @objc private func asColumns() { fm.setColumnView(nil) }
    @objc private func toggleHidden() { fm.toggleHidden(nil) }
    @objc private func refresh() { fm.refresh(nil) }

    @objc private func compress() { fm.createZip(nil) }

    @objc private func sortBy(_ sender: NSMenuItem) {
        guard let field = (sender.representedObject as? String).flatMap(SortField.init(key:)) else { return }
        fm.setSort(field, descending: field.startsDescending)
    }

    @objc private func copyFolderPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fm.activeTab.path, forType: .string)
        UI.hud("Folder path copied", in: fm.window)
    }

    @objc private func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        UI.hud(paths.count == 1 ? "Path copied" : "\(paths.count) paths copied", in: fm.window)
    }

    @objc private func showInFinder() {
        Finder.reveal(urls.map(\.path))
    }

    @objc private func showFolderInFinder() {
        Finder.reveal([fm.activeTab.archive ?? fm.activeTab.path])
    }

    @objc private func openTerminal() {
        if let p = paths.first { Self.terminal(at: p) }
    }

    @objc private func smartRename() { fm.smartRename(nil) }
    @objc private func getInfo() { InfoPanel.shared.show(paths, near: fm.window) }
    @objc private func copyText() { fm.copyText(from: paths) }
    @objc private func useAsBackdrop() {
        if let path = paths.first, Backdrop.shared.set(file: path) {
            UI.hud("Set as background. View › Background… to blur or soften it.", in: fm.window)
        }
    }
    @objc private func share() { fm.shareSelection(nil) }

    @objc private func cloudDownload() {
        for p in paths { try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: p)) }
        UI.hud("Downloading from \(paths.lazy.compactMap(CloudSync.place).first?.name ?? "the cloud")…", in: fm.window)
    }

    @objc private func cloudEvict() {
        let paths = paths, window = fm.window, place = paths.lazy.compactMap(CloudSync.place).first?.name ?? "the cloud"
        DispatchQueue.global(qos: .userInitiated).async {
            var unsent = 0, failed = 0
            for p in paths {
                // Never the only copy.
                if CloudSync.files(under: p).contains(where: { CloudSync.state($0)?.isUnsent != false }) { unsent += 1; continue }
                do { try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: p)) } catch { failed += 1 }
            }
            DispatchQueue.main.async {
                UI.hud(unsent > 0 ? "Not uploaded to \(place) yet, so the copy here stays" : failed > 0 ? "\(failed) could not be removed from this Mac"
                       : "Removed from this Mac. The file stays in \(place).", in: window)
                CloudBadge.recheck()
                self.fm.repaintFiles()
            }
        }
    }

    @objc private func uploadTo(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { fm.uploadToCloud(paths, account: id) }
    }

    @objc private func archiveTo(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let drive = DriveRegistry.shared.drive(id) else { return }
        let window = fm.window
        Archive.shared.archive(paths, to: drive, ops: fm.ops) { added in
            guard !added.isEmpty else { return }
            UI.hud("Archived to “\(drive.name)”. The originals are in the Trash: empty it to free the space.", in: window)
        }
    }

    @objc private func showSpace() {
        if let p = paths.first { fm.showSpace(folder: p) }
    }

    @objc private func openTerminalHere() {
        Self.terminal(at: fm.activeTab.path)
    }

    static func terminal(at path: String) {
        let ws = NSWorkspace.shared
        guard let terminal = ws.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        ws.open([URL(fileURLWithPath: path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func openWithOther() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        let targets = urls
        guard let window = fm.window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let app = panel.url else { return }
            NSWorkspace.shared.open(targets, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// Finder's row of colour tag dots. Click a dot to add that tag to every
/// selected item, or remove it if they all have it already.
final class TagStrip: NSView {
    static let tags: [(String, NSColor)] = [
        ("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow), ("Green", .systemGreen),
        ("Blue", .systemBlue), ("Purple", .systemPurple), ("Gray", .systemGray),
    ]
    private let paths: [String]

    init(paths: [String], lead: CGFloat = 20) {
        self.paths = paths
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 28))
        let current = Set(paths.flatMap(Self.tagNames(of:)))
        var x: CGFloat = lead
        for (name, color) in Self.tags {
            let dot = TagDot(name: name, color: color, on: current.contains(name)) { [weak self] in self?.toggle(name) }
            dot.frame = NSRect(x: x, y: 5, width: 18, height: 18)
            addSubview(dot)
            x += 26
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func tagNames(of path: String) -> [String] {
        ((try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames) ?? []
    }

    private func toggle(_ tag: String) {
        let allHave = paths.allSatisfy { Self.tagNames(of: $0).contains(tag) }
        for p in paths {
            var tags = Self.tagNames(of: p)
            if allHave { tags.removeAll { $0 == tag } } else if !tags.contains(tag) { tags.append(tag) }
            try? (URL(fileURLWithPath: p) as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
        NotificationCenter.default.post(name: Tags.changed, object: nil)
        enclosingMenuItem?.menu?.cancelTracking()
    }
}

private final class TagDot: NSView {
    private let color: NSColor
    private let on: Bool
    private let action: () -> Void
    private var hover = false

    init(name: String, color: NSColor, on: Bool, action: @escaping () -> Void) {
        self.color = color
        self.on = on
        self.action = action
        super.init(frame: .zero)
        toolTip = name
        setAccessibilityLabel("\(name) tag")
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func mouseUp(with event: NSEvent) { action() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: hover ? 0.5 : 2, dy: hover ? 0.5 : 2)
        color.setFill()
        NSBezierPath(ovalIn: r).fill()
        if on {
            NSColor.white.setStroke()
            let check = NSBezierPath()
            check.lineWidth = 1.8
            check.move(to: NSPoint(x: r.minX + r.width * 0.28, y: r.midY))
            check.line(to: NSPoint(x: r.minX + r.width * 0.45, y: r.minY + r.height * 0.3))
            check.line(to: NSPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.72))
            check.stroke()
        }
    }
}
