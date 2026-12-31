#if DEBUG
import AppKit

/// Test hook, development builds only.
///   sound    FILOFINDER_SOUND=<a song with a cover and a title>: it is played in the preview pane with controls of ours. Silent.
extension DebugTests {
    static func soundTest(_ fm: FileManagerWindowController, song: String) {
        let dir = emptyFolder(fm, "sound")
        guard FileManager.default.fileExists(atPath: song) else { log("sound: needs FILOFINDER_SOUND=<a song> → WRONG"); exit(1) }
        try? FileManager.default.copyItem(atPath: song, toPath: dir + "/song.mp3")
        try? FileManager.default.copyItem(atPath: "/System/Library/Sounds/Glass.aiff", toPath: dir + "/ping.aiff")
        FileManager.default.createFile(atPath: dir + "/broken.mp3", contents: Data("not a song".utf8))
        FileManager.default.createFile(atPath: dir + "/notes.txt", contents: Data("hello".utf8))
        let wasShown = fm.showPreview
        var pane: PreviewPaneView { fm.debugInspector }
        var player: VideoPreview { pane.debugVideo }
        func pick(_ name: String) { fm.activeTab.selection = [name]; fm.debugPanel.applySelection(); fm.selectionDidChange() }
        /// A click on `view`, `across` of its width from the left.
        func click(_ view: NSView, across: CGFloat = 0.5) {
            guard let window = view.window else { return }
            let at = view.convert(NSPoint(x: view.bounds.width * across, y: view.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false) // a button waits for it while it is held
            window.sendEvent(event(.leftMouseDown))
        }
        var stopped = 0.0
        func tiles() -> [GridTile] { fm.debugPanel.grid.visibleItems().compactMap { $0 as? GridTile } }
        func tile(_ name: String) -> GridTile? { tiles().first { $0.path.hasSuffix("/" + name) } }
        debugOnTimeout = { log("sound: shows \(pane.debugPreview), playing \(player.isPlaying) at \(player.fraction), clock \(player.debugClock), title \(player.debugCard.debugTitle) by \(player.debugCard.debugArtist), cover \(player.debugCard.debugHasCover), fits \(player.debugBarFits), size \(player.frame)") }
        run([
            ("sound: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 4 }),
            ("sound: a song is shown here, with its cover, title and artist", { if !fm.showPreview { fm.togglePreview(nil) }; pick("song.mp3") },
             { pane.debugPreview == "video" && player.isSound && player.debugCard.debugTitle == "Evening Walk" && player.debugCard.debugArtist.hasPrefix("Test Player") && player.debugCard.debugHasCover }),
            ("sound: its length is there before it plays", { if !player.debugMuted { player.toggleMute() } }, { player.debugClock == "0:00 / 1:35" && !player.isPlaying }),
            ("sound: Play and the other controls are all in view", {}, { player.debugBarFits && player.debugPlayKey.toolTip == "Play" }),
            ("sound: also in the lowest preview", { UserDefaults.standard.set(0.01, forKey: "previewShareOther"); pane.setFrameSize(pane.frame.size) }, { pane.debugPreviewHeight < 112 && player.debugBarFits }),
            ("sound: a click on Play plays it, and it becomes Pause", { pane.debugGrip.onReset(); click(player.debugPlayKey) }, { player.isPlaying && player.fraction > 0.005 && player.debugPlayKey.toolTip == "Pause" }),
            ("sound: a click on the bar goes there", { click(player.debugScrubber, across: 0.5) }, { abs(player.fraction - 0.5) < 0.05 && !player.debugScrubber.dragging }),
            ("sound: a click on Pause stops it where it is", { click(player.debugPlayKey) }, { stopped = player.fraction; return !player.isPlaying && stopped > 0.4 && player.debugPlayKey.toolTip == "Play" }),
            ("sound: one without a title goes by its file name", { pick("ping.aiff") }, { player.isSound && player.debugCard.debugTitle == "ping" && !player.debugCard.debugHasCover && player.debugClock.hasSuffix("0:01") }),
            ("sound: one that cannot be played is left to Quick Look", { pick("broken.mp3") }, { pane.debugPreview == "quicklook" }),
            ("sound: another file selected, the song stops", { pick("song.mp3"); player.toggle(); after(1) { pick("notes.txt") } }, { pane.debugPreview == "quicklook" && pane.debugShown == dir + "/notes.txt" && !player.isPlaying }),
            ("sound: the files themselves carry a play mark, a text file does not", { fm.setGridView(nil); pick("notes.txt") },
             { tiles().count == 4 && tiles().allSatisfy { $0.debugPlayMark == !$0.path.hasSuffix(".txt") } }),
            ("sound: it is in the middle, on a cover and on a plain icon", {}, { tile("song.mp3")?.debugPlayMarkCentred == true && tile("ping.aiff")?.debugPlayMarkCentred == true }),
            ("sound: a click on it opens the preview pane and plays the song", { if fm.showPreview { fm.togglePreview(nil) }; tile("song.mp3")?.debugClickPlay() },
             { fm.showPreview && fm.activeTab.selection == ["song.mp3"] && player.isSound && player.isPlaying }),
            ("sound: the ring on it fills as it goes", {}, { (tile("song.mp3")?.debugPlayback).map { $0.0 > 0.005 && $0.1 } ?? false }),
            ("sound: a second click pauses it", { tile("song.mp3")?.debugClickPlay() }, { !player.isPlaying && tile("song.mp3")?.debugPlayback.1 == false }),
            ("sound: a third goes on", { tile("song.mp3")?.debugClickPlay() }, { player.isPlaying }),
            ("sound: another one's mark plays that one instead", { tile("ping.aiff")?.debugClickPlay() },
             { fm.activeTab.selection == ["ping.aiff"] && player.path?.hasSuffix("ping.aiff") == true && tile("song.mp3")?.debugPlayback.1 == false && pane.startedPlaying?.hasSuffix("ping.aiff") == true }),
            ("sound: (put back)", { if fm.showPreview != wasShown { fm.togglePreview(nil) } }, { true }),
        ], clipboard: false)
    }
}
#endif
