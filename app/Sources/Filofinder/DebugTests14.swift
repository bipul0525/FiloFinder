#if DEBUG
import AppKit

/// Test hooks, development builds only.
///   uploads     a stand-in for a Google Drive folder (FILOFINDER_CLOUDSTORAGE, empty): what is put there says
///               how far it is on its way, and nothing that has no copy in the cloud yet goes without a question
///   cloudsafe   connected accounts (scripts/mock_cloud.py on FILOFINDER_MOCK): nothing is written over, no edit is lost
/// Both leave the clipboard alone.
extension DebugTests {
    static func installUploads(_ fm: FileManagerWindowController, env: [String: String]) -> Bool {
        switch env["FILOFINDER_TEST"] {
        case "uploads": after(1.0) { uploadsTest(fm) }
        case "cloudsafe": after(1.0) { cloudSafe(fm, port: env["FILOFINDER_MOCK"] ?? "18790") }
        default: return false
        }
        return true
    }

    private static func uploadsTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "uploads"), files = FileManager.default, watch = UploadWatch.shared
        let account = SyncedFolder.root + "/GoogleDrive-me@example.com", mine = account + "/My Drive"
        guard ProcessInfo.processInfo.environment["FILOFINDER_CLOUDSTORAGE"] != nil, !files.fileExists(atPath: account) else { log("uploads: needs FILOFINDER_CLOUDSTORAGE, an empty folder → WRONG"); exit(1) }
        // As Google's app makes it: the account's own folder takes nothing, "My Drive" in it does.
        try? files.createDirectory(atPath: mine, withIntermediateDirectories: true)
        try? files.createDirectory(atPath: account + "/.shortcut-targets-by-id", withIntermediateDirectories: true)
        chmod(account, 0o500)
        for (name, text) in [("one.txt", "one"), ("two.txt", "two"), ("moved.txt", "moved"), ("dragged.txt", "dragged"), ("plain.txt", "plain")] { files.createFile(atPath: dir + "/" + name, contents: Data(text.utf8)) }
        try? files.createDirectory(atPath: dir + "/Trip/Day 1", withIntermediateDirectories: true)
        for name in ["a.jpg", "Day 1/b.jpg"] { files.createFile(atPath: dir + "/Trip/" + name, contents: Data(name.utf8)) }
        func ls(_ path: String) -> [String] { ((try? files.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        var sheet: NSWindow? { fm.window?.attachedSheet }
        func words(_ v: NSView?) -> String { guard let v else { return "" }; return ([(v as? NSTextField)?.stringValue ?? ""] + v.subviews.map(words)).filter { !$0.isEmpty }.joined(separator: " | ") }
        /// FILOFINDER_PICTURES=<folder>: what the list and the question look like.
        func picture(_ view: NSView?, _ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["FILOFINDER_PICTURES"], let view else { return }
            view.appearance = NSAppearance(named: .aqua)
            view.wantsLayer = true
            view.effectiveAppearance.performAsCurrentDrawingAppearance { view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
            view.layoutSubtreeIfNeeded()
            if view.window == nil { view.setFrameSize(view.fittingSize); view.layoutSubtreeIfNeeded() }
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/" + name + ".png"))
        }
        func press(_ title: String) { func find(_ v: NSView) -> NSButton? { (v as? NSButton).flatMap { $0.title == title ? $0 : nil } ?? v.subviews.lazy.compactMap(find).first }; sheet?.contentView.flatMap(find)?.performClick(nil) }
        var clouds: [String] { fm.debugPanel.debugClouds }
        var job: TransferJob? { fm.ops.lastJob }
        var asked = ""
        let up = "icloud.and.arrow.up", there = "checkmark.icloud", away = "exclamationmark.icloud.fill"
        let view = fm.viewMode
        func finish() { fm.viewMode = view; chmod(account, 0o700); bringBack() }
        // Nothing of the test stays in the Trash.
        func bringBack() { for t in job?.result.trashed ?? [] where files.fileExists(atPath: t.trashed) { try? files.moveItem(atPath: t.trashed, toPath: t.original) } }
        debugOnTimeout = { log("uploads: at \(fm.activeTab.path) \(clouds) drive \(ls(mine)) here \(ls(dir)) waiting \(watch.pending.map { ($0.path as NSString).lastPathComponent }) batches \(watch.batches.map { $0.title + ", " + $0.detail }) sheet “\(words(sheet?.contentView))” job \(job?.state as Any) \(job?.result.errors ?? []) status \(fm.debugPane(.left).footer.debugUploads ?? "-")"); finish() }
        run([
            ("uploads: a click on Google Drive opens My Drive, not a folder with one folder in it", { fm.viewMode = .list; fm.navigate(to: SyncedFolder.landing(account)) }, { fm.activeTab.path == mine && !fm.activeTab.loading }),
            ("uploads: what is put in the account's own folder goes to My Drive, and the window goes along", { fm.navigate(to: account); after(0.8) { fm.ops.transfer([dir + "/one.txt"], mode: .copy, into: account) } },
             { job?.state == .done && ls(mine) == ["one.txt"] && fm.activeTab.path == mine }),
            ("uploads: the copy says it is not in the cloud yet", {}, { clouds == ["one.txt " + up] && fm.debugPane(.left).footer.debugUploads == "1 file still uploading" && fm.debugTransfersShown }),
            ("uploads: so does the list behind the ring", {}, { watch.batches.last?.title == "Google Drive is uploading “one.txt”" && watch.batches.last?.detail == "Keep the original until this is done" }),
            ("uploads: deleting the original now is stopped", { fm.ops.moveToTrash([dir + "/one.txt"]) }, { asked = words(sheet?.contentView); picture(sheet?.contentView, "question"); return asked.contains("“one.txt” is not in Google Drive yet") && asked.contains("Keep the original until then.") }),
            ("uploads: Keep It keeps it", { press("Keep It") }, { sheet == nil && text(dir + "/one.txt") == "one" }),
            ("uploads: so is deleting the only copy in the cloud folder", { fm.ops.moveToTrash([mine + "/one.txt"]) }, { asked = words(sheet?.contentView); return asked.contains("not in Google Drive yet") && asked.contains("This Mac may have the only copy.") }),
            ("uploads: (keep it)", { press("Keep It") }, { sheet == nil }),
            ("uploads: and deleting for good asks this first, then its own question", { fm.ops.deletePermanently([dir + "/one.txt"]) }, { words(sheet?.contentView).contains("not in Google Drive yet") }),
            ("uploads: (go on)", { press("Delete Anyway…") }, { words(sheet?.contentView).contains("permanently?") }),
            ("uploads: (no)", { press("Cancel") }, { sheet == nil && files.fileExists(atPath: dir + "/one.txt") }),
            ("uploads: when it has arrived the mark says so, and the ring goes", { CloudSync.debugSet(mine + "/one.txt", "uploaded") },
             { clouds == ["one.txt " + there] && watch.active.isEmpty && fm.debugPane(.left).footer.debugUploads == nil && watch.batches.last?.title == "“one.txt” is in Google Drive" }),
            ("uploads: then the original can go, with the usual question", { fm.ops.moveToTrash([dir + "/one.txt"]) }, { words(sheet?.contentView).contains("Move “one.txt” to the Trash?") }),
            ("uploads: (no)", { press("Cancel") }, { sheet == nil }),
            ("uploads: a folder counts every file in it", { fm.ops.transfer([dir + "/Trip"], mode: .copy, into: mine) }, { watch.count(under: mine + "/Trip") == 2 && clouds.contains("Trip " + up) }),
            ("uploads: half way it says how many", { CloudSync.debugSet(mine + "/Trip/a.jpg", "uploaded") }, { watch.batches.last?.detail == "1 of 2 uploaded · Keep the original until this is done" }),
            ("uploads: one file of it that is not there yet is enough to stop the folder being deleted", { fm.ops.moveToTrash([dir + "/Trip"]) }, { words(sheet?.contentView).contains("“b.jpg” is not in Google Drive yet") }),
            ("uploads: (keep it)", { press("Keep It") }, { sheet == nil }),
            ("uploads: an upload that failed says why, in red", { CloudSync.debugSet(mine + "/Trip/Day 1/b.jpg", "full") }, { guard watch.batches.last?.detail == "Google Drive is full. Keep the original." && watch.batches.last?.title == "1 file is not in Google Drive" && clouds.contains("Trip " + away) && fm.debugPane(.left).footer.debugUploads == "1 file could not be uploaded" else { return false }
                let list = TransfersPopover(); _ = list.view; list.viewWillAppear(); picture(list.view, "list"); list.viewDidDisappear(); return true }),
            ("uploads: it is still followed, and arrives", { CloudSync.debugSet(mine + "/Trip/Day 1/b.jpg", "uploaded"); CloudSync.debugSet(mine + "/Trip", "uploaded") }, { watch.active.isEmpty && clouds.contains("Trip " + there) }),
            ("uploads: a move into the cloud folder leaves the original in the Trash", { fm.ops.transfer([dir + "/moved.txt"], mode: .cut, into: mine) },
             { job?.state == .done && text(mine + "/moved.txt") == "moved" && !files.fileExists(atPath: dir + "/moved.txt") && (job?.result.trashed.first).flatMap { text($0.trashed) } == "moved" }),
            ("uploads: and that one may not be deleted for good yet", { fm.ops.deletePermanently([job?.result.trashed.first?.trashed ?? ""]) }, { words(sheet?.contentView).contains("“moved.txt” is not in Google Drive yet") }),
            ("uploads: (keep it)", { press("Keep It"); bringBack() }, { sheet == nil && text(dir + "/moved.txt") == "moved" }),
            ("uploads: a rename on the way is followed", { fm.activeTab.selection = []; fm.ops.rename([BatchRename.Change(path: mine + "/moved.txt", old: "moved.txt", new: "renamed.txt")]) },
             { ls(mine).contains("renamed.txt") && watch.pending.map(\.path) == [mine + "/renamed.txt"] && clouds.contains("renamed.txt " + up) }),
            ("uploads: it is remembered over a restart", {}, {
                let file = (ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"] ?? "") + "/uploads.json"
                return (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap { try? JSONDecoder().decode([UploadWatch.Batch].self, from: $0) }?.last?.items.map(\.path) == [mine + "/renamed.txt"]
            }),
            ("uploads: dragging into the cloud folder or out of it copies, within it or outside it moves", {}, {
                DragDrop.copies([dir + "/dragged.txt"], into: mine) && DragDrop.copies([mine + "/one.txt"], into: dir) && !DragDrop.copies([mine + "/one.txt"], into: mine + "/Trip") && !DragDrop.copies([dir + "/dragged.txt"], into: dir + "/Trip")
            }),
            ("uploads: a move within the cloud folder is a plain move", { fm.ops.transfer([mine + "/renamed.txt"], mode: .cut, into: mine + "/Trip") },
             { job?.state == .done && job?.result.trashed.isEmpty == true && ls(mine + "/Trip") == ["Day 1", "a.jpg", "renamed.txt"] && watch.pending.map(\.path) == [mine + "/Trip/renamed.txt"] }),
            ("uploads: icons carry the same marks", { CloudSync.debugSet(mine + "/Trip/renamed.txt", "full"); fm.viewMode = .grid; fm.navigate(to: mine + "/Trip") }, { clouds == ["Day 1 " + up, "a.jpg " + there, "renamed.txt " + away] || clouds.contains("renamed.txt " + away) && clouds.contains("a.jpg " + there) }),
            ("uploads: an ordinary folder has none", { CloudSync.debugSet(mine + "/Trip/renamed.txt", "uploaded"); fm.navigate(to: dir) }, { fm.activeTab.path == dir && !fm.activeTab.loading && clouds.isEmpty && watch.active.isEmpty }),
            ("uploads: and its files are deleted with the usual question", { fm.ops.moveToTrash([dir + "/plain.txt"]) }, { words(sheet?.contentView).contains("Move “plain.txt” to the Trash?") }),
            ("uploads: (no)", { press("Cancel") }, { sheet == nil }),
            ("uploads: a new folder and a new file go to My Drive as well", { fm.ops.newFile(in: account) }, { ls(mine).contains("untitled.txt") }),
            ("uploads: (end)", { sheet.map { fm.window?.endSheet($0) } }, { sheet == nil }),
            ("uploads: what a failed copy was to replace is put back", {
                files.createFile(atPath: mine + "/two.txt", contents: Data("older".utf8))
                chmod(dir + "/two.txt", 0)
                fm.ops.debugReplace(dir + "/two.txt", into: mine)
            }, { job?.state == .failed && text(mine + "/two.txt") == "older" }),
        ], clipboard: false, done: { chmod(dir + "/two.txt", 0o600); finish(); exit(0) })
    }

    private static func cloudSafe(_ fm: FileManagerWindowController, port: String) {
        let dir = emptyFolder(fm, "cloudsafe"), files = FileManager.default, page = fm.cloudPage, accounts = CloudAccounts.shared
        files.createFile(atPath: dir + "/notes.txt", contents: Data("first".utf8))
        try? files.createDirectory(atPath: dir + "/new/Album", withIntermediateDirectories: true)
        files.createFile(atPath: dir + "/new/notes.txt", contents: Data("second".utf8))
        files.createFile(atPath: dir + "/new/Album/a.txt", contents: Data("a".utf8))
        var opened = ""
        var job: TransferJob? { Transfers.shared.jobs.last }
        var account: CloudAccount? { accounts.accounts.first }
        page.opener = { opened = $0 }
        final class Quiet: TransferProgress { func advanced(bytes: UInt64) {} }
        func there(_ path: String) -> String? {
            guard let account, let client = accounts.client(for: account.id) else { return nil }
            let tmp = NSTemporaryDirectory() + "ff-safe-\(UUID().uuidString)"
            defer { try? files.removeItem(atPath: tmp) }
            try? client.download(path: path, dest: tmp, control: TransferControl(), progress: Quiet())
            return try? String(contentsOfFile: tmp, encoding: .utf8)
        }
        func edit(_ text: String, _ later: TimeInterval) {
            try? text.write(toFile: opened, atomically: true, encoding: .utf8)
            try? files.setAttributes([.modificationDate: Date().addingTimeInterval(later)], ofItemAtPath: opened)
        }
        debugOnTimeout = { log("cloudsafe: names \(page.debugNames) job \(job?.title ?? "-") \(job?.state as Any) \(job?.result.errors ?? []) opened \(opened) form \(page.debugFormError)") }
        run([
            ("cloudsafe: (connect)", { fm.showCloud(account: nil); page.debugFill(provider: "r2", name: "Safe R2", endpoint: "http://127.0.0.1:\(port)", key: "TESTKEY", secret: "TESTSECRET", bucket: "docs"); page.connect() },
             { page.debugTitle == "Safe R2" && !page.debugLoading }),
            ("cloudsafe: (a file is there)", { page.upload([dir + "/notes.txt", dir + "/new/Album"]) }, { job?.state == .done && page.debugNames == ["Album/", "notes.txt"] }),
            ("cloudsafe: another one of that name does not replace it", { page.upload([dir + "/new/notes.txt", dir + "/new/Album"]) },
             { job?.state == .done && page.debugNames == ["Album/", "Album 2/", "notes 2.txt", "notes.txt"] && there("notes.txt") == "first" && there("notes 2.txt") == "second" && there("Album 2/a.txt") == "a" }),
            ("cloudsafe: (a file is opened)", { page.debugSelect(["notes.txt"]); page.openSelected() }, { (try? String(contentsOfFile: opened, encoding: .utf8)) == "first" }),
            ("cloudsafe: an edit that cannot be sent stays here", { CloudOps.debugOffline = true; CloudOps.retryAfter = 600; edit("edited", 5); CloudOps.checkOpened(window: fm.window) },
             { job?.state == .failed && there("notes.txt") == "first" && (try? String(contentsOfFile: opened, encoding: .utf8)) == "edited" }),
            ("cloudsafe: opening the file again shows the edit, not the older one from the cloud", { opened = ""; page.debugSelect(["notes.txt"]); page.openSelected() }, { (try? String(contentsOfFile: opened, encoding: .utf8)) == "edited" }),
            ("cloudsafe: (and it has been tried again)", { CloudOps.checkOpened(window: fm.window) }, { job?.state == .failed && Transfers.shared.active.isEmpty }),
            ("cloudsafe: after a restart it is sent", { CloudOps.debugOffline = false; CloudOps.debugRelaunch() }, { there("notes.txt") == "edited" && Transfers.shared.active.isEmpty }),
            ("cloudsafe: (another is opened)", { opened = ""; page.reload(); after(0.6) { page.debugSelect(["notes 2.txt"]); page.openSelected() } }, { (try? String(contentsOfFile: opened, encoding: .utf8)) == "second" }),
            ("cloudsafe: changed there as well meanwhile, both versions stay", {
                CloudOps.run({ Thread.sleep(forTimeInterval: 1.2); try accounts.client(for: account!.id)?.upload(src: dir + "/notes.txt", path: "notes 2.txt", control: TransferControl(), progress: Quiet()) }) { _ in
                    edit("mine", 9)
                    CloudOps.checkOpened(window: fm.window)
                }
            }, { there("notes 2.txt") == "first" && there("notes 2 2.txt") == "mine" }),
            ("cloudsafe: deleting a file that is being uploaded is stopped", {
                files.createFile(atPath: dir + "/big.bin", contents: Data(count: 40_000_000))
                Transfers.shared.debugStartPaused = true
                page.upload([dir + "/big.bin"])
                Transfers.shared.debugStartPaused = false
                fm.ops.moveToTrash([dir + "/big.bin"])
            }, { func words(_ v: NSView) -> String { ((v as? NSTextField)?.stringValue ?? "") + v.subviews.map(words).joined() }
                return fm.window?.attachedSheet?.contentView.map(words)?.contains("“big.bin” is still being copied") == true }),
            ("cloudsafe: (it goes on)", { fm.window?.attachedSheet.map { fm.window?.endSheet($0) }; job.map { Transfers.shared.setPaused($0, false) } }, { job?.state == .done && files.fileExists(atPath: dir + "/big.bin") }),
        ], clipboard: false, done: { account.map { accounts.remove($0.id) }; exit(0) })
    }
}
#endif
