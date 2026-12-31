#if DEBUG
import AppKit

/// Checks for pasted paths (`FILOFINDER_TEST=paths`, in a folder of its own that is empty or holds
/// only what this made) and the About window's message box (`about`, with FILOFINDER_MESSAGE_URL
/// at a stand-in that answers by what the message says; see CONTRIBUTING).
extension DebugTests {
    static func installPaths(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "paths": after(1.5) { paths(fm) }
        case "about": after(1.0) { about(fm) }
        case "headcount": after(1.0) { headCount(fm) }
        case "narrow": after(1.0) { narrow(fm) }
        case "freelist": after(2.0) { freeList() }
        case "firstread": after(1.0) { firstRead(fm, picture: env["FILOFINDER_FIRSTREAD_PICTURE"]) }
        case "markdown": after(1.0) { markdown(fm) }
        case "sound": after(1.0) { soundTest(fm, song: env["FILOFINDER_SOUND"] ?? "") }
        case "folder": after(1.0) { folderTest(fm) }
        case "svg": after(1.0) { svgTest(fm) }
        case "svgcopy": after(1.0) { svgCopyTest(fm) }
        case "split": after(1.0) { splitView(fm) }
        case "gdrive": after(1.0) { googleDrive(fm) }
        default: if !installUploads(fm, env: env) { installColumns(fm, env: env) }
        }
    }

    /// Only looks: what Free Up Space would list on this Mac, and how long finding it takes.
    /// Give it a copy of the index (FILOFINDER_INDEX_DIR).
    private static func freeList() {
        DispatchQueue.global(qos: .userInitiated).async {
            let home = Tab.home
            func time<T>(_ what: String, _ work: () -> T) -> T {
                let t = CACurrentMediaTime(), r = work()
                log("freelist: \(what) took \(Int((CACurrentMediaTime() - t) * 1000)) ms")
                return r
            }
            for item in time("clean up", { Cleanup.items(home: home) }) {
                log("freelist: [\(item.tier)] \(item.title) \(Storage.text(item.bytes)) · \(item.detail)")
                for p in item.parts.prefix(12) { log("freelist:     \(p.name) \(Storage.text(p.bytes)) \(p.note)") }
            }
            for kind in Archive.Suggestion.Kind.allCases {
                let found = time("\(kind)", { Unused.list(kind, home: home) })
                log("freelist: \(kind): \(found.count), \(Storage.text(found.reduce(0) { $0 + $1.bytes }))")
                for s in found.prefix(6) { log("freelist:     \(s.path.dropFirst(home.count)) \(Storage.text(s.bytes)) \(Archive.monthYear(s.lastUsed))") }
            }
            exit(0)
        }
    }

    /// The first Copy Text of an app macOS has not met before (in an empty folder; a copy of the build
    /// with a bundle identifier of its own makes it a first time again). It can take two minutes.
    /// FILOFINDER_FIRSTREAD_PICTURE=<file.png> keeps a picture of the window while it waits.
    private static func firstRead(_ fm: FileManagerWindowController, picture: String?) {
        let path = fm.activeTab.path + "/words.png"
        write(testPicture(600, 300, text: "Quarterly Report"), to: path)
        var text: String?, noted = false
        func find(_ v: NSView) -> WorkCard? { (v as? WorkCard) ?? v.subviews.lazy.compactMap(find).first }
        var card: WorkCard? { fm.window?.contentView.flatMap(find) }
        borrowClipboard()
        let began = CACurrentMediaTime()
        fm.copyText(from: [path]) { text = $0 }
        func look() {
            let waited = CACurrentMediaTime() - began
            if !noted, card?.debugText.detail == TextReader.firstTime {
                noted = true
                log(String(format: "firstread: the card explained the wait after %.1f s", waited))
                if let picture, let view = fm.window?.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: picture))
                }
            }
            if let text {
                log(String(format: "firstread: the text came after %.1f s", waited))
                check("firstread: a long first wait is explained, a short one is not", noted == (waited > 4.5) || (4...5).contains(waited))
                check("firstread: the words are read", text.contains("Quarterly"), text)
                giveBack()
                exit(0)
            }
            if waited > 240 { log("firstread: no text within four minutes → WRONG"); giveBack(); exit(1) }
            after(0.2, look)
        }
        look()
    }

    private static func paths(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default, panel = fm.searchPanel
        func path(_ name: String) -> String { dir + "/" + name }
        try? files.createDirectory(atPath: path("My Folder/In ner"), withIntermediateDirectories: true)
        files.createFile(atPath: path("My Folder/In ner/café (1).txt"), contents: Data("hello".utf8))
        files.createFile(atPath: path("My Folder/main.rs"), contents: Data("x".utf8))
        let cafe = path("My Folder/In ner/café (1).txt"), rs = path("My Folder/main.rs")
        func escaped(_ p: String) -> String { p.replacingOccurrences(of: " ", with: "\\ ").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)") }
        func shows(_ p: String) -> Bool { panel.debugRows.count == 1 && SearchPanel.path(of: panel.debugRows[0]) == p && panel.debugChips == ["Path"] }
        /// Clears the list first, so that an answer from the step before cannot pass for this one.
        func paste(_ text: String) { panel.setText("/"); after(0.4) { panel.setText(text) } }
        let home = NSHomeDirectory()
        check("paths: names, dates and ratios are not paths", ["report", "1/2", "and/or", "", "size:>5mb", "~x"].allSatisfy { TypedPath.readings($0).isEmpty })
        check("paths: a path is cleaned up", TypedPath.readings("  /a//b/./c/../d/ \n").first == "/a/b/d" && TypedPath.readings("~/x").first == home + "/x" && TypedPath.readings("/").first == "/")
        var zip = ""
        debugOnTimeout = { log("paths: panel hidden \(panel.isHidden) rows \(panel.debugRows.map(SearchPanel.path(of:))) chips \(panel.debugChips) status \(panel.debugStatus) tab \(fm.activeTab.path) selected \(fm.activeTab.selection) loading \(fm.activeTab.loading)") }
        run([
            ("paths: a pasted path shows the file, even while the index is not ready", { fm.showSearch(nil); paste(cafe) }, { shows(cafe) && panel.debugRows[0].size == 5 && panel.debugHints.hasPrefix("↩ Show in Folder") }),
            ("paths: as Terminal writes it", { paste(escaped(cafe)) }, { shows(cafe) }),
            ("paths: in the wrong case", { paste(cafe.replacingOccurrences(of: "My Folder", with: "my folder")) }, { shows(cafe) }),
            ("paths: in quotes", { paste("'\(cafe)'") }, { shows(cafe) }),
            ("paths: as a browser writes it", { paste(URL(fileURLWithPath: cafe).absoluteString) }, { shows(cafe) }),
            ("paths: with a line number, as in an error message", { paste(rs + ":12:5") }, { shows(rs) }),
            ("paths: a folder, with a slash at its end", { paste(path("My Folder") + "/") }, { shows(path("My Folder")) && panel.debugRows[0].isFolder }),
            ("paths: in Text in Files and Folders too", { panel.setMode(.text); paste(rs) }, { shows(rs) }),
            ("paths: ↩ shows the file selected in its folder", { panel.setMode(.search); paste(cafe); after(1) { panel.openSelected() } }, {
                panel.isHidden && fm.activeTab.path == path("My Folder/In ner") && fm.activeTab.selection == ["café (1).txt"] && !fm.activeTab.loading
            }),
            ("paths: something gone is said to be gone, with the closest folder there is", { fm.showSearch(nil); paste(path("My Folder/gone/deeper/file.txt")) }, {
                panel.debugChips == ["Not there any more"] && panel.debugRows.last.map(SearchPanel.path(of:)) == path("My Folder") && panel.debugStatus.contains("“file.txt” is not there")
            }),
            ("paths: a drive that is not connected is named", { paste("/Volumes/No Such Drive/film.mov") }, { panel.debugStatus == "“No Such Drive” is not connected" }),
            ("paths: a plain name searches names again", { panel.setText("main") }, { panel.debugChips.isEmpty && panel.debugHints.hasPrefix("↩ Open") }),
            ("paths: (a ZIP is made)", {
                panel.close()
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--keepParent", path("My Folder"), path("packed.zip")]
                try? p.run()
                p.waitUntilExit()
                zip = path("packed.zip")
            }, { files.fileExists(atPath: zip) }),
            ("paths: a path into an archive", { fm.showSearch(nil); paste(zip + "/My Folder/main.rs") }, { shows(zip + "/My Folder/main.rs") }),
            ("paths: and ↩ goes there", { panel.openSelected() }, { fm.activeTab.path == zip + "/My Folder" && fm.activeTab.selection == ["main.rs"] }),
            ("paths: (tidy)", { fm.navigate(to: dir); for n in ["My Folder", "packed.zip"] { try? files.removeItem(atPath: path(n)) } }, { fm.activeTab.path == dir }),
        ])
    }

    /// With FILOFINDER_COUNT_URL at a stand-in. The user's own answer and dates are put back.
    private static func headCount(_ fm: FileManagerWindowController) {
        let defaults = UserDefaults.standard
        let was = HeadCount.debugKeys.map { ($0, defaults.object(forKey: $0)) }
        func putBack() { for (key, value) in was { defaults.set(value, forKey: key) } }
        debugOnTimeout = putBack
        HeadCount.debugKeys.forEach(defaults.removeObject)
        check("headcount: the test counts at a stand-in", ProcessInfo.processInfo.environment["FILOFINDER_COUNT_URL"]?.hasPrefix("http://127.0.0.1:") == true)
        func day(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T12:00:00Z")! }
        func flags(_ last: String?, _ now: String) -> String? {
            HeadCount.note(last: last.map(day), now: day(now)).map { ($0.new ? "n" : "") + ($0.week ? "w" : "") + ($0.month ? "m" : "") }
        }
        check("headcount: first ever, then once a day, week and month", flags(nil, "2026-12-29") == "nwm" && flags("2026-12-29", "2026-12-29") == nil
            && flags("2026-12-29", "2026-12-30") == "" && flags("2026-12-27", "2026-12-28") == "w" && flags("2026-11-30", "2026-12-01") == "m")
        check("headcount: the same week across New Year is one week, and a clock set back counts nothing", flags("2026-12-31", "2027-01-01") == "m" && flags("2026-12-29", "2026-12-20") == nil)
        let window = fm.window, now = Date()
        var waited = false, last: Date?
        func counted() -> Bool { defaults.object(forKey: "countedAt") != nil }
        run([
            ("headcount: switched off in Settings, nothing is sent", { HeadCount.allowed = false; HeadCount.tick(now: now); after(1.5) { waited = true } }, { waited && !counted() }),
            ("headcount: a new copy counts at once, and asks nothing", { defaults.removeObject(forKey: "countMe"); HeadCount.debugRetry(); HeadCount.tick(now: now) }, { counted() && HeadCount.allowed && window?.attachedSheet == nil }),
            ("headcount: and not twice in a day", { last = defaults.object(forKey: "countedAt") as? Date; HeadCount.debugRetry(); HeadCount.tick(now: now.addingTimeInterval(1)) }, { defaults.object(forKey: "countedAt") as? Date == last }),
        ], done: { putBack(); exit(0) })
    }

    /// The window at its smallest and wide again: every column in view, and the folder you are in named.
    private static func narrow(_ fm: FileManagerWindowController) {
        guard let window = fm.window else { exit(1) }
        let before = window.frame, mode = fm.viewMode, dir = fm.activeTab.path
        let deep = dir + "/One folder/Another folder/And a third one", long = dir + "/" + String(repeating: "long name ", count: 20) + "end"
        for d in [deep, long] { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        func size(_ w: CGFloat, _ h: CGFloat) { window.setFrame(NSRect(x: before.minX, y: before.minY, width: w, height: h), display: true) }
        var bar: BreadcrumbBar { fm.debugPathBar }
        debugOnTimeout = { log("narrow: overhang \(fm.debugPanel.debugListOverhang), shown \(bar.debugShownCrumbs), last in view \(bar.debugLastInView), window \(window.frame)") }
        run([
            ("narrow: at the smallest size the list shows all its columns", { fm.viewMode = .list; size(900, 480) }, { window.frame.width < 960 && fm.debugPanel.debugListOverhang == 0 }),
            ("narrow: the path bar names the folder you are in", { fm.navigate(to: deep) }, { bar.debugShownCrumbs.last == "And a third one" && bar.debugLastInView && bar.debugShownCrumbs.count < bar.debugCrumbs.count }),
            ("narrow: a name longer than the bar is shortened, not cut off", { fm.navigate(to: long) }, { bar.debugShownCrumbs.count == 1 && bar.debugLastInView && window.frame.width < 960 }),
            ("narrow: with more room more of the path is back", { fm.navigate(to: deep); size(1300, 700) }, { bar.debugShownCrumbs.count > 3 && bar.debugLastInView && fm.debugPanel.debugListOverhang == 0 }),
            ("narrow: and small again", { size(900, 480) }, { bar.debugLastInView && fm.debugPanel.debugListOverhang == 0 }),
        ], done: { fm.viewMode = mode; window.setFrame(before, display: false); exit(0) })
    }

    private static func about(_ fm: FileManagerWindowController) {
        let about = AboutWindow.shared
        check("about: the test sends to a stand-in", ProcessInfo.processInfo.environment["FILOFINDER_MESSAGE_URL"]?.hasPrefix("http://127.0.0.1:") == true)
        run([
            ("about: opens, with nothing to send yet", { about.show(nil) }, { about.debugWindow?.isVisible == true && !about.debugCanSend }),
            ("about: the license and the libraries' notices are inside the app", {}, {
                let file = AboutWindow.terms.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                return ["PolyForm Strict License 1.0.0", "riyaaa-04", "uniffi", "resvg", "Sparkle"].allSatisfy(file.contains)
            }),
            ("about: spaces are no message", { about.debugType("  \n ") }, { !about.debugCanSend }),
            ("about: a message goes, and the box is empty for the next", { about.debugType("Hello “there”\n<b>&", reach: "me@example.org"); about.debugSend() }, { about.debugStatus == "Sent. Thank you!" && about.debugWords.isEmpty }),
            ("about: with an address it no longer says “anonymously”", { about.debugType("x", reach: "@me") }, { about.debugSendTitle == "Send" }),
            ("about: without one it does", { about.debugType("x") }, { about.debugSendTitle == "Send Anonymously" }),
            ("about: too many in an hour is said so", { about.debugType("answer 429"); about.debugSend() }, { about.debugStatus.contains("an hour") && about.debugWords == "answer 429" }),
            ("about: when it fails the words stay", { about.debugType("answer 502"); about.debugSend() }, { about.debugStatus.hasPrefix("That did not go through") && about.debugWords == "answer 502" && about.debugCanSend }),
            ("about: swallowed by the robot trap is not “sent”", { about.debugType("answer nowhere"); about.debugSend() }, { about.debugStatus.hasPrefix("That did not go through") }),
            ("about: more than fits says by how much", { about.debugType(String(repeating: "a", count: 2003)) }, { about.debugStatus == "3 characters too long" && !about.debugCanSend }),
            ("about: closed and opened again, unsent words are still there", { about.debugType("draft"); about.debugWindow?.performClose(nil); after(0.3) { about.show(nil) } }, { about.debugWindow?.isVisible == true && about.debugWords == "draft" }),
        ])
    }
}
#endif
