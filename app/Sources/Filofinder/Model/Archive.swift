import AppKit
import CoreServices

/// Something moved to another drive to free space on the Mac.
struct ArchiveEntry: Codable, Equatable {
    var id: String
    var name: String
    /// Where it was on the Mac.
    var original: String
    var driveID: String
    var driveName: String
    /// Where it is on the drive, from the drive's top folder.
    var relative: String
    var bytes: Int64
    var isFolder: Bool
    var archived: Date
    /// Set when it was brought back (kept as history).
    var restored: Date?
}

/// Moving old things to a drive, and getting them back.
///
/// Nothing here acts by itself: suggestions are a list the user ticks,
/// the move is compared byte for byte before the original leaves its
/// place, and the original then waits in the Trash. The catalog remembers
/// what went where, so it can be found and brought back.
final class Archive {
    static let shared = Archive()
    static let changed = Notification.Name("FilofinderArchiveChanged")
    /// The folder archives go into, at the top of the drive.
    static let folderName = "FiloFinder Archive"

    private(set) var entries: [ArchiveEntry] = []
    private let file: URL

    init() {
        let env = ProcessInfo.processInfo.environment
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("archive.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: file), let saved = try? decoder.decode([ArchiveEntry].self, from: data) { entries = saved }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) { try? data.write(to: file, options: .atomic) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: Suggestions

    struct Suggestion: Equatable {
        let path: String
        let isFolder: Bool
        let bytes: Int64
        let files: Int
        /// The latest sign of use: changed, read, or opened.
        let lastUsed: Date
        /// An old file or folder of the user's, a forgotten download, an app not opened for months,
        /// a build folder of an idle project, or a device backup.
        enum Kind: Int, CaseIterable { case file, download, app, project, backup }
        var kind: Kind = .file
        /// For a backup, the device's name; for an app, a remark about its last use; for a build folder, its project.
        var note: String?
        var name: String { (path as NSString).lastPathComponent }
    }

    /// The home folder (a test's stand-in root takes its place).
    static var home: String {
        let root = IndexService.shared.boot.root
        return root == "/" ? Tab.home : root
    }

    /// The folders suggestions come from: what the user keeps in their
    /// home folder. Never the Library, never applications.
    static func roots(home: String) -> [String] {
        let skip: Set<String> = ["Library", "Applications", "Public"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { !$0.hasPrefix(".") && !skip.contains($0) }.map { home + "/" + $0 }.filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue
        }
    }

    /// How many months without a sign of use make something "not used": the user's choice.
    static let periods = [3, 6, 12, 24]
    static var months: Int {
        get { periods.contains(UserDefaults.standard.integer(forKey: "unusedMonths")) ? UserDefaults.standard.integer(forKey: "unusedMonths") : 6 }
        set { UserDefaults.standard.set(newValue, forKey: "unusedMonths") }
    }
    static func words(_ months: Int) -> String {
        [3: "three months", 6: "six months", 12: "a year", 24: "two years"][months] ?? "\(months) months"
    }

    private static let monthFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return f
    }()
    static func monthYear(_ date: Date) -> String { monthFormat.string(from: date) }

    /// The newest sign that something was used. No single date can be trusted: "last opened" is
    /// often missing, and a copy keeps its old "changed" date, so whichever is latest counts.
    static func lastSign(_ path: String, isFolder: Bool, changed: Date) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var used = changed
        if !isFolder { used = max(used, Date(timeIntervalSince1970: Double(info.st_atimespec.tv_sec))) }
        if let md = MDItemCreate(nil, path as CFString) {
            for name in [kMDItemLastUsedDate, kMDItemDateAdded] {
                if let date = MDItemCopyAttribute(md, name) as? Date { used = max(used, date) }
            }
        }
        return used
    }

    /// Big things not used for a long time. Reads the index and looks at
    /// each candidate on disk: call it off the main thread. Downloads have
    /// a list of their own (`Unused.downloads`).
    static func suggestions(home: String, minBytes: Int64 = 50_000_000, days: Int = Archive.months * 30, now: Date = Date()) -> [Suggestion] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let found = IndexService.shared.store.oldAndBig(roots: roots(home: home).filter { $0 != home + "/Downloads" }, minBytes: UInt64(minBytes),
                                                         before: UInt32(max(0, cutoff.timeIntervalSince1970)), limit: 300)
        var out: [Suggestion] = []
        for item in found {
            // The index knows when it last changed. Reading and opening count as use too.
            guard let used = lastSign(item.path, isFolder: item.isFolder, changed: Date(timeIntervalSince1970: Double(item.newest))), used < cutoff else { continue }
            out.append(Suggestion(path: item.path, isFolder: item.isFolder, bytes: Int64(item.disk), files: Int(item.files), lastUsed: used))
        }
        return out
    }

    // MARK: Archiving

    /// Drives things can be archived to: connected, and not the Mac's own.
    static func destinations() -> [Drive] {
        let registry = DriveRegistry.shared
        return registry.drives.filter { registry.isConnected($0.id) && $0.kind != .startup && FileManager.default.isWritableFile(atPath: $0.root) }
    }

    /// Where `path` goes on the drive: its place under the home folder is
    /// kept, so the archive reads like the Mac did.
    static func destination(for path: String, on drive: Drive, home: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let inside = parent == home ? "" : parent.hasPrefix(home + "/") ? String(parent.dropFirst(home.count + 1)) : "Other" + parent
        let base = (drive.root as NSString).appendingPathComponent(folderName)
        return inside.isEmpty ? base : (base as NSString).appendingPathComponent(inside)
    }

    /// Moves `paths` to the drive. Each is copied, compared with the
    /// original, and only then does the original go to the Trash.
    func archive(_ paths: [String], to drive: Drive, ops: FileOps, home: String = Archive.home, done: (([ArchiveEntry]) -> Void)? = nil) {
        // Archived files stay findable when the drive is unplugged.
        if !IndexService.shared.isIndexed(drive.id) { IndexService.shared.setIndexed(drive.id, true) }
        var groups: [String: [String]] = [:]
        for p in paths { groups[Self.destination(for: p, on: drive, home: home), default: []].append(p) }
        var sizes: [String: Int64] = [:]
        for p in paths {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: p, isDirectory: &isDir)
            sizes[p] = isDir.boolValue ? Int64(IndexService.shared.folderSize(p)?.disk ?? 0) : Int64(Storage.onDisk(p) ?? 0)
        }
        var left = groups.count
        var added: [ArchiveEntry] = []
        for (dest, sources) in groups.sorted(by: { $0.key < $1.key }) {
            do {
                try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
            } catch {
                UI.hud("Couldn’t write to “\(drive.name)”: \(error.localizedDescription)", in: NSApp.keyWindow)
                left -= 1
                continue
            }
            ops.transfer(sources, mode: .cut, into: dest, disposal: .trash, finished: { [weak self] job in
                guard let self else { return }
                for (from, to) in job.result.moved {
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: to, isDirectory: &isDir)
                    let entry = ArchiveEntry(id: UUID().uuidString, name: (to as NSString).lastPathComponent, original: from, driveID: drive.id,
                                             driveName: drive.name, relative: String(to.dropFirst(drive.root.count + 1)), bytes: sizes[from] ?? 0,
                                             isFolder: isDir.boolValue, archived: Date(), restored: nil)
                    self.entries.append(entry)
                    added.append(entry)
                }
                self.save()
                left -= 1
                if left == 0 { done?(added) }
            })
        }
        if groups.isEmpty { done?([]) }
    }

    // MARK: Getting things back

    /// Where the entry is now, if its drive is connected.
    func location(of entry: ArchiveEntry) -> String? {
        let registry = DriveRegistry.shared
        guard registry.isConnected(entry.driveID), let drive = registry.drive(entry.driveID) else { return nil }
        let path = (drive.root as NSString).appendingPathComponent(entry.relative)
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Moves an archived item back to where it was.
    func bringBack(_ entry: ArchiveEntry, ops: FileOps, done: ((Bool) -> Void)? = nil) {
        guard let source = location(of: entry) else { done?(false); return }
        let folder = (entry.original as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            UI.hud("Couldn’t recreate “\((folder as NSString).lastPathComponent)”: \(error.localizedDescription)", in: NSApp.keyWindow)
            done?(false)
            return
        }
        ops.transfer([source], mode: .cut, into: folder, finished: { [weak self] job in
            guard let self else { return }
            let ok = !job.result.moved.isEmpty
            if ok, let i = self.entries.firstIndex(where: { $0.id == entry.id }) {
                self.entries[i].restored = Date()
                self.save()
            }
            done?(ok)
        })
    }

    /// Takes an entry off the list. The files stay where they are.
    func forget(_ entry: ArchiveEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    /// What is on drives now (not brought back), newest first; then the history.
    var current: [ArchiveEntry] { entries.filter { $0.restored == nil }.sorted { $0.archived > $1.archived } }
    var history: [ArchiveEntry] { entries.filter { $0.restored != nil }.sorted { ($0.restored ?? $0.archived) > ($1.restored ?? $1.archived) } }
}
