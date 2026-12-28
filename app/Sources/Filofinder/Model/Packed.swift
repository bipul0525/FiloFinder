import AppKit
import UniformTypeIdentifiers

/// Archives as folders. A place in one is written as if the archive were a folder,
/// "/Users/me/photos.zip/2024/beach.jpg"; the Rust core lists it like any other folder.
/// Nothing in an archive can be changed: things are looked at, opened, and taken out.
enum Packed {
    /// A double-click opens an archive like a folder; off, it is unpacked beside itself.
    static var opensLikeFolder: Bool {
        get { UserDefaults.standard.object(forKey: "archivesOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "archivesOpen") }
    }

    static func isArchive(_ path: String) -> Bool { packedOpens(name: (path as NSString).lastPathComponent) }
    static func canLook(_ path: String) -> Bool { packedCanLook(name: (path as NSString).lastPathComponent) }

    /// The archive a path leads into, or is; nil for everything else. Cheap for ordinary paths:
    /// the disk is asked only about a part of the path that is named like an archive.
    static func place(_ path: String) -> PackedPlace? {
        path.hasPrefix("/") && path.contains(".") ? packedLocate(path: path) : nil
    }
    /// Something in an archive, not the archive file itself.
    static func isInside(_ path: String) -> Bool { place(path).map { !$0.inner.isEmpty } ?? false }

    /// There is something at this path, on the disk or in an archive.
    static func exists(_ path: String) -> Bool {
        if FileManager.default.fileExists(atPath: path) { return true }
        guard isInside(path) else { return false }
        return (try? listDir(path: (path as NSString).deletingLastPathComponent, showHidden: true, backend: .bulk))?
            .indexOf(name: (path as NSString).lastPathComponent) != nil
    }

    // MARK: Real copies, to open or to look at

    /// Where they are kept. They go when they have not been made for a day.
    static let cache: String = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].path
        return base + "/app.filofinder/Inside Archives"
    }()

    /// Off the main thread, some time after launch.
    static func clearOldCopies(olderThan age: TimeInterval = 86_400) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: cache)) ?? [] {
            let path = cache + "/" + name
            guard let made = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date, -made.timeIntervalSinceNow > age else { continue }
            try? files.removeItem(atPath: path)
        }
    }

    /// Passwords that opened an archive, until the app is quit. Never written anywhere.
    private static var passwords: [String: String] = [:]
    private static let lock = NSLock()
    static func password(for archive: String) -> String? { lock.withLock { passwords[archive] } }
    static func remember(_ password: String?, for archive: String) { lock.withLock { passwords[archive] = password } }

    /// Blocking.
    static func realCopy(_ path: String, control: TransferControl = TransferControl()) throws -> String {
        try packedOpenCopy(path: path, cache: cache, password: place(path).flatMap { password(for: $0.archive) }, control: control)
    }

    private static let queue = DispatchQueue(label: "app.filofinder.packed", qos: .userInitiated)
    /// Copies already made, by the path in the archive (main thread only).
    private static var made: [String: String] = [:]

    /// The real copy, if it was made before and is still there.
    static func readyCopy(_ path: String) -> String? {
        made[path].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    /// Real copies of `paths`, made off the main thread, in the same order. Asks for the
    /// password if one is needed. `done` gets nothing when it could not be done or was stopped.
    static func copies(of paths: [String], fm: FileManagerWindowController, title: String? = nil, asking: Bool = true, done: @escaping ([String]) -> Void) {
        let ready = paths.compactMap(readyCopy)
        if ready.count == paths.count { done(ready); return }
        let name = paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : "\(paths.count) items"
        let job = title.map { fm.work.begin($0 + " " + name, kind: .unzip, cancellable: true) }
        let control = job?.control ?? TransferControl()
        queue.async {
            let result = Result { try paths.map { try realCopy($0, control: control) } }
            DispatchQueue.main.async { [weak fm] in
                guard let fm else { return }
                if let job { fm.work.end(job) }
                switch result {
                case .success(let copies):
                    for (path, copy) in zip(paths, copies) { made[path] = copy }
                    done(copies)
                case .failure(FfiError.Cancelled):
                    done([])
                case .failure(let error):
                    guard asking else { done([]); return }
                    guard let wrong = passwordProblem(error), let archive = place(paths[0])?.archive else {
                        UI.hud("\(error)", in: fm.window)
                        done([])
                        return
                    }
                    askPassword(for: archive, wrong: wrong, in: fm.window) { given in
                        guard given else { done([]); return }
                        copies(of: paths, fm: fm, title: title, done: done)
                    }
                }
            }
        }
    }

    // MARK: Passwords

    /// nil: the error is about something else. True: a password was given and it is wrong.
    static func passwordProblem(_ error: Error) -> Bool? {
        switch error {
        case FfiError.NeedsPassword: return false
        case FfiError.WrongPassword: return true
        default: return nil
        }
    }

    #if DEBUG
    /// Test hook: answers the question instead of a person.
    static var debugPassword: ((Bool) -> String?)?
    #endif

    static func askPassword(for archive: String, wrong: Bool, in window: NSWindow?, then: @escaping (Bool) -> Void) {
        func answer(_ text: String?) {
            guard let text, !text.isEmpty else { remember(nil, for: archive); then(false); return }
            remember(text, for: archive)
            then(true)
        }
        #if DEBUG
        if let debugPassword { answer(debugPassword(wrong)); return }
        #endif
        guard let window else { then(false); return }
        let name = (archive as NSString).lastPathComponent
        let alert = NSAlert()
        alert.messageText = wrong ? "That password doesn’t open “\(name)”." : "“\(name)” is protected with a password."
        alert.informativeText = wrong ? "Check it and try again." : "It is remembered until you quit FiloFinder, and not written down anywhere."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

    // MARK: Handing things to other apps

    /// On the pasteboard beside what other apps understand: the place in the archive.
    static let pasteboardType = NSPasteboard.PasteboardType("app.filofinder.packed-item")

    /// What a drag brings in, when it comes from an archive tab.
    static func paths(on pasteboard: NSPasteboard) -> [String] {
        guard pasteboard.types?.contains(pasteboardType) == true else { return [] }
        return pasteboard.pasteboardItems?.compactMap { $0.string(forType: pasteboardType) } ?? []
    }

    /// Takes `path` out into a folder of its own, for another app. Blocking.
    fileprivate static func takeOut(_ path: String) throws -> String {
        let folder = cache + "/" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let r = try packedTakeOut(paths: [path], destDir: folder, password: place(path).flatMap { password(for: $0.archive) }, control: TransferControl(), progress: Silent())
        guard let out = r.outputs.first, r.failed.isEmpty else { throw FfiError.Io(message: r.failed.first ?? "it could not be taken out") }
        return out
    }

    private final class Silent: TransferProgress { func advanced(bytes: UInt64) {} }

    /// Copied: other apps get a real file, made only when one of them asks for it.
    final class Copied: NSObject, NSPasteboardItemDataProvider {
        private let path: String
        private static var held: [ObjectIdentifier: Copied] = [:]
        private init(_ path: String) { self.path = path }

        static func item(_ path: String) -> NSPasteboardItem {
            let provider = Copied(path), item = NSPasteboardItem()
            item.setString(path, forType: pasteboardType)
            item.setDataProvider(provider, forTypes: [.fileURL])
            held[ObjectIdentifier(provider)] = provider
            return item
        }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            guard type == .fileURL, let real = try? takeOut(path) else { return }
            item.setString(URL(fileURLWithPath: real).absoluteString, forType: .fileURL)
        }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) { Copied.held[ObjectIdentifier(self)] = nil }
    }

    /// Dragged: Finder and other apps get a promise, and the file is written where it is dropped.
    final class Dragged: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
        private var path = ""
        private static let queue: OperationQueue = {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 2
            q.qualityOfService = .userInitiated
            return q
        }()

        convenience init(_ path: String, isFolder: Bool) {
            let type = isFolder ? UTType.folder : UTType(filenameExtension: (path as NSString).pathExtension) ?? .data
            self.init()
            fileType = type.identifier
            self.path = path
            delegate = self
        }

        override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { super.writableTypes(for: pasteboard) + [pasteboardType] }
        override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
            type == pasteboardType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
        }
        override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            type == pasteboardType ? path : super.pasteboardPropertyList(forType: type)
        }

        func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { (path as NSString).lastPathComponent }
        func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Dragged.queue }
        func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
            do {
                try FileManager.default.moveItem(at: URL(fileURLWithPath: takeOut(path)), to: url)
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}
