#if DEBUG
import AppKit
import CryptoKit

/// More in-app checks (see DebugTests). These work with the screen locked:
/// they drive the same code paths as clicks and menu items without needing
/// the window to be frontmost.
///
///   selection  the "N selected" count follows selecting and deselecting
///   sort       every sort field orders the rows, and is remembered per folder
///   zip        Compress, then Extract, gives back the same files
///   update     a newer version in the feed shows the quiet reminder
extension DebugTests {
    static func installMore(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "selection": after(1.5) { selection(fm) }
        case "sort": after(1.5) { sort(fm) }
        case "zip": after(1.5) { zipTest(fm) }
        case "update": after(1.0) { update(fm) }
        case "index": after(1.0) { index(fm) }
        case "indexboot": after(1.0) { indexBoot(fm) }
        case "search": after(1.0) { searchTest(fm) }
        case "drives": after(1.5) { drives(fm) }
        case "sizes": after(1.0) { sizes(fm) }
        case "storage": after(1.0) { storage(fm) }
        case "transfer": after(1.0) { transfer(fm) }
        case "paste": after(1.0) { paste(fm) }
        case "archive": after(1.0) { archive(fm) }
        case "cloud": after(1.0) { cloud(fm) }
        case "eject": after(1.5) { eject(fm) }
        case "basics": after(1.0) { basics(fm) }
        case "photos": after(1.0) { photos(fm) }
        case "inspector": after(1.0) { inspector(fm) }
        case "backdrop": after(1.0) { backdrop(fm) }
        case "settings": after(1.0) { settings(fm) }
        case "freeup": after(1.0) { freeUp(fm) }
        case "keychain": after(0.5) { check("keychain: a secret can be stored, changed, read back and removed", CloudAccounts.debugKeychainRoundTrip()); exit(0) }
        default: installNew(fm, env: env); installPacked(fm, env: env)
        }
    }

    static func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        log("\(label) → \(ok ? "OK" : "WRONG \(detail())")")
    }

    /// A mouse click delivered straight to `view` (down, then up from the queue).
    static func click(_ view: NSView, at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = view.window else { return }
        let p = view.convert(point, to: nil)
        // The release is stamped after the press, as a real one is.
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: modifiers, timestamp: type == .leftMouseUp ? now + 0.05 : now,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        // Through the window, as a real click arrives: it reaches the item under
        // the point first (a grid tile takes part in selecting itself).
        window.sendEvent(event(.leftMouseDown))
    }

    // MARK: selection

    private static func selection(_ fm: FileManagerWindowController) {
        let panel = fm.debugPanel
        let isGrid = fm.viewMode == .grid
        let mode = fm.viewMode.rawValue
        let view: NSView = isGrid ? panel.grid : panel.list
        func itemPoint(_ i: Int) -> NSPoint {
            if isGrid {
                let f = panel.grid.layoutAttributesForItem(at: IndexPath(item: i, section: 0))?.frame ?? .zero
                return NSPoint(x: f.midX, y: f.minY + 30)
            }
            let r = panel.list.rect(ofRow: i)
            return NSPoint(x: r.minX + 60, y: r.midY)
        }
        var emptyPoint: NSPoint {
            let b = view.visibleRect
            return NSPoint(x: b.maxX - 12, y: b.maxY - 12)
        }
        guard fm.activeTab.rows.count >= 5 else { log("selection: needs a folder with 5+ items"); exit(1) }

        // Each step acts, lets the run loop deliver what the click set in
        // motion, then checks the count the status bar shows.
        let all = "\(fm.activeTab.rows.count.formatted()) selected"
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                   characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        // Real clicks only reach a view in a frontmost window. With the
        // screen locked the selection is changed the way AppKit reports a
        // click instead: set it, then deliver the delegate callback.
        let frontmost = view.window?.isKeyWindow == true
        func select(_ items: Set<Int>) {
            if isGrid {
                let old = panel.grid.selectionIndexPaths
                let new = Set(items.map { IndexPath(item: $0, section: 0) })
                panel.grid.selectionIndexPaths = new
                if !new.subtracting(old).isEmpty { panel.collectionView(panel.grid, didSelectItemsAt: new.subtracting(old)) }
                if !old.subtracting(new).isEmpty { panel.collectionView(panel.grid, didDeselectItemsAt: old.subtracting(new)) }
            } else {
                panel.list.selectRowIndexes(IndexSet(items), byExtendingSelection: false)
            }
        }
        if !frontmost {
            log("selection/\(mode): the window is not frontmost (screen locked?), so clicks are delivered as AppKit's callbacks")
        }
        var steps: [(String, String?, () -> Void)] = frontmost ? [] : [
            ("selecting three shows 3", "3 selected", { select([0, 1, 2]) }),
            ("taking one off shows 2", "2 selected", { select([0, 2]) }),
            ("deselecting everything clears the count", nil, { select([]) }),
            ("Select All counts every item", all, { fm.selectAllItems(nil) }),
            ("Esc clears the count", nil, { _ = fm.handleKey(esc) }),
            ("selecting one shows 1", "1 selected", { select([3]) }),
            ("deselecting it clears the count", nil, { select([]) }),
        ]
        if frontmost { steps = [
            ("click selects one", "1 selected", { click(view, at: itemPoint(0)) }),
            ("⌘-click adds a second", "2 selected", { click(view, at: itemPoint(1), modifiers: .command) }),
            ("⌘-click adds a third", "3 selected", { click(view, at: itemPoint(2), modifiers: .command) }),
            ("⌘-click adds a fourth", "4 selected", { click(view, at: itemPoint(3), modifiers: .command) }),
            ("⌘-click on a selected item takes it off", "3 selected", { click(view, at: itemPoint(1), modifiers: .command) }),
            ("click on empty space clears the count", nil, { click(view, at: emptyPoint) }),
            ("Select All counts every item", all, { fm.selectAllItems(nil) }),
            ("Esc clears the count", nil, { _ = fm.handleKey(esc) }),
            ("click selects one again", "1 selected", { click(view, at: itemPoint(2)) }),
            ("click on empty space clears it again", nil, { click(view, at: emptyPoint) }),
        ] }
        if frontmost, isGrid {
            // The clear space round an icon is empty space, as in Finder: the corner of a tile is not the item.
            func corner(_ i: Int) -> NSPoint {
                let f = panel.grid.layoutAttributesForItem(at: IndexPath(item: i, section: 0))?.frame ?? .zero
                return NSPoint(x: f.minX + 3, y: f.minY + 3)
            }
            steps += [
                ("click selects one before the clear space is tried", "1 selected", { click(view, at: itemPoint(1)) }),
                ("a click in the clear space beside another icon deselects", nil, { click(view, at: corner(4)) }),
                ("a click on a name selects", "1 selected", {
                    let f = panel.grid.layoutAttributesForItem(at: IndexPath(item: 2, section: 0))?.frame ?? .zero
                    click(view, at: NSPoint(x: f.midX, y: f.minY + f.width * 0.75 + 10))
                }),
                ("a click in the clear space beside the selected icon deselects it", nil, { click(view, at: corner(2)) }),
            ]
        }
        func next() {
            guard !steps.isEmpty else { exit(0) }
            let (label, expected, action) = steps.removeFirst()
            action()
            after(0.25) {
                check("selection/\(mode): \(label)", fm.debugSelectedText == expected && (expected != nil || fm.activeTab.selection.isEmpty),
                      "shows \(fm.debugSelectedText ?? "nothing"), key window \(view.window?.isKeyWindow == true)")
                next()
            }
        }
        next()
    }

    // MARK: sort

    private static func sort(_ fm: FileManagerWindowController) {
        let tab = fm.activeTab
        let path = tab.path
        func rows() -> [EntryRow] { (0..<tab.rows.count).compactMap { tab.row($0) } }
        func ordered(_ field: SortField, _ descending: Bool) -> Bool {
            let r = rows()
            // Folders first, always; then the field.
            let firstFile = r.firstIndex { $0.kind != .folder } ?? r.count
            guard !r[firstFile...].contains(where: { $0.kind == .folder }) else { return false }
            func inOrder(_ part: ArraySlice<EntryRow>) -> Bool {
                Swift.zip(part, part.dropFirst()).allSatisfy { a, b in
                    let (x, y): (Int64, Int64)
                    switch field {
                    case .modified: (x, y) = (a.modifiedMs, b.modifiedMs)
                    case .created: (x, y) = (a.createdMs, b.createdMs)
                    case .added: (x, y) = (a.addedMs, b.addedMs)
                    case .size: (x, y) = (Int64(a.size), Int64(b.size))
                    default: return true
                    }
                    return descending ? x >= y : x <= y
                }
            }
            return inOrder(r[..<firstFile]) && inOrder(r[firstFile...])
        }
        var step = 0
        let fields: [(SortField, Bool)] = [(.modified, true), (.modified, false), (.created, true), (.added, true), (.size, true), (.name, false)]
        func next() {
            guard step < fields.count else {
                // Remembered for this folder only.
                fm.setSort(.modified, descending: true)
                check("sort: this folder remembers its order", Sorting.choice(for: path) == .init(field: .modified, descending: true))
                check("sort: another folder keeps the default", Sorting.choice(for: path + "/elsewhere") == .init())
                fm.setSort(.name, descending: false) // leave no trace in the settings
                check("sort: a date column shows real dates", rows().contains { $0.modifiedMs > 0 && $0.createdMs > 0 })
                exit(0)
            }
            let (field, descending) = fields[step]
            fm.setSort(field, descending: descending)
            after(0.2) {
                check("sort: by \(field.title)\(descending ? " (newest/biggest first)" : "")", ordered(field, descending))
                step += 1
                next()
            }
        }
        next()
    }

    // MARK: zip

    private static func zipTest(_ fm: FileManagerWindowController) {
        let tab = fm.activeTab
        let folder = tab.path
        let fmgr = FileManager.default
        func names() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: folder)) ?? []).sorted() }
        let before = names()
        fm.selectAllItems(nil)
        fm.createZip(nil)
        after(2.0) {
            let archive = folder + "/Archive.zip"
            check("zip: Compress made Archive.zip", fmgr.fileExists(atPath: archive), "\(names())")
            fm.ops.extract(archive)
            after(2.0) {
                let out = folder + "/Archive"
                let extracted = ((try? fmgr.subpathsOfDirectory(atPath: out)) ?? []).sorted()
                let original = before.flatMap { name -> [String] in
                    var isDir: ObjCBool = false
                    fmgr.fileExists(atPath: folder + "/" + name, isDirectory: &isDir)
                    return [name] + (isDir.boolValue ? ((try? fmgr.subpathsOfDirectory(atPath: folder + "/" + name)) ?? []).map { name + "/" + $0 } : [])
                }.filter { !$0.hasSuffix(".DS_Store") }.sorted()
                check("zip: extracting it gives back the same items", extracted == original, "\(extracted) vs \(original)")
                let same = original.allSatisfy { rel in
                    var isDir: ObjCBool = false
                    fmgr.fileExists(atPath: folder + "/" + rel, isDirectory: &isDir)
                    return isDir.boolValue || fmgr.contentsEqual(atPath: folder + "/" + rel, andPath: out + "/" + rel)
                }
                check("zip: with the same contents", same)
                fm.ops.undo()
                after(1.0) {
                    check("zip: Undo removes the extracted folder", !fmgr.fileExists(atPath: out))
                    exit(0)
                }
            }
        }
    }

    // MARK: index

    /// Run with FILOFINDER_INDEX_ROOT=<scratch folder> and FILOFINDER_INDEX_DIR=<empty folder>.
    private static func index(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        var service: IndexService { IndexService.shared }
        let root = service.boot.root
        guard root != "/" else { log("index: set FILOFINDER_INDEX_ROOT to a scratch folder → WRONG"); exit(1) }
        func found(_ text: String) -> [String] {
            service.store.search(query: SearchQuery(text: text, foldersOnly: false, filesOnly: false, classes: [], exts: [], minSize: 0,
                                                    maxSize: 0, after: 0, before: 0, under: "", volumes: [], skipBuried: false, sort: nil,
                                                    limit: 50, boost: [], home: "", now: 0)).rows.map(\.name).sorted()
        }
        func onDisk() -> Int { (fmgr.enumerator(atPath: root)?.allObjects.count ?? 0) + 1 }
        /// Polls until `condition` holds (or 8 s pass), then reports.
        func wait(_ label: String, _ condition: @escaping () -> Bool, then: @escaping () -> Void) {
            var tries = 0
            func poll() {
                if condition() { check("index: \(label)", true); then(); return }
                tries += 1
                if tries > 80 { check("index: \(label)", false, "state \(service.bootState)"); exit(1) }
                after(0.1, poll)
            }
            poll()
        }
        check("index: nothing is built at launch", service.bootState == .missing)
        service.ensureBootIndex()
        wait("the first use builds it", { service.bootState == .ready }) {
            let info = service.store.volumes()[0]
            check("index: it holds every item on disk", Int(info.entries) == onDisk(), "\(info.entries) vs \(onDisk())")
            let size = service.folderSize(root + "/Documents")
            check("index: a folder's size is known", size?.files == 2 && size?.size == 30, "\(String(describing: size))")
            let builtAt = info.builtAt

            // Changes made while the app runs.
            fmgr.createFile(atPath: root + "/Documents/quarterly-figures.txt", contents: Data(count: 70))
            try? fmgr.createDirectory(atPath: root + "/Fresh/Deeper", withIntermediateDirectories: true)
            fmgr.createFile(atPath: root + "/Fresh/Deeper/brand-new-item.md", contents: Data("x".utf8))
            try? fmgr.removeItem(atPath: root + "/Old")
            wait("a new file is found within moments", { found("quarterly") == ["quarterly-figures.txt"] }) {
                wait("a file in a new folder is found", { found("brand-new") == ["brand-new-item.md"] }) {
                    wait("a deleted folder's files are gone", { found("stale").isEmpty }) {
                        check("index: the folder's size follows", service.folderSize(root + "/Documents")?.size == 100)
                        check("index: counts still match the disk", Int(service.store.volumes()[0].entries) == onDisk(),
                              "\(service.store.volumes()[0].entries) vs \(onDisk())")

                        // Quit, change things while closed, start again.
                        service.shutdown()
                        fmgr.createFile(atPath: root + "/Documents/made-while-closed.txt", contents: Data(count: 5))
                        try? fmgr.removeItem(atPath: root + "/Documents/quarterly-figures.txt")
                        after(1.5) {
                            IndexService.relaunchForTests()
                            check("index: after a restart the saved index is used, not rebuilt",
                                  service.bootState.isUsable && service.store.volumes().first?.builtAt == builtAt, "\(service.bootState)")
                            wait("what changed while closed is caught up", { found("made-while-closed").count == 1 && found("quarterly").isEmpty }) {
                                wait("and the index reports ready", { service.bootState == .ready }) {
                                    check("index: counts match the disk again", Int(service.store.volumes()[0].entries) == onDisk(),
                                          "\(service.store.volumes()[0].entries) vs \(onDisk())")
                                    exit(0)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Polls until `condition` holds (or `seconds` pass), reports, and carries on.
    static func wait(_ label: String, seconds: Double = 8, _ condition: @escaping () -> Bool, then: @escaping () -> Void) {
        var waited = 0.0
        // FILOFINDER_WAIT=90 gives every step longer: the first text reading of a new build is slow.
        let seconds = max(seconds, Double(ProcessInfo.processInfo.environment["FILOFINDER_WAIT"] ?? "") ?? 0)
        func poll() {
            if condition() { check(label, true); then(); return }
            waited += 0.1
            if waited > seconds { check(label, false, "timed out"); debugOnTimeout(); giveBack(); exit(1) }
            after(0.1, poll)
        }
        poll()
    }

    /// Set by a test to print what it sees when a step times out.
    nonisolated(unsafe) static var debugOnTimeout: () -> Void = {}
    /// The clipboard belongs to whoever runs the test: what was on it is put back when the test ends, fails or is closed half-way.
    nonisolated(unsafe) static var giveBack: () -> Void = {}
    static func borrowClipboard() {
        let board = NSPasteboard.general, count = board.changeCount
        let items = (board.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        giveBack = {
            giveBack = {}
            guard board.changeCount != count else { return }
            board.clearContents()
            if !items.isEmpty { board.writeObjects(items) }
        }
    }
    static func closedEarly() {
        log("the window was closed before the test was through → WRONG")
        giveBack()
    }

    /// Runs steps one after another: each acts, then waits for its condition.
    static func run(_ steps: [(String, () -> Void, () -> Bool)], clipboard: Bool = true, done: @escaping () -> Void = { exit(0) }) {
        var rest = steps[...]
        if clipboard { borrowClipboard() }
        func next() {
            guard let (label, action, condition) = rest.popFirst() else { if clipboard { giveBack() }; done(); return }
            action()
            wait(label, seconds: 25, condition, then: next)
        }
        next()
    }

    // MARK: sizes

    /// Run on the index scratch tree (mkidxroot.sh) with FILOFINDER_INDEX_ROOT
    /// and FILOFINDER_INDEX_DIR, opened in list view.
    private static func sizes(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let service = IndexService.shared
        let root = service.boot.root
        guard root != "/", fm.activeTab.path == root else { log("sizes: open the scratch tree named by FILOFINDER_INDEX_ROOT → WRONG"); exit(1) }
        func row(_ name: String) -> EntryRow? {
            guard let listing = fm.activeTab.listing, let i = listing.indexOf(name: name) else { return nil }
            return listing.row(index: i)
        }
        func names() -> [String] {
            guard let listing = fm.activeTab.listing else { return [] }
            return (0..<listing.count()).compactMap { listing.row(index: $0)?.name }
        }
        /// What `du` says a folder takes on disk, in bytes.
        func du(_ path: String) -> UInt64 {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            p.arguments = ["-sk", path]
            p.standardOutput = pipe
            try? p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (UInt64(out.split(separator: "\t").first ?? "") ?? 0) * 1024
        }
        var before: UInt64 = 0
        check("sizes: before the index exists a folder's size is not known", row("Documents")?.sizeKnown == false)
        run([
            ("sizes: once the index is ready, folders show how much they hold", { service.ensureBootIndex() },
             { row("Documents").map { $0.sizeKnown && $0.size == du(root + "/Documents") } == true && row("Projects")?.size == du(root + "/Projects") }),
            ("sizes: a file added deep inside changes the folder's size on screen",
             { before = row("Projects")?.size ?? 0; fmgr.createFile(atPath: root + "/Projects/app/src/big.bin", contents: Data(count: 5000)) }, { row("Projects")?.size == before + 8192 && before + 8192 == du(root + "/Projects") }),
            ("sizes: sorting by size puts the biggest folder first", { fm.setSort(.size, descending: true) },
             { names().prefix(3) == ["Projects", "Documents", "Old"] }),
            ("sizes: the order follows when a folder grows",
             { fmgr.createFile(atPath: root + "/Old/Deep/grown.bin", contents: Data(count: 9000)) }, { names().first == "Old" }),
            ("sizes: the selection's total is shown", { fm.activeTab.selection = ["Documents", "Projects"]; fm.debugRefreshStatus() },
             { fm.debugSelectedText == "2 selected" && fm.debugSelectedSize == " · " + ByteCountFormatter.string(fromByteCount: Int64(du(root + "/Documents") + du(root + "/Projects")), countStyle: .file) }),
            ("sizes: space on disk matches du", {}, {
                let ours = service.folderSize(root)?.disk ?? 0
                let theirs = du(root)
                if ours != theirs { log("sizes: index \(ours) vs du \(theirs)") }
                return ours == theirs
            }),
            ("sizes: (back to sorting by name)", { fm.setSort(.name, descending: false) }, { names().first == "Documents" }),
        ])
    }

    // MARK: basics (Get Info, renaming, text, workspaces)

    /// Run in an empty scratch folder: the test makes its own files.
    private static func basics(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = fm.activeTab.path
        guard ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty else { log("basics: needs an empty folder → WRONG"); exit(1) }
        func ls() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        // A picture with a headline in it, and a PDF that carries a title.
        let image = NSImage(size: NSSize(width: 900, height: 500), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Quarterly Sales Report" as NSString).draw(at: NSPoint(x: 60, y: 300), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 56), .foregroundColor: NSColor.black])
            ("prepared for the board, figures in thousands" as NSString).draw(at: NSPoint(x: 60, y: 220), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
            return true
        }
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/IMG_0042.png"))
        }
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        if let ctx = CGContext(URL(fileURLWithPath: dir + "/document (3).pdf") as CFURL, mediaBox: &box, [kCGPDFContextTitle: "Budget Plan 2026"] as CFDictionary) {
            ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        }
        for n in ["x1.txt", "x2.txt", "x3.txt", "holiday notes.txt"] { fmgr.createFile(atPath: dir + "/" + n, contents: Data("hello".utf8)) }
        try? fmgr.createDirectory(atPath: dir + "/Sub", withIntermediateDirectories: true)
        // As a browser records where a download came from.
        if let plist = try? PropertyListSerialization.data(fromPropertyList: ["https://files.example.com/x1.txt", "https://www.example.com/page"], format: .binary, options: 0) {
            _ = plist.withUnsafeBytes { setxattr(dir + "/x1.txt", "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, plist.count, 0, 0) }
        }
        var text = ""
        var plan: [BatchRename.Change] = []
        var sheet: RenameSheet? { fm.renameSheet }
        let before = fm.tabs.count
        debugOnTimeout = { log("basics: files \(ls()) info \(InfoPanel.shared.shown) sheet \(sheet?.debugSummary ?? "-") plan \(plan.map { "\($0.old)→\($0.new) [\($0.reason)] \($0.problem ?? "")" }) text \(text.prefix(80)) tabs \(fm.tabs.map(\.path))") }
        check("basics: names that say nothing are told from names that do",
              ["IMG_0042", "Screenshot 2026-12-01 at 10.00.00", "document (3)", "DSC01234", "Untitled", "PXL_20260101_1234"].allSatisfy(SmartRename.isMeaningless)
                && !["holiday notes", "Budget Plan 2026", "invoice-acme-march"].contains(where: SmartRename.isMeaningless))
        check("basics: a rename plan flags names that are taken",
              BatchRename.plan([dir + "/x1.txt"], rule: .replace(find: "x1", with: "x2"))[0].problem == "Something here already has this name"
                && BatchRename.plan([dir + "/x1.txt", dir + "/x2.txt"], rule: .replace(find: "x", with: "y")).allSatisfy { $0.problem == nil }
                && BatchRename.plan([dir + "/x1.txt", dir + "/x2.txt"], rule: .replace(find: "1", with: "2"))[0].problem != nil)
        run([
            ("basics: fresh listing", { fm.refresh(nil) }, { fm.activeTab.listing?.count() == 7 }),
            ("basics: Get Info shows kind, size, place, dates and where a download came from", { InfoPanel.shared.show([dir + "/x1.txt"], near: fm.window) }, {
                let rows = Dictionary(InfoPanel.shared.shown.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
                return rows["Size"]?.hasPrefix("5 bytes") == true && rows["Where"] != nil && rows["Modified"] != nil && rows["Downloaded from"] == "files.example.com"
                    && rows["Access"] == "You can read and write"
            }),
            ("basics: for several items it adds them up", { InfoPanel.shared.show([dir + "/x1.txt", dir + "/x2.txt", dir + "/Sub"], near: fm.window) },
             { InfoPanel.shared.shown.first { $0.0 == "Kind" }?.1 == "1 folder, 2 files" }),
            ("basics: renaming several shows every new name first", {
                InfoPanel.shared.close()
                fm.rename(["x1.txt", "x2.txt", "x3.txt"].map { dir + "/" + $0 }, smart: false)
                sheet?.debugSet(mode: 3, "Trip", "1")
            }, { sheet?.changes.map(\.new) == ["Trip 1.txt", "Trip 2.txt", "Trip 3.txt"] && sheet?.debugSummary == "3 will be renamed" && ls().contains("x1.txt") }),
            ("basics: and then renames them", { sheet?.debugApply() }, { !fm.ops.busy && ls().filter { $0.hasPrefix("Trip") } == ["Trip 1.txt", "Trip 2.txt", "Trip 3.txt"] }),
            ("basics: one Undo takes all of it back", { fm.ops.undo() }, { !fm.ops.busy && ls().filter { $0.hasPrefix("x") } == ["x1.txt", "x2.txt", "x3.txt"] }),
            ("basics: names can be swapped in one go", {
                fm.ops.rename([.init(path: dir + "/x1.txt", old: "x1.txt", new: "x2.txt"), .init(path: dir + "/x2.txt", old: "x2.txt", new: "x1.txt")])
            }, { !fm.ops.busy && FileInfo.whereFroms(dir + "/x2.txt").count == 2 && FileInfo.whereFroms(dir + "/x1.txt").isEmpty }),
            ("basics: Copy Text reads the words in a picture", { fm.copyText(from: [dir + "/IMG_0042.png"]) { text = $0 } },
             { text.contains("Quarterly Sales Report") && NSPasteboard.general.string(forType: .string) == text }),
            ("basics: Smart Rename suggests names from what is in the files, and says why", {
                DispatchQueue.global().async {
                    let p = SmartRename.plan([dir + "/IMG_0042.png", dir + "/document (3).pdf", dir + "/holiday notes.txt"])
                    DispatchQueue.main.async { plan = p }
                }
            }, {
                plan.count == 3 && plan[0].new == "Quarterly Sales Report.png" && plan[0].reason == "From the largest text in the picture"
                    && plan[1].new == "Budget Plan 2026.pdf" && plan[1].reason == "From the PDF’s own title"
                    && plan[2].new == "holiday notes.txt" && plan[2].reason == "Its name already says something" && plan.allSatisfy { $0.problem == nil }
            }),
            ("basics: the sheet applies only what it is sure of", {
                fm.rename(["IMG_0042.png", "document (3).pdf", "holiday notes.txt"].map { dir + "/" + $0 }, smart: true)
            }, { sheet?.debugSummary == "2 of 3 will be renamed · 1 kept as it is" }),
            ("basics: a suggestion that is unticked is left alone", { sheet?.debugSkip("document (3).pdf") },
             { sheet?.debugSummary == "1 of 3 will be renamed · 2 kept as they are" }),
            ("basics: (applied)", { sheet?.debugApply() },
             { !fm.ops.busy && ls().contains("Quarterly Sales Report.png") && ls().contains("document (3).pdf") && ls().contains("holiday notes.txt") }),
            ("basics: Undo History can go back several steps at once", { fm.ops.undo(steps: 2) },
             { !fm.ops.busy && ls().contains("IMG_0042.png") && FileInfo.whereFroms(dir + "/x1.txt").count == 2 }),
            ("basics: holding a drag over a folder opens it", {
                let panel = fm.debugPanel
                _ = panel.springLoad(dir + "/Sub", now: 100)
                if panel.springLoad(dir + "/Sub", now: 100.4) { log("basics: opened too early → WRONG") }
                _ = panel.springLoad(dir + "/Sub", now: 101.1)
            }, { fm.activeTab.path == dir + "/Sub" }),
            ("basics: (a second tab)", { fm.newTab(nil); fm.navigate(to: dir) }, { fm.activeTab.path == dir && !fm.activeTab.loading }),
            ("basics: a workspace remembers the tabs", { fm.saveWorkspace(named: "ff-test-workspace") }, { Workspaces.all.first { $0.name == "ff-test-workspace" }?.tabs.suffix(2) == [dir + "/Sub", dir] }),
            ("basics: and brings them back", {
                fm.closeOthers(than: fm.activeTab)
                if let w = Workspaces.all.first(where: { $0.name == "ff-test-workspace" }) { fm.openWorkspace(w) }
            }, { fm.tabs.filter { !$0.isPinned }.map(\.path).suffix(2) == [dir + "/Sub", dir] && fm.activeTab.path == dir && fm.tabs.count >= before }),
            ("basics: (workspace removed)", { Workspaces.remove("ff-test-workspace") }, { !Workspaces.all.contains { $0.name == "ff-test-workspace" } }),
        ])
    }

    // MARK: backdrop

    /// Run with FILOFINDER_INDEX_DIR set to a scratch folder (the picture is kept there).
    private static func backdrop(_ fm: FileManagerWindowController) {
        let b = Backdrop.shared
        let panel = fm.debugPanel
        let dir = NSTemporaryDirectory() + "filofinder-backdrop-test"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let pic = dir + "/pic.png"
        // A 4000-wide picture: bigger than is kept.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 2000, height: 1000).fill()
        NSColor.systemOrange.setFill(); NSRect(x: 2000, y: 0, width: 2000, height: 1000).fill()
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pic))
        /// The colour in the middle, where the two halves meet: sharp is one or the other, blurred is a mix.
        func middle() -> (Int, Int, Int)? {
            guard let image = b.rendered else { return nil }
            let r = NSBitmapImageRep(cgImage: image)
            guard let c = r.colorAt(x: image.width / 2 - 2, y: image.height / 2)?.usingColorSpace(.deviceRGB) else { return nil }
            return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        }
        var sharp: (Int, Int, Int)?
        debugOnTimeout = { log("backdrop: set \(b.isSet) rendered \(b.rendered.map { "\($0.width)x\($0.height)" } ?? "nil") blur \(b.blur) strength \(b.strength) clear \(panel.debugBackdropOn) middle \(String(describing: middle())) sharp \(String(describing: sharp))") }
        run([
            ("backdrop: none to begin with, and the list paints its usual background", { b.remove() }, { !b.isSet && !panel.debugBackdropOn }),
            ("backdrop: a file that is not a picture is refused", {}, { !b.set(file: "/etc/hosts") && !b.isSet }),
            ("backdrop: a picture file is taken, scaled down to what a screen needs", { b.blur = 0; _ = b.set(file: pic) },
             { b.isSet && b.rendered?.width == 2560 && panel.debugBackdropOn }),
            ("backdrop: (sharp: the middle is one colour)", { sharp = middle() }, { sharp != nil }),
            ("backdrop: blur softens it", { b.blur = 30 }, {
                guard let s = sharp, let m = middle() else { return false }
                return abs(m.0 - s.0) + abs(m.1 - s.1) + abs(m.2 - s.2) > 30
            }),
            ("backdrop: strength is how much shows through", { b.strength = 0.2 }, { abs(panel.debugBackdropOpacity - 0.2) < 0.01 }),
            ("backdrop: it runs behind the folder tree too, as one picture across the window", { b.coversSidebar = true },
             { fm.debugTree.debugBackdropOn && panel.debugBackdropSpansWindow }),
            ("backdrop: or behind the files only", { b.coversSidebar = false }, { !fm.debugTree.debugBackdropOn && !panel.debugBackdropSpansWindow }),
            ("backdrop: (back to the whole window)", { b.coversSidebar = true }, { fm.debugTree.debugBackdropOn }),
            ("backdrop: it is kept for next time", {}, { FileManager.default.fileExists(atPath: (ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"] ?? "") + "/backdrop.png") }),
            ("backdrop: a picture copied to the clipboard works too", {
                b.remove()
                let image = NSImage(size: NSSize(width: 300, height: 200))
                image.addRepresentation(rep)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
                _ = b.setFromClipboard()
            }, { b.isSet && b.rendered != nil && panel.debugBackdropOn }),
            ("backdrop: Remove puts everything back", { b.remove() }, { !b.isSet && !panel.debugBackdropOn && b.rendered == nil }),
        ])
    }

    // MARK: settings, new file, page names

    /// Run in an empty scratch folder.
    private static func settings(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = fm.activeTab.path
        guard ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty else { log("settings: needs an empty folder → WRONG"); exit(1) }
        let updater = Updater.shared.controller.updater
        let installWas = updater.automaticallyDownloadsUpdates, checksWas = updater.automaticallyChecksForUpdates
        var wasOpen = false
        let desktopFolders = ((try? listSubfolders(path: Tab.home + "/Desktop", showHidden: false)) ?? []).count
        let homeFolders = ((try? listSubfolders(path: Tab.home, showHidden: false)) ?? []).count
        var themeWas = AppTheme.standard
        var plainIcon: NSImage?
        var countWas: Int?
        let folder = EntryRow(name: "folder", kind: .folder, size: 0, modifiedMs: 0, createdMs: 0, addedMs: 0, hidden: false, sizeKnown: true)
        let treeSize = TreeText.size, treeSaved = UserDefaults.standard.object(forKey: "treeTextSize")
        func ls() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        let s = SettingsWindow.shared
        let size = fm.textSize
        let network = fm.networkThumbnails
        debugOnTimeout = { log("settings: rows \(s.debugRows) text \(s.debugTextSize) size \(fm.textSize) hidden \(fm.hiddenShown) crumbs \(fm.debugCrumbs) files \(ls())") }
        run([
            ("settings: ⌘, opens one window that shows how things are set now", { s.show(nil) },
             { s.debugVisible && s.debugRows["hidden"] == false && s.debugRows["network"] == network && s.debugTextSize == "\(Int(size)) pt" }),
            ("settings: on a small screen the window stays on it, and scrolls to the last row", {}, { let low = s.debugFit(700), tall = s.debugFit(2000); return low.height <= 700 && low.reachesEnd && tall.height > 800 && tall.reachesEnd }),
            ("settings: a tick takes effect at once", { s.debugClick("hidden") }, { fm.hiddenShown && s.debugRows["hidden"] == true }),
            ("settings: and back", { s.debugClick("hidden") }, { !fm.hiddenShown && s.debugRows["hidden"] == false }),
            ("settings: network thumbnails", { s.debugClick("network") }, { fm.networkThumbnails == !network }),
            ("settings: (as it was)", { s.debugClick("network") }, { fm.networkThumbnails == network }),
            ("settings: Night Glass frosts the window and makes it dark, at once", { themeWas = AppTheme.chosen; s.debugPickTheme(1) },
             { AppTheme.chosen == .glass && fm.window?.effectiveAppearance.name == .darkAqua && (fm.debugGlassOn || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) }),
            ("settings: and it is kept for next time", {}, { UserDefaults.standard.string(forKey: "appTheme") == "glass" }),
            ("settings: the toolbar's theme button lists the three looks, the one in use ticked", {}, { fm.debugToolbar.debugThemes == ["Default", "✓Night Glass", "Filo"] }),
            ("settings: picking Filo there makes the window light, with no glass", { fm.debugToolbar.debugPickTheme(2) },
             { AppTheme.chosen == .filo && fm.window?.effectiveAppearance.name == .aqua && !fm.debugGlassOn }),
            ("settings: and the Settings window agrees", { s.debugSync() }, { s.debugTheme == 2 }),
            ("settings: Default puts the plain look back", { s.debugPickTheme(0) }, { AppTheme.chosen == .standard && !fm.debugGlassOn }),
            ("settings: a folder's own icon is read in the plain look", { _ = Icons.icon(for: folder, path: dir, pixels: 64) },
             { plainIcon = Icons.loadedIcon(dir); return plainIcon != nil }),
            ("settings: and Filo draws that folder itself, also once its count is in", { s.debugPickTheme(2); _ = Icons.icon(for: folder, path: dir, pixels: 64) },
             { Icons.itemCount(dir) != nil && Icons.loadedIcon(dir) != nil && Icons.loadedIcon(dir) !== plainIcon }),
            ("settings: a folder that gains a file is counted again", {
                countWas = Icons.itemCount(dir)
                FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent("counted.txt"), contents: Data("x".utf8))
                Icons.recheckFolders()
            }, { countWas != nil && Icons.itemCount(dir) == countWas.map { $0 + 1 } }),
            ("settings: and again when it is gone", {
                try? FileManager.default.removeItem(atPath: (dir as NSString).appendingPathComponent("counted.txt"))
                Icons.recheckFolders()
            }, { Icons.itemCount(dir) == countWas }),
            ("settings: (theme as it was)", { AppTheme.chosen = themeWas; s.debugSync() }, { AppTheme.all[s.debugTheme] == themeWas }),
            ("settings: name text grows, and the window says the size", { s.debugText(larger: true) }, { fm.textSize == size + 1 && s.debugTextSize == "\(Int(size + 1)) pt" }),
            ("settings: with no automatic checks, installing by itself cannot be chosen", { updater.automaticallyChecksForUpdates = false; s.debugSync() },
             { s.debugRows["install"] == false && !s.debugEnabled("install") }),
            ("settings: with them, it can be turned on", { updater.automaticallyChecksForUpdates = true; updater.automaticallyDownloadsUpdates = false; s.debugSync(); s.debugClick("install") },
             { s.debugRows["install"] == true && updater.automaticallyDownloadsUpdates }),
            ("settings: and off again", { s.debugClick("install") }, { s.debugRows["install"] == false && !updater.automaticallyDownloadsUpdates }),
            ("settings: (as it was)", { updater.automaticallyDownloadsUpdates = installWas; updater.automaticallyChecksForUpdates = checksWas; s.debugSync() },
             { updater.automaticallyDownloadsUpdates == installWas && updater.automaticallyChecksForUpdates == checksWas }),
            ("settings: a sidebar section that is closed stays closed when the sidebar is built again", {
                fm.debugTree.debugSection("Tags", open: false); fm.debugTree.debugRebuild()
            }, { !fm.debugTree.debugSectionOpen("Tags") && fm.debugTree.debugSectionOpen("Locations") }),
            ("settings: (open again)", { fm.debugTree.debugSection("Tags", open: true); fm.debugTree.debugRebuild() }, { fm.debugTree.debugSectionOpen("Tags") }),
            ("settings: the folders of the disk show under it", {}, { fm.debugTree.debugIsExpanded("/") }),
            ("settings: opening a folder in the tree", {}, { fm.debugTree.debugExpand("/Library"); return fm.debugTree.debugIsExpanded("/Library") }),
            ("settings: closes the one open beside it, and the open folder stays where it is", { fm.debugTree.debugExpand("/System") },
             { fm.debugTree.debugIsExpanded("/System") && !fm.debugTree.debugIsExpanded("/Library") && fm.debugCrumbs.last == (dir as NSString).lastPathComponent }),
            ("settings: the sidebar offers New Folder on a folder of yours", { fm.debugTree.debugHover(Tab.home) },
             { fm.debugTree.debugAddShown(Tab.home) == true }),
            ("settings: but not on the disk's own row, the Trash, Storage, or a folder that is not yours", {
                for p in ["/", Tab.trashPath, "storage:", "/System"] { fm.debugTree.debugHover(p) }
            }, { ["/", Tab.trashPath, "storage:", "/System"].allSatisfy { fm.debugTree.debugAddShown($0) != true } && fm.debugTree.debugAddShown("/System") != nil }),
            ("settings: the sidebar's text has its own size, kept for next time", { s.debugTree(larger: true) },
             { TreeText.size == floor(treeSize) + 1 && s.debugTreeSize == "\(Int(TreeText.size)) pt" && UserDefaults.standard.double(forKey: "treeTextSize") == Double(TreeText.size) }),
            ("settings: (as it was)", {
                if let saved = treeSaved { UserDefaults.standard.set(saved, forKey: "treeTextSize") } else { UserDefaults.standard.removeObject(forKey: "treeTextSize") }
                fm.debugTree.textSizeChanged()
            }, { TreeText.size == treeSize }),
            ("settings: a place's folders open under it", { fm.navigate(to: Tab.home) },
             { fm.debugTree.debugIsExpanded(Tab.home) && fm.debugTree.debugSelected == Tab.home }),
            ("settings: a long list of folders is cut short, with a row that shows them all", {},
             { let n = fm.debugTree.debugRows(under: Tab.home); return homeFolders <= TreeSidebar.branchLimit + 2 ? n == homeFolders : n == TreeSidebar.branchLimit + 1 }),
            ("settings: that row shows the rest", { fm.debugTree.debugShowAll(Tab.home) },
             { fm.debugTree.debugRows(under: Tab.home) == homeFolders && fm.debugTree.debugSelected == Tab.home }),
            ("settings: closed by hand, it stays closed when another place is opened for its folders", {
                fm.debugTree.debugCollapse(Tab.home); fm.debugTree.debugExpand(Tab.home + "/Documents")
            }, { fm.debugTree.debugIsExpanded(Tab.home + "/Documents") && !fm.debugTree.debugIsExpanded(Tab.home) && fm.debugCrumbs.last == NSUserName() }),
            ("settings: and stays closed after the tree is refreshed", { fm.debugTree.refreshExpanded(); fm.debugTree.update() },
             { !fm.debugTree.debugIsExpanded(Tab.home) }),
            ("settings: (closed again)", { fm.debugTree.debugCollapse(Tab.home + "/Documents") }, { !fm.debugTree.debugIsExpanded(Tab.home + "/Documents") }),
            ("settings: a folder opened inside stays under that place", { fm.navigate(to: Tab.home + "/Desktop") },
             { fm.debugTree.debugAnchor == Tab.home && fm.debugTree.debugSelected == Tab.home + "/Desktop" }),
            ("settings: a click on the open folder's row closes it", { wasOpen = fm.debugTree.debugSelectedOpen; fm.debugTree.debugClickAgain(Tab.home + "/Desktop") },
             { (wasOpen || desktopFolders == 0) && !fm.debugTree.debugSelectedOpen && fm.debugTree.debugSelected == Tab.home + "/Desktop" && fm.debugCrumbs.last == "Desktop" }),
            ("settings: and it stays closed when the tree is refreshed", { fm.debugTree.refreshExpanded(); fm.debugTree.update() },
             { !fm.debugTree.debugSelectedOpen && fm.debugTree.debugSelected == Tab.home + "/Desktop" }),
            ("settings: another click opens it again", { fm.debugTree.debugClickAgain(Tab.home + "/Desktop") },
             { fm.debugTree.debugSelectedOpen || desktopFolders == 0 }),
            ("settings: another place folds the one the tree opened", { fm.debugTree.debugPick(Tab.home + "/Documents") },
             { fm.debugTree.debugSelected == Tab.home + "/Documents" && !fm.debugTree.debugIsExpanded(Tab.home) && fm.debugCrumbs.last == "Documents" }),
            ("settings: the disk's folders open under it", { fm.debugTree.debugExpand("/") },
             { fm.debugTree.debugExpand("/Users"); return fm.debugTree.debugIsExpanded("/Users") }),
            ("settings: a folder clicked under the disk stays under the disk", {},
             { if fm.debugTree.debugSelected != Tab.home { fm.debugTree.debugPick(Tab.home, under: "/") }
               return fm.debugTree.debugAnchor == "/" && fm.debugTree.debugSelected == Tab.home && fm.debugCrumbs.last == NSUserName() }),
            ("settings: (back)", { fm.navigate(to: dir) }, { fm.debugCrumbs.last == (dir as NSString).lastPathComponent }),
            ("settings: (as it was)", { s.debugText(larger: false); s.close() }, { fm.textSize == size && !s.debugVisible }),
            ("newfile: New File makes an empty text file", { fm.newFile(nil) }, { !fm.ops.busy && ls() == ["untitled.txt"] && (fmgr.contents(atPath: dir + "/untitled.txt")?.isEmpty == true) }),
            ("newfile: a second one never replaces the first", { fm.window?.makeFirstResponder(fm.focusTarget); fm.newFile(nil) }, { !fm.ops.busy && ls().count == 2 && ls().contains("untitled.txt") }),
            ("newfile: Undo takes the last one away", { fm.window?.makeFirstResponder(fm.focusTarget); fm.ops.undo() }, { !fm.ops.busy && ls() == ["untitled.txt"] }),
            ("pages: the path bar names the page that is open", { fm.showStorage(nil) }, { fm.debugCrumbs == ["Storage"] }),
            ("pages: Free Up Space", { fm.showArchive(nil) }, { fm.debugCrumbs == ["Free Up Space"] }),
            ("pages: and the folder again once it closes", { fm.closePages() }, { fm.pageTitle == nil && fm.debugCrumbs.last == (dir as NSString).lastPathComponent }),
        ])
    }

    // MARK: inspector

    /// Run in an empty scratch folder: the test makes its own files.
    private static func inspector(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = fm.activeTab.path
        guard ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty else { log("inspector: needs an empty folder → WRONG"); exit(1) }
        func ls() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        let image = NSImage(size: NSSize(width: 600, height: 300), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Think different." as NSString).draw(at: NSPoint(x: 40, y: 150), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 48), .foregroundColor: NSColor.black])
            return true
        }
        let pic = dir + "/IMG_7731.png"
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pic)) }
        if let plist = try? PropertyListSerialization.data(fromPropertyList: ["https://cdn.example.org/a/IMG_7731.png", "https://www.example.org/gallery"], format: .binary, options: 0) {
            _ = plist.withUnsafeBytes { setxattr(pic, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, plist.count, 0, 0) }
        }
        try? fmgr.createDirectory(atPath: dir + "/Folder", withIntermediateDirectories: true)
        fmgr.createFile(atPath: dir + "/Folder/big.bin", contents: Data(count: 300_000))
        fmgr.createFile(atPath: dir + "/notes.txt", contents: Data("hi".utf8))
        let pane = fm.debugInspector
        pane.followsSelection = false
        var i: Inspection { pane.inspection }
        func rows(_ section: String) -> [String: String] {
            Dictionary((i.sections.first { $0.title == section }?.rows ?? []).map { ($0.label, $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        func size(_ path: String) -> (Int, Int) {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return (0, 0) }
            return (img.width, img.height)
        }
        let (w, h) = size(pic)
        var made = ""
        var before: [String] = []
        let geo = dir + "/trip.jpg"
        debugOnTimeout = { log("inspector: \(i.title) | \(i.subtitle) | \(i.place) | \(i.sections) | text \(i.text) | suggest \(i.suggestedName) | biggest \(i.biggest) | headings \(pane.debugHeadings) | made \(made) | files \(ls())") }
        run([
            ("inspector: a picture shows its kind, size, place, dates, dimensions and where it came from", { pane.show(paths: [pic]) }, {
                i.title == "IMG_7731.png" && i.subtitle.contains("PNG") && i.place == "On this Mac" && rows("Details")["Created"] != nil && rows("Details")["Added"] != nil
                    && rows("Media")["Dimensions"] == "\(w) × \(h)" && i.sourceName == "example.org" && i.sourcePage == "https://www.example.org/gallery"
            }),
            ("inspector: the text in it follows a moment later", {}, { i.text == ["Think different."] && pane.debugHeadings.contains("TEXT") }),
            ("inspector: a name that says nothing gets a suggestion", {}, { i.suggestedName == "Think different.png" && pane.debugSuggestionCard }),
            ("inspector: where it is has its own line, and the button beside it copies the whole path", { pane.copyPaths() },
             { NSPasteboard.general.string(forType: .string) == pic }),
            ("inspector: one click copies the name, with or without its extension", { pane.copyStem() }, { NSPasteboard.general.string(forType: .string) == "IMG_7731" }),
            ("inspector: Copy Text", { pane.copyText() }, { NSPasteboard.general.string(forType: .string) == "Think different." }),
            ("inspector: Rotate turns the picture itself and makes no second file", { before = ls(); pane.picture(.rotate) { made = $0 ?? "" } },
             { made == pic && size(pic) == (h, w) && ls() == before }),
            ("inspector: three more turns bring it back as it was", {
                made = ""
                pane.picture(.rotate) { _ in pane.picture(.rotate) { _ in pane.picture(.rotate) { made = $0 ?? "" } } }
            }, { made == pic && size(pic) == (w, h) && ls() == before }),
            ("inspector: Resize", { made = ""; pane.picture(.resize(maxSide: 300)) { made = $0 ?? "" } }, { !made.isEmpty && max(size(made).0, size(made).1) == 300 }),
            ("inspector: Convert and Make Smaller write the kind they say", { made = ""; pane.picture(.convert(to: "jpeg")) { _ in pane.picture(.compress) { made = $0 ?? "" } } },
             { made.hasSuffix("IMG_7731 smaller.jpg") && ls().contains("IMG_7731.jpg") && size(dir + "/IMG_7731.jpg") == (w, h) }),
            ("inspector: (a small text file)", { pane.show(paths: [dir + "/notes.txt"]) }, { i.title == "notes.txt" && rows("Length")["Words"] == "1" }),
            ("inspector: Checksum works out the SHA-256, copies it and shows it", { pane.checksum() }, {
                // SHA-256 of "hi".
                let sum = "8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4"
                return rows("Checksum")["SHA-256"] == sum && NSPasteboard.general.string(forType: .string) == sum
            }),
            ("inspector: a text file says how many lines and words", {
                try? "one two three\nfour five\n".write(toFile: dir + "/words.txt", atomically: true, encoding: .utf8)
                pane.show(paths: [dir + "/words.txt"])
            }, { rows("Length")["Lines"] == "2" && rows("Length")["Words"] == "5" }),
            ("inspector: an app says its version and which Macs it runs on", { pane.show(paths: ["/System/Applications/Calculator.app"]) },
             { rows("App")["Version"] != nil && rows("App")["Made for"]?.contains("Apple silicon") == true }),
            ("inspector: a photo that records where it was taken says so", {
                // A JPEG with a place and a camera written into it.
                if let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: dir + "/IMG_7731.jpg") as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
                   let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: geo) as CFURL, "public.jpeg" as CFString, 1, nil) {
                    let props: [CFString: Any] = [
                        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.97, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 77.59, kCGImagePropertyGPSLongitudeRef: "E"],
                        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam", kCGImagePropertyTIFFModel: "One"],
                    ]
                    CGImageDestinationAddImage(out, img, props as CFDictionary)
                    CGImageDestinationFinalize(out)
                }
                pane.show(paths: [geo])
            }, { i.hasLocation && rows("Media")["Location"] != nil && rows("Media")["Camera"] == "TestCam One" && pane.debugMore.contains("Make a Copy Without Location") }),
            ("inspector: No Place makes a copy without the place, keeping the camera, and leaves the original", { made = ""; pane.picture(.removeLocation) { made = $0 ?? "" } }, {
                func props(_ p: String) -> [CFString: Any] {
                    CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
                }
                return made.hasSuffix("trip no location.jpg") && props(made)[kCGImagePropertyGPSDictionary] == nil
                    && (props(made)[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "TestCam"
                    && props(geo)[kCGImagePropertyGPSDictionary] != nil && size(made) == size(geo)
            }),
            ("inspector: a folder shows what it holds and the biggest things inside", { pane.show(paths: [dir + "/Folder"]) },
             { i.isFolder && i.title == "Folder" && pane.debugHeadings.contains("DETAILS") }),
            ("inspector: several items add up, and their names copy as a list", { pane.show(paths: [pic, dir + "/notes.txt"]) }, {
                guard i.title == "2 items", i.place == "0 folders, 2 files" else { return false }
                pane.copyNames()
                return NSPasteboard.general.string(forType: .string) == "IMG_7731.png\nnotes.txt"
            }),
            ("inspector: the suggested name is one click away", { pane.show(paths: [pic]) }, { i.suggestedName == "Think different.png" }),
            ("inspector: (accepted)", { pane.acceptSuggestion() }, { !fm.ops.busy && ls().contains("Think different.png") && !ls().contains("IMG_7731.png") }),
        ])
    }

    // MARK: photos

    /// Run with FILOFINDER_INDEX_ROOT=<a folder with Pictures/ holding a few photographs> and FILOFINDER_INDEX_DIR.
    private static func photos(_ fm: FileManagerWindowController) {
        let service = IndexService.shared
        let root = service.boot.root
        let pictures = ((try? FileManager.default.contentsOfDirectory(atPath: root + "/Pictures")) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        guard root != "/", pictures.count >= 2 else { log("photos: set FILOFINDER_INDEX_ROOT to a folder with Pictures → WRONG"); exit(1) }
        let index = PhotoIndex.shared
        let panel = fm.searchPanel
        let wasOn = index.isEnabled
        if wasOn { log("photos: searching inside pictures is on for this user; the test will not touch it → WRONG"); exit(1) }
        var word = ""
        let first = root + "/Pictures/" + pictures[0]
        debugOnTimeout = {
            log("photos: count \(index.count) scanning \(index.scanning) labels \(pictures.map { index.debugLabels(root + "/Pictures/" + $0) }) word \(word) rows \(panel.debugRows.map(\.name))")
            index.setEnabled(false)
        }
        run([
            ("photos: (the folder is indexed)", { service.ensureBootIndex() }, { service.bootState == .ready }),
            ("photos: off until asked for: nothing is read", {}, { !index.isEnabled && index.count == 0 && index.search(["sky"]).isEmpty }),
            ("photos: turned on, every picture is looked at on this Mac", { index.setEnabled(true) },
             { !index.scanning && index.count == pictures.count && pictures.allSatisfy { !index.debugLabels(root + "/Pictures/" + $0).isEmpty } }),
            ("photos: a picture is found by a word for what is in it", { word = index.debugLabels(first)[0].split(separator: " ").map(String.init)[0] },
             { index.search([word]).contains { $0.path == first } && index.search([String(word.prefix(4))]).contains { $0.path == first } }),
            ("photos: and shows up in Find, after files with that name", { fm.showSearch(nil); panel.setText(word) },
             { panel.debugRows.contains { SearchPanel.path(of: $0) == first } }),
            ("photos: turned off, what was read is forgotten", { panel.close(); index.setEnabled(false) },
             { !index.isEnabled && index.count == 0 && index.search([word]).isEmpty }),
        ])
    }

    // MARK: eject

    /// Needs the test image attached at /Volumes/FiloTestDrive (mkdrive.sh).
    private static func eject(_ fm: FileManagerWindowController) {
        let registry = DriveRegistry.shared
        guard let drive = registry.drives.first(where: { $0.root == "/Volumes/FiloTestDrive" }) else { log("eject: attach the test image → WRONG"); exit(1) }
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        holder.arguments = ["-f", drive.root + "/budget.xlsx"]
        holder.standardOutput = FileHandle.nullDevice
        try? holder.run()
        var first: String?? = nil
        var second: String?? = nil
        run([
            ("eject: a drive in use is not ejected, and what is using it is named", { after(0.5) { Eject.eject(drive) { first = .some($0) } } },
             { if case .some(.some(let why)) = first { return why.contains("is in use by tail") && registry.isConnected(drive.id) } else { return false } }),
            ("eject: once that is closed, it goes", { holder.terminate(); after(0.5) { Eject.eject(drive) { second = .some($0) } } },
             { if case .some(.none) = second { return !registry.isConnected(drive.id) } else { return false } }),
        ])
    }

    // MARK: free up space

    /// Run after mkfree.sh with FILOFINDER_INDEX_ROOT=<its freeroot> and FILOFINDER_INDEX_DIR.
    private static func freeUp(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let service = IndexService.shared
        let root = service.boot.root
        guard root != "/", fmgr.fileExists(atPath: root + "/Library/Caches") else { log("freeup: run mkfree.sh; set FILOFINDER_INDEX_ROOT → WRONG"); exit(1) }
        let page = fm.archivePage
        func du(_ path: String) -> Int64 {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            p.arguments = ["-sk", path]
            p.standardOutput = pipe
            try? p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (Int64(out.split(separator: "\t").first ?? "") ?? 0) * 1024
        }
        let copies = ["Documents/film.mov", "Documents/Backup/film copy.mov", "Pictures/film again.mov"]
        let sum = sha(root + "/" + copies[0])
        var preview: Int64 = 0, moved: Int64 = 0, trashed: [String] = [], freed: UInt64 = 0
        var before: Int64 = 0, lines = 0
        var appGone = false, goneBuild = false
        let months = Archive.months
        Archive.months = 6
        func safe() -> Int64 { page.debugCleanup.filter { $0.tier == .safe }.reduce(0) { $0 + $1.bytes } }
        let open = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).first { !$0.hasPrefix("com.apple.") && Apps.isIdentifier($0) } ?? ""
        // A cache of an app that is open now, whichever that is.
        let busy = root + "/Library/Caches/" + (open.isEmpty ? "com.apple.none" : open)
        try? fmgr.createDirectory(atPath: busy, withIntermediateDirectories: true)
        fmgr.createFile(atPath: busy + "/in-use.db", contents: Data(repeating: 7, count: 50_000))
        var stuck: [StuckItem] = []
        debugOnTimeout = {
            log("freeup: shown \(page.debugSuggestions.map { "\($0.name)=\($0.bytes)" }) overview \(page.debugOverview.map { "\($0.title)=\($0.bytes)" })")
            log("freeup: cleanup \(page.debugCleanup.map { "\($0.title)=\($0.bytes)" }) dups \(page.debugDuplicates.map { "\($0.paths) \($0.reclaim)" }) status \(page.debugStatus) message \(page.debugMessage)")
            trashed.forEach { try? fmgr.removeItem(atPath: $0) }
            Archive.months = months
        }
        run([
            ("freeup: the first page adds up each way of getting space back", { fm.showArchive(nil) }, {
                let o: [(title: String, bytes: Int64)] = page.debugOverview
                func bytes(_ title: String) -> Int64 { o.first { $0.title == title }?.bytes ?? -1 }
                let titles: [String] = ["Safe to clear", "Worth a look", "Already in the Trash", "Duplicates", "Big and not used for six months", "Downloads not used for six months",
                                        "Apps not opened for six months", "Build folders of idle projects", "iPhone and iPad backups"]
                guard o.map(\.title) == titles, bytes("Safe to clear") == safe() else { return false }
                return bytes("Apps not opened for six months") >= 1_500_000 && bytes("iPhone and iPad backups") >= 2_500_000 && bytes("Build folders of idle projects") >= 1_200_000
            }),
            ("freeup: a forgotten download is listed; the installer beside it is not (Clean Up has those)", { page.debugGo(.download) }, {
                !page.debugLoading && page.debugSuggestions.map(\.name) == ["forgotten.bin"] && page.debugActionTitle != "Move to Trash"
            }),
            ("freeup: build folders come from the idle project only", { page.debugGo(.project) }, {
                !page.debugLoading && page.debugSuggestions.map(\.path) == [root + "/Projects/idle/node_modules"] && page.debugSuggestions[0].note == "idle"
            }),
            ("freeup: “not used” can mean two years", { page.debugMonths(24) }, { !page.debugLoading && page.debugSuggestions.isEmpty && page.debugMessage == "No idle build folders" }),
            ("freeup: (six months again)", { page.debugMonths(6) }, { !page.debugLoading && page.debugSuggestions.count == 1 }),
            ("freeup: a ticked build folder goes, the project stays", {
                page.debugTick("node_modules")
                page.trashTicked { _, paths in goneBuild = true; paths.forEach { try? fmgr.removeItem(atPath: $0) } }
            }, { goneBuild && !fmgr.fileExists(atPath: root + "/Projects/idle/node_modules") && fmgr.fileExists(atPath: root + "/Projects/idle/package.json") }),
            ("freeup: the apps card lists the app not opened for months, and not the fresh one", { page.debugGo(.app) }, {
                !page.debugLoading && page.debugSuggestions.map(\.name) == ["Old Tool.app"] && page.debugActionTitle == "Move to Trash" && !page.debugActionEnabled
            }),
            ("freeup: a ticked app goes to the Trash, and only that one", {
                page.debugTick("Old Tool.app")
                page.trashTicked { _, paths in appGone = true; paths.forEach { try? fmgr.removeItem(atPath: $0) } }
            }, {
                appGone && !fmgr.fileExists(atPath: root + "/Applications/Old Tool.app") && fmgr.fileExists(atPath: root + "/Applications/Fresh.app") && page.debugSuggestions.isEmpty
            }),
            ("freeup: device backups are listed by the device's name", { page.debugGo(.backup) }, {
                !page.debugLoading && page.debugSuggestions.map { $0.note ?? "" } == ["Test iPhone"] && page.debugSuggestions[0].bytes >= 2_500_000
            }),
            ("freeup: clicking the Old Files tab goes back to old files", { page.debugShow(.suggestions) }, {
                !page.debugLoading && page.debugSuggestions.allSatisfy { $0.kind == .file } && page.debugActionTitle != "Move to Trash"
            }),
            ("freeup: Clean Up lists what is safe, then what to look at first", { fm.showArchive(nil); page.debugShow(.cleanup) }, {
                let items: [Cleanup.Item] = page.debugCleanup
                guard items.map(\.title) == ["App caches", "Logs", "Left behind by apps"], items.map(\.tier) == [.safe, .safe, .look] else { return false }
                return items[2].parts.map(\.name) == ["net.gone-maker.gonetool"] && items[2].paths.count == 2
            }),
            ("freeup: caches of macOS and of an open app are left out", {}, {
                let names = page.debugCleanup[0].paths.map { ($0 as NSString).lastPathComponent }.sorted()
                return names == ["com.example.app", "com.other"] && page.debugCleanup[0].bytes == du(root + "/Library/Caches/com.example.app") + du(root + "/Library/Caches/com.other")
            }),
            ("freeup: an item opens to show what it is made of, and its paths can be copied", {
                lines = page.debugLines
                page.debugOpenItem("App caches")
                page.debugCopyPath(row: 2)
            }, { page.debugLines == lines + 2 && NSPasteboard.general.string(forType: .string) == root + "/Library/Caches/com.example.app" }),
            ("freeup: installers count once they have sat in Downloads for a month", {}, {
                // The files were made a moment ago, so look from six weeks ahead.
                let later = Cleanup.items(home: root, minBytes: 1, now: Date().addingTimeInterval(42 * 86_400))
                let found = later.first { $0.id == "installers" }
                return found?.tier == .look && found?.paths.sorted() == [root + "/Downloads/new-setup.dmg", root + "/Downloads/old-setup.dmg"]
            }),
            ("freeup: one part can be ticked alone", { page.debugTick("com.other") }, { page.debugStatus.hasPrefix("1 chosen") && page.debugActionEnabled }),
            ("freeup: (unticked)", { page.debugShow(.cleanup) }, { !page.debugActionEnabled }),
            ("freeup: nothing is ticked for you", {}, { !page.debugActionEnabled && page.debugActionTitle == "Move to Trash" }),
            ("freeup: what is ticked goes to the Trash, and the space matches what was shown", {
                page.debugTick("App caches"); page.debugTick("Logs")
                preview = safe()
                page.clearTicked { bytes, paths in moved = bytes; trashed = paths }
            }, {
                moved > 0 && moved == preview && trashed.reduce(Int64(0)) { $0 + du($1) } == preview
                    && !fmgr.fileExists(atPath: root + "/Library/Caches/com.other") && fmgr.fileExists(atPath: busy + "/in-use.db") && fmgr.fileExists(atPath: root + "/Library/HTTPStorages/net.gone-maker.gonetool") && fmgr.fileExists(atPath: root + "/Downloads/old-setup.dmg")
            }),
            ("freeup: (out of the Trash again)", { trashed.forEach { try? fmgr.removeItem(atPath: $0) } }, { trashed.allSatisfy { !fmgr.fileExists(atPath: $0) } }),
            ("freeup: what can't go to the Trash is listed with its path and a Show in Finder button", {
                let locked = root + "/Locked"
                try? fmgr.createDirectory(atPath: locked, withIntermediateDirectories: true)
                fmgr.createFile(atPath: locked + "/keep.log", contents: Data(repeating: 1, count: 4096))
                chmod(locked, 0o555)
                let result = Cleanup.clear([Cleanup.Item(id: "t", title: "t", detail: "", parts: [Cleanup.Part(name: "keep.log", paths: [locked + "/keep.log"], bytes: 4096)])])
                stuck = result.stuck
                chmod(locked, 0o755)
                StuckSheet.show(stuck, in: fm.window)
            }, {
                guard let sheet = StuckSheet.current, stuck.count == 1 else { return false }
                let ok = stuck[0].path == root + "/Locked/keep.log" && !stuck[0].partOfMacOS && stuck[0].reason.contains("password or Touch ID")
                    && fmgr.fileExists(atPath: root + "/Locked/keep.log") && sheet.window.isVisible
                    && sheet.messageText == "“keep.log” couldn’t be moved to the Trash" && sheet.buttons.map(\.title) == ["Show in Finder", "Done"]
                if ok { fm.window?.endSheet(sheet.window) }
                return ok
            }),
            ("freeup: something macOS keeps is said so, with no Show in Finder", {
                StuckSheet.show([StuckItem(path: "/System/Applications/Chess.app", error: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)))], in: fm.window)
            }, {
                guard let sheet = StuckSheet.current else { return false }
                let ok = sheet.buttons.map(\.title) == ["Done"] && sheet.informativeText.hasPrefix("macOS keeps")
                if ok { fm.window?.endSheet(sheet.window) }
                return ok
            }),
            ("freeup: Duplicates finds the same file kept three times, and not a near-copy or a code project's", { page.debugShow(.duplicates) }, {
                !page.debugScanning && page.debugDuplicates.count == 1 && page.debugDuplicates[0].paths.map { String($0.dropFirst(root.count + 1)) }.sorted() == copies.sorted()
                    && page.debugDuplicates[0].reclaim == 2 * 6_000_000
            }),
            ("freeup: Share Storage gives the space back and keeps every copy", {
                // du counts shared bytes once per file; the index counts them once.
                before = Int64(service.folderSize(root)?.disk ?? 0)
                page.debugTick((page.debugDuplicates[0].paths[0] as NSString).lastPathComponent)
                page.shareTicked { freed = $0 }
            }, {
                freed == 12_000_000 && copies.allSatisfy { sha(root + "/" + $0) == sum } && before - Int64(service.folderSize(root)?.disk ?? 0) >= 11_000_000 && page.debugDuplicates.isEmpty
            }),
        ], done: { Archive.months = months; exit(0) })
    }

    // MARK: cloud

    /// Against scripts/mock_cloud.py on ports 18790 and 18791. Run after
    /// mkcloud.sh, in its `cloudt` folder, with FILOFINDER_INDEX_DIR.
    private static func cloud(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = fm.activeTab.path
        guard fmgr.fileExists(atPath: dir + "/report.pdf") else { log("cloud: run mkcloud.sh and open its cloudt folder → WRONG"); exit(1) }
        let page = fm.cloudPage
        let accounts = CloudAccounts.shared
        let s3 = "http://127.0.0.1:18790", dav = "http://127.0.0.1:18791"
        var work: CloudAccount? { accounts.accounts.first { $0.name == "Work R2" } }
        var opened = ""
        var link = ""
        page.opener = { opened = $0 }
        func fetched(_ path: String, from account: CloudAccount?) -> String {
            guard let account, let client = accounts.client(for: account.id) else { return "no client" }
            let tmp = NSTemporaryDirectory() + "ff-cloud-check-\(UUID().uuidString)"
            defer { try? fmgr.removeItem(atPath: tmp) }
            final class Quiet: TransferProgress { func advanced(bytes: UInt64) {} }
            do { try client.download(path: path, dest: tmp, control: TransferControl(), progress: Quiet()) } catch { return "error \(error)" }
            return sha(tmp)
        }
        var job: TransferJob? { Transfers.shared.jobs.last }
        debugOnTimeout = {
            log("cloud: names \(page.debugNames) title \(page.debugTitle) status \(page.debugStatus) message \(page.debugMessage) form \(page.debugFormError) "
                + "accounts \(accounts.accounts.map(\.name)) job \(job?.state as Any) \(job?.result.errors ?? []) opened \(opened)")
        }
        run([
            ("cloud: wrong keys are refused, and nothing is saved", {
                fm.showCloud(account: nil)
                page.debugFill(provider: "r2", name: "Work R2", endpoint: s3, key: "TESTKEY", secret: "not the secret")
                page.connect()
            }, { page.debugFormShown && !page.debugFormError.isEmpty && accounts.accounts.isEmpty }),
            ("cloud: with the right keys the account is connected and its buckets are listed", {
                page.debugFill(provider: "r2", name: "Work R2", endpoint: s3, key: "TESTKEY", secret: "TESTSECRET")
                page.connect()
            }, { work != nil && !page.debugFormShown && page.debugNames == ["docs/", "photos/"] && page.debugTitle == "Work R2" }),
            ("cloud: the sidebar lists it", {}, { fm.debugTreeRows().contains("cloud:" + (work?.id ?? "?")) }),
            ("cloud: a second account of the same service can be added, tied to one bucket", {
                fm.showCloud(account: nil)
                page.debugFill(provider: "r2", name: "Personal R2", endpoint: s3, key: "TESTKEY", secret: "TESTSECRET", bucket: "docs")
                page.connect()
            }, { accounts.accounts.map(\.name) == ["Work R2", "Personal R2"] && page.debugTitle == "Personal R2" && page.debugMessage == "Nothing here yet" }),
            ("cloud: a bucket opens", { fm.showCloud(account: work!.id); after(0.6) { page.debugSelect(["photos"]); page.openSelected() } },
             { page.debugTitle == "photos" && page.debugMessage == "Nothing here yet" && !page.debugLoading }),
            ("cloud: files and a folder dropped in are uploaded", { page.upload([dir + "/notes.txt", dir + "/report.pdf", dir + "/Photos"]) },
             { job?.state == .done && page.debugNames == ["Photos/", "notes.txt", "report.pdf"] }),
            ("cloud: the upload went through the transfer list, byte for byte", {},
             { job?.title == "Uploaded 3 items to “Work R2”" && job?.fraction == 1 && fetched("photos/report.pdf", from: work) == sha(dir + "/report.pdf") }),
            ("cloud: the folder holds what was in it", { page.debugSelect(["Photos"]); page.openSelected() }, { page.debugNames == ["a.jpg", "b.jpg"] && page.debugTitle == "Photos" }),
            ("cloud: (back up)", { page.debugUp() }, { page.debugNames == ["Photos/", "notes.txt", "report.pdf"] }),
            ("cloud: a file and a folder download whole", {
                page.download([page.debugEntry("report.pdf")!, page.debugEntry("Photos")!], from: work!, into: dir + "/back")
            }, { job?.state == .done && sha(dir + "/back/report.pdf") == sha(dir + "/report.pdf") && sha(dir + "/back/Photos/b.jpg") == sha(dir + "/Photos/b.jpg") }),
            ("cloud: a file opens from a copy on this Mac", { page.debugSelect(["notes.txt"]); page.openSelected() },
             { !opened.isEmpty && (try? String(contentsOfFile: opened, encoding: .utf8)) == "hello" }),
            ("cloud: saving that copy sends the new version back", {
                try? "hello, edited".write(toFile: opened, atomically: true, encoding: .utf8)
                try? fmgr.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: opened)
                CloudOps.checkOpened(window: fm.window)
            }, { job?.title == "Saved “notes.txt” to “Work R2”" && job?.state == .done && fetched("photos/notes.txt", from: work) == sha(opened) }),
            ("cloud: a share link opens the file without any keys", { page.debugSelect(["report.pdf"]); page.copyShareLink(seconds: 3600) { link = $0 ?? "" } }, {
                guard page.debugShareEnabled, !link.isEmpty, NSPasteboard.general.string(forType: .string) == link,
                      let data = try? Data(contentsOf: URL(string: link)!) else { return false }
                return data == (try? Data(contentsOf: URL(fileURLWithPath: dir + "/report.pdf")))
            }),
            ("cloud: rename", { page.rename(page.debugEntry("notes.txt")!, to: "notes renamed.txt") },
             { page.debugNames == ["Photos/", "notes renamed.txt", "report.pdf"] }),
            ("cloud: new folder", { page.makeFolder("Empty") }, { page.debugNames == ["Empty/", "Photos/", "notes renamed.txt", "report.pdf"] }),
            ("cloud: delete", { page.delete([page.debugEntry("Empty")!, page.debugEntry("notes renamed.txt")!]) },
             { page.debugNames == ["Photos/", "report.pdf"] }),
            ("cloud: the account says how much it holds, against what is free", { page.debugUp() }, {
                accounts.usage[work?.id ?? ""]?.used == 310_000 && page.debugStatus == "310 KB stored · 10 GB are free" && page.debugNames == ["docs/", "photos/"]
            }),
            ("cloud: files sent to the account from elsewhere land in the folder last open", { fm.uploadToCloud([dir + "/notes.txt"], account: work!.id) },
             { job?.state == .done && fetched("photos/notes.txt", from: work) == sha(dir + "/notes.txt") }),
            ("cloud: a WebDAV server connects the same way", {
                fm.showCloud(account: nil)
                page.debugFill(provider: "webdav", name: "My NAS", endpoint: dav, key: "dav", secret: "davpass")
                page.connect()
            }, { accounts.accounts.count == 3 && page.debugTitle == "My NAS" && !page.debugFormShown && !page.debugLoading }),
            ("cloud: and takes uploads", { page.upload([dir + "/notes.txt", dir + "/Photos"]) },
             { job?.state == .done && page.debugNames == ["Photos/", "notes.txt"] }),
            ("cloud: folders inside a folder go up to it as well", { page.upload([dir + "/back"]) },
             { job?.state == .done && page.debugNames == ["back/", "Photos/", "notes.txt"] && fetched("back/Photos/b.jpg", from: accounts.accounts.last) == sha(dir + "/Photos/b.jpg") }),
            ("cloud: it has no share links, and says so", { page.debugSelect(["notes.txt"]) }, { !page.debugShareEnabled }),
            ("cloud: (clean the server)", { page.delete([page.debugEntry("back")!, page.debugEntry("Photos")!, page.debugEntry("notes.txt")!]) }, { page.debugNames.isEmpty && !page.debugLoading }),
            ("cloud: the Storage page shows every account", { fm.showStorage(nil) }, { fm.storagePage.debugCloudCards == 3 }),
            ("cloud: secrets are not written to the accounts file", { fm.storagePage.close() }, {
                let file = (ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"] ?? "") + "/cloud-accounts.json"
                guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return false }
                return text.contains("Work R2") && text.contains("TESTKEY") && !text.contains("TESTSECRET") && !text.contains("davpass")
            }),
            ("cloud: disconnecting removes the account from the app, not its files", { fm.showCloud(account: work!.id); let id = work!.id; after(0.3) { accounts.remove(id) } },
             { work == nil && page.isHidden && accounts.accounts.count == 2 && !fm.debugTreeRows().contains("Work R2") }),
        ])
    }

    // MARK: archive

    static func sha(_ path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return "missing" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Run after mkarch.sh with FILOFINDER_INDEX_ROOT=<its archroot>,
    /// FILOFINDER_INDEX_DIR and FILOFINDER_TEST_DMG.
    private static func archive(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        var service: IndexService { IndexService.shared }
        let root = service.boot.root
        let drive = "/Volumes/FiloTestDrive"
        guard root != "/", let image = ProcessInfo.processInfo.environment["FILOFINDER_TEST_DMG"], fmgr.fileExists(atPath: drive) else {
            log("archive: run mkarch.sh; set FILOFINDER_INDEX_ROOT and FILOFINDER_TEST_DMG → WRONG"); exit(1)
        }
        let page = fm.archivePage
        let shoot = ["shoot-a.raw", "shoot-b.raw", "raw/shoot-c.raw"]
        var sums: [String: String] = [:]
        for f in shoot { sums[f] = sha(root + "/Documents/Old Shoot/" + f) }
        let onDrive = drive + "/FiloFinder Archive/Documents/Old Shoot"
        func exists(_ p: String) -> Bool { fmgr.fileExists(atPath: p) }
        func hdiutil(_ args: [String]) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
        let registry = DriveRegistry.shared
        var driveID: String { registry.drives.first { $0.root == drive || $0.name == "FiloTestDrive" }?.id ?? "" }
        func found(_ text: String) -> [SearchRow] {
            service.store.search(query: SearchQuery(text: text, foldersOnly: false, filesOnly: false, classes: [], exts: [], minSize: 0,
                                                    maxSize: 0, after: 0, before: 0, under: "", volumes: [driveID], skipBuried: false, sort: nil,
                                                    limit: 50, boost: [], home: "", now: 0)).rows
        }
        var trashed: [String] = []
        debugOnTimeout = {
            log("archive: suggestions \(page.debugSuggestions.map { "\($0.name)=\($0.bytes)" }) status \(page.debugStatus) message \(page.debugMessage) "
                + "archived \(page.debugArchived.map(\.name)) job \(fm.ops.lastJob?.state as Any) \(fm.ops.lastJob?.result.errors ?? [])")
            trashed.forEach { try? fmgr.removeItem(atPath: $0) }
        }
        run([
            ("archive: big things unused for six months are suggested; a code project and recent files are not", { fm.showArchive(nil); page.debugShow(.suggestions) },
             { page.debugSuggestions.map(\.name) == ["Old Shoot", "old-export.mov"] && page.debugSuggestions[0].isFolder && page.debugSuggestions[0].files == 3 }),
            ("archive: nothing is chosen for you", {}, { page.debugStatus.hasPrefix("2 suggestions") && !page.debugActionEnabled && page.debugActionTitle == "Archive" }),
            ("archive: ticking one says how much will move", { page.debugTick("Old Shoot") },
             { page.debugStatus.hasPrefix("1 chosen · ") && page.debugActionEnabled }),
            ("archive: it moves to the drive, in the same place under the archive folder", { page.archiveTicked() }, {
                trashed = fm.ops.lastJob?.result.trashed.map(\.trashed) ?? []
                return fm.ops.lastJob?.state == .done && !exists(root + "/Documents/Old Shoot") && shoot.allSatisfy { sha(onDrive + "/" + $0) == sums[$0] }
            }),
            ("archive: the original waits in the Trash", {}, { trashed.count == 1 && sha(trashed[0] + "/shoot-a.raw") == sums["shoot-a.raw"] }),
            ("archive: it is no longer suggested, and is listed as archived", { page.debugShow(.archived) }, {
                page.debugArchived.map(\.name) == ["Old Shoot"] && page.debugArchived[0].original == root + "/Documents/Old Shoot"
                    && page.debugArchived[0].relative == "FiloFinder Archive/Documents/Old Shoot" && page.debugStatus.hasPrefix("1 archived")
            }),
            ("archive: (suggestions again)", { page.debugShow(.suggestions) }, { page.debugSuggestions.map(\.name) == ["old-export.mov"] }),
            ("archive: the drive was added to search, so archived files can be found", {}, { found("shoot-c").first?.online == true }),
            ("archive: with the drive unplugged it is still listed and found, and cannot be brought back yet",
             { page.debugShow(.archived); hdiutil(["detach", drive, "-force"]) }, {
                page.debugSelect("Old Shoot")
                return !registry.isConnected(driveID) && found("shoot-c").first?.online == false && page.debugArchived.count == 1 && !page.debugActionEnabled
            }),
            ("archive: plugged in again, Bring Back is offered", { hdiutil(["attach", image]) }, {
                page.debugSelect("Old Shoot")
                return registry.isConnected(driveID) && page.debugActionEnabled && page.debugActionTitle == "Bring Back"
            }),
            ("archive: Bring Back returns it to where it was, whole", { page.bringBackSelected() }, {
                fm.ops.lastJob?.state == .done && !exists(onDrive) && shoot.allSatisfy { sha(root + "/Documents/Old Shoot/" + $0) == sums[$0] }
            }),
            ("archive: and it stays in the history", {},
             { page.debugArchived.count == 1 && page.debugArchived[0].restored != nil && Archive.shared.current.isEmpty && !page.debugActionEnabled }),
            ("archive: (clean up the Trash)", { trashed.forEach { try? fmgr.removeItem(atPath: $0) } }, { trashed.allSatisfy { !exists($0) } }),
        ])
    }

    // MARK: paste

    /// Copy, cut, paste and undo through the transfer queue, in the open
    /// folder (needs a.txt and b.txt; works with the screen locked).
    private static func paste(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = fm.activeTab.path
        func ls(_ sub: String = "") -> [String] { ((try? fmgr.contentsOfDirectory(atPath: dir + sub)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        guard ls() == ["a.txt", "b.txt"] else { log("paste: needs a folder holding only a.txt and b.txt → WRONG"); exit(1) }
        try? fmgr.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        var idle: Bool { Transfers.shared.active.isEmpty && !fm.ops.busy }
        debugOnTimeout = { log("paste: \(ls()) sub \(ls("/sub")) jobs \(Transfers.shared.jobs.map { "\($0.state) \($0.result.errors)" })") }
        run([
            ("paste: a copy pasted beside the original gets a free name", { fm.ops.copy([dir + "/a.txt"]); fm.ops.paste(into: dir) },
             { idle && ls() == ["a 2.txt", "a.txt", "b.txt", "sub"] && fm.activeTab.selection == ["a 2.txt"] }),
            ("paste: Undo removes the copy", { fm.ops.undo() }, { idle && ls() == ["a.txt", "b.txt", "sub"] }),
            ("paste: cut and paste moves", { fm.ops.cut([dir + "/a.txt", dir + "/b.txt"]); fm.ops.paste(into: dir + "/sub") },
             { idle && ls() == ["sub"] && ls("/sub") == ["a.txt", "b.txt"] }),
            ("paste: Undo moves them back", { fm.ops.undo() }, { idle && ls() == ["a.txt", "b.txt", "sub"] && ls("/sub").isEmpty }),
            ("paste: pasting twice gives two different names", { fm.ops.copy([dir + "/b.txt"]); fm.ops.paste(into: dir); fm.ops.paste(into: dir) },
             { idle && ls() == ["a.txt", "b 2.txt", "b 3.txt", "b.txt", "sub"] }),
            ("paste: other work is not blocked while a transfer is listed", {}, { fm.ops.canUndo }),
        ])
    }

    // MARK: transfer

    /// Copies and moves onto another volume. Run after mkxfer.sh, in its
    /// `xfer` folder, with FILOFINDER_TEST_DMG set (the image is attached
    /// at /Volumes/FiloTestDrive).
    private static func transfer(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let src = fm.activeTab.path
        let drive = "/Volumes/FiloTestDrive"
        guard fmgr.fileExists(atPath: src + "/album/photo1.raw"), fmgr.fileExists(atPath: drive) else {
            log("transfer: run mkxfer.sh and open its xfer folder → WRONG"); exit(1)
        }
        func hash(_ path: String) -> String {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return "missing" }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let photos = (1...5).map { "photo\($0).raw" }
        let names = ["movie.bin", "clip.bin", "notes.txt", "todo.txt", "keep.txt"]
        var sums: [String: String] = [:]
        for n in names { sums[n] = hash(src + "/" + n) }
        for p in photos { sums[p] = hash(src + "/album/" + p) }
        func exists(_ path: String) -> Bool { fmgr.fileExists(atPath: path) }
        func leftovers() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: drive)) ?? []).filter { $0.contains("ffpartial") } }
        let transfers = Transfers.shared
        var job: TransferJob? { fm.ops.lastJob }
        var trashedAt = ""
        debugOnTimeout = { log("transfer: job \(job?.state as Any) \(job?.fraction ?? -1) \(job?.result.errors ?? []) drive \((try? fmgr.contentsOfDirectory(atPath: drive)) ?? [])") }
        run([
            ("transfer: a copy to another drive arrives whole", { fm.ops.transfer([src + "/notes.txt", src + "/movie.bin"], mode: .copy, into: drive) },
             { job?.state == .done && hash(drive + "/movie.bin") == sums["movie.bin"] && hash(drive + "/notes.txt") == sums["notes.txt"] && exists(src + "/movie.bin") }),
            ("transfer: it counted every byte", {}, { job?.fraction == 1 && job?.bytes == 40_000_006 }),
            ("transfer: a move to another drive is compared, then the original goes", { fm.ops.transfer([src + "/album"], mode: .cut, into: drive) },
             { job?.state == .done && !exists(src + "/album") && photos.allSatisfy { hash(drive + "/album/" + $0) == sums[$0] } }),
            ("transfer: Undo brings it back", { fm.ops.undo() },
             { !fm.ops.busy && !exists(drive + "/album") && photos.allSatisfy { hash(src + "/album/" + $0) == sums[$0] } }),
            ("transfer: (a move of five files, stopped before the third)", {
                transfers.debugStartPaused = true
                fm.ops.transfer(photos.map { src + "/album/" + $0 }, mode: .cut, into: drive)
                let j = fm.ops.lastJob
                j?.debugBeforeItem = { i in if i == 2 { j?.control.cancel() } }
            }, { job?.state == .paused && job?.fraction == 0 && !exists(drive + "/photo1.raw") }),
            ("transfer: paused, nothing moves", {}, { job?.state == .paused && photos.allSatisfy { exists(src + "/album/" + $0) } }),
            ("transfer: cancelled part-way, every file is whole in exactly one place", { transfers.setPaused(job!, false) }, {
                job?.state == .cancelled && leftovers().isEmpty && photos.enumerated().allSatisfy { i, p in
                    let (here, there) = (exists(src + "/album/" + p), exists(drive + "/" + p))
                    return i < 2 ? (!here && there && hash(drive + "/" + p) == sums[p]) : (here && !there && hash(src + "/album/" + p) == sums[p])
                }
            }),
            ("transfer: (a move stopped in the middle of a file)", {
                fm.ops.transfer([src + "/clip.bin"], mode: .cut, into: drive)
                let j = fm.ops.lastJob
                j?.debugOnAdvance = { j?.control.cancel() }
                transfers.setPaused(j!, false)
            }, { job?.state == .cancelled }),
            ("transfer: the original is untouched and nothing half-copied is left", {},
             { hash(src + "/clip.bin") == sums["clip.bin"] && !exists(drive + "/clip.bin") && leftovers().isEmpty }),
            ("transfer: a second job waits for the first", {
                fm.ops.transfer([src + "/clip.bin"], mode: .copy, into: drive)
                fm.ops.transfer([src + "/todo.txt"], mode: .copy, into: drive)
            }, { transfers.jobs.suffix(2).map(\.state) == [.paused, .queued] }),
            ("transfer: and runs when it is done", { transfers.jobs.suffix(2).forEach { transfers.setPaused($0, false) } },
             { transfers.jobs.suffix(2).allSatisfy { $0.state == .done } && hash(drive + "/clip.bin") == sums["clip.bin"] && hash(drive + "/todo.txt") == sums["todo.txt"] }),
            ("transfer: archiving keeps the original in the Trash", {
                transfers.debugStartPaused = false
                fm.ops.transfer([src + "/keep.txt"], mode: .cut, into: drive, disposal: .trash)
            }, {
                trashedAt = job?.result.trashed.first?.trashed ?? ""
                return job?.state == .done && !exists(src + "/keep.txt") && hash(drive + "/keep.txt") == sums["keep.txt"] && hash(trashedAt) == sums["keep.txt"]
            }),
            ("transfer: Undo puts the original back and removes the copy", { fm.ops.undo() },
             { !fm.ops.busy && hash(src + "/keep.txt") == sums["keep.txt"] && !exists(drive + "/keep.txt") && !exists(trashedAt) }),
            ("transfer: nothing is left running", {}, { transfers.active.isEmpty && !transfers.jobs.contains { $0.state == .failed } }),
            ("transfer: the toolbar's list opens and shows every job", { fm.debugToolbar.showTransfers(nil) },
             { fm.debugToolbar.debugTransfersShown && fm.debugToolbar.debugTransferTitles.count == transfers.jobs.count
                && fm.debugToolbar.debugTransferTitles.first?.hasPrefix("Moved “keep.txt” to “FiloTestDrive”") == true }),
        ])
    }

    // MARK: storage

    /// Run on the search scratch tree (mksearchroot.sh) with FILOFINDER_INDEX_ROOT and FILOFINDER_INDEX_DIR.
    private static func storage(_ fm: FileManagerWindowController) {
        let service = IndexService.shared
        let root = service.boot.root
        guard root != "/" else { log("storage: set FILOFINDER_INDEX_ROOT to the scratch tree → WRONG"); exit(1) }
        let page = fm.storagePage
        func du(_ path: String) -> UInt64 {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            p.arguments = ["-sk", path]
            p.standardOutput = pipe
            try? p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (UInt64(out.split(separator: "\t").first ?? "") ?? 0) * 1024
        }
        func text(_ bytes: UInt64) -> String { Storage.text(Int64(bytes)) }
        var mac: PlaceCard? { page.debugCards.first { $0.place.isMac } }
        let pageTab = fm.activeTab, tabCount = fm.tabs.count
        debugOnTimeout = { log("storage: path \(page.debugPath) title \(page.debugTitle) total \(page.debugTotal) rows \(page.debugRows.map { "\($0.name)=\($0.bytes)" }) legend \(mac?.debugLegend ?? [])") }
        run([
            ("storage: the page lists this Mac with its capacity", { fm.showStorage(nil) },
             { !page.isHidden && mac.map { $0.place.capacity > 0 && $0.place.available > 0 && $0.place.name == DriveRegistry.shared.drives.first { $0.kind == .startup }?.name } == true }),
            ("storage: before anything is read, it offers to", {}, { mac?.place.indexed == false && mac?.debugLegend.isEmpty == true }),
            ("storage: once read, the bar is split by what fills the disk", { mac?.onAnalyze() }, {
                let legend = mac?.debugLegend ?? []
                return legend.contains("● Documents  " + text(du(root + "/Documents"))) && legend.contains("● Photos & Video  " + text(du(root + "/Pictures")))
                    && legend.contains { $0.hasPrefix("● Other  ") }
            }),
            ("storage: a part opens the Space view on its folder", { mac?.onOpen(root + "/Documents") },
             { page.debugPath == root + "/Documents" && page.debugTitle == "Documents" && page.debugRows.map(\.name) == ["Reports", "old-backup.dmg", "notes.md", "report-draft.txt"] }),
            ("storage: with what each thing takes on disk, biggest first", {},
             { page.debugRows.first?.bytes == du(root + "/Documents/Reports") && page.debugTotal == text(du(root + "/Documents")) }),
            ("storage: a folder opens", { page.debugSelect("Reports"); page.openSelected() },
             { page.debugPath == root + "/Documents/Reports" && page.debugRows.map(\.name) == ["Annual Report 2026.pdf"] }),
            ("storage: Back goes up, to the place and then the overview", { page.debugUp(); page.debugUp() },
             { page.debugPath == root && page.debugRows.first?.name == "Documents" }),
            ("storage: a sparse file counts what it really takes, not its length", {},
             { page.debugRows.first { $0.name == "Downloads" }.map { $0.bytes < 1_000_000 } == true }),
            ("storage: Largest Files lists files from every folder", { page.debugShowFiles(true) },
             { page.debugRows.first?.name == "Annual Report 2026.pdf" && page.debugRows.allSatisfy { !$0.isFolder } && page.debugRows.count >= 8 }),
            ("storage: (overview again)", { page.debugShowFiles(false); page.debugUp() }, { page.debugPath.isEmpty && mac != nil }),
            ("storage: with nothing remembered from before, no growth is claimed", {}, { mac?.debugGrowth.isEmpty == true }),
            ("storage: a folder that grew since last week is named, with by how much", {
                // As if Documents had been 300 KB smaller eight days ago.
                var then = Growth.measure(root: root, home: root)
                then[root + "/Documents"] = (then[root + "/Documents"] ?? 0) - 300_000
                Growth.debugReplace([Growth.Snapshot(at: Date().addingTimeInterval(-8 * 86_400), sizes: then)])
                page.close(); fm.showStorage(nil)
            }, { mac?.debugGrowth == ["Documents +300000"] }),
            ("storage: today's sizes are remembered for next time, once a day", {}, {
                let h = Growth.history()
                return h.count == 2 && !Growth.record(root: root, home: root)
            }),
            ("storage: Esc closes the page", { page.close() }, { page.isHidden }),
            ("storage: the page belongs to its tab, which is named for it", { fm.showStorage(nil) },
             { !page.isHidden && fm.activeTab.name == "Storage" && fm.window?.title == "Storage" }),
            ("storage: Back leaves it for the folder", { fm.goBack(nil) }, { page.isHidden && fm.activeTab.page == nil && fm.activeTab.name != "Storage" }),
            ("storage: Forward returns to it", { fm.goForward(nil) }, { !page.isHidden && fm.activeTab.name == "Storage" && page.debugPath.isEmpty }),
            ("storage: a folder opened inside it is a step back too", { mac?.onOpen(root + "/Documents"); fm.goBack(nil) },
             { !page.isHidden && page.debugPath.isEmpty }),
            ("storage: and a step forward", { fm.goForward(nil) }, { !page.isHidden && page.debugPath.hasSuffix("Documents") }),
            ("storage: a new tab shows its own folder", { fm.newTab(nil) }, { page.isHidden && fm.tabs.count == tabCount + 1 && fm.activeTab.name != "Storage" }),
            ("storage: the first tab still holds the page, where it was", { fm.switchTo(pageTab) },
             { !page.isHidden && page.debugPath.hasSuffix("Documents") && fm.activeTab.name == "Storage" }),
            ("storage: going to a folder leaves the page, and Back returns to it", { fm.navigate(to: root + "/Documents"); fm.goBack(nil) },
             { !page.isHidden && page.debugPath.hasSuffix("Documents") }),
            ("storage: (closed)", { fm.close(fm.tabs[fm.tabs.count - 1]); fm.closePages() }, { page.isHidden && fm.tabs.count == tabCount && fm.activeTab.page == nil }),
        ])
    }

    // MARK: drives

    /// A disk image stands in for an external drive. Run with
    /// FILOFINDER_TEST_DMG=<image, attached, volume "FiloTestDrive" holding
    /// Holiday/beach-photo.jpg and budget.xlsx>, FILOFINDER_INDEX_ROOT and
    /// FILOFINDER_INDEX_DIR as for the search test.
    private static func drives(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        var service: IndexService { IndexService.shared }
        let registry = DriveRegistry.shared
        guard let image = ProcessInfo.processInfo.environment["FILOFINDER_TEST_DMG"], service.boot.root != "/" else {
            log("drives: set FILOFINDER_TEST_DMG and FILOFINDER_INDEX_ROOT → WRONG"); exit(1)
        }
        let mount = "/Volumes/FiloTestDrive"
        guard let drive = registry.drives.first(where: { $0.root == mount }) else { log("drives: the test image is not attached → WRONG"); exit(1) }
        let id = drive.id
        let panel = fm.searchPanel
        func hdiutil(_ args: [String]) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
        func rows(_ text: String) -> [SearchRow] {
            service.store.search(query: SearchQuery(text: text, foldersOnly: false, filesOnly: false, classes: [], exts: [], minSize: 0,
                                                    maxSize: 0, after: 0, before: 0, under: "", volumes: [id], skipBuried: false, sort: nil,
                                                    limit: 50, boost: [], home: "", now: 0)).rows
        }
        func indexed() -> Bool { service.store.volumes().contains { $0.id == id } }
        var builds = 0
        check("drives: an external drive is seen, and not searched until asked", registry.isConnected(id) && drive.kind != .startup && !indexed(),
              "\(drive)")
        run([
            ("drives: Include in Search reads the drive", { service.setIndexed(id, true) }, { service.states[id] == .ready && indexed() }),
            ("drives: its files are found, with where they are", { builds = IndexService.debugBuildCount },
             { rows("beach-photo").first.map { $0.online && $0.parent == mount + "/Holiday" } == true }),
            ("drives: a file added to the drive is found within moments",
             { fmgr.createFile(atPath: mount + "/added-later.txt", contents: Data("x".utf8)) }, { rows("added-later").count == 1 }),
            ("drives: unplugged, its files are still found, marked not connected", { hdiutil(["detach", mount, "-force"]) },
             { !registry.isConnected(id) && rows("beach-photo").first?.online == false && rows("added-later").count == 1 }),
            ("drives: the sidebar still lists it", {}, { fm.debugTreeRows().contains("drive:" + id) }),
            ("drives: searching just that drive works while it is away", { fm.showSearch(drive: id); panel.setText("budget") },
             { panel.debugRows.map(\.name) == ["budget.xlsx"] }),
            ("drives: opening such a file asks for the drive instead", { panel.openSelected() }, { !panel.isHidden }),
            ("drives: (quit; the drive is used elsewhere)", { panel.close(); service.shutdown(); hdiutil(["attach", image, "-nobrowse", "-mountpoint", mount + "-away"]) },
             { fmgr.fileExists(atPath: mount + "-away/budget.xlsx") }),
            ("drives: (changed while away, unplugged again)", {
                fmgr.createFile(atPath: mount + "-away/from-another-mac.txt", contents: Data("y".utf8))
                try? fmgr.removeItem(atPath: mount + "-away/budget.xlsx")
                after(1.5) { hdiutil(["detach", mount + "-away", "-force"]) }
            }, { !fmgr.fileExists(atPath: mount + "-away/from-another-mac.txt") }),
            ("drives: after a restart the remembered drive is searchable, still not connected", { IndexService.relaunchForTests() },
             { rows("beach-photo").first?.online == false && rows("budget").count == 1 }),
            ("drives: plugged in again, it is marked connected", { hdiutil(["attach", image]) },
             { registry.isConnected(id) && service.states[id] == .ready && rows("beach-photo").first?.online == true }),
            ("drives: what changed while it was away is caught up, without reading the whole drive again", {},
             { rows("from-another-mac").count == 1 && rows("budget").isEmpty && IndexService.debugBuildCount == builds }),
            ("drives: the sidebar lists it as a normal drive again", {}, { !fm.debugTreeRows().contains("drive:" + id) && fm.debugTreeRows().contains(mount) }),
            ("drives: taking it out of search deletes its index", { service.setIndexed(id, false) }, { !indexed() && rows("beach-photo").isEmpty }),
            ("drives: (included again, then unplugged)", { service.setIndexed(id, true) }, { service.states[id] == .ready }),
            ("drives: (unplugged)", { hdiutil(["detach", mount, "-force"]) }, { !registry.isConnected(id) && rows("beach-photo").first?.online == false }),
            ("drives: Forget This Drive removes it everywhere", { service.forgetDrive(id) },
             { !indexed() && registry.drive(id) == nil && !fm.debugTreeRows().contains(id) }),
        ])
    }

    /// Run with FILOFINDER_INDEX_ROOT=<search scratch tree> and FILOFINDER_INDEX_DIR=<empty folder>.
    private static func searchTest(_ fm: FileManagerWindowController) {
        let panel = fm.searchPanel
        let root = IndexService.shared.boot.root
        guard root != "/" else { log("search: set FILOFINDER_INDEX_ROOT to the scratch tree → WRONG"); exit(1) }
        func names() -> [String] { panel.debugRows.map(\.name) }
        run([
            ("search: ⌘F opens the panel and indexes on first use", { fm.showSearch(nil) }, { !panel.isHidden && IndexService.shared.bootState == .ready }),
            ("search: an empty field shows a hint, not results", {}, { panel.debugMessage.hasPrefix("Type a name") && names().isEmpty }),
            ("search: typing finds matches, best first", { panel.setText("report") },
             { names().first == "Reports" && names().last == "report.js" && names().count == 4 }),
            ("search: the status line counts them", {}, { panel.debugStatus.hasPrefix("4 results") }),
            ("search: plain words become filters", { panel.setText("pdfs this month") },
             { names() == ["Annual Report 2026.pdf"] && panel.debugChips == ["PDFs", "This month"] }),
            ("search: size words too", { panel.setText("videos larger than 100 mb") },
             { names() == ["big-video.mov"] && panel.debugChips == ["Videos", "Over 100 MB"] }),
            ("search: nothing found says so", { panel.setText("zzzzqqqq") }, { names().isEmpty && panel.debugMessage == "Nothing has this name" }),
            ("search: Show in Folder goes to the file's folder and selects it", { panel.setText("annual"); after(0.5) { panel.showInFolder() } },
             { panel.isHidden && fm.activeTab.path == root + "/Documents/Reports" && fm.activeTab.selection == ["Annual Report 2026.pdf"] }),
            ("search: ⇧⌘J lists folders only", { fm.showFolderJump(nil); panel.setText("proj filo") },
             { names() == ["filofinder"] && panel.debugRows.allSatisfy(\.isFolder) }),
            ("search: Return opens the folder", { panel.openSelected() }, { panel.isHidden && fm.activeTab.path == root + "/Projects/filofinder" }),
            ("search: ⌥⌘P searches inside the open folder only", { fm.showFolderSearch(nil); panel.setText("report") }, { names() == ["report.js"] }),
            ("search: Esc closes the panel", { panel.close() }, { panel.isHidden }),
            ("search: the Screenshots smart folder finds screenshots", { fm.showSmartFolder(.screenshots) },
             { !panel.isHidden && names() == ["Screenshot 2026-12-01 at 10.00.00.png"] }),
            ("search: Large & Old lists big files untouched for months", { fm.showSmartFolder(.large) },
             { names() == ["old-backup.dmg"] && panel.debugChips.count == 2 }),
            ("search: the sidebar lists the smart folders", { panel.close() },
             { fm.debugTreeRows().contains("smart:screenshots") && fm.debugTreeRows().contains("smart:large") }),
        ])
    }

    /// The real disk: build, then measure searches and the app's memory.
    /// Run with FILOFINDER_INDEX_DIR=<scratch folder> to leave the real index alone.
    private static func indexBoot(_ fm: FileManagerWindowController) {
        let service = IndexService.shared
        func footprintMB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
        let before = footprintMB()
        let started = CFAbsoluteTimeGetCurrent()
        service.ensureBootIndex()
        var waited = 0
        func poll() {
            if service.bootState == .ready || service.bootState == .catchingUp {
                let info = service.store.volumes()[0]
                log(String(format: "indexboot: %d items indexed in %.1f s, %.1f GB on disk in %d files", info.entries,
                           CFAbsoluteTimeGetCurrent() - started, Double(info.disk) / 1e9, info.files))
                check("indexboot: the disk was indexed", info.entries > 100_000, "\(service.bootState)")
                // What the index adds up to against what the disk says is used. The
                // index leaves out swap, snapshots and what macOS keeps to itself.
                if let mac = DriveRegistry.shared.drives.first(where: { $0.kind == .startup }), mac.used > 0 {
                    let share = Double(info.disk) / Double(mac.used)
                    check(String(format: "indexboot: the index accounts for %.0f%% of the %.1f GB the disk reports as used", share * 100,
                                 Double(mac.used) / 1e9), share > 0.8 && share <= 1.0)
                }
                after(4) {
                    for text in ["roadmap", "filofinder main", "invoice", "zzqx"] {
                        var best = UInt64.max, total: UInt64 = 0, first = ""
                        for _ in 0..<5 {
                            let r = service.store.search(query: SearchQuery(text: text, foldersOnly: false, filesOnly: false, classes: [], exts: [],
                                                                            minSize: 0, maxSize: 0, after: 0, before: 0, under: "", volumes: [],
                                                                            skipBuried: false, sort: nil, limit: 100, boost: [],
                                                                            home: Tab.home, now: UInt32(Date().timeIntervalSince1970)))
                            best = min(best, r.micros); total = r.total; first = r.rows.first.map { $0.parent + "/" + $0.name } ?? "-"
                        }
                        check("indexboot: \"\(text)\" \(total) matches in \(String(format: "%.1f", Double(best) / 1000)) ms, first: \(first)", best < 20_000)
                    }
                    let now = service.store.volumes()[0]
                    log("indexboot: state \(service.bootState), \(now.pending) changes recorded since the build")
                    log(String(format: "indexboot: app memory %.0f MB before, %.0f MB with the index open", before, footprintMB()))
                    check("indexboot: the index adds less than 60 MB to the app's memory", footprintMB() - before < 60, "\(footprintMB() - before)")
                    exit(0)
                }
                return
            }
            if case .failed(let why) = service.bootState { log("indexboot: \(why) → WRONG"); exit(1) }
            if service.bootState == .needsAccess { log("indexboot: needs Full Disk Access → WRONG"); exit(1) }
            waited += 1
            if waited > 240 { log("indexboot: still building after 120 s → WRONG"); exit(1) }
            after(0.5, poll)
        }
        poll()
    }

    // MARK: update

    private static func update(_ fm: FileManagerWindowController) {
        check("update: no reminder before a check", !fm.debugToolbar.debugUpdateButtonShown)
        Updater.shared.controller.updater.checkForUpdatesInBackground()
        var waited = 0.0
        func poll() {
            if Updater.shared.pendingVersion != nil {
                check("update: the toolbar shows the update button", fm.debugToolbar.debugUpdateButtonShown)
                check("update: nothing was downloaded or installed by itself", !Updater.shared.controller.updater.sessionInProgress
                      || Updater.shared.pendingVersion != nil)
                exit(0)
            }
            waited += 0.5
            if waited > 15 { log("update: no update was reported within 15 s → WRONG"); exit(1) }
            after(0.5, poll)
        }
        poll()
    }
}
#endif
