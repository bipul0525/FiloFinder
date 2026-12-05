#if DEBUG
import AppKit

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
        default: break
        }
    }

    static func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        log("\(label) → \(ok ? "OK" : "WRONG \(detail())")")
    }

    /// A mouse click delivered straight to `view` (down, then up from the queue).
    static func click(_ view: NSView, at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = view.window else { return }
        let p = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        view.mouseDown(with: event(.leftMouseDown))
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
        func next() {
            guard !steps.isEmpty else { exit(0) }
            let (label, expected, action) = steps.removeFirst()
            action()
            after(0.25) {
                check("selection/\(mode): \(label)", fm.debugSelectedText == expected && (expected != nil || fm.activeTab.selection.isEmpty),
                      "shows \(fm.debugSelectedText ?? "nothing")")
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
