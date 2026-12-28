import AppKit

/// What can go, in two kinds that are never mixed:
///
/// - Safe: caches, build leftovers and logs that are made again when needed. What an open app is
///   using right now, and what belongs to macOS, is left out.
/// - Look first: probably of no more use, but only the user can say so (what removed apps left
///   behind, old installers, models that take hours to download again).
///
/// Everything comes from well-known places; nothing is guessed from a name that looks like rubbish.
/// Clearing means moving to the Trash, after a look.
enum Cleanup {
    enum Tier: Int { case safe, look }

    /// One line inside an item, which can be ticked by itself.
    struct Part: Equatable {
        let name: String
        let paths: [String]
        let bytes: Int64
        /// Said beside it ("not used since May 2026").
        var note = ""
        var id: String { paths[0] }
    }

    struct Item: Equatable {
        let id: String
        var tier: Tier = .safe
        let title: String
        /// What it is and what clearing it costs, in one line.
        var detail: String
        /// What it is made of, biggest first.
        let parts: [Part]
        /// What would go to the Trash.
        var paths: [String] { parts.flatMap(\.paths) }
        var bytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }

        /// Only the parts that were ticked; nil when there are none.
        func only(_ ticked: Set<String>) -> Item? {
            let chosen = parts.filter { ticked.contains($0.id) }
            return chosen.isEmpty ? nil : Item(id: id, tier: tier, title: title, detail: detail, parts: chosen)
        }
    }

    private static func children(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 != ".DS_Store" && $0 != ".localized" }.map { dir + "/" + $0 }
    }

    private static func size(_ path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return Int64(Storage.onDisk(path) ?? 0) }
        return Int64(IndexService.shared.store.folderSize(path: path)?.disk ?? 0)
    }

    private static func modified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
    }

    /// What could be cleared now: the safe things first, each kind biggest first. Reads the index
    /// and the disk: off the main thread. Items under `minBytes` are left out.
    static func items(home: String, minBytes: Int64 = 1_000_000, now: Date = Date()) -> [Item] {
        let library = home + "/Library"
        let apps = Apps.now(home: home)
        var out: [Item] = []
        func add(_ id: String, _ title: String, _ detail: String, tier: Tier = .safe, parts: [Part]) {
            let kept = parts.filter { $0.bytes > 0 }.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
            let item = Item(id: id, tier: tier, title: title, detail: detail, parts: kept)
            if !kept.isEmpty, item.bytes >= minBytes { out.append(item) }
        }
        func each(_ paths: [String], name: (String) -> String = { ($0 as NSString).lastPathComponent }) -> [Part] {
            paths.filter { FileManager.default.fileExists(atPath: $0) }.map { Part(name: name($0), paths: [$0], bytes: size($0)) }
        }
        /// The same, named by where they are: "~/.npm/_cacache" says more than "_cacache".
        func places(_ paths: [String]) -> [Part] { each(paths) { $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 } }

        // Caches of apps. An open app is writing in its own, so that one waits until the app is closed.
        let caches = children(library + "/Caches").filter { !Apps.isMacOS(($0 as NSString).lastPathComponent) }
        let busy = caches.filter { apps.isOpen(($0 as NSString).lastPathComponent) }
        add("caches", "App caches", "Apps make these again as they need them"
                + (busy.isEmpty ? "" : ". Left out: \(busy.count == 1 ? "one that belongs to an open app" : "\(busy.count) that belong to open apps")"),
            parts: each(caches.filter { !busy.contains($0) }) { apps.name(for: ($0 as NSString).lastPathComponent) })
        if !apps.open.contains("com.apple.dt.xcode") {
            add("xcode", "Xcode build files", "Made again the next time you build", parts: each(children(library + "/Developer/Xcode/DerivedData")))
        }
        add("devices", "Xcode device support", "Copied again when you plug the device in",
            parts: ["iOS", "watchOS", "tvOS", "visionOS"].flatMap { each(children(library + "/Developer/Xcode/\($0) DeviceSupport")) })
        add("simulators", "Simulator caches", "Made again when a simulator starts", parts: each(children(library + "/Developer/CoreSimulator/Caches")))
        let models: Set<String> = ["huggingface", "torch", "whisper", "lm-studio"]
        add("tools", "Developer tool downloads", "npm, Cargo, Gradle and others download these again when needed",
            parts: places([home + "/.npm/_cacache", home + "/.bun/install/cache", home + "/.cargo/registry/cache", home + "/.cargo/registry/src", home + "/.gradle/caches"]
                + children(home + "/.cache").filter { !models.contains(($0 as NSString).lastPathComponent) }))
        add("logs", "Logs", "Records apps keep of what they did", parts: each(children(library + "/Logs")) )

        // Disk images and installer packages that have sat in Downloads for a month.
        let month = now.addingTimeInterval(-30 * 86_400)
        let installers = children(home + "/Downloads").filter { path in
            guard isInstaller(path) else { return false }
            let added = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey]))
            return (added?.addedToDirectoryDate ?? added?.contentModificationDate ?? now) < month
        }
        add("installers", "Old installers in Downloads", "Disk images and packages downloaded over a month ago", tier: .look, parts: each(installers))
        add("leftovers", "Left behind by apps", "No app with this identifier is installed. It may hold settings or data you want back one day",
            tier: .look, parts: leftovers(library: library, apps: apps, now: now))
        add("models", "Downloaded AI models", "Tools can download them again, which may take hours", tier: .look,
            parts: each(children(home + "/.cache/huggingface/hub").filter { ($0 as NSString).lastPathComponent.contains("--") }) {
                ($0 as NSString).lastPathComponent.components(separatedBy: "--").dropFirst().joined(separator: "/")
            } + places([home + "/.cache/torch", home + "/.cache/whisper", home + "/.ollama/models", home + "/.lmstudio/models"]))
        add("archives", "Xcode archives", "Needed to read crash reports of the versions you released", tier: .look,
            parts: children(library + "/Developer/Xcode/Archives").flatMap { each(children($0)) })
        return out.sorted { ($0.tier.rawValue, -$0.bytes) < ($1.tier.rawValue, -$1.bytes) }
    }

    static func isInstaller(_ path: String) -> Bool { ["dmg", "pkg"].contains((path as NSString).pathExtension.lowercased()) }

    // MARK: What removed apps left

    /// Folders and settings named after an identifier no installed app has, or shares a maker with,
    /// untouched for three months. Going by the identifier alone finds less than going by names
    /// would, and never takes something of an app that is still here.
    private static func leftovers(library: String, apps: Apps, now: Date) -> [Part] {
        let quiet = now.addingTimeInterval(-90 * 86_400)
        var found: [String: [String]] = [:]
        for folder in ["Application Support", "HTTPStorages", "WebKit", "Saved Application State", "Preferences"] {
            for path in children(library + "/" + folder) {
                var id = (path as NSString).lastPathComponent
                for end in [".savedState", ".plist", ".binarycookies"] where id.hasSuffix(end) { id = String(id.dropLast(end.count)) }
                guard Apps.isIdentifier(id), !Apps.isMacOS(id), !apps.knows(id) else { continue }
                found[id.lowercased(), default: []].append(path)
            }
        }
        return found.compactMap { id, paths in
            // In use by something that is not an app (a command-line tool, a helper)? Then it has changed lately.
            let newest = paths.flatMap { [$0] + children($0) }.compactMap(modified).max() ?? now
            guard newest < quiet else { return nil }
            let sorted = paths.map { ($0, size($0)) }.sorted { $0.1 > $1.1 }
            return Part(name: id, paths: sorted.map(\.0), bytes: sorted.reduce(0) { $0 + $1.1 }, note: "unchanged since " + Archive.monthYear(newest))
        }
    }

    /// Moves the items' files to the Trash. Returns the bytes that went
    /// (what emptying the Trash will then free) and what could not be moved.
    static func clear(_ items: [Item], _ work: Work? = nil) -> (bytes: Int64, trashed: [String], stuck: [StuckItem]) {
        var bytes: Int64 = 0
        var trashed: [String] = []
        var stuck: [StuckItem] = []
        work?.expect(UInt64(items.reduce(0) { $0 + $1.paths.count }), bytes: false)
        // An app may have been opened since the list was made: its cache stays.
        let apps = items.contains { $0.id == "caches" } ? Apps.now(home: Archive.home) : nil
        for item in items {
            for path in item.paths {
                if item.id == "caches", apps?.isOpen((path as NSString).lastPathComponent) == true { continue }
                work?.now((path as NSString).lastPathComponent)
                defer { work?.advanced(bytes: 1) }
                let before = size(path)
                do {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
                    if let to = out?.path {
                        TrashBook.record(trashed: to, original: path)
                        trashed.append(to)
                    }
                    bytes += before
                } catch {
                    stuck.append(StuckItem(path: path, error: error))
                }
            }
        }
        return (bytes, trashed, stuck)
    }
}

/// Which apps are on this Mac and which are open, to tell what a folder in the Library belongs to.
/// All identifiers are in lower case.
struct Apps {
    let installed: Set<String>
    let open: Set<String>
    /// The first word of each open app's name and the parts of its identifier ("chrome", "google").
    private let openWords: Set<String>

    static func now(home: String) -> Apps {
        var ids = Set<String>()
        func look(_ folder: String, deeper: Bool) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".") {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
                    if let id = plist?["CFBundleIdentifier"] as? String { ids.insert(id.lowercased()) }
                } else if deeper { look(path, deeper: false) }
            }
        }
        for folder in ["/Applications", home + "/Applications"] { look(folder, deeper: true) }
        let running = NSWorkspace.shared.runningApplications
        var words = Set<String>()
        for app in running {
            let id = app.bundleIdentifier?.lowercased() ?? ""
            if id.hasPrefix("com.apple.") { continue }
            words.formUnion(id.split(separator: ".").dropFirst().map(String.init))
            if let name = app.localizedName?.lowercased() {
                words.insert(name)
                if let first = name.split(separator: " ").first { words.insert(String(first)) }
            }
        }
        // Too common to say anything about whose it is.
        words.subtract(["app", "desktop", "mac", "macos", "helper", "client", "the", "com", "github"])
        return Apps(installed: ids, open: Set(running.compactMap { $0.bundleIdentifier?.lowercased() }), openWords: words.filter { $0.count > 2 })
    }

    private init(installed: Set<String>, open: Set<String>, openWords: Set<String>) {
        self.installed = installed
        self.open = open
        self.openWords = openWords
    }

    /// "com.maker.Product": at least three parts, the first a known ending.
    static func isIdentifier(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }), !text.contains(" ") else { return false }
        return ["com", "org", "net", "io", "app", "dev", "co", "ai", "me", "de", "uk", "fr", "jp", "cn", "in", "so", "tv", "us", "ru", "eu", "nl", "it", "at", "ch", "se", "sh", "xyz", "company", "software"]
            .contains(parts[0].lowercased())
    }

    /// macOS looks after these itself.
    static func isMacOS(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("com.apple.") || n.hasPrefix("group.com.apple.")
            || ["amsdatamigratortool", "animoji", "cloudkit", "familycircle", "gamekit", "geoservices", "passkit", "siritts", "askpermissiond", "familycircled", "ap.adprivacyd", "metadata"].contains(n)
    }

    /// The maker: "com.google", or "com.github.somebody" where many share the first two parts.
    private static func maker(_ id: String) -> String {
        let p = id.split(separator: ".")
        return p.prefix(p.count > 2 && ["github", "gitlab"].contains(String(p[1])) ? 3 : 2).joined(separator: ".")
    }

    /// Does this identifier belong to an app that is here, or to another of its maker's?
    func knows(_ id: String) -> Bool {
        let low = id.lowercased(), maker = Self.maker(low)
        if installed.contains(low) || (installed.union(open)).contains(where: { Self.maker($0) == maker }) { return true }
        // Anywhere else on the disk macOS knows an app to be.
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
    }

    /// Is a cache folder of this name one an open app is using? When in doubt, yes.
    func isOpen(_ folder: String) -> Bool {
        let name = folder.lowercased()
        if Self.isIdentifier(folder) {
            let maker = Self.maker(name)
            return open.contains { $0 == name || Self.maker($0) == maker }
        }
        return openWords.contains { $0 == name || ($0.count > 3 && name.hasPrefix($0)) || (name.count > 3 && $0.hasPrefix(name)) }
    }

    /// The app's own name for its folder, when it is installed.
    func name(for folder: String) -> String {
        guard Self.isIdentifier(folder), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: folder) else { return folder }
        return url.deletingPathExtension().lastPathComponent
    }
}
