#if DEBUG
import AppKit

/// Development-only checks that run inside the app (not in release builds).
/// Start the app with FILOFINDER_TEST=<name>; results go to stderr as
/// "[test] …" lines and the app quits.
///
///   hover    the hover highlight follows the pointer, also after scrolling
///   keys     ⌘A and ⌘Z act on the Go to Folder text field
///   buttons  the window buttons stay put through resize, title change and full screen
///   scroll   scrolls the open folder fast and counts dropped frames
///   fileops  ⌘C ⌘V ⌘Z ⌘D through the menu on the first file of the open folder
///            (use a scratch folder; the clipboard is put back afterwards)
enum DebugTests {
    /// Stands in for the real pointer (window coordinates) in `pointerLocation`.
    static var pointerInWindow: NSPoint?
    static var keep: [Any] = []

    static func log(_ text: String) {
        FileHandle.standardError.write(Data("[test] \(text)\n".utf8))
    }

    static func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    static func install(_ fm: FileManagerWindowController, env: [String: String]) {
        if env["FILOFINDER_TEST"] != nil {
            // Tests often run with the screen locked or the app in the
            // background, where macOS slows an idle-looking app down
            // (App Nap). Timings have to be the ones a user would see.
            keep.append(ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "in-app tests"))
        }
        switch env["FILOFINDER_TEST"] {
        case "hover": after(1.5) { hover(fm) }
        case "keys": after(0.5) { NSApp.activate(ignoringOtherApps: true) }; after(1.5) { keys(fm) }
        case "buttons": after(1.0) { buttons(fm) }
        case "scroll": after(0.5) { NSApp.activate(ignoringOtherApps: true) }; after(2.0) { scroll(fm) }
        case "fileops": after(0.5) { NSApp.activate(ignoringOtherApps: true) }; after(1.5) { fileOps(fm) }
        default: installMore(fm, env: env)
        }
    }

    // MARK: hover

    private static func hover(_ fm: FileManagerWindowController) {
        let panel = fm.debugPanel
        let isGrid = fm.viewMode == .grid
        let view: NSView = isGrid ? panel.grid : panel.list
        let scrollView = isGrid ? panel.gridScroll : panel.listScroll
        guard let window = view.window else { return }
        // A point in the middle of the file view, where the pointer "rests".
        let rest = scrollView.convert(NSPoint(x: scrollView.bounds.midX - 100, y: scrollView.bounds.midY), to: nil)
        pointerInWindow = rest

        func report(_ label: String) {
            let p = view.convert(pointerInWindow ?? rest, from: nil)
            if isGrid {
                let under = (panel.grid.collectionViewLayout as? CaptoolsGridLayout)?.item(at: p) ?? -1
                let lit = panel.grid.visibleItems().compactMap { $0 as? GridTile }.filter(\.debugHovered)
                    .compactMap { panel.grid.indexPath(for: $0)?.item }
                // The clear space of a tile, beside or above its icon, is not the item.
                let tile = under >= 0 ? panel.grid.item(at: IndexPath(item: under, section: 0)) as? GridTile : nil
                let on = tile.map { $0.covers($0.view.convert(p, from: panel.grid)) }
                let place = under < 0 ? "between tiles" : on == nil ? "NO TILE" : on == true ? "on the item" : "in the tile's clear space"
                log("hover/\(label): item under pointer \(under) (\(place)), highlighted \(lit) → \(under >= 0 && on == nil ? "WRONG" : lit == (on == true ? [under] : []) ? "OK" : "WRONG")")
            } else {
                let under = view.visibleRect.contains(p) ? panel.list.row(at: p) : -1
                var lit: [Int] = []
                panel.list.enumerateAvailableRowViews { rowView, row in
                    if (rowView as? ListRowView)?.hovered == true { lit.append(row) }
                }
                log("hover/\(label): row under pointer \(under), highlighted \(lit) → \(lit == (under >= 0 ? [under] : []) ? "OK" : "WRONG")")
            }
        }

        // The pointer arrives.
        if isGrid { panel.grid.updateHover() } else { panel.list.updateHover() }
        report("pointer at rest")
        // Scroll under the still pointer, in uneven steps, as a trackpad does.
        let clip = scrollView.contentView
        var step = 0
        let steps: [CGFloat] = [37, 120, 9, 260, 64, 513, 18, 2345, 3120, 1777, 4001, 2893] // the last five land where no tile has been made yet
        func next() {
            guard step < steps.count else {
                pointerInWindow = NSPoint(x: -50, y: -50) // the pointer leaves
                if isGrid { panel.grid.updateHover() } else { panel.list.updateHover() }
                report("pointer left")
                _ = window
                exit(0)
            }
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + steps[step]))
            scrollView.reflectScrolledClipView(clip)
            step += 1
            after(0.15) { report("after scroll \(step)"); next() }
        }
        next()
    }

    // MARK: keys

    static func key(_ character: String, code: UInt16, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: character,
                                            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
    }

    private static func keys(_ fm: FileManagerWindowController) {
        let before = fm.activeTab.selection.count
        fm.focusPath(nil)
        after(1.0) {
            guard let sheet = NSApp.keyWindow, let editor = sheet.firstResponder as? NSTextView else {
                log("keys: the Go to Folder field is not focused (key window \(String(describing: NSApp.keyWindow)))")
                exit(1)
            }
            let original = editor.string
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            key("a", code: 0, in: sheet)
            let all = editor.selectedRange() == NSRange(location: 0, length: (original as NSString).length)
            log("keys: ⌘A selects the whole path in the field → \(all ? "OK" : "WRONG (selection \(editor.selectedRange()))")")
            log("keys: ⌘A left the file selection alone → \(fm.activeTab.selection.count == before ? "OK" : "WRONG")")
            // Type over the selection with real key events, as a person would.
            for (character, code) in [("x", UInt16(7)), ("y", 16)] {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: sheet.windowNumber, context: nil, characters: character,
                                                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) {
                        NSApp.sendEvent(event)
                    }
                }
            }
            let typed = editor.string
            log("keys: typing replaced the path with \"\(typed)\"; undo available: \(editor.undoManager?.canUndo ?? false)")
            after(0.3) {
                let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
                edit?.update()
                let undoItem = edit?.items.first { $0.keyEquivalent == "z" }
                log("keys: Edit → Undo is enabled while typing in the field → \(undoItem?.isEnabled == true ? "OK" : "WRONG")")
                key("z", code: 6, in: sheet)
                log("keys: ⌘Z undoes typing (\"\(typed)\" → \"\(editor.string)\") → \(editor.string == original ? "OK" : "WRONG")")
                exit(0)
            }
        }
    }

    // MARK: file operations through the menu

    private static func fileOps(_ fm: FileManagerWindowController) {
        guard let window = fm.window else { return }
        let folder = fm.activeTab.path
        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }
        // Keep whatever the user had on the clipboard.
        let pasteboard = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        func finish(_ code: Int32) -> Never {
            pasteboard.clearContents()
            pasteboard.writeObjects(saved.map { pairs in
                let item = NSPasteboardItem()
                pairs.forEach { item.setData($0.1, forType: $0.0) }
                return item
            })
            exit(code)
        }
        func enabled(_ menu: String, key: String, mods: NSEvent.ModifierFlags = .command) -> Bool {
            let m = NSApp.mainMenu?.items.first { $0.title == menu }?.submenu
            m?.update()
            return m?.items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == mods }?.isEnabled ?? false
        }
        let start = names()
        guard let first = fm.activeTab.row(0)?.name else { log("fileops: the folder is empty"); finish(1) }
        log("fileops: nothing selected: Copy enabled=\(enabled("Edit", key: "c")) Cut enabled=\(enabled("Edit", key: "x")) → \(!enabled("Edit", key: "c") && !enabled("Edit", key: "x") ? "OK" : "WRONG")")
        fm.activeTab.selection = [first]
        fm.debugPanel.applySelection()
        fm.selectionDidChange()
        log("fileops: \(first) selected: Copy enabled=\(enabled("Edit", key: "c")) Cut enabled=\(enabled("Edit", key: "x")) → \(enabled("Edit", key: "c") && enabled("Edit", key: "x") ? "OK" : "WRONG")")
        key("c", code: 8, in: window)
        log("fileops: after ⌘C, Paste enabled=\(enabled("Edit", key: "v")) → \(enabled("Edit", key: "v") ? "OK" : "WRONG")")
        key("v", code: 9, in: window)
        after(2.5) {
            let pasted = names()
            log("fileops: ⌘V added \(pasted.filter { !start.contains($0) }) → \(pasted.count == start.count + 1 ? "OK" : "WRONG")")
            log("fileops: (frontmost \(NSApp.isActive), main window \(NSApp.mainWindow != nil)) Undo enabled=\(enabled("Edit", key: "z")) → \(enabled("Edit", key: "z") ? "OK" : "WRONG")")
            key("z", code: 6, in: window)
            after(2.5) {
                // Undoing a paste asks before it removes the copy; confirm it.
                if let sheet = window.attachedSheet { NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: nil); log("fileops: undo showed a sheet: \(sheet)") }
                log("fileops: ⌘Z removed the copy → \(names() == start ? "OK" : "WRONG (\(names()))")")
                fm.activeTab.selection = [first]
                fm.debugPanel.applySelection()
                fm.selectionDidChange()
                key("d", code: 2, in: window)
                after(2.5) {
                    let duplicated = names()
                    log("fileops: ⌘D added \(duplicated.filter { !start.contains($0) }) → \(duplicated.count == start.count + 1 ? "OK" : "WRONG")")
                    let shown = fm.showPreview
                    key("p", code: 35, in: window)
                    let switched = fm.showPreview != shown
                    key("p", code: 35, in: window)
                    log("fileops: ⌘P opens the preview pane and closes it → \(switched && fm.showPreview == shown ? "OK" : "WRONG")")
                    finish(0)
                }
            }
        }
    }

    // MARK: window buttons

    private static func buttons(_ fm: FileManagerWindowController) {
        guard let window = fm.window else { return }
        func frames() -> String {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
                .map { b -> String in
                    let f = b.convert(b.bounds, to: nil)
                    return "(x \(Int(f.minX)), centre \(Int((window.frame.height - f.midY).rounded())) pt from top)"
                }.joined(separator: " ")
        }
        let expected = frames()
        var failures = 0
        func check(_ label: String) {
            let now = frames()
            if now != expected { failures += 1 }
            log("buttons/\(label): \(now) → \(now == expected ? "OK" : "MOVED")")
        }
        log("buttons/start: \(expected)")
        let original = window.frame
        window.setFrame(original.insetBy(dx: 120, dy: 90), display: true)
        check("smaller window")
        window.setFrame(original, display: true)
        check("original size")
        window.title = "Another Folder"
        fm.navigate(to: "/Applications")
        after(0.8) {
            check("title changed and another folder opened")
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            NSApp.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
            after(0.6) {
            check("appearance switched")
            NSApp.appearance = nil
            // Full screen would take the whole display from whoever is using the Mac.
            if ProcessInfo.processInfo.environment["FILOFINDER_BACKGROUND"] != nil {
                log("buttons: \(failures == 0 ? "all → OK" : "\(failures) → WRONG") (full screen not tried in the background)")
                exit(0)
            }
            window.toggleFullScreen(nil)
            after(2.5) {
                log("buttons/in full screen: \(window.styleMask.contains(.fullScreen) ? "entered" : "did not enter")")
                window.toggleFullScreen(nil)
                after(2.5) {
                    check("back from full screen")
                    log("buttons: \(failures == 0 ? "all OK" : "\(failures) FAILED")")
                    exit(0)
                }
            }
            }
        }
    }

    // MARK: scroll

    /// Scrolls down fast for 3 s (then back up for 2 s), moving once per
    /// display frame, and counts frames that arrived late.
    @available(macOS 14.0, *)
    private final class Scroller: NSObject {
        let scrollView: NSScrollView
        let done: (String) -> Void
        var link: CADisplayLink?
        var last: CFTimeInterval = 0, started: CFTimeInterval = 0
        var frames = 0, dropped = 0
        var worst: CFTimeInterval = 0
        var gaps: [CFTimeInterval] = []

        init(_ scrollView: NSScrollView, done: @escaping (String) -> Void) {
            self.scrollView = scrollView
            self.done = done
            super.init()
            let l = scrollView.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }

        @objc func tick(_ l: CADisplayLink) {
            let now = l.timestamp
            let interval = l.targetTimestamp - l.timestamp
            if last == 0 { started = now } else {
                let gap = now - last
                frames += 1
                gaps.append(gap)
                worst = max(worst, gap)
                if interval > 0, gap > interval * 1.5 { dropped += Int((gap / interval).rounded()) - 1 }
            }
            last = now
            let t = now - started
            let clip = scrollView.contentView
            let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
            // 6,000 pt/s: a hard flick. Down for 3 s, then back up.
            let speed: CGFloat = t < 3 ? 6000 : -6000
            let y = min(max(clip.bounds.minY + speed * CGFloat(interval > 0 ? interval : 1.0 / 60), 0), maxY)
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            if t >= 5 {
                link?.invalidate()
                let sorted = gaps.sorted()
                let p99 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
                done(String(format: "%d frames at %.0f Hz, %d dropped, worst frame %.1f ms, 99%% of frames within %.1f ms",
                            frames, interval > 0 ? 1 / interval : 0, dropped, worst * 1000, p99 * 1000))
            }
        }
    }

    private static func scroll(_ fm: FileManagerWindowController) {
        guard #available(macOS 14.0, *) else { log("scroll: needs macOS 14"); exit(0) }
        let panel = fm.debugPanel
        let scrollView = fm.viewMode == .grid ? panel.gridScroll : panel.listScroll
        let items = fm.activeTab.rows.count
        keep.append(Scroller(scrollView) { summary in
            log("scroll (\(fm.viewMode.rawValue) view, \(items) items): \(summary)")
            exit(0)
        })
    }
}
#endif
