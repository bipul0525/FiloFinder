import AppKit

/// Cut / copy / paste, rename, new folder, duplicate, Trash and undo.
/// All disk work runs on one background queue through the Rust core, which
/// never overwrites and never leaves half-copied files (PLAN §5).
final class FileOps {
    enum Mode { case copy, cut }

    struct Clipboard {
        let mode: Mode
        let paths: [String]
        /// NSPasteboard change count when we wrote it; if Finder copies
        /// something later, the system pasteboard wins.
        let changeCount: Int
    }

    /// A reversible operation, recorded after it ran (undo applies the inverse).
    enum Undo {
        case moved([(from: String, to: String)])
        case created([String])
        case renamed(from: String, to: String)
        case trashed([(original: String, trashed: String)])
        /// Moved to another drive with the originals kept in the Trash.
        case archived(moved: [(from: String, to: String)], trashed: [(original: String, trashed: String)])
    }

    private(set) var clipboard: Clipboard?
    private(set) var undoStack: [(title: String, op: Undo)] = []
    var busy: Bool { running > 0 }
    private var running = 0
    /// What is on its way out of its folder (to the Trash, deleted, moved): the file list shows it as leaving.
    private(set) var leaving: Set<String> = []
    private let queue = DispatchQueue(label: "app.filofinder.jobs", qos: .userInitiated)
    private unowned let fm: FileManagerWindowController

    init(fm: FileManagerWindowController) {
        self.fm = fm
    }

    var cutPaths: Set<String> {
        guard let c = clipboard, c.mode == .cut, c.changeCount == NSPasteboard.general.changeCount else { return [] }
        return Set(c.paths)
    }

    var canPaste: Bool {
        if let c = clipboard, c.changeCount == NSPasteboard.general.changeCount { return true }
        return !pasteboardFiles().isEmpty || looseKind != nil
    }

    /// What a paste would make when the clipboard holds no files: a picture
    /// copied in a browser or a screenshot, a web link, or some text.
    enum Loose { case picture, link, text }

    var looseKind: Loose? {
        let pb = NSPasteboard.general
        if !pasteboardFiles().isEmpty { return nil }
        if ImageClipboard.hasImage { return .picture }
        guard let text = pb.availableType(from: [.string]).flatMap({ _ in pb.string(forType: .string) })?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return Self.webLink(text) != nil ? .link : .text
    }

    /// A picture is on the clipboard: by itself, or as the one file that was copied.
    var holdsPicture: Bool { ImageClipboard.file != nil || looseKind == .picture }

    private static func webLink(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    /// Items a paste would bring in (for "Paste Item" vs "Paste Items").
    var pendingCount: Int {
        if let c = clipboard, c.changeCount == NSPasteboard.general.changeCount { return c.paths.count }
        let files = pasteboardFiles().count
        return files == 0 && looseKind != nil ? 1 : files
    }

    var canUndo: Bool { !undoStack.isEmpty && !busy }
    var undoTitle: String? { undoStack.last?.title }

    // MARK: Clipboard

    func copy(_ paths: [String]) { put(paths, mode: .copy) }
    func cut(_ paths: [String]) { put(paths, mode: .cut) }
    #if DEBUG
    func debugHold(_ paths: [String]) {
        clipboard = Clipboard(mode: .cut, paths: paths, changeCount: NSPasteboard.general.changeCount)
        UI.hud("Cut \(count(paths.count)) — paste to move", in: fm.window)
    }
    #endif

    private func put(_ paths: [String], mode: Mode) {
        guard !paths.isEmpty else { return }
        // Also on the system pasteboard, so Finder and other apps can paste copies.
        let pb = NSPasteboard.general
        pb.clearContents()
        // From an archive things can only be copied out.
        let packed = paths.contains(where: Packed.isInside)
        let mode = packed ? .copy : mode
        // One picture: the picture itself goes with the file, so it can be pasted into a chat or a document too.
        let picture = !packed && mode == .copy && paths.count == 1 && ImageClipboard.canCarry(paths[0])
        if packed {
            pb.writeObjects(paths.map(Packed.Copied.item))
        } else if picture {
            ImageClipboard.put(file: paths[0])
        } else {
            pb.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        }
        clipboard = Clipboard(mode: mode, paths: paths, changeCount: pb.changeCount)
        if mode == .cut { ImageClipboard.cutAt = pb.changeCount }
        fm.clipboardCard.check()
        // The card shows the picture and what it was copied as: a note over it would say it twice.
        if picture, fm.clipboardCard.isOut { return }
        UI.hud(mode == .cut ? "Cut \(count(paths.count)) — paste to move" : picture ? "Picture copied as \(ImageClipboard.kindName(of: paths[0]))" : "Copied \(count(paths.count))", in: fm.window)
    }

    private func pasteboardFiles() -> [String] {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.map(\.path) ?? []
    }

    // MARK: Paste

    /// Where things put in `folder` really go: a Google account's own folder takes nothing, "My Drive" in it does.
    /// When that is the open folder, the window goes along, so what was put there can be seen.
    private func land(_ folder: String) -> String {
        let real = SyncedFolder.landing(folder)
        if real != folder, fm.activeTab.path == folder { fm.navigate(to: real) }
        return real
    }

    func paste(into dest: String) {
        let sources: [String]
        let mode: Mode
        if let c = clipboard, c.changeCount == NSPasteboard.general.changeCount {
            sources = c.paths
            mode = c.mode
        } else {
            sources = pasteboardFiles() // copied in Finder or another app
            mode = .copy
        }
        guard !sources.isEmpty else { pasteLoose(into: dest); return }
        let dest = land(dest)
        transfer(sources, mode: mode, into: dest) { [weak self] in
            if mode == .cut { self?.clipboard = nil }
        }
    }

    /// The clipboard holds no files: its picture, link or text becomes a new file in `dest`.
    /// `format` is "png", "jpeg" or "heic": a copied picture, or picture file, becomes a file of that kind.
    /// When it is not said, a picture keeps the format it was copied in, or becomes a PNG.
    func pasteLoose(into dest: String, format: String? = nil) {
        guard let kind = format != nil && holdsPicture ? .picture : looseKind else { NSSound.beep(); return }
        let dest = land(dest)
        let pb = NSPasteboard.general
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let when = f.string(from: Date())
        // The clipboard is read here, on the main thread, and only because Paste was chosen.
        var name: String
        var make: (String) -> Bool
        switch kind {
        case .picture:
            guard let found = ImageClipboard.read() else { UI.hud("The picture on the clipboard could not be read", in: fm.window); return }
            let format = format ?? found.format ?? "png"
            name = "\(found.name ?? "Pasted Image \(when)").\(ImageClipboard.fileExtension(format))"
            make = { path in
                // Written as it was copied when it has that format already; otherwise made from the picture.
                guard let data = (format == found.format ? found.data : nil) ?? ImageClipboard.data(found.image, format: format) else { return false }
                return FileManager.default.createFile(atPath: path, contents: data)
            }
        case .link:
            guard let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), let url = Self.webLink(text) else { return }
            name = (url.host ?? "Link").replacingOccurrences(of: "www.", with: "") + ".webloc"
            make = { path in
                guard let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0) else { return false }
                return FileManager.default.createFile(atPath: path, contents: data)
            }
        case .text:
            guard let text = pb.string(forType: .string) else { return }
            name = "Pasted Text \(when).txt"
            make = { path in FileManager.default.createFile(atPath: path, contents: Data(text.utf8)) }
        }
        let said = kind == .picture ? "Picture saved as" : kind == .link ? "Link saved as" : "Text saved as"
        run("Pasting") { _ in
            name = uniqueName(dir: dest, name: name)
            let path = (dest as NSString).appendingPathComponent(name)
            guard make(path) else {
                return Outcome(undo: nil, select: [], errors: ["“\(name)” could not be written here."], summary: nil)
            }
            return Outcome(undo: ("Paste", .created([path])), select: [name], errors: [], summary: "\(said) “\(name)”")
        }
    }

    /// Shared by paste and drag-and-drop: move or copy `sources` into `dest`,
    /// asking about name conflicts first.
    /// `finished` gets the job when it ends (what moved, what failed).
    func transfer(_ sources: [String], mode: Mode, into dest: String, disposal: TransferJob.Disposal = .delete,
                  finished: ((TransferJob) -> Void)? = nil, done: (() -> Void)? = nil) {
        guard Packed.place(dest) == nil else { UI.hud("Archives can be looked into, not changed", in: fm.window); return }
        let dest = land(dest)
        // Out of an archive: a job of its own.
        let packed = sources.filter(Packed.isInside)
        if !packed.isEmpty {
            takeOut(packed, into: dest)
            let rest = sources.filter { !packed.contains($0) }
            if rest.isEmpty { done?() } else { transfer(rest, mode: mode, into: dest, disposal: disposal, finished: finished, done: done) }
            return
        }
        // Moving items into the folder they already live in does nothing.
        let pending = mode == .cut ? sources.filter { ($0 as NSString).deletingLastPathComponent != dest } : sources
        guard !pending.isEmpty else { done?(); return }

        // Conflicts: same name already in the destination (copies into their
        // own folder are just duplicates and always "keep both").
        let fmgr = FileManager.default
        let conflicts = pending.filter { src in
            let sameFolder = (src as NSString).deletingLastPathComponent == dest
            return !sameFolder && fmgr.fileExists(atPath: (dest as NSString).appendingPathComponent((src as NSString).lastPathComponent))
        }
        resolveConflicts(conflicts, dest: dest) { [weak self] resolution in
            guard let self, let resolution else { return }
            self.runPaste(pending, mode: mode, dest: dest, resolution: resolution, conflicts: Set(conflicts), disposal: disposal,
                          finished: finished, done: done)
        }
    }

    enum Resolution { case keepBoth, replace, skip }

    private func resolveConflicts(_ conflicts: [String], dest: String, then: @escaping (Resolution?) -> Void) {
        guard !conflicts.isEmpty, let window = fm.window else { then(.keepBoth); return }
        let alert = NSAlert()
        let first = (conflicts[0] as NSString).lastPathComponent
        alert.messageText = conflicts.count == 1
            ? "An item named “\(first)” already exists in this folder."
            : "\(conflicts.count) items with the same names already exist in this folder."
        alert.informativeText = "Replace moves the existing items to the Trash. Keep Both gives the new items a free name."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Both")
        let replace = alert.addButton(withTitle: "Replace")
        replace.hasDestructiveAction = true
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn: then(.keepBoth)
            case .alertSecondButtonReturn: then(.replace)
            case .alertThirdButtonReturn: then(.skip)
            default: then(nil)
            }
        }
    }

    /// Hands the work to the transfer queue, which shows progress and can
    /// be paused or cancelled. Other operations stay available meanwhile.
    private func runPaste(_ sources: [String], mode: Mode, dest: String, resolution: Resolution, conflicts: Set<String>,
                          disposal: TransferJob.Disposal = .delete, finished: ((TransferJob) -> Void)? = nil, done: (() -> Void)?) {
        var items: [TransferJob.Item] = []
        // Names given out in this batch, so two "keep both" items never get the same one.
        var taken = Set<String>()
        for src in sources {
            var name = (src as NSString).lastPathComponent
            var replaces = false
            let sameFolder = (src as NSString).deletingLastPathComponent == dest
            if conflicts.contains(src) {
                switch resolution {
                case .skip: continue
                case .keepBoth: name = freeName(name, in: dest, taken: taken)
                case .replace: replaces = true
                }
            } else if sameFolder || taken.contains(name) {
                name = freeName(name, in: dest, taken: taken) // duplicate in place
            }
            taken.insert(name)
            items.append(.init(source: src, name: name, replaces: replaces))
        }
        guard !items.isEmpty else { done?(); return }
        let moving = mode == .cut ? items.map(\.source) : []
        // Into a cloud folder, or out of one: a move is a copy that is compared, and the original waits in the
        // Trash. It takes no more room on the same disk, and nothing depends on the upload having worked.
        let cloud = mode == .cut && items.contains { CloudSync.crosses($0.source, dest) }
        let disposal: TransferJob.Disposal = cloud ? .trash : disposal
        markLeaving(moving)
        lastJob = Transfers.shared.add(mode: mode, disposal: disposal, dest: dest, items: items) { [weak self] job in
            guard let self else { return }
            self.unmarkLeaving(moving)
            let r = job.result
            if mode == .cut, !r.moved.isEmpty {
                // An archived original sits in the Trash: undo puts it back and removes the copy.
                self.undoStack.append(r.trashed.isEmpty ? ("Move", .moved(r.moved)) : ("Move", .archived(moved: r.moved, trashed: r.trashed)))
            } else if !r.created.isEmpty {
                self.undoStack.append(("Copy", .created(r.created)))
            }
            let inTrash = Dictionary(r.trashed.map { ($0.original, $0.trashed) }, uniquingKeysWith: { a, _ in a })
            for m in r.moved { UploadWatch.shared.moved(m.from, to: m.to) }
            if mode == .cut { UploadWatch.shared.landed(r.moved.filter { CloudSync.crosses($0.from, $0.to) }.map { (inTrash[$0.from], $0.to) }) }
            else {
                // A "keep both" has another name than its original.
                let from = Dictionary(items.map { ($0.name, $0.source) }, uniquingKeysWith: { a, _ in a })
                UploadWatch.shared.landed(r.created.map { (from[($0 as NSString).lastPathComponent], $0) })
            }
            done?()
            finished?(job)
            let landed = (r.moved.map(\.to) + r.created).map { ($0 as NSString).lastPathComponent }
            self.fm.operationFinished(select: self.fm.activeTab.path == dest ? landed : [])
            switch job.state {
            case .done:
                // On this Mac's side of the cloud folder. It is in the cloud when the upload is done, and not before.
                let place = CloudSync.place(of: dest)?.name
                UI.hud("\(mode == .cut ? "Moved" : "Copied") \(count(landed.count))" + (place.map { ". \($0) is uploading \(landed.count == 1 ? "it" : "them") now" } ?? "")
                       + (r.replaced == 0 ? "" : " · replaced \(r.replaced) (in Trash)") + (cloud ? " · \(r.trashed.count == 1 ? "the original is" : "the originals are") in the Trash" : ""),
                       in: self.fm.window)
            case .cancelled:
                UI.hud("Cancelled · \(count(landed.count)) \(mode == .cut ? "moved" : "copied")", in: self.fm.window)
            default:
                self.showErrors(r.errors)
            }
        }
    }

    /// A name not used in `dir` and not handed out already in this batch.
    private func freeName(_ name: String, in dir: String, taken: Set<String>) -> String {
        let first = uniqueName(dir: dir, name: name)
        guard taken.contains(first) else { return first }
        let ns = name as NSString
        let (base, ext) = (ns.deletingPathExtension, ns.pathExtension)
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !taken.contains(candidate), !FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(candidate)) {
                return candidate
            }
            n += 1
        }
    }

    #if DEBUG
    /// Test hook: "Replace" was chosen for a name that is taken.
    func debugReplace(_ source: String, into dest: String) { runPaste([source], mode: .copy, dest: dest, resolution: .replace, conflicts: [source], done: nil) }
    #endif

    /// The transfer started last (tests, and the status line).
    private(set) var lastJob: TransferJob?

    // MARK: Single operations

    func newFolder(in dir: String) {
        let dir = land(dir)
        run("Creating a folder") { _ in
            do {
                let path = try Filofinder.newFolder(dir: dir)
                return Outcome(undo: ("New Folder", .created([path])), select: [(path as NSString).lastPathComponent],
                               errors: [], summary: nil, renameAfter: path)
            } catch {
                return Outcome(undo: nil, select: [], errors: ["\(error)"], summary: nil)
            }
        }
    }

    /// An empty text file, named and ready to be renamed (like New Folder).
    func newFile(in dir: String) {
        let dir = land(dir)
        run("Creating a file") { _ in
            let path = (dir as NSString).appendingPathComponent(uniqueName(dir: dir, name: "untitled.txt"))
            // Never over an existing file: O_EXCL fails if something took the name meanwhile.
            let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else { return Outcome(undo: nil, select: [], errors: ["Could not create a file here: \(String(cString: strerror(errno)))"], summary: nil) }
            Darwin.close(fd)
            return Outcome(undo: ("New File", .created([path])), select: [(path as NSString).lastPathComponent],
                           errors: [], summary: nil, renameAfter: path)
        }
    }

    func duplicate(_ paths: [String]) {
        run("Duplicating \(named(paths))", files: paths, cancellable: true) { work in
            var created: [String] = []
            var errors: [String] = []
            work.expect(transferSize(paths: paths, destDir: (paths.first.map { ($0 as NSString).deletingLastPathComponent }) ?? "/", mode: .copy).units, bytes: true)
            for src in paths {
                let dir = (src as NSString).deletingLastPathComponent
                if paths.count > 1 { work.now((src as NSString).lastPathComponent) }
                do {
                    created.append(try transferItem(src: src, destDir: dir, name: uniqueName(dir: dir, name: (src as NSString).lastPathComponent),
                                                    mode: .copy, control: work.control ?? TransferControl(), progress: work))
                } catch FfiError.Cancelled { break } catch { errors.append("\(error)") }
            }
            return Outcome(undo: created.isEmpty ? nil : ("Duplicate", .created(created)),
                           select: created.map { ($0 as NSString).lastPathComponent }, errors: errors,
                           summary: "Duplicated \(count(created.count))")
        }
    }

    func rename(_ path: String) {
        guard let window = fm.window else { return }
        let old = (path as NSString).lastPathComponent
        let alert = NSAlert()
        alert.messageText = "Rename “\(old)”"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = old
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let new = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !new.isEmpty, new != old else { return }
            self.run("Renaming “\(old)”") { _ in
                do {
                    let to = try renameItem(path: path, newName: new)
                    return Outcome(undo: ("Rename", .renamed(from: path, to: to)), select: [new], errors: [], summary: nil)
                } catch {
                    return Outcome(undo: nil, select: [old], errors: ["\(error)"], summary: nil)
                }
            }
        }
        // Select the name without its extension, like Finder.
        DispatchQueue.main.async {
            let ext = (old as NSString).pathExtension
            let length = ext.isEmpty ? old.utf16.count : old.utf16.count - ext.utf16.count - 1
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: max(length, 0))
        }
    }

    /// Every delete asks first (the items can still be restored from the
    /// Trash or with ⌘Z, but nothing disappears by accident).
    /// Renames many items in one step (one Undo). Names are swapped
    /// through temporary ones, so "a → b" and "b → a" in one go works.
    func rename(_ changes: [BatchRename.Change]) {
        guard !changes.isEmpty else { return }
        run("Renaming \(count(changes.count))") { work in
            work.expect(UInt64(changes.count), bytes: false)
            var done: [(String, String)] = []
            var errors: [String] = []
            var staged: [(temp: String, change: BatchRename.Change)] = []
            for (i, c) in changes.enumerated() {
                do {
                    let temp = try renameItem(path: c.path, newName: ".ffrename-\(i)-\(UUID().uuidString.prefix(8))")
                    staged.append((temp, c))
                } catch { errors.append("\(c.old): \(error)") }
            }
            for s in staged {
                defer { work.advanced(bytes: 1) }
                do {
                    done.append((s.change.path, try renameItem(path: s.temp, newName: s.change.new)))
                } catch {
                    errors.append("\(s.change.old): \(error)")
                    _ = try? renameItem(path: s.temp, newName: s.change.old) // back to what it was
                }
            }
            return Outcome(undo: done.isEmpty ? nil : ("Rename \(count(done.count))", .moved(done)),
                           select: done.map { ($0.1 as NSString).lastPathComponent }, errors: errors, summary: "Renamed \(count(done.count))")
        }
    }

    /// Undoes the last `steps` operations, one after another.
    func undo(steps: Int) {
        guard steps > 0, canUndo else { return }
        undo()
        guard steps > 1 else { return }
        func wait() {
            if busy { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: wait) } else { undo(steps: steps - 1) }
        }
        wait()
    }

    func moveToTrash(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        checkCopies(of: paths, anyway: paths.count == 1 ? "Move to Trash Anyway" : "Move All to Trash Anyway", go: { [weak self] in self?.performMoveToTrash(paths) }) { [weak self] in self?.askMoveToTrash(paths) }
    }

    /// Stops before the only safe copy of something goes: one that is still being uploaded, or read by a copy
    /// under way. `safe` runs when there is nothing to worry about, `go` when it is wanted all the same.
    private func checkCopies(of paths: [String], anyway: String, go: @escaping () -> Void, safe: @escaping () -> Void) {
        UploadWatch.shared.risk(of: paths) { [weak self] risk in
            guard let risk else { safe(); return }
            guard let window = self?.fm.window else { return }
            let alert = NSAlert()
            let name = (risk.files[0] as NSString).lastPathComponent, one = risk.files.count == 1, n = risk.files.count.formatted()
            if risk.isReading {
                alert.messageText = one ? "“\(name)” is still being copied" : "\(n) of these are still being copied"
                alert.informativeText = "If \(one ? "it goes" : "they go") now, the copy will not be finished. Wait until it is done."
            } else {
                alert.messageText = one ? "“\(name)” is not in \(risk.place) yet" : "\(n) files are not in \(risk.place) yet"
                let state = risk.problem.map { "\(risk.place) could not take \(one ? "it" : "them"): \($0)" } ?? "\(one ? "It is" : "They are") still being uploaded."
                alert.informativeText = state + " " + (risk.isOriginal ? "Keep the original\(one ? "" : "s") until then." : "This Mac may have the only copy.")
            }
            alert.alertStyle = .warning
            alert.addButton(withTitle: one ? "Keep It" : "Keep Them")
            let button = alert.addButton(withTitle: anyway)
            button.hasDestructiveAction = true
            alert.beginSheetModal(for: window) { response in
                // After the sheet has gone: what follows may show one of its own.
                if response == .alertSecondButtonReturn { DispatchQueue.main.async(execute: go) }
            }
        }
    }

    private func askMoveToTrash(_ paths: [String]) {
        guard let window = fm.window else { return }
        let alert = NSAlert()
        alert.messageText = paths.count == 1
            ? "Move “\((paths[0] as NSString).lastPathComponent)” to the Trash?"
            : "Move \(paths.count.formatted()) items to the Trash?"
        alert.informativeText = "You can put them back from the Trash, or undo with ⌘Z."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performMoveToTrash(paths)
        }
    }

    func performMoveToTrash(_ paths: [String]) {
        run("Moving \(named(paths)) to the Trash", kind: .trash, files: paths, leaving: true, cancellable: paths.count > 1) { work in
            var trashed: [(String, String)] = []
            var stuck: [StuckItem] = []
            if paths.count > 1 { work.expect(UInt64(paths.count), bytes: false) }
            for p in paths {
                if work.isCancelled { break }
                work.now(paths.count > 1 ? (p as NSString).lastPathComponent : Self.sizeText(p))
                defer { work.advanced(bytes: 1) }
                #if DEBUG
                Thread.sleep(forTimeInterval: Self.debugSlow)
                #endif
                do {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: &out)
                    trashed.append((p, out?.path ?? ""))
                    TrashBook.record(trashed: out?.path ?? "", original: p)
                } catch {
                    stuck.append(StuckItem(path: p, error: error))
                }
            }
            return Outcome(undo: trashed.isEmpty ? nil : ("Move to Trash", .trashed(trashed)), select: [], errors: [],
                           summary: trashed.isEmpty ? nil : "Moved \(trashed.count == 1 ? named(trashed.map(\.0)) : count(trashed.count)) to the Trash", stuck: stuck, offersUndo: true)
        }
    }

    func deletePermanently(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let ask = { [weak self] in self?.askDelete(paths) ?? () }
        // Deleting for good always asks its own question too.
        checkCopies(of: paths, anyway: "Delete Anyway…", go: ask, safe: ask)
    }

    private func askDelete(_ paths: [String]) {
        guard let window = fm.window else { return }
        let alert = NSAlert()
        alert.messageText = paths.count == 1
            ? "Delete “\((paths[0] as NSString).lastPathComponent)” permanently?"
            : "Delete \(paths.count) items permanently?"
        alert.informativeText = paths.count == 1 ? "This item will be deleted immediately. You can’t undo this action."
            : "These items will be deleted immediately. You can’t undo this action."
        // As Finder asks it: plain buttons, Delete first, no red.
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.run("Deleting \(named(paths))", kind: .delete, files: paths, leaving: true, cancellable: true) { work in
                let (done, errors) = Self.delete(paths, work)
                return Outcome(undo: nil, select: [], errors: errors, summary: "Deleted \(count(done))")
            }
        }
    }

    /// Deletes for good, one file at a time so it can be counted and stopped. Worker thread.
    private static func delete(_ paths: [String], _ work: Work) -> (done: Int, errors: [String]) {
        var errors: [String] = []
        var done = 0
        work.now("Counting…")
        work.expect(transferSize(paths: paths, destDir: "/", mode: .copy).items, bytes: false)
        for p in paths {
            work.now((p as NSString).lastPathComponent)
            #if DEBUG
            Thread.sleep(forTimeInterval: debugSlow)
            #endif
            do {
                try deleteTracked(path: p, control: work.control ?? TransferControl(), progress: work)
                done += 1
            } catch FfiError.Cancelled { break } catch { errors.append("\(error)") }
        }
        return (done, errors)
    }

    /// "4.2 GB" for a file; nothing for a folder, which would first have to be added up.
    private static func sizeText(_ path: String) -> String {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(st.st_size), countStyle: .file)
    }

    #if DEBUG
    /// Test hook: each item takes this much longer, as a very large one would.
    static var debugSlow: TimeInterval = 0
    #endif

    /// Unpacks an archive beside itself, or into `folder`.
    func extract(_ archive: String, into folder: String? = nil) {
        let dir = folder.map(land) ?? (archive as NSString).deletingLastPathComponent
        let name = (archive as NSString).lastPathComponent
        run("Extracting “\(name)”", kind: .unzip, files: [archive], cancellable: true) { [weak self] work in
            do {
                work.expect(packedSize(paths: [archive]), bytes: true)
                let r = try extractArchive(archive: archive, destDir: dir, password: Packed.password(for: archive), control: work.control ?? TransferControl(), progress: work)
                let out = (r.output as NSString).lastPathComponent
                var summary = "Extracted \(r.files.formatted()) \(r.files == 1 ? "file" : "files") to “\(out)”"
                if r.skippedJunk > 0 { summary += " · \(r.skippedJunk) system files skipped" }
                var errors = r.failed
                if r.skippedUnsafe > 0 { errors.append("\(r.skippedUnsafe) unsafe entries were skipped (paths or links leaving the folder).") }
                return Outcome(undo: ("Extract", .created([r.output])), select: folder == nil ? [out] : [], errors: errors, summary: summary)
            } catch FfiError.Cancelled {
                return Outcome(undo: nil, select: [], errors: [], summary: "Extracting “\(name)” was stopped. Nothing was left behind.")
            } catch {
                if let wrong = Packed.passwordProblem(error) {
                    return Outcome(select: [], errors: [], password: (archive, wrong, { self?.extract(archive, into: folder) }))
                }
                return Outcome(undo: nil, select: [], errors: ["\(name): \(error)"], summary: nil)
            }
        }
    }

    /// Takes items out of an archive and puts them in `dest`, beside what is there.
    func takeOut(_ paths: [String], into dest: String) {
        guard let first = paths.first, let archive = Packed.place(first)?.archive else { return }
        let dest = land(dest)
        let label = paths.count == 1 ? "“\((first as NSString).lastPathComponent)”" : count(paths.count)
        run("Taking \(label) out of “\((archive as NSString).lastPathComponent)”", kind: .unzip, cancellable: true) { [weak self] work in
            do {
                work.expect(packedSize(paths: paths), bytes: true)
                let r = try packedTakeOut(paths: paths, destDir: dest, password: Packed.password(for: archive), control: work.control ?? TransferControl(), progress: work)
                var errors = r.failed
                if r.skippedUnsafe > 0 { errors.append("\(r.skippedUnsafe) unsafe entries were skipped (paths or links leaving the folder).") }
                let names = r.outputs.map { ($0 as NSString).lastPathComponent }
                return Outcome(undo: r.outputs.isEmpty ? nil : ("Extract", .created(r.outputs)), select: names, errors: errors,
                               summary: "\(names.count == 1 ? "“\(names[0])” is" : "\(names.count) items are") in “\((dest as NSString).lastPathComponent)”", landsIn: dest)
            } catch FfiError.Cancelled {
                return Outcome(undo: nil, select: [], errors: [], summary: "Stopped. Nothing was left behind.")
            } catch {
                if let wrong = Packed.passwordProblem(error) {
                    return Outcome(select: [], errors: [], password: (archive, wrong, { self?.takeOut(paths, into: dest) }))
                }
                return Outcome(undo: nil, select: [], errors: ["\(error)"], summary: nil)
            }
        }
    }

    /// Compresses items into one ZIP in `dest` (never replaces a file).
    func compress(_ paths: [String], into dest: String) {
        let dest = land(dest)
        let label = paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : "\(paths.count) items"
        run("Compressing \(label)", kind: .zip, files: paths, cancellable: true) { work in
            do {
                work.expect(transferSize(paths: paths, destDir: dest, mode: .copy).bytes, bytes: true)
                let r = try createZip(items: paths, destDir: dest, control: work.control ?? TransferControl(), progress: work)
                let out = (r.output as NSString).lastPathComponent
                return Outcome(undo: ("Compress", .created([r.output])), select: [out], errors: [],
                               summary: "Created “\(out)” from \(r.files.formatted()) \(r.files == 1 ? "file" : "files")")
            } catch FfiError.Cancelled {
                return Outcome(undo: nil, select: [], errors: [], summary: "Compressing was stopped. Nothing was left behind.")
            } catch {
                return Outcome(undo: nil, select: [], errors: ["Compress: \(error)"], summary: nil)
            }
        }
    }

    // MARK: Trash

    /// Moves trashed items back to where Filofinder deleted them from.
    func putBack(_ paths: [String]) {
        run("Putting back \(named(paths))", kind: .back, files: paths, leaving: true) { work in
            if paths.count > 1 { work.expect(UInt64(paths.count), bytes: false) }
            var moved: [(String, String)] = []
            var errors: [String] = []
            for p in paths {
                let name = (p as NSString).lastPathComponent
                if paths.count > 1 { work.now(name) }
                defer { work.advanced(bytes: 1) }
                guard let original = TrashBook.original(for: p) else {
                    errors.append("\(name): its original location is unknown (it wasn’t deleted with Filofinder). Use Finder’s Put Back.")
                    continue
                }
                let dir = (original as NSString).deletingLastPathComponent
                do {
                    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    let to = try moveItem(src: p, destDir: dir, name: (original as NSString).lastPathComponent)
                    moved.append((p, to))
                    TrashBook.forget(p)
                } catch {
                    errors.append("\(name): \(error)")
                }
            }
            return Outcome(undo: moved.isEmpty ? nil : ("Put Back", .moved(moved)), select: [], errors: errors,
                           summary: "Put back \(count(moved.count))")
        }
    }

    /// Permanently erases everything in the Trash, after confirmation.
    func emptyTrash() {
        guard let window = fm.window else { return }
        let items = ((try? FileManager.default.contentsOfDirectory(atPath: Tab.trashPath)) ?? [])
            .filter { $0 != ".DS_Store" && $0 != ".localized" }
            .map { (Tab.trashPath as NSString).appendingPathComponent($0) }
        guard !items.isEmpty else { UI.hud("The Trash is empty", in: window); return }
        let ask = { [weak self] in self?.askEmptyTrash(items) ?? () }
        checkCopies(of: items, anyway: "Empty Anyway…", go: ask, safe: ask)
    }

    private func askEmptyTrash(_ items: [String]) {
        guard let window = fm.window else { return }
        let alert = NSAlert()
        alert.messageText = "Permanently erase \(count(items.count)) in the Trash?"
        alert.informativeText = "You can’t undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.run("Emptying the Trash", kind: .delete, files: items, leaving: true, cancellable: true) { work in
                let (done, errors) = Self.delete(items, work)
                // Stopped part-way, what is still there can still be put back.
                if work.isCancelled { return Outcome(undo: nil, select: [], errors: errors, summary: "Deleted \(count(done)) from the Trash") }
                TrashBook.forgetAll()
                return Outcome(undo: nil, select: [], errors: errors, summary: "Trash emptied")
            }
        }
    }

    // MARK: Undo

    func undo() {
        guard !busy, let last = undoStack.popLast() else { return }
        run("Undoing \(last.title)", kind: .back) { _ in
            var errors: [String] = []
            func restore(_ current: String, to original: String) {
                do {
                    _ = try moveItem(src: current, destDir: (original as NSString).deletingLastPathComponent,
                                     name: (original as NSString).lastPathComponent)
                } catch { errors.append("\(error)") }
            }
            switch last.op {
            case .moved(let pairs):
                // Renames within one folder can cross (a ↔ b): they go back
                // through temporary names. Real moves go straight back.
                var staged: [(temp: String, from: String)] = []
                for (i, (from, to)) in pairs.enumerated().reversed() {
                    if (from as NSString).deletingLastPathComponent == (to as NSString).deletingLastPathComponent, pairs.count > 1 {
                        do { staged.append((try renameItem(path: to, newName: ".ffundo-\(i)-\(UUID().uuidString.prefix(8))"), from)) }
                        catch { errors.append("\(error)") }
                    } else {
                        restore(to, to: from)
                    }
                }
                for s in staged {
                    do { _ = try renameItem(path: s.temp, newName: (s.from as NSString).lastPathComponent) } catch { errors.append("\(error)") }
                }
            case .created(let paths):
                // Like Finder: undoing a copy moves the copy to the Trash.
                for p in paths {
                    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil) }
                    catch { errors.append("\((p as NSString).lastPathComponent): \(error.localizedDescription)") }
                }
            case .renamed(let from, let to):
                do { _ = try renameItem(path: to, newName: (from as NSString).lastPathComponent) } catch { errors.append("\(error)") }
            case .trashed(let pairs):
                for (original, trashed) in pairs where !trashed.isEmpty {
                    restore(trashed, to: original)
                    TrashBook.forget(trashed)
                }
            case .archived(let moved, let trashed):
                // The originals come back out of the Trash; then the copies go.
                var back = Set<String>()
                for (original, inTrash) in trashed {
                    let before = errors.count
                    restore(inTrash, to: original)
                    if errors.count == before {
                        TrashBook.forget(inTrash)
                        back.insert(original)
                    }
                }
                for (from, to) in moved where back.contains(from) {
                    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: to), resultingItemURL: nil) }
                    catch { errors.append("\((to as NSString).lastPathComponent): \(error.localizedDescription)") }
                }
            }
            return Outcome(undo: nil, select: [], errors: errors, summary: "Undid \(last.title)")
        }
    }

    // MARK: Job runner

    struct Outcome {
        var undo: (String, Undo)?
        var select: [String]
        var errors: [String]
        var summary: String?
        var renameAfter: String? = nil
        /// Items that could not go to the Trash: listed with their paths.
        var stuck: [StuckItem] = []
        /// The card offers to undo it.
        var offersUndo = false
        /// It needs a password first (true: the one given was wrong); then it is done again.
        var password: (archive: String, wrong: Bool, again: () -> Void)?
        /// The folder `select` is about, when it need not be the open one.
        var landsIn: String?
    }

    /// Runs `work` on the file queue. `title` says what is being done ("Moving “a.mov” to the
    /// Trash"); the card over the files shows it with its progress, and says `summary` at the end.
    private func run(_ title: String, kind: Work.Kind = .other, files: [String] = [], leaving: Bool = false, cancellable: Bool = false,
                     work: @escaping (Work) -> Outcome) {
        running += 1
        if leaving { markLeaving(files) }
        let job = fm.work.begin(title, kind: kind, files: files, cancellable: cancellable)
        fm.setActivity(title + "…")
        queue.async { [weak self] in
            let outcome = work(job)
            DispatchQueue.main.async {
                guard let self else { return }
                self.running -= 1
                if let u = outcome.undo {
                    self.undoStack.append((u.0, u.1))
                    switch u.1 {
                    case .created(let paths): UploadWatch.shared.landed(paths.map { (nil, $0) })
                    case .renamed(let from, let to): UploadWatch.shared.moved(from, to: to)
                    case .moved(let pairs): for p in pairs { UploadWatch.shared.moved(p.from, to: p.to) }
                    default: break
                    }
                }
                if !self.busy { self.fm.setActivity(nil) }
                self.fm.operationFinished(select: outcome.landsIn.map { $0 == self.fm.activeTab.path } ?? true ? outcome.select : [])
                if leaving { self.unmarkLeaving(files) }
                // An error or a list of what is stuck comes up by itself; nothing cheerful beside it.
                let said = outcome.errors.isEmpty ? outcome.summary : nil
                self.fm.work.end(job, said.map { .init(text: $0, kind: kind, undo: outcome.offersUndo && outcome.undo != nil, stopped: job.isCancelled) })
                if !outcome.errors.isEmpty { self.showErrors(outcome.errors) }
                else if !outcome.stuck.isEmpty { StuckSheet.show(outcome.stuck, in: self.fm.window) }
                if let r = outcome.renameAfter { self.rename(r) }
                if let p = outcome.password { Packed.askPassword(for: p.archive, wrong: p.wrong, in: self.fm.window) { if $0 { p.again() } } }
            }
        }
    }

    private func markLeaving(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        leaving.formUnion(paths)
        fm.repaintFiles()
    }

    private func unmarkLeaving(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        leaving.subtract(paths)
        fm.repaintFiles()
    }

    /// Shows what a cloud job could not do.
    func showCloudErrors(_ errors: [String]) { showErrors(errors) }

    private func showErrors(_ errors: [String]) {
        guard let window = fm.window else { return }
        let alert = NSAlert()
        alert.messageText = errors.count == 1 ? "The operation couldn’t be completed." : "\(errors.count) items couldn’t be completed."
        alert.informativeText = errors.prefix(8).joined(separator: "\n") + (errors.count > 8 ? "\n…and \(errors.count - 8) more" : "")
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }
}

/// "“holiday.mov”", or "12 items".
private func named(_ paths: [String]) -> String {
    paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : count(paths.count)
}

private func count(_ n: Int) -> String {
    n == 1 ? "1 item" : "\(n.formatted()) items"
}
