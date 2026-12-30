#if DEBUG
import AppKit

/// Test hook, development builds only.
///   folder    a folder in the preview pane shows what is in it, and a click goes there
extension DebugTests {
    static func folderTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "folder"), trip = dir + "/Trip", files = FileManager.default
        for name in ["Trip/Maps/Old", "Empty", "Secret"] { try? files.createDirectory(atPath: dir + "/" + name, withIntermediateDirectories: true) }
        func put(_ name: String, _ text: String = "hello") { files.createFile(atPath: trip + "/" + name, contents: Data(text.utf8)) }
        for i in 1...4 { write(testPicture(300, 200, text: "\(i)"), to: trip + "/photo\(i).png") }
        put("Plan.txt"); put("Costs.csv"); put("song.mp3"); put(".hidden"); put("Maps/city.txt")
        files.createFile(atPath: dir + "/notes.txt", contents: Data("hello".utf8))
        try? files.setAttributes([.posixPermissions: 0], ofItemAtPath: dir + "/Secret")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", trip, dir + "/packed.zip"]
        try? zip.run(); zip.waitUntilExit()
        let wasShown = fm.showPreview
        var pane: PreviewPaneView { fm.debugInspector }
        var inside: FolderPreview { pane.debugFolder }
        func pick(_ name: String) { fm.activeTab.selection = [name]; fm.debugPanel.applySelection(); fm.selectionDidChange() }
        func click(_ name: String) {
            guard let (view, point) = inside.debugPoint(name), let window = view.window else { return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        debugOnTimeout = { log("folder: shows \(pane.debugPreview) \(pane.debugShown ?? "-"), “\(inside.debugSummary)” “\(inside.debugWords)” \(inside.debugNames), tab \(fm.activeTab.path) \(fm.activeTab.selection), fits \(inside.debugFits), size \(inside.frame)")
            if let (view, point) = inside.debugPoint("photo2.png"), let window = view.window {
                let at = view.convert(point, to: nil)
                log("folder: photo2 at \(at), under it \(window.contentView?.superview?.hitTest(at).map { "\(type(of: $0))" } ?? "nothing"), window \(window.frame.size)")
            } }
        run([
            ("folder: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 5 }),
            ("folder: a folder shows what is in it, counted by kind", { if !fm.showPreview { fm.togglePreview(nil) }; pick("Trip") },
             { pane.debugPreview == "folder" && inside.debugSummary == "8 items · 4 pictures, 2 documents, 1 folder, 1 sound" && inside.debugNames.count == 8 && inside.debugFits }),
            ("folder: a file put into it appears by itself", { put("Extra.txt") }, { inside.debugSummary.hasPrefix("9 items · 4 pictures, 3 documents") && inside.debugNames.contains("Extra.txt") }),
            ("folder: hidden files only when they are shown", { fm.toggleHidden(nil) }, { inside.debugNames.contains(".hidden") }),
            ("folder: (hidden again)", { fm.toggleHidden(nil) }, { !inside.debugNames.contains(".hidden") && inside.debugNames.count == 9 }),
            ("folder: an empty one says so", { pick("Empty") }, { inside.debugWords == "This folder is empty" && inside.debugSummary.isEmpty }),
            ("folder: one that may not be read says so", { pick("Secret") }, { inside.debugWords == "FiloFinder may not look into this folder" }),
            ("folder: a file after it is shown as before", { pick("notes.txt") }, { pane.debugPreview == "quicklook" && inside.isHidden && inside.path == nil }),
            ("folder: a click on a file goes to it, in the same tab", { pick("Trip"); after(1) { click("photo2.png") } },
             { fm.activeTab.path == trip && fm.activeTab.selection == ["photo2.png"] && pane.debugPreview == "picture 300x200" && fm.activeTab.back.last == dir }),
            ("folder: and Back leads back", { fm.goBack(nil) }, { fm.activeTab.path == dir && fm.activeTab.rows.count == 5 }),
            ("folder: a click on a folder opens it", { pick("Trip"); after(1) { click("Maps") } }, { fm.activeTab.path == trip + "/Maps" && fm.activeTab.rows.count == 2 }),
            ("folder: a folder in an archive shows what is in it too", { fm.navigate(to: dir + "/packed.zip"); after(1.5) { pick("Trip") } },
             { pane.debugPreview == "folder" && inside.debugNames.count == 8 }),
            ("folder: and a click leads to the file there", { click("Plan.txt") }, { fm.activeTab.path == dir + "/packed.zip/Trip" && fm.activeTab.selection == ["Plan.txt"] }),
            ("folder: (put back)", {
                try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/Secret")
                if fm.showPreview != wasShown { fm.togglePreview(nil) }
            }, { true }),
        ], clipboard: false)
    }
}
#endif
