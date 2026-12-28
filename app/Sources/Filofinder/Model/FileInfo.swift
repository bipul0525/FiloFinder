import AppKit
import CoreServices
import UniformTypeIdentifiers

/// What Get Info shows about one item.
struct FileInfo {
    var path: String
    var name: String
    var kind: String
    var isFolder: Bool
    /// Length of the file; for a folder, of everything inside (nil if not known).
    var size: Int64?
    var onDisk: Int64?
    var items: Int?
    var created: Date?
    var modified: Date?
    var lastOpened: Date?
    /// Where it was downloaded from (the page, then the file's own address).
    var downloadedFrom: [String]
    var tags: [String]
    /// "You can read and write"
    var access: String
    /// "In iCloud, not on this Mac" and the like; empty for ordinary files.
    var cloud: String

    /// Reads everything about `path`. Touches the disk, the index and
    /// Spotlight: off the main thread.
    static func load(_ path: String) -> FileInfo {
        if Packed.isInside(path) { return packed(path) }
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .localizedTypeDescriptionKey, .fileSizeKey, .totalFileAllocatedSizeKey,
                                         .creationDateKey, .contentModificationDateKey, .contentAccessDateKey, .tagNamesKey,
                                         .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let v = try? url.resourceValues(forKeys: keys)
        let isFolder = v?.isDirectory ?? false
        var info = FileInfo(path: path, name: url.lastPathComponent, kind: v?.localizedTypeDescription ?? (isFolder ? "Folder" : "Document"),
                            isFolder: isFolder, size: nil, onDisk: nil, items: nil, created: v?.creationDate, modified: v?.contentModificationDate,
                            lastOpened: nil, downloadedFrom: [], tags: v?.tagNames ?? [], access: "", cloud: "")
        if isFolder {
            if let t = IndexService.shared.store.folderSize(path: path) {
                info.size = Int64(t.size)
                info.onDisk = Int64(t.disk)
                info.items = Int(t.files)
            }
        } else {
            info.size = v?.fileSize.map(Int64.init)
            info.onDisk = v?.totalFileAllocatedSize.map(Int64.init)
        }
        if let md = MDItemCreate(nil, path as CFString) {
            info.lastOpened = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date
            info.downloadedFrom = (MDItemCopyAttribute(md, kMDItemWhereFroms) as? [String])?.filter { !$0.isEmpty } ?? []
        }
        if info.downloadedFrom.isEmpty { info.downloadedFrom = whereFroms(path) }
        let fm = FileManager.default
        let (r, w) = (fm.isReadableFile(atPath: path), fm.isWritableFile(atPath: path))
        info.access = r && w ? "You can read and write" : r ? "You can only read" : w ? "You can only write" : "No access"
        if v?.isUbiquitousItem == true {
            switch v?.ubiquitousItemDownloadingStatus {
            case .some(.notDownloaded): info.cloud = "In iCloud, not on this Mac"
            case .some(.downloaded), .some(.current): info.cloud = "In iCloud and on this Mac"
            default: info.cloud = "In iCloud"
            }
        }
        return info
    }

    /// What an archive says about something in it.
    private static func packed(_ path: String) -> FileInfo {
        let name = (path as NSString).lastPathComponent
        let row = (try? listDir(path: (path as NSString).deletingLastPathComponent, showHidden: true, backend: .bulk)).flatMap { l in
            l.indexOf(name: name).flatMap { l.row(index: $0) }
        }
        let isFolder = row?.kind == .folder
        let kind = isFolder ? "Folder" : UTType(filenameExtension: (name as NSString).pathExtension)?.localizedDescription ?? "Document"
        return FileInfo(path: path, name: name, kind: kind + ", in an archive", isFolder: isFolder, size: row.map { Int64($0.size) }, onDisk: nil, items: nil,
                        created: nil, modified: row.flatMap { $0.modifiedMs > 0 ? Date(timeIntervalSince1970: Double($0.modifiedMs) / 1000) : nil },
                        lastOpened: nil, downloadedFrom: [], tags: [], access: "You can open it or take it out, not change it", cloud: "")
    }

    /// The download source recorded on the file itself (Spotlight may not
    /// have read it yet, or may be off for the folder).
    static func whereFroms(_ path: String) -> [String] {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return list.filter { !$0.isEmpty }
    }

    /// "example.com" from the first address that has a host.
    static func site(_ sources: [String]) -> String? {
        for s in sources {
            if let host = URL(string: s)?.host { return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        }
        return nil
    }

    /// The rows Get Info shows, in order: label and value.
    var rows: [(String, String)] {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        var out: [(String, String)] = [("Kind", kind)]
        if let size {
            var text = Storage.text(size)
            if let onDisk, abs(onDisk - size) > 4096 { text += " (\(Storage.text(onDisk)) on disk)" }
            if let items { text += " · \(items.formatted()) \(items == 1 ? "item" : "items")" }
            out.append(("Size", text))
        } else if isFolder {
            out.append(("Size", "Not counted yet"))
        }
        out.append(("Where", SearchCell.tidy((path as NSString).deletingLastPathComponent)))
        if let created { out.append(("Created", f.string(from: created))) }
        if let modified { out.append(("Modified", f.string(from: modified))) }
        if let lastOpened { out.append(("Last opened", f.string(from: lastOpened))) }
        if !downloadedFrom.isEmpty { out.append(("Downloaded from", FileInfo.site(downloadedFrom) ?? downloadedFrom[0])) }
        if !tags.isEmpty { out.append(("Tags", tags.joined(separator: ", "))) }
        if !cloud.isEmpty { out.append(("iCloud", cloud)) }
        out.append(("Access", access))
        return out
    }
}
