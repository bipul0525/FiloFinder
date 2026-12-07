import AppKit
import ImageIO
import PDFKit
import Vision

/// Suggests a better name for files whose names say nothing ("IMG_4032",
/// "Screenshot 2026-…", "document (3)"), from what is in them. Rules
/// first: a PDF's own title, the headline in a picture, the date a photo
/// was taken. Every suggestion says where it came from, and a file the
/// rules are not sure about is left as it is.
enum SmartRename {
    /// Names that carry no meaning of their own.
    static func isMeaningless(_ stem: String) -> Bool {
        let s = stem.lowercased()
        let patterns = [#"^(img|dsc|dscn|pxl|mvimg|vid|mov|photo|image|scan|doc|document|untitled|download|file|new)[ _-]?\(?\d*\)?$"#,
                        #"^screen ?shot[ _-].*"#, #"^screen recording[ _-].*"#, #"^[0-9a-f]{8}-[0-9a-f]{4}-.*"#, #"^\d{6,}$"#,
                        #"^(img|dsc|pxl|vid)[_-]\d+.*"#, #"^whatsapp (image|video) .*"#, #"^.*\(\d+\)$"#, #"^untitled.*"#,
                        #"^[^a-z0-9]*(copy)?[^a-z0-9]*\d*[^a-z0-9]*$"#]
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }

    /// Makes text fit to be a file name: one line, no slashes or colons, not too long.
    static func tidy(_ text: String, limit: Int = 60) -> String {
        var s = text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
        s = s.components(separatedBy: .newlines).first ?? s
        s = s.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
        if s.count > limit {
            // Cut at a word.
            let cut = String(s.prefix(limit))
            s = cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut
        }
        return s
    }

    private static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private static func photoDate(_ path: String) -> Date? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: text)
    }

    /// A name for one file and the reason for it, or nil when the rules
    /// have nothing they are sure of. Reads the file: off the main thread.
    static func suggest(_ path: String) -> (name: String, reason: String, sure: Bool)? {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "pdf", let doc = PDFDocument(url: URL(fileURLWithPath: path)) {
            if let title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).map({ tidy($0) }), title.count >= 4,
               !isMeaningless(title), !title.lowercased().hasPrefix("microsoft word") {
                return (title, "the PDF’s own title", true)
            }
            let lines = TextReader.lines(in: path, limit: 60)
            // Where the Mac has Apple Intelligence, it reads the text and titles it.
            if lines.count >= 3, let title = SmartNamer.title(for: lines.joined(separator: "\n")) {
                return (title, "Apple Intelligence, reading the text on this Mac", true)
            }
            if let first = lines.prefix(12).map({ tidy($0) }).first(where: { $0.count >= 6 && $0.contains(" ") }) {
                return (first, "the first line of the PDF", true)
            }
            return nil
        }
        guard TextReader.canRead(path) else { return nil }
        let isScreenshot = (path as NSString).lastPathComponent.lowercased().hasPrefix("screen")
        if let taken = photoDate(path), !isScreenshot {
            return ("Photo " + date(taken), "the day the photo was taken", true)
        }
        if let headline = TextReader.headline(in: path).map({ tidy($0) }), headline.count >= 4, headline.contains(where: \.isLetter) {
            return (headline, "the largest text in the picture", true)
        }
        // No words in it and no date: what the picture shows, as the Mac sees it.
        if let seen = subject(of: path) {
            return (seen.name, seen.sure ? "what the picture shows" : "what the picture seems to show (a guess)", seen.sure)
        }
        return nil
    }

    /// Words too broad to name a picture by.
    private static let broad: Set<String> = ["outdoor", "indoor", "people", "adult", "child", "structure", "land", "material", "clothing", "art",
                                             "animal", "plant", "sky", "machine", "tool", "document", "screenshot", "illustrations", "food",
                                             "liquid", "water", "furniture", "vehicle", "container", "text", "font"]

    /// Up to two things the system's classifier sees in a picture ("Statue, night sky"), and
    /// whether it is confident. Nil when it sees nothing it can name. Reads the file.
    static func subject(of path: String) -> (name: String, sure: Bool)? {
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])) != nil else { return nil }
        let seen = (request.results ?? []).filter { $0.confidence >= 0.12 }
            .map { (word: $0.identifier.replacingOccurrences(of: "_", with: " ").lowercased(), confidence: $0.confidence) }
            .filter { !broad.contains($0.word) && !$0.word.hasSuffix(" other") }
        // A word that is part of a longer one says less ("sky" beside "night sky").
        let specific = seen.filter { a in !seen.contains { $0.word != a.word && $0.word.contains(a.word) } }
        guard let first = specific.first else { return nil }
        // A second word only when the classifier is about as sure of it as of the first.
        let kept = specific.prefix(2).filter { $0.confidence >= first.confidence * 0.8 }
        let name = kept.map(\.word).joined(separator: ", ")
        return (name.prefix(1).uppercased() + name.dropFirst(), first.confidence >= 0.6)
    }

    /// The plan for a set of files: a new name where the rules found one
    /// (and the old name says nothing), otherwise unchanged with the reason.
    static func plan(_ paths: [String]) -> [BatchRename.Change] {
        var used: [String: Int] = [:]
        var changes: [BatchRename.Change] = []
        for path in paths {
            let old = (path as NSString).lastPathComponent
            let ns = old as NSString
            let (stem, ext) = (ns.deletingPathExtension, ns.pathExtension.isEmpty ? "" : "." + ns.pathExtension)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            guard !isDir.boolValue else {
                changes.append(.init(path: path, old: old, new: old, reason: "Folders are left as they are"))
                continue
            }
            guard isMeaningless(stem) else {
                changes.append(.init(path: path, old: old, new: old, reason: "Its name already says something"))
                continue
            }
            guard let found = suggest(path) else {
                changes.append(.init(path: path, old: old, new: old, reason: "Not sure: nothing in it suggests a name"))
                continue
            }
            // Two files with the same suggestion get a number.
            let key = (path as NSString).deletingLastPathComponent + "/" + found.name.lowercased() + ext.lowercased()
            used[key, default: 0] += 1
            let name = used[key] == 1 ? found.name : "\(found.name) \(used[key]!)"
            changes.append(.init(path: path, old: old, new: name + ext, reason: "From " + found.reason, unsure: !found.sure))
        }
        return BatchRename.check(changes)
    }
}
