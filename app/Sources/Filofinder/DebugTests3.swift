#if DEBUG
import AppKit
import CryptoKit

/// Checks for the preview pane's own picture drawing, pasting a copied picture
/// as a file, Mark Up and Transcribe. Run in an empty scratch folder.
///
///   preview     the pane shows a picture as soon as it opens, and again when the file changes
///   text        text found in a file: Show All opens all of it, and a part can be copied
///   gone        a selected file that leaves the folder is no longer counted as selected
///   video       FILOFINDER_VIDEO=<a video file>: its thumbnail in the grid carries a play mark
///   autopreview one click on a picture or video opens the preview pane; not for several items, not once closed by hand
///   clipboard   a copied picture, link or text becomes a file; a picture file is copied as PNG or JPEG
///   markup      marks are drawn into the copied and the saved picture; the original stays
///   textsearch  words inside text files, a PDF, an RTF and a Word file are found, and the panel says what it searches
///   textspeed   FILOFINDER_WORDS=<words>: how long looking inside the files of the open folder takes
///   work        the card over the files: progress, Cancel and Undo for the Trash, deleting, zipping and unzipping
///   transcribe  FILOFINDER_SPEECH=<a spoken English .aiff> becomes text and subtitles
extension DebugTests {
    static func installNew(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "preview": after(1.0) { previewTest(fm) }
        case "text": after(1.0) { textTest(fm) }
        case "gone": after(1.0) { goneTest(fm) }
        case "video": after(1.0) { videoTest(fm, video: env["FILOFINDER_VIDEO"] ?? "") }
        case "autopreview": after(1.0) { autoPreviewTest(fm) }
        case "clipboard": after(1.0) { clipboardTest(fm) }
        case "markup": after(1.0) { markupTest(fm) }
        case "work": after(1.0) { workTest(fm) }
        case "textspeed": after(8.0) { textSpeed(fm, words: env["FILOFINDER_WORDS"] ?? "invoice") }
        case "textsearch": after(1.0) { textSearchTest(fm) }
        case "transcribe": after(1.0) { transcribeTest(fm, speech: env["FILOFINDER_SPEECH"] ?? "") }
        default: break
        }
    }

    /// Run in an empty scratch folder. Its own files go to the Trash and come back, or are deleted.
    private static func workTest(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default, card = fm.workCard
        guard dir != Tab.home, (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("work: needs an empty scratch folder → WRONG"); exit(1) }
        func path(_ n: String) -> String { dir + "/" + n }
        func there(_ n: String) -> Bool { files.fileExists(atPath: path(n)) }
        func ls() -> [String] { ((try? files.contentsOfDirectory(atPath: dir)) ?? []).sorted() }
        func press(_ title: String) { fm.window?.attachedSheet?.contentView.map { v in
            func walk(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            walk(v).first { $0.title == title }?.performClick(nil)
        } }
        let three = ["ff-one.mov", "ff-two.mov", "ff-three.mov"]
        for n in three { files.createFile(atPath: path(n), contents: Data(repeating: 7, count: 3_000_000)) }
        // Hard to pack, so zipping it takes a moment.
        var noise = Data(count: 160_000_000)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        files.createFile(atPath: path("ff-noise.bin"), contents: noise)
        for i in 0..<400 { try? files.createDirectory(atPath: path("ff-many/\(i % 20)"), withIntermediateDirectories: true); files.createFile(atPath: path("ff-many/\(i % 20)/\(i)"), contents: Data("x".utf8)) }
        var fractions: [Double] = []
        let watch = Timer(timeInterval: 0.03, repeats: true) { _ in if let f = card.debugFraction { fractions.append(f) } }
        RunLoop.main.add(watch, forMode: .common)
        run([
            ("work: (the files are listed)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 5 }),
            ("work: moving to the Trash shows at once in the list, and on the card with Cancel", { FileOps.debugSlow = 0.8; fm.ops.performMoveToTrash(three.map(path)) }, {
                card.isOut && card.debugText.title == "Moving 3 items to the Trash" && card.debugText.detail.contains("of 3 · ff-") && card.debugKeys == ["Cancel"]
                    && fm.debugPanel.debugLeaving.count == 3
            }),
            ("work: when it is through the card says so and offers Undo", {}, { !fm.ops.busy && card.isOut && card.debugText.title == "Moved 3 items to the Trash" && card.debugKeys == ["Undo"] && three.allSatisfy { !there($0) } }),
            ("work: Undo on the card puts them back, no longer marked", { FileOps.debugSlow = 0; card.undoIt() }, { !fm.ops.busy && three.allSatisfy(there) && fm.activeTab.rows.count == 5 && fm.debugPanel.debugLeaving.isEmpty }),
            ("work: Cancel stops after the one it is at", { FileOps.debugSlow = 0.7; fm.ops.performMoveToTrash(three.map(path)); after(0.35) { card.cancel() } }, {
                !fm.ops.busy && card.debugText.title == "Moved “ff-one.mov” to the Trash" && card.debugKeys == ["Undo"] && !there("ff-one.mov") && there("ff-two.mov") && fm.debugPanel.debugLeaving.isEmpty
            }),
            ("work: (put back)", { FileOps.debugSlow = 0; card.undoIt() }, { !fm.ops.busy && three.allSatisfy(there) }),
            ("work: one file says its size", { FileOps.debugSlow = 0.6; fm.ops.performMoveToTrash([path("ff-two.mov")]) }, { card.isOut && card.debugText.title == "Moving “ff-two.mov” to the Trash" && card.debugText.detail == "3 MB" && card.debugFraction == nil }),
            ("work: (put back)", {}, { !fm.ops.busy && card.debugKeys == ["Undo"] }),
            ("work: (put back)", { FileOps.debugSlow = 0; card.undoIt() }, { !fm.ops.busy && there("ff-two.mov") }),
            ("work: in the list view the leaving row is marked too", { fm.setListView(nil); FileOps.debugSlow = 0.6; fm.ops.performMoveToTrash([path("ff-one.mov")]) }, { fm.debugPanel.debugLeaving == ["ff-one.mov"] }),
            ("work: (put back)", {}, { !fm.ops.busy && card.debugKeys == ["Undo"] }),
            ("work: (put back)", { FileOps.debugSlow = 0; card.undoIt(); fm.setGridView(nil) }, { !fm.ops.busy && there("ff-one.mov") }),
            ("work: zipping fills the bar bit by bit", { fractions = []; Work.debugSlow = 0.25; fm.ops.compress([path("ff-noise.bin")], into: dir) }, {
                !fm.ops.busy && there("ff-noise.bin.zip") && fractions.filter { $0 > 0.02 && $0 < 0.98 }.count > 3 && fractions == fractions.sorted()
            }),
            ("work: Cancel leaves no half-made zip", { fm.ops.compress([path("ff-noise.bin")], into: dir); after(0.4) { card.cancel() } }, {
                !fm.ops.busy && card.debugText.title.hasPrefix("Compressing was stopped") && ls().filter { $0.contains("zip") } == ["ff-noise.bin.zip"]
            }),
            ("work: unzipping gives the same file back", { Work.debugSlow = 0; fm.ops.extract(path("ff-noise.bin.zip")) }, {
                !fm.ops.busy && files.contents(atPath: path("ff-noise 2.bin/ff-noise.bin")) == noise
            }),
            ("work: something short only says it is done", { fm.ops.duplicate([path("ff-one.mov")]) }, { !fm.ops.busy && ls().contains("ff-one 2.mov") }),
            ("work: deleting for good asks first", { fm.ops.deletePermanently([path("ff-many")]) }, { fm.window?.attachedSheet != nil && there("ff-many") }),
            ("work: and then deletes all of it", { press("Delete") }, { !fm.ops.busy && !there("ff-many") }),
        ], done: {
            for n in ls() where n.hasPrefix("ff-") { try? files.removeItem(atPath: path(n)) }
            exit(0)
        })
    }

    private static func textSpeed(_ fm: FileManagerWindowController, words: String) {
        let panel = fm.searchPanel, began = CFAbsoluteTimeGetCurrent()
        var first = 0.0, slowest = 0.0, slowestAt = 0.0, last = began
        fm.showTextSearch(nil)
        panel.setText(words)
        // How long the main thread is ever kept busy: this timer should come round every 5 ms.
        Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            if now - last > slowest { slowest = now - last; slowestAt = last - began }
            last = now
            if first == 0, !panel.debugRows.isEmpty { first = now - began }
            guard !panel.debugBusy, let o = panel.debugOutcome else { return }
            log(String(format: "textspeed: %d files have it, %d read, %d cloud, %d unreadable, %d too long · first rows %.2f s after typing · read in %.2f s · longest pause of the window %.0f ms, at %.2f s",
                       panel.debugRows.count, o.read, o.inCloud, o.unreadable, o.tooLong, first, o.seconds, slowest * 1000, slowestAt))
            exit(0)
        }
    }

    /// Run in an empty scratch folder.
    private static func textSearchTest(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default, panel = fm.searchPanel
        guard dir != Tab.home, (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("textsearch: needs an empty scratch folder → WRONG"); exit(1) }
        try? files.createDirectory(atPath: dir + "/Trip/Papers", withIntermediateDirectories: true)
        try? "Plan\nThe tram leaves at nine.\nTram again.\n".write(toFile: dir + "/Trip/plan.txt", atomically: true, encoding: .utf8)
        try? "nothing here".write(toFile: dir + "/Tram tickets.txt", atomically: true, encoding: .utf8)
        try? "the tram".write(toFile: dir + "/.secret", atomically: true, encoding: .utf8)
        let words = NSAttributedString(string: "A ride on the yellow tram\nin Lisbon", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let all = NSRange(location: 0, length: words.length)
        for (name, type) in [("letter.rtf", NSAttributedString.DocumentType.rtf), ("old.doc", .docFormat), ("new.docx", .officeOpenXML)] {
            files.createFile(atPath: dir + "/Trip/Papers/" + name, contents: try? words.data(from: all, documentAttributes: [.documentType: type]))
        }
        // Two pages: the words are on the second.
        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let ctx = CGContext(consumer: CGDataConsumer(data: pdf)!, mediaBox: &box, nil)!
        for text in ["Cover", "Fare for one tram ride"] {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            (text as NSString).draw(at: NSPoint(x: 40, y: 150), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
            ctx.endPDFPage()
        }
        ctx.closePDF()
        files.createFile(atPath: dir + "/fares.pdf", contents: pdf as Data)
        let folder = (dir as NSString).lastPathComponent
        func names() -> [String] { panel.debugRows.map(\.name).sorted() }
        run([
            ("textsearch: ⇧⌘F says it looks inside files, and in which folder", { fm.showTextSearch(nil) },
             { !panel.isHidden && panel.debugPlaceholder == "Find text inside files in “\(folder)”" && Array(panel.debugScopes.prefix(2)) == ["In “\(folder)”", "In Your Home Folder"] }),
            ("textsearch: one letter is not searched for", { panel.setText("t") }, { !panel.debugBusy && panel.debugMessage.hasPrefix("Type words") }),
            ("textsearch: finds text, PDF, RTF, old and new Word files, not names or hidden files", { panel.setText("TRAM") },
             { !panel.debugBusy && names() == ["fares.pdf", "letter.rtf", "new.docx", "old.doc", "plan.txt"] }),
            ("textsearch: a text file says the line and how often", {}, {
                let hit = panel.debugHit("plan.txt")
                return hit?.place == "Line 2" && hit?.match.count == 2 && hit?.match.before == "The " && hit?.match.hit == "tram" }),
            ("textsearch: a PDF says the page", {}, { panel.debugHit("fares.pdf")?.place == "Page 2" }),
            ("textsearch: words that run over a line end are found in documents", { panel.setText("tram in lisbon") },
             { !panel.debugBusy && names() == ["letter.rtf", "new.docx", "old.doc"] }),
            ("textsearch: nothing found offers to search names", { panel.setText("tickets") },
             { !panel.debugBusy && names().isEmpty && panel.debugMessage == "“tickets” is not inside any file in “\(folder)”" }),
            ("textsearch: the offer switches to names and keeps what was typed", { panel.debugOffer() }, { panel.mode == .search && panel.debugPlaceholder == "Find by name or paste a path, everywhere" }),
            ("textsearch: Tab goes to text in files, and back", { panel.debugTab(); panel.debugTab(true) }, { panel.mode == .search }),
            ("textsearch: typing quickly shows only the last search", { panel.setMode(.text); for t in ["ye", "yel", "yellow", "nine"] { panel.setText(t) } },
             { !panel.debugBusy && names() == ["plan.txt"] }),
            ("textsearch: Show in Folder selects the file", { panel.showInFolder() },
             { panel.isHidden && fm.activeTab.path == dir + "/Trip" && fm.activeTab.selection == ["plan.txt"] }),
        ])
    }

    /// A white picture with a line of black text, exactly `width` × `height` pixels.
    static func testPicture(_ width: Int, _ height: Int, text: String = "") -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (text as NSString).draw(at: NSPoint(x: 30, y: CGFloat(height) / 2), withAttributes: [.font: NSFont.systemFont(ofSize: 30, weight: .medium), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    static func write(_ image: CGImage, to path: String, format: String = "png") {
        FileManager.default.createFile(atPath: path, contents: ImageClipboard.data(image, format: format))
    }

    static func pixels(_ path: String) -> String {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return "unreadable" }
        return "\(i.width)x\(i.height) \(CGImageSourceGetType(s) as String? ?? "")"
    }

    /// Red, green, blue (0–255) of the pixel at `x`, `y` from the top left.
    static func colour(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
        return [Int(px[0]), Int(px[1]), Int(px[2])]
    }

    private static func select(_ fm: FileManagerWindowController, _ name: String) {
        fm.activeTab.selection = [name]
        fm.debugPanel.applySelection()
        fm.selectionDidChange()
    }

    static func emptyFolder(_ fm: FileManagerWindowController, _ test: String) -> String {
        let dir = fm.activeTab.path
        guard ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty else { log("\(test): needs an empty folder → WRONG"); exit(1) }
        return dir
    }

    // MARK: preview

    private static func previewTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "preview")
        write(testPicture(600, 300, text: "First"), to: dir + "/shot.png")
        FileManager.default.createFile(atPath: dir + "/notes.txt", contents: Data("hello".utf8))
        FileManager.default.createFile(atPath: dir + "/broken.png", contents: Data("not a picture".utf8))
        let wasShown = fm.showPreview
        if wasShown { fm.togglePreview(nil) }
        var pane: PreviewPaneView { fm.debugInspector }
        var tall: CGFloat = 0
        /// Drags the line under the preview, as the mouse does.
        func drag(_ down: CGFloat) {
            guard let window = pane.window else { return }
            let grip = pane.debugGrip, at = grip.convert(NSPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType, _ y: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: at.x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            window.sendEvent(event(.leftMouseDown, at.y))
            for step in 1...4 { window.sendEvent(event(.leftMouseDragged, at.y - down * CGFloat(step) / 4)) }
            window.sendEvent(event(.leftMouseUp, at.y - down))
        }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 2 }
        /// The one command of the menu bar with these keys; none if two of them share the keys.
        func shortcut(_ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem? {
            func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            let found = NSApp.mainMenu.map(all)?.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == mods } ?? []
            return found.count == 1 ? found[0] : nil
        }
        check("preview: ⌘P is the preview pane, ⌥⌘P finds in this folder", shortcut("p", [.command])?.action == #selector(FileManagerWindowController.togglePreview(_:))
            && shortcut("p", [.command, .option])?.action == #selector(FileManagerWindowController.showFolderSearch(_:)))
        debugOnTimeout = { log("preview: height \(pane.debugPreviewHeight) of \(pane.frame.height), before \(tall)"); log("preview: shows \(pane.debugPreview), hidden \(pane.isHidden), frame \(pane.frame), selection \(fm.activeTab.selection)") }
        run([
            ("preview: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 3 }),
            ("preview: opened on a picture that is already selected, it shows the picture at once", {
                select(fm, "shot.png")
                fm.togglePreview(nil)
            }, { pane.debugPreview == "picture 600x300" }),
            ("preview: the same name with a new picture inside is drawn again", { write(testPicture(400, 500, text: "Second"), to: dir + "/shot.png") },
             { pane.debugPreview == "picture 400x500" }),
            ("preview: other files go to Quick Look, once the pane has a size", { select(fm, "notes.txt") }, { pane.debugPreview == "quicklook" && pane.frame.width > 100 }),
            ("preview: (split view hides the pane)", { fm.toggleSplit(nil) }, { pane.isHidden }),
            ("preview: and there ⌘P does nothing", {}, { shortcut("p", [.command]).map { !fm.validateMenuItem($0) } == true }),
            ("preview: back from split view it still shows the file", { fm.toggleSplit(nil) }, { !pane.isHidden && pane.debugPreview == "quicklook" }),
            ("preview: closed and opened again on the file, Quick Look is handed it once the pane is back", { fm.togglePreview(nil); fm.togglePreview(nil) },
             { pane.debugPreview == "quicklook" }),
            ("preview: a picture that cannot be decoded falls back to Quick Look", { select(fm, "broken.png") }, { pane.debugPreview == "quicklook" }),
            ("preview: and a good picture after it is drawn here again", { select(fm, "shot.png") }, { pane.debugPreview == "picture 400x500" }),
            ("preview: the line under it makes it taller", { tall = pane.debugPreviewHeight; drag(90) }, { near(pane.debugPreviewHeight, tall + 90) }),
            ("preview: a document has a height of its own", { select(fm, "notes.txt") }, { near(pane.debugPreviewHeight, pane.frame.height * 0.62) }),
            ("preview: dragged far, the file's name and buttons stay in reach", { drag(2000) }, { near(pane.debugPreviewHeight, pane.frame.height - 200) }),
            ("preview: and the other way the preview does not vanish", { drag(-2000) }, { near(pane.debugPreviewHeight, 110) }),
            ("preview: the picture is as tall as it was left", { select(fm, "shot.png") }, { near(pane.debugPreviewHeight, tall + 90) }),
            ("preview: also after the pane was closed", { fm.togglePreview(nil); fm.togglePreview(nil) }, { near(pane.debugPreviewHeight, tall + 90) }),
            ("preview: a double-click puts it back", { pane.debugGrip.onReset(); select(fm, "notes.txt"); after(0.3) { pane.debugGrip.onReset(); select(fm, "shot.png") } }, { near(pane.debugPreviewHeight, tall) }),
            ("preview: nothing selected says so", { fm.activeTab.selection = []; fm.debugPanel.applySelection(); fm.selectionDidChange() }, { pane.debugPreview == "none" }),
            ("preview: (put back)", { if fm.showPreview != wasShown { fm.togglePreview(nil) } }, { true }),
        ], clipboard: false)
    }

    // MARK: text

    private static func textTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "text")
        // PDFs that carry their text: read without the text recogniser.
        func pdf(_ name: String, lines: Int) {
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let ctx = CGContext(URL(fileURLWithPath: dir + "/" + name) as CFURL, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            for n in 1...lines {
                ("Line number \(n) of the letter" as NSString).draw(at: NSPoint(x: 60, y: 760 - CGFloat(n) * 40),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
        }
        pdf("one.pdf", lines: 1)
        pdf("letter.pdf", lines: 9)
        if !fm.showPreview { fm.togglePreview(nil) }
        var pane: PreviewPaneView { fm.debugInspector }
        pane.followsSelection = false
        debugOnTimeout = { log("text: lines \(pane.inspection.text.count), link \(pane.debugShowAll), all \(FullTextPopover.current.map { "\($0.shownText.count) sel '\($0.selectedText)'" } ?? "nil"), board \(NSPasteboard.general.string(forType: .string) ?? "nil")") }
        run([
            ("text: a file with a line of text has no Show All", { pane.show(paths: [dir + "/one.pdf"]) }, { pane.inspection.text.count == 1 && !pane.debugShowAll }),
            ("text: a file with a lot of text offers Show All", { pane.show(paths: [dir + "/letter.pdf"]) }, { pane.inspection.text.count == 9 && pane.debugShowAll }),
            ("text: Show All holds every line, and a selected part copies alone", { pane.showAllText(nil) }, {
                guard let all = FullTextPopover.current, all.isViewLoaded, all.view.window != nil, all.shownText == pane.inspection.text.joined(separator: "\n") else { return false }
                let last = (all.shownText as NSString).range(of: pane.inspection.text[8])
                all.select(last)
                all.copySelection()
                return NSPasteboard.general.string(forType: .string) == pane.inspection.text[8]
            }),
        ], done: { if ProcessInfo.processInfo.environment["FILOFINDER_SNAPSHOT"] == nil { exit(0) } })
    }

    // MARK: gone

    private static func goneTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "gone")
        for name in ["keep.txt", "leave.txt"] { FileManager.default.createFile(atPath: dir + "/" + name, contents: Data("hello".utf8)) }
        debugOnTimeout = { log("gone: rows \(fm.activeTab.rows.count), selection \(fm.activeTab.selection), chip \(fm.debugSelectedText ?? "hidden")") }
        run([
            ("gone: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 2 }),
            ("gone: a selected file is counted", { select(fm, "leave.txt") }, { fm.debugSelectedText == "1 selected" }),
            ("gone: when it leaves the folder, nothing is selected any more", { try? FileManager.default.removeItem(atPath: dir + "/leave.txt"); fm.refresh(nil) },
             { fm.activeTab.rows.count == 1 && fm.activeTab.selection.isEmpty && fm.debugSelectedText == nil }),
        ])
    }

    // MARK: video

    private static func videoTest(_ fm: FileManagerWindowController, video: String) {
        let dir = emptyFolder(fm, "video")
        guard FileManager.default.fileExists(atPath: video) else { log("video: needs FILOFINDER_VIDEO=<a video file> → WRONG"); exit(1) }
        let clip = "clip." + (video as NSString).pathExtension
        try? FileManager.default.copyItem(atPath: video, toPath: dir + "/" + clip)
        write(testPicture(600, 300, text: "Picture"), to: dir + "/shot.png")
        func tiles() -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: fm.debugPanel.grid.visibleItems().compactMap { $0 as? GridTile }.map { (($0.path as NSString).lastPathComponent, $0.debugPlayMark) })
        }
        func tile(_ name: String) -> GridTile? { fm.debugPanel.grid.visibleItems().compactMap { $0 as? GridTile }.first { $0.path.hasSuffix("/" + name) } }
        let wasShown = fm.showPreview
        var paused = -1.0, steady = 0, before = 2.0
        _ = paused
        debugOnTimeout = { log("video: playback \(String(describing: tile(clip)?.debugPlayback)), tiles \(tiles()), preview \(fm.showPreview) \(fm.debugInspector.debugPreview), started \(fm.debugInspector.startedPlaying ?? "nothing"), selection \(fm.activeTab.selection)") }
        // For a picture of the ring (FILOFINDER_SNAPSHOT), stop while the video is playing.
        let snapshot = ProcessInfo.processInfo.environment["FILOFINDER_SNAPSHOT"] != nil
        let steps: [(String, () -> Void, () -> Bool)] = [
            ("video: (the folder lists its files, as icons)", { fm.setGridView(nil); fm.refresh(nil) }, { fm.activeTab.rows.count == 2 && tiles().count == 2 }),
            ("video: a video's thumbnail carries a play mark, a picture's does not", { if fm.showPreview { fm.togglePreview(nil) } }, { tiles() == [clip: true, "shot.png": false] }),
            ("video: the mark is in the middle of the thumbnail", {}, { tile(clip)?.debugPlayMarkCentred == true }),
            ("video: a click on it opens the preview pane on the video and starts it", { tile(clip)?.debugClickPlay() }, {
                fm.showPreview && fm.activeTab.selection == [clip] && fm.debugInspector.debugPreview == "video" && fm.debugInspector.startedPlaying == dir + "/" + clip
            }),
            ("video: it plays, and the ring on its thumbnail fills as it goes", {}, { (tile(clip)?.debugPlayback).map { $0.0 > 0.15 && $0.1 } ?? false }),
            ("video: a second click pauses it where it is", { tile(clip)?.debugClickPlay(); paused = tile(clip)?.debugPlayback.0 ?? -1 }, {
                guard let now = tile(clip)?.debugPlayback, !now.1, now.0 > 0.15 else { return false }
                steady += 1
                return steady > 8 && abs(now.0 - (fm.playback(for: dir + "/" + clip)?.fraction ?? -1)) < 0.01
            }),
            ("video: a third click goes on from there", { before = tile(clip)?.debugPlayback.0 ?? 2; tile(clip)?.debugClickPlay() }, { (tile(clip)?.debugPlayback).map { $0.1 && $0.0 > before } ?? false }),
            ("video: Zoom fills the pane with the video, and again shows all of it", { fm.debugInspector.debugVideo.toggleZoom() }, {
                let v = fm.debugInspector.debugVideo
                guard v.zoomed, v.debugGravity == "fill" else { return false }
                v.toggleZoom()
                return !v.zoomed && v.debugGravity == "fit"
            }),
            ("video: the sound goes off and on", { fm.debugInspector.debugVideo.toggleMute() }, {
                let v = fm.debugInspector.debugVideo
                guard v.debugMuted else { return false }
                v.toggleMute()
                return !v.debugMuted
            }),
            ("video: the slider moves the video", { fm.debugInspector.debugVideo.debugSeek(0.5) }, { abs((fm.playback(for: dir + "/" + clip)?.fraction ?? 0) - 0.5) < 0.2 }),
            ("video: another file selected, the mark is plain again", { select(fm, "shot.png") }, { (tile(clip)?.debugPlayback).map { $0.0 == 0 && !$0.1 } ?? false }),
            ("video: (put back)", { if fm.showPreview != wasShown { fm.togglePreview(nil) } }, { true }),
        ]
        run(snapshot ? Array(steps.prefix(5)) : steps, done: { if !snapshot { exit(0) } })
    }

    // MARK: autopreview

    private static func autoPreviewTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "autopreview")
        write(testPicture(600, 300, text: "One"), to: dir + "/one.png")
        write(testPicture(600, 300, text: "Two"), to: dir + "/two.png")
        FileManager.default.createFile(atPath: dir + "/notes.txt", contents: Data("hello".utf8))
        let wasShown = fm.showPreview, wasEnabled = AutoPreview.enabled, wasDismissals = AutoPreview.dismissals
        if wasShown { fm.togglePreview(nil) }
        AutoPreview.closedByHand = false
        AutoPreview.dismissals = 0
        AutoPreview.enabled = true
        var waited = 0
        func click(_ names: Set<String>) {
            fm.activeTab.selection = names
            fm.debugPanel.applySelection()
            fm.considerAutoPreview(clicked: true, after: 0.2)
            waited = 0
        }
        /// True once enough time has passed for the pane to have opened, had it been going to.
        func stillClosed() -> Bool { waited += 1; return waited > 8 && !fm.showPreview }
        debugOnTimeout = { log("autopreview: shown \(fm.showPreview), selection \(fm.activeTab.selection), byHand \(AutoPreview.closedByHand), enabled \(AutoPreview.enabled)") }
        run([
            ("autopreview: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 3 }),
            ("autopreview: a click on a text file leaves the pane closed", { click(["notes.txt"]) }, stillClosed),
            ("autopreview: two pictures selected leave it closed", { click(["one.png", "two.png"]) }, stillClosed),
            ("autopreview: a selection made without a click leaves it closed", { select(fm, "one.png"); waited = 0 }, stillClosed),
            ("autopreview: with a file selected and the pane closed, a Preview tab is at the edge", {}, { fm.debugPreviewTab }),
            ("autopreview: one click on a picture opens it, on that picture, and the tab goes", { click(["one.png"]) },
             { fm.showPreview && fm.debugInspector.debugPreview == "picture 600x300" && !fm.debugPreviewTab }),
            ("autopreview: closed by hand, the next click leaves it closed", { fm.togglePreview(nil); click(["two.png"]) },
             { stillClosed() && AutoPreview.dismissals == 1 && fm.debugPreviewTab }),
            ("autopreview: the Preview tab opens it", { fm.openPreview() }, { fm.showPreview && !fm.debugPreviewTab }),
            ("autopreview: closing a pane that was asked for is not counted", { fm.togglePreview(nil) }, { !fm.showPreview && AutoPreview.dismissals == 1 }),
            ("autopreview: closed by hand three times, it switches itself off", {
                for _ in 0..<2 {
                    AutoPreview.closedByHand = false
                    AutoPreview.openedByItself = true
                    fm.togglePreview(nil) // (opened, as a click would)
                    AutoPreview.openedByItself = true
                    fm.togglePreview(nil)
                }
            }, { !fm.showPreview && AutoPreview.dismissals == 3 && !AutoPreview.enabled }),
            ("autopreview: switched off in Settings, a click leaves it closed", { AutoPreview.closedByHand = false; AutoPreview.enabled = false; click(["one.png"]) }, stillClosed),
            ("autopreview: (put back)", { AutoPreview.enabled = wasEnabled; AutoPreview.dismissals = wasDismissals; AutoPreview.closedByHand = false; if fm.showPreview != wasShown { fm.togglePreview(nil) }; AutoPreview.closedByHand = false }, { true }),
        ], clipboard: false)
    }

    // MARK: clipboard

    private static func clipboardTest(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = emptyFolder(fm, "clipboard")
        func ls() -> [String] { ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func first(_ prefix: String, _ ext: String) -> String? { ls().first { $0.hasPrefix(prefix) && $0.hasSuffix(ext) } }
        let pb = NSPasteboard.general
        let card = fm.clipboardCard
        var atOnce = false
        func mouse(_ type: NSEvent.EventType, at p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: fm.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        func send(_ e: NSEvent?) { if let e { NSApp.sendEvent(e) } }
        var out: Bool { card.isShown && !card.isHidden && !card.isChip && card.frame.width > 250 }
        var aside: Bool { card.isChip && !card.isHidden && abs(card.frame.width - ClipboardCard.chipSide) < 1 && abs(card.frame.height - ClipboardCard.chipSide) < 1
            && card.frame.maxX > (card.superview?.bounds.width ?? 0) * 0.5 }
        var idle: Bool { Transfers.shared.active.isEmpty && !fm.ops.busy }
        debugOnTimeout = { log("clipboard: card shown \(fm.clipboardCard.isShown) hidden \(fm.clipboardCard.isHidden) chip \(fm.clipboardCard.isChip) frame \(fm.clipboardCard.frame), unexplained \(MainMenu.unexplainedAtBuild) files \(ls().map { "\($0) \(pixels(dir + "/" + $0))" }), kind \(String(describing: fm.ops.looseKind)), types \(pb.types ?? [])") }
        run([
            ("clipboard: a copied picture can be pasted", {
                pb.clearContents()
                pb.setData(ImageClipboard.data(testPicture(300, 200), format: "png"), forType: .png)
            }, { fm.ops.looseKind == .picture && fm.ops.canPaste }),
            ("clipboard: it is offered over the file area, to save or mark up", { fm.clipboardCard.check() },
             { fm.clipboardCard.isShown && !fm.clipboardCard.isHidden && !fm.clipboardCard.isChip && fm.clipboardCard.frame.height > 50 && fm.clipboardCard.frame.width > 250 }),
            ("clipboard: a click on the card itself leaves it there", { mouse(.leftMouseDown, at: card.convert(NSPoint(x: 20, y: 20), to: nil)).map(card.noticed) }, { out }),
            ("clipboard: a click anywhere else sends it to the corner, as the icon", { send(mouse(.leftMouseDown, at: NSPoint(x: 5, y: 5))); send(mouse(.leftMouseUp, at: NSPoint(x: 5, y: 5))) }, { aside }),
            ("clipboard: other things done leave it there", { fm.refresh(nil); fm.setListView(nil); fm.setGridView(nil); card.check() }, { aside }),
            ("clipboard: a click on the icon brings it out again", { mouse(.leftMouseDown, at: .zero).map(card.mouseDown) }, { out }),
            ("clipboard: its cross only puts it aside", { card.debugCross() }, { aside }),
            ("clipboard: in the corner it is the logo and nothing round it", {}, { card.debugOnlyLogo }),
            ("clipboard: (out once more)", { mouse(.leftMouseDown, at: .zero).map(card.mouseDown) }, { out }),
            ("clipboard: a key sends it back too", {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: fm.window?.windowNumber ?? 0, context: nil,
                                 characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125).map(card.noticed)
            }, { aside }),
            ("clipboard: every item in the menu bar says what it does", {}, { MainMenu.unexplainedAtBuild == [] && NSApp.mainMenu?.item(withTitle: "Edit")?.submenu?.item(withTitle: "Paste")?.toolTip != nil }),
            ("clipboard: Paste makes a PNG file of it, and selects it", { fm.pasteItems(nil) },
             { idle && first("Pasted Image", ".png").map { pixels(dir + "/" + $0) == "300x200 public.png" && fm.activeTab.selection == [$0] } == true }),
            ("clipboard: Undo takes the file away again", { fm.ops.undo() }, { idle && ls().isEmpty }),
            ("clipboard: Paste Picture As JPEG makes a JPEG", { fm.ops.pasteLoose(into: dir, format: "jpeg") },
             { idle && first("Pasted Image", ".jpg").map { pixels(dir + "/" + $0) == "300x200 public.jpeg" } == true }),
            ("clipboard: a copied web address becomes a link file", { pb.clearContents(); pb.setString("https://www.example.org/page?x=1", forType: .string); fm.pasteItems(nil) }, {
                guard idle, let data = fmgr.contents(atPath: dir + "/example.org.webloc"),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] else { return false }
                return plist["URL"] == "https://www.example.org/page?x=1"
            }),
            ("clipboard: copied text becomes a text file", { pb.clearContents(); pb.setString("two words\nand a line", forType: .string); fm.pasteItems(nil) },
             { idle && first("Pasted Text", ".txt").flatMap { try? String(contentsOfFile: dir + "/" + $0, encoding: .utf8) } == "two words\nand a line" }),
            ("clipboard: another copied file is pasted as a file, and the offer goes away", {
                guard let txt = first("Pasted Text", ".txt") else { return }
                fm.ops.copy([dir + "/" + txt])
            }, { fm.ops.looseKind == nil && fm.ops.canPaste && !card.isShown }),
            ("clipboard: a copied JPEG file is the picture itself, byte for byte, and the card is there at once", {
                write(testPicture(640, 360, text: "Photo"), to: dir + "/photo.jpg", format: "jpeg")
                fm.ops.copy([dir + "/photo.jpg"])
                atOnce = out && pb.types?.first == ImageClipboard.jpegType
            }, { atOnce && pb.data(forType: ImageClipboard.jpegType) == fmgr.contents(atPath: dir + "/photo.jpg") && fm.ops.holdsPicture }),
            ("clipboard: apps that want PNG or TIFF get that, and folders get the file", {}, {
                func size(_ t: NSPasteboard.PasteboardType) -> Int { pb.data(forType: t).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide ?? 0 }
                let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                return size(.png) == 640 && size(.tiff) == 640 && urls?.map(\.lastPathComponent) == ["photo.jpg"] && pb.string(forType: .string) == nil
            }),
            ("clipboard: Paste still copies the file", { fm.pasteItems(nil) }, {
                idle && ls().filter { $0.hasPrefix("photo") }.count == 2 && ls().filter { $0.hasPrefix("photo") }.allSatisfy { fmgr.contents(atPath: dir + "/" + $0) == fmgr.contents(atPath: dir + "/photo.jpg") }
            }),
            ("clipboard: from the card it is saved in another format under its own name", { fm.ops.pasteLoose(into: dir, format: "png") }, { idle && pixels(dir + "/photo.png") == "640x360 public.png" }),
            ("clipboard: a cut picture is only moved, and nothing is offered", { fm.ops.cut([dir + "/photo.png"]) }, { !card.isShown && !fm.ops.holdsPicture && fm.ops.cutPaths == [dir + "/photo.png"] && !ImageClipboard.hasImage }),
            ("clipboard: two pictures are copied as two files", { fm.ops.copy([dir + "/photo.png", dir + "/photo.jpg"]) }, { !card.isShown && fm.ops.pendingCount == 2 && !ImageClipboard.hasImage }),
            ("clipboard: a picture file copied in Finder is offered too", { pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: dir + "/photo.jpg") as NSURL]); card.check() }, { out && ImageClipboard.read()?.format == "jpeg" }),
            ("clipboard: Copy Picture As HEIC", { fm.copyPicture(dir + "/photo.jpg", format: "heic") }, {
                pb.types?.first == ImageClipboard.heicType && ImageClipboard.read()?.format == "heic" && ImageClipboard.read()?.image.width == 640 && out
            }),
            ("clipboard: and Paste then makes a HEIC", { fm.pasteItems(nil) }, { idle && first("Pasted Image", ".heic").map { pixels(dir + "/" + $0) == "640x360 public.heic" } == true }),
            ("clipboard: a JPEG copied as JPEG loses nothing", { fm.copyPicture(dir + "/photo.jpg", format: "jpeg") }, { pb.types?.first == ImageClipboard.jpegType && pb.data(forType: ImageClipboard.jpegType) == fmgr.contents(atPath: dir + "/photo.jpg") }),
            ("clipboard: Copy Picture As JPEG puts the picture itself on the clipboard", {
                write(testPicture(640, 360), to: dir + "/photo.png")
                fm.copyPicture(dir + "/photo.png", format: "jpeg")
            }, {
                guard pb.types?.first == ImageClipboard.jpegType, let data = pb.data(forType: ImageClipboard.jpegType),
                      let s = CGImageSourceCreateWithData(data as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return false }
                return (CGImageSourceGetType(s) as String?) == "public.jpeg" && i.width == 640 && i.height == 360 && pb.data(forType: .png) != nil
            }),
        ])
    }

    // MARK: markup

    private static func markupTest(_ fm: FileManagerWindowController) {
        let fmgr = FileManager.default
        let dir = emptyFolder(fm, "markup")
        let pic = dir + "/screen.png"
        write(testPicture(900, 400, text: "Mail test@example.com or call +1 415 555 0134"), to: pic)
        let original = sha(pic)
        let pb = NSPasteboard.general
        let before = pb.string(forType: .string)
        var editor: MarkupWindowController? { MarkupWindowController.open.first }
        var canvas: MarkupCanvas? { editor?.canvas }
        var flat: CGImage? { canvas?.flattened() }
        var hidden = -1
        debugOnTimeout = { log("markup: open \(MarkupWindowController.open.count), marks \(canvas?.marks.map { "\($0.tool) \($0.rect)" } ?? []), hidden \(hidden), size \(flat.map { "\($0.width)x\($0.height)" } ?? "-"), saved \(editor?.lastSaved ?? "-")") }
        run([
            ("markup: a picture opens in the Mark Up window", { MarkupWindowController.show(path: pic, from: fm) }, { canvas?.base.width == 900 && editor?.window?.isVisible == true }),
            ("markup: a red rectangle is part of the finished picture", { canvas?.color = .systemRed; canvas?.debugDraw(.rect, from: CGPoint(x: 100, y: 40), to: CGPoint(x: 300, y: 120)) }, {
                guard let f = flat else { return false }
                let (edge, inside) = (colour(f, 200, 40), colour(f, 200, 80))
                return edge[0] > 200 && edge[1] < 110 && edge[2] < 110 && inside == [255, 255, 255]
            }),
            ("markup: an arrow, a circle, a line, text and a numbered step are drawn too", {
                canvas?.color = .systemBlue
                canvas?.debugDraw(.arrow, from: CGPoint(x: 400, y: 60), to: CGPoint(x: 600, y: 60))
                canvas?.debugDraw(.ellipse, from: CGPoint(x: 650, y: 20), to: CGPoint(x: 750, y: 120))
                canvas?.debugDraw(.line, from: CGPoint(x: 100, y: 350), to: CGPoint(x: 300, y: 350))
                canvas?.debugDraw(.number, from: CGPoint(x: 820, y: 70), to: .zero)
                canvas?.debugDraw(.text, from: CGPoint(x: 400, y: 300), to: .zero, text: "Look here")
            }, {
                guard let f = flat, canvas?.marks.count == 6 else { return false }
                func blue(_ c: [Int]) -> Bool { c[2] > 180 && c[0] < 120 }
                // The arrow's shaft, the circle's left edge, the line, and the middle of the step's disc (white digit aside).
                return blue(colour(f, 450, 60)) && blue(colour(f, 650, 70)) && blue(colour(f, 200, 350)) && blue(colour(f, 806, 70))
                    && (0..<200).contains { x in blue(colour(f, 400 + x, 318)) }
            }),
            ("markup: Hide Private Info covers the e-mail address and the phone number", { canvas?.hidePrivate { hidden = $0 } }, {
                guard hidden >= 2, let f = flat, let c = canvas else { return false }
                // Where black letters were, nothing black is left.
                return c.marks.filter { $0.tool == .blur }.allSatisfy { mark in
                    let r = mark.rect.integral
                    return stride(from: Int(r.minX) + 2, to: Int(r.maxX) - 2, by: 3).allSatisfy { x in colour(f, x, Int(r.midY))[0] > 60 }
                }
            }),
            ("markup: Undo takes the last change back, Redo brings it again", { canvas?.undo() }, { canvas?.marks.contains { $0.tool == .blur } == false && canvas?.canRedo == true }),
            ("markup: (redo)", { canvas?.redo() }, { canvas?.marks.filter { $0.tool == .blur }.count == hidden }),
            ("markup: a crop cuts the finished picture", { canvas?.debugDraw(.crop, from: CGPoint(x: 50, y: 10), to: CGPoint(x: 850, y: 380)) }, { flat?.width == 800 && flat?.height == 370 }),
            ("markup: Copy puts the finished picture on the clipboard, and nothing is saved", { editor?.copyPicture() }, {
                guard let data = pb.data(forType: .png), let s = CGImageSourceCreateWithData(data as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return false }
                let edge = colour(i, 150, 30) // the red rectangle, moved by the crop
                return i.width == 800 && i.height == 370 && edge[0] > 200 && edge[1] < 110 && canvas?.dirty == false
                    && ((try? fmgr.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") } == ["screen.png"]
            }),
            ("markup: Save a Copy writes a new file beside the original, which stays as it was", { editor?.saveCopy() },
             { editor?.lastSaved == dir + "/screen marked.png" && pixels(dir + "/screen marked.png") == "800x370 public.png" && sha(pic) == original }),
            ("markup: the window closes without asking once the picture is copied or saved", { editor?.window?.performClose(nil) }, { MarkupWindowController.open.isEmpty }),
            ("markup: a picture on the clipboard opens too (a screenshot)", {
                pb.clearContents()
                pb.setData(ImageClipboard.data(testPicture(320, 240), format: "png"), forType: .png)
                fm.markUpClipboard(nil)
            }, { canvas?.base.width == 320 && canvas?.base.height == 240 }),
            ("markup: (closed, clipboard put back)", {
                editor?.window?.close()
                pb.clearContents()
                if let before { pb.setString(before, forType: .string) }
            }, { MarkupWindowController.open.isEmpty }),
        ])
    }

    // MARK: transcribe

    private static func transcribeTest(_ fm: FileManagerWindowController, speech: String) {
        let fmgr = FileManager.default
        let dir = emptyFolder(fm, "transcribe")
        guard fmgr.fileExists(atPath: speech) else { log("transcribe: set FILOFINDER_SPEECH to a spoken recording → WRONG"); exit(1) }
        let clip = dir + "/talk." + (speech as NSString).pathExtension
        try? fmgr.copyItem(atPath: speech, toPath: clip)
        var languages: [Transcription.Language] = []
        Task { @MainActor in languages = await Transcription.languages() }
        var window: TranscriptWindowController? { TranscriptWindowController.open.first }
        var said: String { (window?.lines ?? []).map(\.text).joined(separator: " ").lowercased() }
        var sound: String?
        debugOnTimeout = { log("transcribe: \(languages.count) languages, running \(window?.running ?? false), error \(window?.lastError ?? "-"), lines \(window?.lines ?? [])") }
        run([
            ("transcribe: this Mac offers Bengali, Hindi in its own letters, and languages only dictation has", {}, {
                languages.contains { $0.id == "bn_IN" } && languages.contains { $0.id == "hi_IN" && $0.dictation && !$0.name.contains("Latin") }
                    && languages.contains { $0.id == "hi_IN" && !$0.dictation && $0.name.contains("Latin") } && languages.contains { $0.id == "ru_RU" && $0.dictation }
            }),
            ("transcribe: a recording gets a Transcript window", { TranscriptWindowController.show(path: clip, from: fm) }, { window?.window?.isVisible == true }),
            ("transcribe: what is said becomes text, with times", { if let en = languages.first(where: { $0.id == "en_US" }) { window?.start(en) } }, {
                guard let w = window, !w.running, w.lastError == nil, let last = w.lines.last else { return false }
                return said.contains("transcription") && said.contains("lazy dog") && last.end > 5 && w.lines.first?.start ?? 9 < 1
            }),
            ("transcribe: Save Subtitles writes a .srt beside it", { window?.saveSubtitles() }, {
                guard let srt = try? String(contentsOfFile: dir + "/talk.srt", encoding: .utf8) else { return false }
                return srt.hasPrefix("1\n00:00:00,") && srt.contains(" --> 00:00:0") && srt.lowercased().contains("transcription")
            }),
            ("transcribe: Copy puts the words on the clipboard", { window?.copyAll() }, { NSPasteboard.general.string(forType: .string)?.lowercased().contains("lazy dog") == true }),
            ("transcribe: a video's sound is saved as a file of its own", { fm.extractAudio(clip) { sound = $0 } },
             { sound == dir + "/talk sound.m4a" && ((try? fmgr.attributesOfItem(atPath: dir + "/talk sound.m4a")[.size]) as? Int ?? 0) > 2000 }),
            ("transcribe: (closed)", { window?.window?.close() }, { TranscriptWindowController.open.isEmpty }),
        ])
    }
}
#endif
