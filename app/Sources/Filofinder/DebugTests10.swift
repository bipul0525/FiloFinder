#if DEBUG
import AppKit

/// Test hook, development builds only.
///   split    split view: the window keeps its size, the pane under the pointer is the one in use, the headers follow the theme
extension DebugTests {
    static func splitView(_ fm: FileManagerWindowController) {
        guard let window = fm.window else { return }
        let dir = emptyFolder(fm, "split")
        for name in ["one.txt", "two.txt"] { FileManager.default.createFile(atPath: dir + "/" + name, contents: Data(name.utf8)) }
        let before = window.frame
        var size = before
        func width(_ w: CGFloat) { size = NSRect(x: before.minX, y: before.minY, width: w, height: before.height); window.setFrame(size, display: true) }
        func pane(_ side: Side) -> PaneView { fm.debugPane(side) }
        /// Both panes lie inside the window, and nothing in their headers is cut off.
        func whole() -> Bool {
            guard abs(window.frame.width - size.width) < 1, let right = fm.paneFrameInWindow(.right), let left = fm.paneFrameInWindow(.left) else { return false }
            return left.minX > -1 && abs(right.maxX - size.width) < 2 && [Side.left, .right].allSatisfy { pane($0).debugHeader?.debugFits == true }
        }
        func same(_ a: CGColor?, _ b: NSColor) -> Bool {
            guard let a = a.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.03
        }
        debugOnTimeout = {
            log("split: window \(window.frame) wanted \(size), focused \(fm.focused), key \(window.isKeyWindow), pointer \(window.frame.contains(NSEvent.mouseLocation)), fits \([Side.left, .right].map { pane($0).debugHeader?.debugFits == true }), first \(String(describing: window.firstResponder.map { type(of: $0) }))")
            log("split: \(fm.debugDumpLayout())")
        }
        var steps: [(String, () -> Void, () -> Bool)] = [
            ("split: (opened)", { fm.toggleSplit(nil) }, { fm.splitMode && whole() }),
            ("split: the pane the pointer rests in is the one in use", { pane(.right).debugPointerCame() }, { fm.focused == .right && window.firstResponder === fm.focusTarget }),
            ("split: and back", { pane(.left).debugPointerCame() }, { fm.focused == .left && window.firstResponder === fm.focusTarget }),
        ]
        for w: CGFloat in [900, 1000, 1240, 1470, 1700] {
            for side in [Side.left, .right] {
                steps.append(("split: \(Int(w)) wide with the \(side) pane in use, all of it is in the window", { width(w); fm.focus(side) }, { fm.focused == side && whole() }))
            }
        }
        steps += [
            ("split: a pane dragged as narrow as it goes still fits its header", { width(1000); fm.debugPanes.setPosition(10, ofDividerAt: 0) },
             { whole() && pane(.left).frame.width > 270 && pane(.left).frame.width < 300 }),
            ("split: while a filter is typed the other pane does not take over", {
                fm.focus(.left); pane(.left).debugHeader?.search.expand(); pane(.right).debugPointerCame()
            }, { window.firstResponder is NSText && fm.focused == .left }),
            ("split: (still so half a second later)", { size.origin.x = -1; after(0.5) { size.origin.x = before.minX } }, { size.origin.x == before.minX && fm.focused == .left }),
            ("split: (the filter is left)", { window.makeFirstResponder(fm.focusTarget); fm.debugPanes.setPosition(500, ofDividerAt: 0) }, { !(window.firstResponder is NSText) }),
        ]
        for theme in [AppTheme.filo, .glass, .standard] {
            for side in [Side.left, .right] {
                steps.append(("split: in \(theme.rawValue) the \(side) pane's edge has the theme's colour", { AppTheme.debugSwitch(to: theme, slow: 0.01); fm.focus(side) }, {
                    fm.focused == side && same(pane(side).debugRing, side.tone.edge) && pane(side.other).debugRing == nil
                        && pane(side).debugHeader?.debugFolderTint == side.tone.edge && pane(side).debugHeader?.debugFill != pane(side.other).debugHeader?.debugFill
                }))
            }
        }
        steps.append(("split: (closed)", { fm.toggleSplit(nil); window.setFrame(before, display: false) }, { !fm.splitMode }))
        run(steps, clipboard: false)
    }
}
#endif
