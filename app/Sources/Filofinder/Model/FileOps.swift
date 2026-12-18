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
    private(set) var busy = false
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

    private func put(_ paths: [String], mode: Mode) {
        guard !paths.isEmpty else { return }
        // Also on the system pasteboard, so Finder and other apps can paste copies.
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        clipboard = Clipboard(mode: mode, paths: paths, changeCount: pb.changeCount)
        UI.hud(mode == .cut ? "Cut \(count(paths.count)) — paste to move" : "Copied \(count(paths.count))", in: fm.window)
    }

    private func pasteboardFiles() -> [String] {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.map(\.path) ?? []
    }

    // MARK: Paste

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
        transfer(sources, mode: mode, into: dest) { [weak self] in
            if mode == .cut { self?.clipboard = nil }
        }
    }

    /// The clipboard holds no files: its picture, link or text becomes a new file in `dest`.
    /// `format` is "png", "jpeg" or "heic" for a picture (PNG when not said).
    func pasteLoose(into dest: String, format: String? = nil) {
        guard let kind = looseKind else { NSSound.beep(); return }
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
            let format = format ?? "png"
            name = "Pasted Image \(when).\(ImageClipboard.fileExtension(format))"
            make = { path in
                // A PNG is written as it was copied; anything else is made from the picture.
                guard let data = format == "png" ? (found.png ?? ImageClipboard.data(found.image, format: "png")) : ImageClipboard.data(found.image, format: format) else { return false }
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
        run("Pasting", total: 1) { _ in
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
        lastJob = Transfers.shared.add(mode: mode, disposal: disposal, dest: dest, items: items) { [weak self] job in
            guard let self else { return }
            let r = job.result
            if mode == .cut, !r.moved.isEmpty {
                // An archived original sits in the Trash: undo puts it back and removes the copy.
                self.undoStack.append(r.trashed.isEmpty ? ("Move", .moved(r.moved)) : ("Move", .archived(moved: r.moved, trashed: r.trashed)))
            } else if !r.created.isEmpty {
                self.undoStack.append(("Copy", .created(r.created)))
            }
            done?()
            finished?(job)
            let landed = (r.moved.map(\.to) + r.created).map { ($0 as NSString).lastPathComponent }
            self.fm.operationFinished(select: self.fm.activeTab.path == dest ? landed : [])
            switch job.state {
            case .done:
                UI.hud("\(mode == .cut ? "Moved" : "Copied") \(count(landed.count))" + (r.replaced == 0 ? "" : " · replaced \(r.replaced) (in Trash)"),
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

    /// The transfer started last (tests, and the status line).
    private(set) var lastJob: TransferJob?

    // MARK: Single operations

    func newFolder(in dir: String) {
        run("Creating folder", total: 1) { _ in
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
        run("Creating file", total: 1) { _ in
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
        run("Duplicating", total: paths.count) { progress in
            var created: [String] = []
            var errors: [String] = []
            for (i, src) in paths.enumerated() {
                progress(i)
                let dir = (src as NSString).deletingLastPathComponent
                do {
                    created.append(try copyItem(src: src, destDir: dir, name: uniqueName(dir: dir, name: (src as NSString).lastPathComponent)))
                } catch { errors.append("\(error)") }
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
            self.run("Renaming", total: 1) { _ in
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
        run("Renaming", total: changes.count) { progress in
            var done: [(String, String)] = []
            var errors: [String] = []
            var staged: [(temp: String, change: BatchRename.Change)] = []
            for (i, c) in changes.enumerated() {
                do {
                    let temp = try renameItem(path: c.path, newName: ".ffrename-\(i)-\(UUID().uuidString.prefix(8))")
                    staged.append((temp, c))
                } catch { errors.append("\(c.old): \(error)") }
            }
            for (i, s) in staged.enumerated() {
                progress(i)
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
        guard let window = fm.window, !paths.isEmpty else { return }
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

    private func performMoveToTrash(_ paths: [String]) {
        run("Moving to Trash", total: paths.count) { progress in
            var trashed: [(String, String)] = []
            var stuck: [StuckItem] = []
            for (i, p) in paths.enumerated() {
                progress(i)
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
                           summary: trashed.isEmpty ? nil : "Moved \(count(trashed.count)) to the Trash", stuck: stuck)
        }
    }

    func deletePermanently(_ paths: [String]) {
        guard let window = fm.window, !paths.isEmpty else { return }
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
            self.run("Deleting", total: paths.count) { progress in
                var errors: [String] = []
                var done = 0
                for (i, p) in paths.enumerated() {
                    progress(i)
                    do { try Filofinder.deletePermanently(path: p); done += 1 } catch { errors.append("\(error)") }
                }
                return Outcome(undo: nil, select: [], errors: errors, summary: "Deleted \(count(done))")
            }
        }
    }

    /// Double-click on a .zip: extract next to it with Filofinder's engine.
    func extract(_ archive: String) {
        let dir = (archive as NSString).deletingLastPathComponent
        let name = (archive as NSString).lastPathComponent
        run("Extracting “\(name)”", total: 1) { _ in
            do {
                let r = try extractZip(archive: archive, destDir: dir)
                let out = (r.output as NSString).lastPathComponent
                var summary = "Extracted \(r.files.formatted()) files to “\(out)”"
                if r.skippedJunk > 0 { summary += " · \(r.skippedJunk) system files skipped" }
                var errors = r.failed
                if r.skippedUnsafe > 0 { errors.append("\(r.skippedUnsafe) unsafe entries were skipped (paths or links leaving the folder).") }
                return Outcome(undo: ("Extract", .created([r.output])), select: [out], errors: errors, summary: summary)
            } catch {
                return Outcome(undo: nil, select: [], errors: ["\(name): \(error)"], summary: nil)
            }
        }
    }

    /// Compresses items into one ZIP in `dest` (never replaces a file).
    func compress(_ paths: [String], into dest: String) {
        let label = paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : "\(paths.count) items"
        run("Compressing \(label)", total: 1) { _ in
            do {
                let r = try createZip(items: paths, destDir: dest)
                let out = (r.output as NSString).lastPathComponent
                return Outcome(undo: ("Compress", .created([r.output])), select: [out], errors: [],
                               summary: "Created “\(out)” from \(r.files.formatted()) files")
            } catch {
                return Outcome(undo: nil, select: [], errors: ["Compress: \(error)"], summary: nil)
            }
        }
    }

    // MARK: Trash

    /// Moves trashed items back to where Filofinder deleted them from.
    func putBack(_ paths: [String]) {
        run("Putting back", total: paths.count) { progress in
            var moved: [(String, String)] = []
            var errors: [String] = []
            for (i, p) in paths.enumerated() {
                progress(i)
                let name = (p as NSString).lastPathComponent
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
        let alert = NSAlert()
        alert.messageText = "Permanently erase \(count(items.count)) in the Trash?"
        alert.informativeText = "You can’t undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.run("Emptying Trash", total: items.count) { progress in
                var errors: [String] = []
                for (i, p) in items.enumerated() {
                    progress(i)
                    do { try Filofinder.deletePermanently(path: p) } catch { errors.append("\(error)") }
                }
                TrashBook.forgetAll()
                return Outcome(undo: nil, select: [], errors: errors, summary: "Trash emptied")
            }
        }
    }

    // MARK: Undo

    func undo() {
        guard !busy, let last = undoStack.popLast() else { return }
        run("Undoing \(last.title)", total: 1) { _ in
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
    }

    private func run(_ verb: String, total: Int, work: @escaping (_ progress: @escaping (Int) -> Void) -> Outcome,
                     done: (() -> Void)? = nil) {
        busy = true
        fm.setActivity(total > 1 ? "\(verb) 0 of \(total)…" : "\(verb)…")
        queue.async { [weak self] in
            let outcome = work { i in
                guard total > 1 else { return }
                DispatchQueue.main.async { self?.fm.setActivity("\(verb) \(i + 1) of \(total)…") }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let u = outcome.undo { self.undoStack.append((u.0, u.1)) }
                done?()
                self.fm.setActivity(nil)
                self.fm.operationFinished(select: outcome.select)
                if let s = outcome.summary, outcome.errors.isEmpty { UI.hud(s, in: self.fm.window) }
                if !outcome.errors.isEmpty { self.showErrors(outcome.errors) }
                else if !outcome.stuck.isEmpty { StuckSheet.show(outcome.stuck, in: self.fm.window) }
                if let r = outcome.renameAfter { self.rename(r) }
            }
        }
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

private func count(_ n: Int) -> String {
    n == 1 ? "1 item" : "\(n.formatted()) items"
}
