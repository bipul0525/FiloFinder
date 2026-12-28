#if DEBUG
import AppKit

/// Column view. Run in an empty scratch folder.
///
///   columns   moving along the columns by click and key, scroll places, changes from outside, speed
extension DebugTests {
    static func installColumns(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "columns": after(1.0) { columnsTest(fm) }
        default: installBusy(fm, env: env)
        }
    }

    private static func columnsTest(_ fm: FileManagerWindowController) {
        let files = FileManager.default, dir = fm.activeTab.path
        guard (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("columns: run it in an empty scratch folder → WRONG"); exit(1) }
        func path(_ n: String) -> String { dir + "/" + n }
        for d in ["Alpha/Inner", "Beta", "Many", "Big"] { try? files.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
        for f in ["Alpha/one.txt", "Alpha/Inner/deep.txt", "z.txt"] { files.createFile(atPath: path(f), contents: Data("x".utf8)) }
        for i in 100..<400 { try? files.createDirectory(atPath: path("Many/d\(i)/in"), withIntermediateDirectories: true) }
        for i in 0..<20_000 { files.createFile(atPath: path("Big/f\(i).txt"), contents: nil) }
        var view: ColumnsView? { fm.debugPanel.debugColumns }
        /// The last few columns: the ones above the scratch folder are not what is tested.
        func columns(_ n: Int) -> [String] { Array((view?.debugColumns ?? []).suffix(n)) }
        func at(_ n: String) -> Bool { fm.activeTab.path == (n.isEmpty ? dir : path(n)) && !fm.activeTab.loading }
        func select(_ n: String) { fm.activeTab.selection = [n]; fm.debugPanel.applySelection(); fm.selectionDidChange() }
        func press(_ code: UInt16) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { _ = fm.handleKey(e) }
        }
        let root = (dir as NSString).lastPathComponent, was = fm.viewMode, width = ColumnsView.width
        var began = 0.0, y: CGFloat = 0
        func done() { fm.viewMode = was; ColumnsView.width = width; exit(0) }
        debugOnTimeout = { log("columns: at \(fm.activeTab.path) selected \(fm.activeTab.selection), columns \(view?.debugColumns ?? []), next \(view?.debugNext?.debugNames.prefix(4) ?? []) “\(view?.debugNext?.debugNote ?? "")” list y \(fm.debugPanel.listScroll.contentView.bounds.minY) wanted \(y), side \(view?.debugAbove.last?.debugPlace ?? "")")
            fm.viewMode = was; ColumnsView.width = width }
        run([
            ("columns: (the files are there)", { fm.setListView(nil); fm.refresh(nil) }, { fm.activeTab.rows.count == 5 && !fm.activeTab.loading }),
            ("columns: the folders above are to the left, the way here marked", { fm.setColumnView(nil) }, {
                columns(2) == [((dir as NSString).deletingLastPathComponent as NSString).lastPathComponent + ">" + root, "[\(root)]"]
                    && view?.debugAbove.last?.debugNames.contains(root) == true && view?.debugActiveShown == true
            }),
            ("columns: a selected folder shows what is in it", { select("Alpha") }, { at("") && columns(2) == ["[\(root)]", "Alpha"] && view?.debugNext?.debugNames == ["Inner", "one.txt"] }),
            ("columns: a selected file shows nothing beside it", { select("z.txt") }, { columns(1) == ["[\(root)]"] }),
            ("columns: an empty folder says so", { select("Beta") }, { view?.debugNext?.debugNote == "Empty" }),
            ("columns: → goes into the folder, on its first item", { select("Alpha"); press(124) }, {
                at("Alpha") && fm.activeTab.selection == ["Inner"] && columns(3) == ["\(root)>Alpha", "[Alpha]", "Inner"] && view?.debugNext?.debugNames == ["deep.txt"]
            }),
            ("columns: ← goes back out, on the folder it came from", { press(123) }, { at("") && fm.activeTab.selection == ["Alpha"] && columns(2) == ["[\(root)]", "Alpha"] }),
            ("columns: a click in the next column opens it there", { view?.debugNext?.debugClick("one.txt") }, { at("Alpha") && fm.activeTab.selection == ["one.txt"] && columns(2) == ["\(root)>Alpha", "[Alpha]"] }),
            ("columns: a click in a column further left leads back there", { view?.debugAbove.last?.debugClick("Beta") }, { at("") && fm.activeTab.selection == ["Beta"] }),
            ("columns: and Back retraces the way", { fm.goBack(nil) }, { at("Alpha") }),
            ("columns: a folder keeps its scroll place as it moves along", {
                fm.navigate(to: path("Many"))
                after(0.5) {
                    select("d350")
                    fm.debugPanel.list.scrollRowToVisible(255)
                    y = fm.debugPanel.listScroll.contentView.bounds.minY
                    press(124)
                }
            }, { at("Many/d350") && y > 1000 && abs((view?.debugAbove.last?.offset ?? 0) - y) < 1 }),
            ("columns: also on the way back", { press(123) }, { at("Many") && abs(fm.debugPanel.listScroll.contentView.bounds.minY - y) < 1 }),
            ("columns: columns beside the open one follow changes on disk", {
                fm.navigate(to: path("Alpha"))
                after(0.5) { select("Inner"); files.createFile(atPath: path("Alpha/Inner/new.txt"), contents: nil); files.createFile(atPath: path("fresh.txt"), contents: nil) }
            }, { view?.debugNext?.debugNames == ["deep.txt", "new.txt"] && view?.debugAbove.last?.debugNames.contains("fresh.txt") == true }),
            ("columns: a file thrown away leaves its column", { fm.navigate(to: path("Alpha/Inner")); after(0.5) { select("new.txt"); fm.ops.performMoveToTrash([path("Alpha/Inner/new.txt")]) } }, {
                !files.fileExists(atPath: path("Alpha/Inner/new.txt")) && !fm.ops.busy && fm.activeTab.rows.count == 1
            }),
            ("columns: (undone)", { fm.ops.undo() }, { fm.activeTab.rows.count == 2 && !fm.ops.busy }),
            ("columns: dragging an edge widens them all, and stays in bounds", { view?.debugDrag(edge: 1, to: 600) }, { ColumnsView.width == 300 && fm.debugPanel.listScroll.frame.width == 299 }),
            ("columns: the list and the grid come back as they were", { fm.setListView(nil) }, {
                view == nil && fm.debugPanel.list.headerView != nil && abs(fm.debugPanel.listScroll.frame.width - fm.debugPanel.bounds.width) < 1
                    && fm.debugPanel.list.tableColumn(withIdentifier: .init("size"))?.isHidden == false
            }),
            ("columns: (back to columns)", { fm.setColumnView(nil); fm.navigate(to: dir) }, { at("") && view != nil }),
            ("columns: 20,000 files in the next column", { began = CACurrentMediaTime(); select("Big") }, {
                guard view?.debugNext?.debugNames.count == 20_000 else { return false }
                log(String(format: "columns: listed beside within %.0f ms", (CACurrentMediaTime() - began) * 1000))
                return true
            }),
            ("columns: holding ↓ through 300 folders never waits", {
                fm.navigate(to: path("Many"))
                after(0.5) {
                    var took: [Double] = []
                    for i in 100..<400 { let t = CACurrentMediaTime(); select("d\(i)"); fm.debugPanel.layoutSubtreeIfNeeded(); took.append(CACurrentMediaTime() - t) }
                    took.sort()
                    log(String(format: "columns: a step takes %.1f ms, the slowest %.1f ms", took[150] * 1000, took[299] * 1000))
                    y = CGFloat(took[285] * 1000)
                }
            }, { at("Many") && fm.activeTab.selection == ["d399"] && view?.debugNext?.debugNames == ["in"] && y < 16 }),
        ], done: done)
    }
}
#endif
