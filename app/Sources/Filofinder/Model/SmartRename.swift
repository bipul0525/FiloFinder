import AppKit
import ImageIO
import PDFKit
import Vision
import UniformTypeIdentifiers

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
                        #"^[^a-z0-9]*(copy)?[^a-z0-9]*\d*[^a-z0-9]*$"#,
                        #"^(photo|image|img|pic|picture|video|scan|screenshot)[^a-z]*$"#]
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

    /// A name that says something, written more cleanly: without the download site's code, the
    /// picture's dimensions and the dashes ("batman-red-5120x2880-19038" becomes "Batman red").
    /// Nil when there is nothing to clean.
    static func cleaned(_ stem: String) -> (name: String, reason: String)? {
        // A name someone typed, with spaces, is left alone.
        guard !stem.contains(" ") else { return nil }
        // Stock photo sites name a file after the photographer and a code.
        for (pattern, cut) in [(#"^.+-[A-Za-z0-9_-]{11}-unsplash$"#, #"-[A-Za-z0-9_-]{11}-unsplash$"#), (#"^pexels-.+?-\d+(-\d+)*$"#, #"^pexels-|(-\d+)+$"#)]
        where stem.range(of: pattern, options: .regularExpression) != nil {
            let who = stem.replacingOccurrences(of: cut, with: "", options: .regularExpression)
                .split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            if who.count >= 3 { return ("Photo by " + who, "The photographer in its name, without the site’s code") }
        }
        // The site it came from, at the front ("wallpaperswide.com-…").
        let stem = stem.replacingOccurrences(of: #"^[A-Za-z0-9]+\.(com|net|org|io|co)[-_]+"#, with: "", options: .regularExpression)
        let noise: Set<String> = ["unsplash", "pexels", "pixabay", "wallpaper", "wallpapers", "hd", "uhd", "4k", "5k", "8k", "copy", "final", "edited"]
        let words = stem.components(separatedBy: CharacterSet(charactersIn: "-_ .")).filter { w in
            guard !w.isEmpty, !noise.contains(w.lowercased()) else { return false }
            if w.range(of: #"^\d+x\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil { return false } // 5120x2880
            if w.range(of: #"^\(?\d+\)?$"#, options: .regularExpression) != nil {                                    // a counter, not a year
                return w.range(of: #"^(19|20)\d\d$"#, options: .regularExpression) != nil
            }
            return true
        }
        let joined = tidy(words.joined(separator: " "))
        guard joined.count >= 3, joined.contains(where: \.isLetter) else { return nil }
        let name = joined.prefix(1).uppercased() + joined.dropFirst()
        // Nothing to offer when only the case of the first letter would change.
        guard name.lowercased() != stem.lowercased() else { return nil }
        return (name, "Its own name, without the codes and dashes")
    }

    /// What a file is and the day it was made ("Picture 2026-10-24"): a name of last resort.
    static func dated(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentTypeKey]), let made = values.creationDate else { return nil }
        let type = values.contentType
        let kind = type?.conforms(to: .image) == true ? "Picture" : type?.conforms(to: .audiovisualContent) == true ? "Video"
            : type?.conforms(to: .pdf) == true || type?.conforms(to: .text) == true ? "Document" : "File"
        return kind + " " + date(made)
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
        guard let first = specific.first else {
            // Nothing it can name exactly: the kind of picture, at least.
            let words = Set((request.results ?? []).filter { $0.confidence >= 0.08 }.map { $0.identifier.lowercased() })
            let drawn = words.contains("illustrations") || words.contains("art")
            let person = words.contains("people") || words.contains("adult")
            if drawn { return (person ? "Illustration of a person" : "Illustration", false) }
            if person { return ("Picture of a person", false) }
            return nil
        }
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
        // Reading the files is the slow part: several at once, then the names in order.
        let lock = NSLock()
        var found: [String: (name: String, reason: String, sure: Bool)?] = [:]
        let toRead = paths.filter { path in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return !isDir.boolValue && (isMeaningless(stem) || cleaned(stem) == nil)
        }
        DispatchQueue.concurrentPerform(iterations: toRead.count) { i in
            let s = suggest(toRead[i])
            lock.lock(); found[toRead[i]] = s; lock.unlock()
        }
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
            let empty = isMeaningless(stem)
            func offer(_ suggestion: String, _ reason: String, unsure: Bool) -> Bool {
                guard (suggestion + ext).lowercased() != old.lowercased() else { return false }
                // Two files with the same suggestion get a number.
                let key = (path as NSString).deletingLastPathComponent + "/" + suggestion.lowercased() + ext.lowercased()
                used[key, default: 0] += 1
                let name = used[key] == 1 ? suggestion : "\(suggestion) \(used[key]!)"
                changes.append(.init(path: path, old: old, new: name + ext, reason: reason, unsure: unsure))
                return true
            }
            // A name that says something, messily: a cleaner way of writing it.
            if !empty, let clean = cleaned(stem), offer(clean.name, clean.reason, unsure: true) { continue }
            // What is in the file. Taken by default only when the name says nothing and the rules are sure.
            if let found = found[path] ?? nil, offer(found.name, "From " + found.reason, unsure: !found.sure || !empty) { continue }
            // Nothing in it to go on: at least what it is and when it was made.
            if empty, let name = dated(path), offer(name, "From the day it was made: nothing in it suggests a name", unsure: true) { continue }
            changes.append(.init(path: path, old: old, new: old, reason: empty ? "Not sure: nothing in it suggests a name" : "Its name already says something"))
        }
        return BatchRename.check(changes)
    }
}
