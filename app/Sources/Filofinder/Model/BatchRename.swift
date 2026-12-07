import Foundation

/// Renaming many things at once, by a rule. The plan is worked out first
/// and shown; nothing is renamed until it is applied.
enum BatchRename {
    enum Rule: Equatable {
        /// Replace `find` with `with` in each name (not in the extension).
        case replace(find: String, with: String)
        /// Put text before or after each name.
        case add(text: String, before: Bool)
        /// Give every item the same name and a number: "Trip 1", "Trip 2"…
        case number(name: String, start: Int)
    }

    struct Change: Equatable {
        let path: String
        let old: String
        var new: String
        /// Why this one cannot be renamed as planned; nil if it can.
        var problem: String?
        /// Shown beside the new name (Smart Rename says where it came from).
        var reason: String = ""
        /// A guess: offered, but not taken unless the user ticks it.
        var unsure = false
    }

    private static func split(_ name: String, isFolder: Bool) -> (stem: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        // A folder's dot is part of its name; so is a leading dot.
        if isFolder || ext.isEmpty || ns.deletingPathExtension.isEmpty { return (name, "") }
        return (ns.deletingPathExtension, "." + ext)
    }

    /// What each of `paths` would be called. Names that would collide,
    /// with each other or with something already in the folder, or that
    /// are not valid, are marked and left out when the plan is applied.
    static func plan(_ paths: [String], rule: Rule) -> [Change] {
        var changes: [Change] = []
        for (i, path) in paths.enumerated() {
            let old = (path as NSString).lastPathComponent
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            let (stem, ext) = split(old, isFolder: isDir.boolValue)
            let new: String
            switch rule {
            case .replace(let find, let with): new = find.isEmpty ? old : stem.replacingOccurrences(of: find, with: with) + ext
            case .add(let text, let before): new = before ? text + stem + ext : stem + text + ext
            case .number(let name, let start): new = "\(name) \(start + i)" + ext
            }
            changes.append(Change(path: path, old: old, new: new))
        }
        return check(changes)
    }

    /// Marks the changes that cannot be made.
    static func check(_ input: [Change]) -> [Change] {
        var changes = input
        let leaving = Set(changes.filter { $0.new != $0.old }.map(\.path))
        var taken: [String: Int] = [:]
        for c in changes { taken[(c.path as NSString).deletingLastPathComponent + "/" + c.new.lowercased(), default: 0] += 1 }
        for i in changes.indices {
            let c = changes[i]
            let folder = (c.path as NSString).deletingLastPathComponent
            let target = folder + "/" + c.new
            if c.new == c.old {
                changes[i].problem = nil
            } else if c.new.trimmingCharacters(in: .whitespaces).isEmpty || c.new.contains("/") || c.new == "." || c.new == ".." || c.new.utf8.count > 255 {
                changes[i].problem = "Not a valid name"
            } else if taken[folder + "/" + c.new.lowercased()] ?? 0 > 1 {
                changes[i].problem = "Two items would get this name"
            } else if FileManager.default.fileExists(atPath: target), !leaving.contains(target), c.new.lowercased() != c.old.lowercased() {
                changes[i].problem = "Something here already has this name"
            } else {
                changes[i].problem = nil
            }
        }
        return changes
    }
}
