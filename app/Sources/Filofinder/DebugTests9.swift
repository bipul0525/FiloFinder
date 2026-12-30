#if DEBUG
import AppKit

/// The Markdown preview (`FILOFINDER_TEST=markdown`), in an empty folder. Whatever the file asks the web for
/// goes to http://127.0.0.1:18999: a stand-in there must have been asked nothing.
extension DebugTests {
    static func markdown(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default, pane = fm.debugInspector, page = pane.debugMarkdown
        func write(_ name: String, _ text: String) { try? text.write(toFile: dir + "/" + name, atomically: false, encoding: .utf8) }
        try? files.createDirectory(atPath: dir + "/my docs", withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 60, height: 30), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        if let tiff = image.tiffRepresentation { try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/my docs/a pic.png")) }
        write("my docs/other.md", "# Other")
        write("plain.txt", "words")
        let spy = "http://127.0.0.1:18999"
        write("read.md", """
        # Title

        [Down](#far-down) · [Web](https://example.com/x) · [File](my%20docs/other.md) · [Gone](nope.md)

        | a | b |
        |---|---|
        | 1 | 2 |

        - [x] done
        - [ ] open

        ![local](my%20docs/a%20pic.png)
        ![spy](\(spy)/spy.png)

        <script>document.title = "ran"; document.body.innerText = "ran"</script>
        <img src="x" onerror="document.title='ran'">
        <iframe src="\(spy)/frame"></iframe>
        <meta http-equiv="refresh" content="0;url=\(spy)/away">
        <link rel="stylesheet" href="\(spy)/style.css">

        \((1...80).map { "Line \($0)\n" }.joined(separator: "\n"))

        ## Far down

        The end.
        """)
        write("web.md", "![badge](https://127.0.0.1:18998/badge.png)")
        files.createFile(atPath: dir + "/huge.md", contents: Data(repeating: 0x61, count: 2_100_000))
        fm.showPreview = true
        fm.refreshAll()
        var opened: [URL] = [], said: [String: Any] = [:], place = 0.0, waiting = false
        page.browser = { opened.append($0) }
        func pick(_ name: String) { fm.activeTab.selection = [name]; fm.debugPanel.applySelection(); fm.selectionDidChange(); pane.update() }
        /// Asks the page until the answer is as it should be.
        func says(_ question: String, _ right: @escaping (Any) -> Bool) -> Bool {
            if let answer = said[question], right(answer) { said = [:]; return true }
            if !waiting { waiting = true; page.debugAsk(question) { waiting = false; said[question] = $0 ?? "nothing" } }
            return false
        }
        func stayed(_ answer: Any) -> Bool {
            let parts = (answer as? String ?? "").components(separatedBy: "|")
            guard parts.count == 2, parts[1] == "true", let y = Double(parts[0]) else { return false }
            return abs(y - place) < 60
        }
        func click(_ words: String) { page.debugAsk("[...document.links].find(a => a.innerText == '\(words)').click()") { _ in } }
        debugOnTimeout = { log("markdown: shows \(pane.debugPreview) \(pane.debugShown ?? "-") said \(said) opened \(opened) tab \(fm.activeTab.path) \(fm.activeTab.selection)") }
        let steps: [(String, () -> Void, () -> Bool)] = [
            ("markdown: a file is shown formatted", { fm.refresh(nil); after(1) { pick("read.md") } }, {
                pane.debugPreview == "markdown" && says("[document.querySelectorAll('h1,h2').length, document.querySelectorAll('td').length, document.querySelectorAll('input:checked').length].join()") { $0 as? String == "2,2,1" }
            }),
            ("markdown: with the pictures beside it, also behind a space in the name", {}, { says("document.images[0].naturalWidth") { ($0 as? Int ?? 0) > 0 } }),
            ("markdown: it gets more of the pane", {}, { page.frame.height > pane.frame.height * 0.55 }),
            ("markdown: what is written in it cannot run", {}, { says("document.title + document.querySelectorAll('td').length") { $0 as? String == "2" } }),
            ("markdown: web pictures wait to be asked for", {}, { page.debugOffersWebPictures }),
            ("markdown: a link to a heading goes there", { click("Down") }, { says("window.scrollY") { place = $0 as? Double ?? 0; return place > 300 } }),
            ("markdown: a change on disk shows, at the same place", {
                let text = (try? String(contentsOfFile: dir + "/read.md", encoding: .utf8)) ?? ""
                write("read.md", text + "\n\nAdded later.\n")
                pane.update()
            }, { says("window.scrollY + '|' + document.body.innerText.includes('Added later')", stayed) }),
            ("markdown: a web link opens in the browser", { click("Web") }, { opened.map(\.absoluteString) == ["https://example.com/x"] && pane.debugPreview == "markdown" }),
            ("markdown: the plain text is one click away", { pane.switchMarkdown() }, { pane.debugPreview == "quicklook" && page.isHidden }),
            ("markdown: and back", { pane.switchMarkdown() }, { pane.debugPreview == "markdown" }),
            ("markdown: another kind of file looks as before", { pick("plain.txt") }, { pane.debugPreview == "quicklook" && page.isHidden && page.path == nil }),
            ("markdown: a very big one is left to Quick Look", { pick("huge.md") }, { pane.debugPreview == "quicklook" && page.isHidden }),
            ("markdown: asked for, web pictures are let in", { pick("web.md") ; after(0.8) { page.loadWebPictures() } },
             { !page.debugOffersWebPictures && says("document.querySelector('meta[http-equiv]').content.includes('https:')") { $0 as? Bool == true || $0 as? Int == 1 } }),
            ("markdown: a link to a file shows that file", { pick("read.md"); after(1) { click("File") } },
             { fm.activeTab.path == dir + "/my docs" && fm.activeTab.selection == ["other.md"] }),
        ]
        run(steps, clipboard: false)
    }
}
#endif
