import Foundation

/// One tab = a location on disk plus its navigation history.
/// Tabs browse the whole Mac; there is no "opened folder" restriction.
final class Tab {
    let id = UUID()
    var path: String
    var back: [String] = []
    var forward: [String] = []
    var listing: ListingHandle?
    /// Rows fetched from Rust so far, filled lazily as views scroll.
    var rows: [EntryRow?] = []
    var selection = Set<String>()
    var query = ""
    var loading = false
    /// Bumped per listing request; stale results for this tab are dropped.
    var generation = 0
    /// macOS refused to list this folder (privacy protection).
    var accessDenied = false
    /// The folder is on a network drive, where every extra read is slow.
    var isNetwork = false
    /// "list 3 ms · sort 1 ms · 9 ms total" for the status bar.
    var timing = ""
    /// The folder this tab was pinned at; pinned tabs reopen there on launch.
    var pinnedPath: String?
    var isPinned: Bool { pinnedPath != nil }
    /// A page shown in this tab in place of its folder (Storage, Free Up Space, a cloud account),
    /// written as a place to go: it sits in `back` and `forward` beside folder paths.
    var page: String?
    static let storagePage = "page:storage", freeUpPage = "page:freeup", cloudPage = "page:cloud"
    static let pageSeparator = "\u{1}"
    static func isPage(_ place: String) -> Bool { place.hasPrefix("page:") }
    static func pageName(_ page: String) -> String {
        let parts = page.components(separatedBy: pageSeparator)
        switch parts[0] {
        case storagePage: return "Storage"
        case freeUpPage: return "Free Up Space"
        case cloudPage where parts.count > 1 && parts[1] == Google.all: return Google.allTitle
        default: return parts.count > 1 ? CloudAccounts.shared.account(parts[1])?.name ?? "Cloud" : "Add Cloud Storage"
        }
    }

    // Looked up once: these are asked for on every refresh and every tree row.
    static let home: String = FileManager.default.homeDirectoryForCurrentUser.path

    init(path: String = Tab.home) {
        self.path = path
    }

    /// The archive this tab is looking into, if it is: things there can be opened and taken out, not changed.
    var archive: String? {
        if archiveFor != path {
            archiveFor = path
            archiveFound = Packed.place(path)?.archive
        }
        return archiveFound
    }
    private var archiveFor: String?, archiveFound: String?
    /// The folder on the disk: the open one, or the one the archive is in.
    var diskFolder: String { archive.map { ($0 as NSString).deletingLastPathComponent } ?? path }

    /// A tag-results tab ("tag:Red"): rows are files from anywhere.
    var isVirtual: Bool { Tags.tag(fromPath: path) != nil }

    static let trashPath: String =
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?.path
            ?? (home as NSString).appendingPathComponent(".Trash")
    var isTrash: Bool { path == Tab.trashPath }

    var name: String {
        if let page { return Tab.pageName(page) }
        if let tag = Tags.tag(fromPath: path) { return tag }
        if isTrash { return "Trash" }
        if path == "/" { return volumeName("/") }
        if path == Tab.home { return NSUserName() }
        return (path as NSString).lastPathComponent
    }

    func row(_ i: Int) -> EntryRow? {
        guard i >= 0, i < rows.count else { return nil }
        if let r = rows[i] { return r }
        let r = listing?.row(index: UInt32(i))
        rows[i] = r
        return r
    }

    /// Call after the listing's view (filter/sort) changed.
    func resetRows() {
        rows = Array(repeating: nil, count: Int(listing?.count() ?? 0))
    }

    func fullPath(_ name: String) -> String {
        // Virtual listings already name rows by their absolute path.
        if isVirtual || name.hasPrefix("/") { return name }
        return (path as NSString).appendingPathComponent(name)
    }

    func duplicate() -> Tab {
        let t = Tab(path: path)
        t.back = back
        t.forward = forward
        return t
    }
}

enum Volumes {
    /// True when `path` is on a network drive (SMB, AFP, NFS, WebDAV…).
    /// Reads the disk: call it off the main thread.
    static func isNetwork(_ path: String) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["FILOFINDER_TREAT_AS_NETWORK"] != nil { return true }
        #endif
        return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }
}

/// "Macintosh HD" for /, the volume name for mount points.
func volumeName(_ path: String) -> String {
    let url = URL(fileURLWithPath: path)
    return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? (path == "/" ? "Macintosh HD" : url.lastPathComponent)
}

/// The two panes of split view.
enum Side {
    case left, right

    var tone: Tone { self == .left ? .left : .right }
    var other: Side { self == .left ? .right : .left }
}

enum ViewMode: String {
    case list, grid, columns
}
