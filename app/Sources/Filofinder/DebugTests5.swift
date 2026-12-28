#if DEBUG
import AppKit

/// Archives as folders, and tabs that come back. Run in an empty scratch folder.
///
///   packed    look into archives, take things out, passwords, changes from outside
///   session   tabs closed and opened again, and a window made from the tabs of the last one
extension DebugTests {
    static func installPacked(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "packed": after(1.0) { packedTest(fm) }
        case "session": after(1.0) { sessionTest(fm) }
        default: installPaths(fm, env: env)
        }
    }

    @discardableResult
    private static func shell(_ tool: String, _ args: [String], in folder: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private static func packedTest(_ fm: FileManagerWindowController) {
        let files = FileManager.default, dir = fm.activeTab.path
        guard (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("packed: run it in an empty scratch folder → WRONG"); exit(1) }
        func path(_ n: String) -> String { dir + "/" + n }
        func names() -> [String] { (0..<fm.activeTab.rows.count).compactMap { fm.activeTab.row($0)?.name } }
        func open(_ n: String) { if let i = fm.activeTab.listing?.indexOf(name: n) { fm.open(index: Int(i)) } }
        func text(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
        var real: [String] = [], tries: [Bool] = [], began = 0.0
        func select(_ n: String) { fm.activeTab.selection = [n]; fm.debugPanel.applySelection(); fm.selectionDidChange() }
        func at(_ p: String) -> Bool { fm.activeTab.path == path(p) && !fm.activeTab.loading }

        // Something to look into, packed by the Mac's own tools.
        try? files.createDirectory(atPath: path("src/Trip/Día 1"), withIntermediateDirectories: true)
        files.createFile(atPath: path("src/Trip/notes.txt"), contents: Data("the notes".utf8))
        files.createFile(atPath: path("src/Trip/Día 1/a.txt"), contents: Data(repeating: 65, count: 5000))
        let image = NSImage(size: NSSize(width: 80, height: 60), flipped: false) { NSColor.systemPink.setFill(); $0.fill(); return true }
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            files.createFile(atPath: path("src/Trip/pink.png"), contents: png)
        }
        shell("/usr/bin/ditto", ["-c", "-k", "--keepParent", "Trip", "../trip.zip"], in: path("src"))
        shell("/usr/bin/bsdtar", ["--format", "7zip", "-cf", "../trip.7z", "Trip"], in: path("src"))
        shell("/usr/bin/zip", ["-q", "-P", "sesame", "../../locked.zip", "notes.txt"], in: path("src/Trip"))
        shell("/usr/bin/ditto", ["-c", "-k", "trip.zip", "outer.zip"], in: dir)

        debugOnTimeout = { log("packed: at \(fm.activeTab.path), rows \(names().prefix(5)), selected \(fm.activeTab.selection), tries \(tries), real \(real), sheet \(fm.window?.attachedSheet.map { "\($0)" } ?? "none")") }
        let asked = Packed.opensLikeFolder
        Packed.opensLikeFolder = true
        run([
            ("packed: (the archives are there)", { fm.refresh(nil) }, { names().contains("trip.zip") && names().contains("outer.zip") && !fm.activeTab.loading }),
            ("packed: a double-click opens an archive like a folder", { open("trip.zip") }, { at("trip.zip") && names() == ["Trip"] }),
            ("packed: its folders know their size at once", {}, { (fm.activeTab.row(0).map { $0.sizeKnown && $0.size > 5009 }) == true }),
            ("packed: folders in it open, names with accents are right", { open("Trip") }, { at("trip.zip/Trip") && names() == ["Día 1", "notes.txt", "pink.png"] }),
            ("packed: the path bar leads back out", {}, { fm.debugCrumbs.suffix(2) == ["trip.zip", "Trip"] }),
            ("packed: nothing can be thrown away, renamed or added", {
                select("notes.txt")
                fm.moveToBin(nil); fm.renameItem(nil); fm.newFolder(nil); fm.pasteItems(nil); fm.createZip(nil)
            }, { names().count == 3 && files.fileExists(atPath: path("trip.zip")) && !fm.ops.busy && fm.window?.attachedSheet == nil
                && !fm.validateMenuItem(NSMenuItem(title: "", action: #selector(FileManagerWindowController.moveToBin(_:)), keyEquivalent: "")) }),
            ("packed: a real copy to open, with the right contents, that says it is read-only", {
                Packed.copies(of: [path("trip.zip/Trip/notes.txt")], fm: fm) { real = $0 }
            }, { real.count == 1 && text(real[0]) == "the notes" && !files.isWritableFile(atPath: real[0]) }),
            ("packed: the preview shows a picture in it", {
                if !fm.showPreview { fm.showPreview = true; fm.refreshAll() }
                select("pink.png")
            }, { fm.debugInspector.debugShown?.hasSuffix("/pink.png") == true && fm.debugInspector.debugShown?.hasPrefix(Packed.cache) == true }),
            ("packed: its menu offers to take it out, and nothing that would change it", {}, {
                let t = fm.contextMenu(onItems: true).items.map(\.title)
                return t.contains("Extract “pink.png”") && !t.contains("Move to Trash") && !t.contains("Rename…")
            }),
            ("packed: copied there and pasted in a folder, it is a real file", {
                fm.activeTab.selection = Set(names().filter { $0 != "pink.png" }); fm.debugPanel.applySelection()
                fm.copyItems(nil)
                fm.navigate(to: dir)
                after(0.5) { fm.pasteItems(nil) }
            }, { text(path("notes.txt")) == "the notes" && files.fileExists(atPath: path("Día 1/a.txt")) && !fm.ops.busy
                && fm.activeTab.selection == ["notes.txt", "Día 1"] && files.isWritableFile(atPath: path("notes.txt")) }),
            ("packed: undo takes them away again", { fm.ops.undo() }, { !files.fileExists(atPath: path("notes.txt")) && !files.fileExists(atPath: path("Día 1")) && !fm.ops.busy }),
            ("packed: another app that pastes gets a real file too", {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([Packed.Copied.item(path("trip.7z/Trip/notes.txt"))])
                real = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.map(\.path) ?? []
            }, { real.count == 1 && text(real[0]) == "the notes" && files.isWritableFile(atPath: real[0]) }),
            ("packed: dragged to another app, it is written where it is dropped", {
                let drag = Packed.Dragged(path("trip.7z/Trip/Día 1"), isFolder: true)
                drag.filePromiseProvider(drag, writePromiseTo: URL(fileURLWithPath: path("dropped"))) { real = ["\(String(describing: $0))"] }
            }, { real == ["nil"] && files.fileExists(atPath: path("dropped/a.txt")) }),
            ("packed: an archive in an archive opens too", { fm.navigate(to: path("outer.zip")); after(0.6) { open("trip.zip") } }, {
                fm.activeTab.path.hasPrefix(Packed.cache) && names() == ["Trip"] && fm.debugCrumbs.first == "trip.zip"
            }),
            ("packed: a locked one shows its names, and asks again after a wrong password", {
                fm.navigate(to: path("locked.zip"))
                Packed.debugPassword = { wrong in tries.append(wrong); return wrong ? "sesame" : "guess" }
                after(0.6) { fm.ops.takeOut([path("locked.zip/notes.txt")], into: dir) }
            }, { names() == ["notes.txt"] && tries == [false, true] && text(path("notes.txt")) == "the notes" && !fm.ops.busy }),
            ("packed: changed from outside, the open archive follows", {
                fm.navigate(to: path("trip.zip"))
                after(0.8) { files.createFile(atPath: path("later.txt"), contents: Data("x".utf8)); shell("/usr/bin/zip", ["-q", "trip.zip", "later.txt"], in: dir) }
            }, { at("trip.zip") && names() == ["Trip", "later.txt"] }),
            ("packed: Extract All unpacks it beside itself", { fm.extractAll(nil) }, { text(path("trip/Trip/notes.txt")) == "the notes" && !fm.ops.busy }),
            ("packed: and it is a tab like any other: Back leads out of it", { fm.navigate(to: path("src")); after(0.4) { fm.goBack(nil) } }, { at("trip.zip") }),
            ("packed: (20,000 files in a ZIP)", {
                try? files.createDirectory(atPath: path("many"), withIntermediateDirectories: true)
                for i in 0..<20_000 { files.createFile(atPath: path("many/f\(i).txt"), contents: Data("\(i)".utf8)) }
                shell("/usr/bin/ditto", ["-c", "-k", "--keepParent", "many", "many.zip"], in: dir)
                began = CACurrentMediaTime()
                fm.navigate(to: path("many.zip/many"))
            }, {
                guard at("many.zip/many"), fm.activeTab.rows.count == 20_000 else { return false }
                if began > 0 { log(String(format: "packed: on screen %.0f ms after the click", (CACurrentMediaTime() - began) * 1000)); began = 0 }
                return true
            }),
        ], done: { Packed.opensLikeFolder = asked; Packed.debugPassword = nil; exit(0) })
    }

    private static func sessionTest(_ fm: FileManagerWindowController) {
        let files = FileManager.default, dir = fm.activeTab.path
        guard (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("session: run it in an empty scratch folder → WRONG"); exit(1) }
        func path(_ n: String) -> String { dir + "/" + n }
        for i in 0..<30 { try? files.createDirectory(atPath: path("t\(i)/in"), withIntermediateDirectories: true) }
        func open(_ p: String) { fm.debugOpenTab(p) }
        // The pinned tabs of whoever runs this come along, and are not what is tested.
        let pins = fm.tabs.filter(\.isPinned).count
        var saved = SessionWindow(tabs: [], front: 0), again: FileManagerWindowController?
        func seconds(_ s: SessionWindow) -> Double {
            let t = CACurrentMediaTime()
            let c = FileManagerWindowController(path: nil, restoring: s)
            let took = CACurrentMediaTime() - t
            c.window?.close()
            return took
        }
        run([
            ("session: a closed tab opens again where it was", {
                open(path("t1")); open(path("t2"))
                after(0.4) { fm.navigate(to: path("t2/in")) }
                after(0.9) { fm.close(fm.activeTab); fm.reopenClosedTab(nil) }
            }, { fm.activeTab.path == path("t2/in") && fm.activeTab.back.last == path("t2") && fm.tabs.count == pins + 3 && fm.activeTab.listing != nil }),
            ("session: a window with the same tabs, the same one in front, and Back still leads back", {
                fm.switchTo(fm.tabs[pins + 1])
                saved = fm.session
                again = FileManagerWindowController(path: nil, restoring: saved)
            }, { again?.session == saved && again?.activeTab.path == path("t1") && again?.tabs.last?.back.last == path("t2") }),
            ("session: only the tab in front is read, the others when they are looked at", {}, {
                again?.activeTab.listing != nil && again?.tabs.last?.listing == nil
            }),
            ("session: and then they are", { again.map { $0.switchTo($0.tabs.last!) } }, { again?.activeTab.path == path("t2/in") && again?.activeTab.listing != nil }),
            ("session: a folder that is gone loses its tab, also the one in front", {
                saved.tabs = [.init(path: path("gone")), .init(path: path("t3")), .init(path: path("gone too"))]
                saved.front = pins
                again = FileManagerWindowController(path: nil, restoring: saved)
            }, { again?.activeTab.path == Tab.home && again?.tabs.dropFirst(pins).map(\.path) == [path("t3"), Tab.home] }),
            ("session: split view comes back with both folders", {
                saved = SessionWindow(tabs: [.init(path: path("t4")), .init(path: path("t5"))], front: pins + 1, split: pins)
                again = FileManagerWindowController(path: nil, restoring: saved)
            }, { again?.splitMode == true && again?.session == saved }),
            ("session: thirty tabs open as fast as one", {}, {
                let one = SessionWindow(tabs: [.init(path: path("t0"))], front: pins), all = SessionWindow(tabs: (0..<30).map { .init(path: path("t\($0)")) }, front: pins)
                _ = seconds(one)
                var a: [Double] = [], b: [Double] = []
                for _ in 0..<5 { a.append(seconds(one)); b.append(seconds(all)) }
                log(String(format: "session: 1 tab %.0f ms, 30 tabs %.0f ms", a.sorted()[2] * 1000, b.sorted()[2] * 1000))
                return b.sorted()[2] < a.sorted()[2] + 0.05
            }),
        ], done: { exit(0) })
    }
}
#endif
