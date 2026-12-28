import Foundation

/// A place on the disk as people paste it: from "Copy Path" here or in Finder, from Terminal
/// (`My\ File`, 'quoted'), from a browser (`file:///…%20…`), from an error message (`main.rs:12:5`).
enum TypedPath {
    /// The first of these that is there is what was meant; empty when the text is not a path at all.
    static func readings(_ typed: String) -> [String] {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("<", ">"), ("`", "`")]
        where text.count > 2 && text.hasPrefix(open) && text.hasSuffix(close) { text = String(text.dropFirst().dropLast()) }
        var out: [String] = []
        func add(_ raw: String) {
            let path = clean(raw)
            if path.hasPrefix("/"), !out.contains(path) { out.append(path) }
        }
        if text.lowercased().hasPrefix("file://") {
            if let url = URL(string: text), url.isFileURL { add(url.path) }
            add(String(text.dropFirst(7)).removingPercentEncoding ?? String(text.dropFirst(7)))
            return out
        }
        guard text.hasPrefix("/") || text == "~" || text.hasPrefix("~/") else { return [] }
        add(text)
        // Several, one under the other: the first of them.
        if let first = text.split(whereSeparator: \.isNewline).first, first.count < text.count { add(String(first)) }
        if text.contains("\\") {
            var plain = "", escaped = false
            for c in text { if c == "\\", !escaped { escaped = true } else { plain.append(c); escaped = false } }
            add(plain)
        }
        if let numbers = text.range(of: #"(:\d+){1,2}:?$"#, options: .regularExpression) { add(String(text[..<numbers.lowerBound])) }
        return out
    }

    private static func clean(_ raw: String) -> String {
        var path = raw == "~" || raw.hasPrefix("~/") ? NSHomeDirectory() + raw.dropFirst() : raw
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        if path.contains("/../") || path.contains("/./") || path.hasSuffix("/..") || path.hasSuffix("/.") { path = (path as NSString).standardizingPath }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    struct Place {
        let path: String
        let there: Bool
        /// When it is not there: the closest folder above it that is.
        let nearest: String
    }

    /// Asks the disk, which can be slow on a network drive: off the main thread.
    static func find(_ readings: [String]) -> Place? {
        guard let first = readings.first else { return nil }
        func there(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 || Packed.exists(path)
        }
        if let path = readings.first(where: there).map(asOnDisk) { return Place(path: path, there: true, nearest: path) }
        var up = (first as NSString).deletingLastPathComponent
        while up.count > 1, !there(up) { up = (up as NSString).deletingLastPathComponent }
        return Place(path: first, there: false, nearest: up.isEmpty ? "/" : asOnDisk(up))
    }

    /// The disk finds "Café" typed with either kind of é, and in any case; the lists here go by the
    /// name as it is written there, so each part of the path is taken from the disk.
    static func asOnDisk(_ path: String) -> String {
        var out = ""
        for part in path.split(separator: "/").map(String.init) {
            let real = (try? URL(fileURLWithPath: out + "/" + part).resourceValues(forKeys: [.nameKey]))?.name
            out += "/" + (real.flatMap { $0.compare(part, options: .caseInsensitive) == .orderedSame ? $0 : nil } ?? part)
        }
        return out.isEmpty ? "/" : out
    }

    static func isFolder(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) { return isDir.boolValue }
        // In an archive: a folder is what can be listed.
        return Packed.isInside(path) && (try? listDir(path: path, showHidden: true, backend: .bulk)) != nil
    }
}
