import AppKit
import CoreServices

/// Two more things that take space and are easy to forget: apps not opened
/// for months, and backups of phones and tablets kept by Finder. Both are
/// the user's own, so they are only listed; nothing is removed until chosen.
enum Unused {
    /// Apps not opened for `days`. Apple's own apps and this one are left out.
    /// Reads the disk and the index: off the main thread.
    static func apps(home: String, minBytes: Int64 = 20_000_000, days: Int = 180, now: Date = Date()) -> [Archive.Suggestion] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let real = home == FileManager.default.homeDirectoryForCurrentUser.path
        let folders = real ? ["/Applications", home + "/Applications"] : [home + "/Applications"]
        var out: [Archive.Suggestion] = []
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                let path = folder + "/" + name
                let id = Bundle(path: path)?.bundleIdentifier ?? ""
                if id.hasPrefix("com.apple.") || id == Bundle.main.bundleIdentifier { continue }
                // A link (Safari lives elsewhere) is not the app's space.
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                let item = MDItemCreate(nil, path as CFString)
                let opened = item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
                // No record of it being opened: go by when it arrived.
                let added = item.flatMap { MDItemCopyAttribute($0, kMDItemDateAdded) as? Date }
                    ?? Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
                guard (opened ?? added) < cutoff else { continue }
                let bytes = Int64(IndexService.shared.store.folderSize(path: path)?.disk ?? 0)
                guard bytes >= minBytes else { continue }
                out.append(Archive.Suggestion(path: path, isFolder: false, bytes: bytes, files: 0, lastUsed: opened ?? added,
                                              kind: .app, note: opened == nil ? "no record of it being opened" : nil))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Backups of iPhones and iPads made through Finder, newest first for each device name.
    static func backups(home: String) -> [Archive.Suggestion] {
        let folder = home + "/Library/Application Support/MobileSync/Backup"
        var out: [Archive.Suggestion] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".") {
            let path = folder + "/" + name
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            let plist = NSDictionary(contentsOfFile: path + "/Info.plist")
            let device = (plist?["Device Name"] as? String) ?? (plist?["Product Name"] as? String) ?? "Device backup"
            let made = (plist?["Last Backup Date"] as? Date)
                ?? ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? Date()
            let bytes = Int64(IndexService.shared.store.folderSize(path: path)?.disk ?? 0)
            guard bytes > 0 else { continue }
            out.append(Archive.Suggestion(path: path, isFolder: true, bytes: bytes, files: 0, lastUsed: made, kind: .backup, note: device))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Moves the chosen apps or backups to the Trash.
    static func trash(_ items: [Archive.Suggestion]) -> (bytes: Int64, trashed: [String], errors: [String]) {
        var bytes: Int64 = 0
        var trashed: [String] = []
        var errors: [String] = []
        for item in items {
            do {
                var out: NSURL?
                try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: &out)
                if let to = out?.path {
                    TrashBook.record(trashed: to, original: item.path)
                    trashed.append(to)
                }
                bytes += item.bytes
            } catch {
                errors.append("\(item.name): \(error.localizedDescription)")
            }
        }
        return (bytes, trashed, errors)
    }
}
