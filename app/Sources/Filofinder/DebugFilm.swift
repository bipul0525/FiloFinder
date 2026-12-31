#if DEBUG
import AppKit

/// Goes through the steps of a script and takes a picture of the window after the ones that ask for it: how the
/// website's film (landing/video) gets its pictures of the real app. FILOFINDER_FILM=<script>, FILOFINDER_FILM_OUT=<folder>.
/// One step to a line: `shot name`, `wait 0.5`, `go /path`, `select a.jpg`, `search text`, `cut`, `paste`, `split /path`, …
enum DebugFilm {
    static func install(_ fm: FileManagerWindowController, env: [String: String]) {
        guard let file = env["FILOFINDER_FILM"], let out = env["FILOFINDER_FILM_OUT"], let script = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        let steps = script.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }.filter { !$0.isEmpty }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { run(steps[...], fm, out) }
    }

    private static func run(_ steps: ArraySlice<[String]>, _ fm: FileManagerWindowController, _ out: String) {
        guard let step = steps.first else { NSApp.terminate(nil); return }
        let what = step.count > 1 ? step[1] : ""
        var pause = 0.12
        switch step[0] {
        case "wait": pause = Double(what) ?? 1
        case "size":
            let n = what.split(separator: "x").compactMap { Double($0) }
            if let w = fm.window, n.count == 2 { w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: n[0], height: n[1])), display: true) }
        case "go": fm.navigate(to: what); pause = 0.9
        case "select": fm.activeTab.selection = what.isEmpty ? [] : Set(what.components(separatedBy: "|")); fm.debugPanel.applySelection(); fm.selectionDidChange(); pause = 0.4
        case "preview": if fm.showPreview != (what == "on") { fm.togglePreview(nil) }; pause = 1.2
        case "find": fm.showSearch(nil); pause = 0.5
        case "search": fm.searchPanel.setText(what); pause = 0.3
        case "unfind": fm.searchPanel.close(); pause = 0.3
        case "cut": fm.ops.debugCut(fm.selectedPaths()); fm.debugPanel.reloadVisible(); pause = 0.45
        case "paste": if !fm.ops.cutPaths.isEmpty { fm.pasteItems(nil) }; pause = 1
        case "undo": fm.undoAction(nil); pause = 1
        case "text": fm.searchPanel.open(mode: .text, scope: .folder(Tab.home), text: what); pause = 2.5
        case "reveal": fm.searchPanel.showInFolder(); pause = 1
        case "drop": fm.ops.transfer(fm.selectedPaths(), mode: .cut, into: what); pause = 1 // what letting go of a drag does
        case "side": fm.focus(what == "right" ? .right : .left); pause = 0.4
        case "rename": if let p = fm.selectedPaths().first { fm.ops.rename([.init(path: p, old: (p as NSString).lastPathComponent, new: what)]) }; pause = 1.4
        case "rotate": fm.debugInspector.picture(.rotate); pause = 1.6
        case "markup": fm.markUp(nil); pause = 1.2
        case "marksize":
            let n = what.split(separator: "x").compactMap { Double($0) }
            if let w = MarkupWindowController.open.first?.window, n.count == 2 { w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: n[0], height: n[1])), display: true) }
        case "mark": // mark arrow 10 10 90 90: in the picture's own points
            let n = what.split(separator: " "), at = n.dropFirst().compactMap { Double($0) }
            if let canvas = MarkupWindowController.open.first?.canvas, let tool = ["arrow": MarkTool.arrow, "number": .number, "rect": .rect, "highlight": .highlight][String(n[0])], at.count == 4 {
                canvas.debugDraw(tool, from: CGPoint(x: at[0], y: at[1]), to: CGPoint(x: at[2], y: at[3]))
            }
        case "tool": if let w = MarkupWindowController.open.first { w.debugPick(what == "number" ? .number : .arrow) }
        case "playmark": fm.debugPanel.grid.visibleItems().compactMap { $0 as? GridTile }.first { $0.path.hasSuffix("/" + what) }?.debugClickPlay(); pause = 2
        case "zoom": fm.zoom = Double(what) ?? 1; fm.refreshAll(); pause = 0.8
        case "unmark": MarkupWindowController.open.first?.canvas.undo()
        case "ghost": NSApp.windows.forEach { $0.alphaValue = 0; $0.ignoresMouseEvents = true } // out of the way of whoever is using this Mac
        case "hide": // the first time, the text reader needs a minute or more
            MarkupWindowController.open.first?.hidePrivate()
            func wait(_ left: Int) {
                let done = MarkupWindowController.open.first?.canvas.marks.contains { $0.tool == .blur } != false
                DispatchQueue.main.asyncAfter(deadline: .now() + (done ? 4 : 1)) { if done || left == 0 { run(steps.dropFirst(), fm, out) } else { wait(left - 1) } }
            }
            wait(280)
            return
        case "markshot":
            let w = MarkupWindowController.open.first?.window
            w?.becomeKey(); w?.becomeMain(); shoot(w, "\(out)/\(what).png")
        case "markdone": MarkupWindowController.open.forEach { $0.canvas.dirty = false; $0.window?.close() }
        case "split": fm.toggleSplit(nil); if !what.isEmpty { fm.focus(.right); fm.navigate(to: what); fm.focus(.left) }; pause = 1
        case "storage": if what.isEmpty { fm.showStorage(nil) } else { fm.showSpace(drive: IndexService.shared.boot.id, path: what) }; pause = 1.5
        case "free": fm.showArchive(nil); pause = 1.8
        case "clean": fm.archivePage.debugShow(.cleanup); pause = 1.5
        case "open": fm.archivePage.debugOpenItem(what); pause = 0.5
        case "tick": fm.archivePage.debugTick(what); pause = 0.4
        case "theme": if let t = AppTheme(rawValue: what) { AppTheme.debugSwitch(to: t, slow: 0.01) }; pause = 1.4
        case "look": NSApp.appearance = NSAppearance(named: what == "dark" ? .darkAqua : .aqua); pause = 1
        case "shot":
            fm.window?.becomeKey(); fm.window?.becomeMain()
            fm.debugInspector.debugMarkdown.debugBake { DispatchQueue.main.async { shoot(fm.window, "\(out)/\(what).png"); run(steps.dropFirst(), fm, out) } }
            return
        default: FileHandle.standardError.write(Data("[film] unknown step \(step)\n".utf8))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { run(steps.dropFirst(), fm, out) }
    }

    private static func shoot(_ window: NSWindow?, _ path: String) {
        guard let view = window?.contentView?.superview ?? window?.contentView,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 3), pixelsHigh: Int(view.bounds.height * 3), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

extension FileOps {
    /// Cuts without writing to the clipboard, so that whoever is using this Mac keeps what they copied.
    func debugCut(_ paths: [String]) { debugHold(paths) }
}
#endif
