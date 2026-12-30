import AppKit
import Security

/// A kind of cloud storage the app knows how to set up.
struct CloudProvider: Equatable {
    let id: String
    let title: String
    let kind: CloudKind
    /// What to type for the address, shown greyed in the field.
    let endpointHint: String
    /// Filled in for you where the service has one fixed value.
    let endpoint: String
    let region: String
    /// Storage that costs nothing on this service, in bytes (0: none to show).
    let freeBytes: Int64
    /// One line on where the keys are found.
    let help: String

    static let all: [CloudProvider] = [
        .init(id: "gdrive", title: "Google Drive", kind: .googleDrive, endpointHint: "", endpoint: "", region: "",
              freeBytes: 0, help: "Google gives access to a client ID. Your own is free, works only for your Google account, and is made once."),
        .init(id: "r2", title: "Cloudflare R2", kind: .s3, endpointHint: "https://<account id>.r2.cloudflarestorage.com", endpoint: "", region: "auto",
              freeBytes: 10_000_000_000, help: "Cloudflare dashboard → R2 → Manage API Tokens. The address is shown beside each bucket."),
        .init(id: "b2", title: "Backblaze B2", kind: .s3, endpointHint: "https://s3.us-west-004.backblazeb2.com", endpoint: "", region: "",
              freeBytes: 10_000_000_000, help: "Backblaze → Application Keys. The address is the bucket’s “Endpoint”."),
        .init(id: "s3", title: "Amazon S3", kind: .s3, endpointHint: "https://s3.eu-west-1.amazonaws.com", endpoint: "", region: "",
              freeBytes: 0, help: "AWS console → IAM → Access keys. Use the address of the bucket’s region."),
        .init(id: "gcs", title: "Google Cloud Storage", kind: .s3, endpointHint: "https://storage.googleapis.com", endpoint: "https://storage.googleapis.com", region: "auto",
              freeBytes: 0, help: "For buckets, not Google Drive. Cloud Storage → Settings → Interoperability → Create a key. Name the bucket below."),
        .init(id: "wasabi", title: "Wasabi", kind: .s3, endpointHint: "https://s3.eu-central-1.wasabisys.com", endpoint: "", region: "",
              freeBytes: 0, help: "Wasabi console → Access Keys. Use the address of the bucket’s region."),
        .init(id: "spaces", title: "DigitalOcean Spaces", kind: .s3, endpointHint: "https://fra1.digitaloceanspaces.com", endpoint: "", region: "us-east-1",
              freeBytes: 0, help: "DigitalOcean → API → Spaces Keys."),
        .init(id: "e2", title: "IDrive e2", kind: .s3, endpointHint: "https://<region>.e2.idrivee2.com", endpoint: "", region: "",
              freeBytes: 0, help: "IDrive e2 → Access Keys. The address is shown with the region."),
        .init(id: "storj", title: "Storj", kind: .s3, endpointHint: "https://gateway.storjshare.io", endpoint: "https://gateway.storjshare.io", region: "us-east-1",
              freeBytes: 0, help: "Storj → Access → S3 credentials."),
        .init(id: "minio", title: "MinIO or another S3 server", kind: .s3, endpointHint: "https://nas.local:9000", endpoint: "", region: "us-east-1",
              freeBytes: 0, help: "The address of the server, and an access key made on it."),
        .init(id: "hetzner", title: "Hetzner Storage Box", kind: .webDav, endpointHint: "https://u123456.your-storagebox.de", endpoint: "", region: "",
              freeBytes: 0, help: "The box’s user name and password, with WebDAV switched on for it."),
        .init(id: "koofr", title: "Koofr", kind: .webDav, endpointHint: "https://app.koofr.net/dav/Koofr", endpoint: "https://app.koofr.net/dav/Koofr", region: "",
              freeBytes: 10_000_000_000, help: "Your Koofr email, and an app password made under Preferences → Password."),
        .init(id: "nextcloud", title: "Nextcloud", kind: .webDav, endpointHint: "https://cloud.example.com/remote.php/dav/files/<user>", endpoint: "", region: "",
              freeBytes: 0, help: "Files → Settings shows the WebDAV address. An app password is safest."),
        .init(id: "webdav", title: "Another WebDAV server", kind: .webDav, endpointHint: "https://server.example.com/dav", endpoint: "", region: "",
              freeBytes: 0, help: "The WebDAV address, user name and password."),
    ]

    static func named(_ id: String) -> CloudProvider { all.first { $0.id == id } ?? all[all.count - 1] }
}

/// One connected account. The secret is not here: it is in the Keychain.
struct CloudAccount: Codable, Equatable {
    var id: String
    /// What the user called it ("Work R2").
    var name: String
    var provider: String
    var endpoint: String
    var region: String
    /// S3: access key id. WebDAV: user name. Google Drive: client ID.
    var key: String
    /// S3: the one bucket this account is for, if it is tied to one.
    var bucket: String?
    /// Where uploads dropped on the account go (a folder path inside it).
    var inbox: String = ""
    /// Google Drive: whose it is (the email address).
    var owner: String?
    /// Google Drive: the key opens only files added from here or chosen on Google's page.
    var chosenOnly: Bool?

    /// Lists of Google's that are not folders: nothing can be put in them.
    static let googleViews = ["Shared with me", "Shared drives"]
    /// Things sent here from elsewhere have a folder to go to (an account that lists buckets needs one opened first).
    var takesFiles: Bool { !(kind == .s3 && (bucket ?? "").isEmpty && inbox.isEmpty) }
    /// "b@example.com › Work": the folder things sent here go to.
    var inboxTitle: String { inbox.isEmpty ? name : name + " › " + (inbox as NSString).lastPathComponent }

    var kind: CloudKind { CloudProvider.named(provider).kind }
    var symbol: String { kind == .webDav ? "externaldrive.connected.to.line.below" : "cloud" }
}

/// Signing in to Google. The app may carry a client ID of its own (set when it is built, see
/// scripts/build.sh); without one, each person uses theirs.
enum Google {
    static let ownID = built("FFGoogleClientID")
    static let ownSecret = built("FFGoogleClientSecret")
    /// Google has reviewed the app's client ID for the whole Drive. Without that it asks only for
    /// chosen files, which needs no review and has no limit on the number of people.
    static let ownIsReviewed = built("FFGoogleReviewed") == "1"
    static var isReady: Bool { !ownID.isEmpty }

    private static func built(_ key: String) -> String {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["FILOFINDER_" + key] { return test }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    /// Stands for all Google accounts together, where an account's id is expected.
    static let all = "google"
    static let allTitle = "Google Storage"

    /// Google's page on what an account has and what more would cost.
    static func plans(_ email: String?) -> URL {
        var c = URLComponents(string: "https://one.google.com/storage")!
        if let email, !email.isEmpty { c.queryItems = [URLQueryItem(name: "authuser", value: email)] }
        return c.url!
    }

    // Google's own app for the Mac: it takes free and paid accounts, up to four at once.
    static let getApp = URL(string: "https://www.google.com/drive/download/")!
    static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.drivefs") }

    /// Google's page that makes a client ID for one's own account in one step.
    static let makeID = URL(string: "https://console.cloud.google.com/auth/overview/personal")!
    /// Where the Drive API is switched on. A client ID starts with its project's number.
    static func switchOn(_ clientID: String) -> URL {
        let project = clientID.prefix { $0.isASCII && $0.isNumber }
        return URL(string: "https://console.cloud.google.com/apis/library/drive.googleapis.com" + (project.isEmpty ? "" : "?project=\(project)"))!
    }
}

/// Folders that other apps keep in step with their own cloud (Google Drive for Desktop, Dropbox,
/// OneDrive, Box, …). macOS keeps them all in one place.
struct SyncedFolder: Equatable {
    let path: String
    let name: String

    static let root = ProcessInfo.processInfo.environment["FILOFINDER_CLOUDSTORAGE"] ?? Tab.home + "/Library/CloudStorage"

    /// The accounts Google's own app is signed in to.
    static var googleAccounts: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("GoogleDrive-") }.map { String($0.dropFirst(12)) }.sorted()
    }

    static func holds(_ path: String) -> Bool { path.hasPrefix(root + "/") }

    /// Only the names are read here. Looking inside is what macOS asks the user about, so that
    /// waits until they open one.
    static var all: [SyncedFolder] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let titles = names.map(title)
        // An account connected here can have the same name as the other app's folder.
        let connected = Set(CloudAccounts.shared.accounts.map(\.name))
        return zip(names, titles).map { name, title in
            // Two of one service: told apart by the account.
            let account = name.split(separator: "-", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            let twins = (titles.filter { $0 == title }.count > 1 || connected.contains(title)) && !account.isEmpty
            return SyncedFolder(path: root + "/" + name, name: twins ? "\(title) (\(account))" : title)
        }
    }

    /// Where things put in `folder` go. The folder of a Google account takes nothing itself: it only holds
    /// "My Drive" (named in the person's language) beside lists like the shared drives. So: the one
    /// folder in it that can be written to. Any other folder is its own answer.
    static func landing(_ folder: String) -> String {
        guard folder.hasPrefix(root + "/"), (folder as NSString).deletingLastPathComponent == root, !FileManager.default.isWritableFile(atPath: folder) else { return folder }
        let open = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.map { folder + "/" + $0 }.filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue && FileManager.default.isWritableFile(atPath: $0)
        }
        return open.count == 1 ? open[0] : folder
    }

    /// "GoogleDrive-me@gmail.com" → "Google Drive".
    static func title(_ folder: String) -> String {
        let service = folder.split(separator: "-", maxSplits: 1).first.map(String.init) ?? folder
        return ["GoogleDrive": "Google Drive", "ProtonDrive": "Proton Drive"][service] ?? service
    }
}

/// The user's cloud accounts. Several of one kind are fine (two R2
/// accounts, say): each has its own name and keys.
final class CloudAccounts {
    static let shared = CloudAccounts()
    static let changed = Notification.Name("FilofinderCloudAccountsChanged")
    private static let service = "app.filofinder.cloud"

    private(set) var accounts: [CloudAccount] = []
    private let file: URL
    private var clients: [String: CloudClient] = [:]
    /// Secrets kept for this run only (tests never touch the Keychain).
    private var memory: [String: String] = [:]
    private let memoryOnly: Bool

    struct Usage: Equatable {
        var used: Int64
        var available: Int64?
        var objects: Int
        var partial: Bool
        var asOf: Date
    }
    /// What each account holds, as last counted (counting lists the whole account).
    private(set) var usage: [String: Usage] = [:]
    private var counting = Set<String>()

    init() {
        let env = ProcessInfo.processInfo.environment
        memoryOnly = env["FILOFINDER_TEST"] != nil && env["FILOFINDER_TEST"] != "keychain"
        let dir = env["FILOFINDER_INDEX_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Filofinder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("cloud-accounts.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([CloudAccount].self, from: data) { accounts = saved }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(accounts) { try? data.write(to: file, options: .atomic) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func account(_ id: String) -> CloudAccount? { accounts.first { $0.id == id } }

    /// Adds an account (or replaces the one with the same id) and stores its secret.
    func add(_ account: CloudAccount, secret: String) {
        setSecret(secret, for: account.id)
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        clients[account.id] = nil
        save()
    }

    func update(_ account: CloudAccount) {
        guard let i = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[i] = account
        save()
    }

    /// Disconnects an account. Nothing stored in it is touched.
    func remove(_ id: String) {
        // Google is told too, unless the same Google account is connected here a second time.
        if let a = account(id), a.kind == .googleDrive, let secret = secret(for: id), !accounts.contains(where: { $0.id != id && $0.key == a.key && $0.owner == a.owner }) {
            let config = Self.config(a, secret: secret)
            DispatchQueue.global(qos: .utility).async { try? googleSignOut(config: config) }
        }
        accounts.removeAll { $0.id == id }
        clients[id] = nil
        usage[id] = nil
        CloudOps.forget(id)
        deleteSecret(for: id)
        save()
    }

    /// The connection for an account (any thread may use it).
    func client(for id: String) -> CloudClient? {
        if let hit = clients[id] { return hit }
        guard let account = account(id), let secret = secret(for: id) else { return nil }
        let client = CloudClient(config: Self.config(account, secret: secret))
        clients[id] = client
        return client
    }

    static func config(_ account: CloudAccount, secret: String) -> CloudConfig {
        CloudConfig(kind: account.kind, endpoint: account.endpoint, region: account.region, key: account.key, secret: secret,
                    bucket: account.bucket?.isEmpty == false ? account.bucket : nil)
    }

    /// Counts what an account holds, in the background, and posts `changed`.
    func refreshUsage(_ id: String) {
        guard !counting.contains(id), let client = client(for: id) else { return }
        counting.insert(id)
        DispatchQueue.global(qos: .utility).async {
            let result = try? client.usage(path: "")
            DispatchQueue.main.async {
                self.counting.remove(id)
                if let u = result {
                    self.usage[id] = Usage(used: Int64(u.used), available: u.available.map(Int64.init), objects: Int(u.objects), partial: u.partial, asOf: Date())
                }
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
    }

    func isCounting(_ id: String) -> Bool { counting.contains(id) }

    // MARK: Google accounts together

    var google: [CloudAccount] { accounts.filter { $0.kind == .googleDrive } }

    /// Where files can be sent: every account, and with several Google accounts, whichever has the most room.
    var uploadTargets: [(String, String)] {
        accounts.map { ($0.name, $0.id) } + (google.count > 1 ? [("Google Drive with the Most Space", Google.all)] : [])
    }

    func googleStorage(_ account: CloudAccount) -> GoogleStorage? {
        secret(for: account.id).map { GoogleStorage(config: Self.config(account, secret: $0)) }
    }

    func note(_ space: GoogleSpace, for id: String) {
        usage[id] = Usage(used: Int64(space.used), available: space.limit.map { Int64($0 > space.used ? $0 - space.used : 0) }, objects: 0, partial: false, asOf: Date())
    }

    /// Forgets an account's open connection, with what it remembers of the folders.
    func reconnect(_ id: String) { clients[id] = nil }

    /// The Google account with the most room for these files. nil: none has enough, or none answered.
    func roomiest(for paths: [String], then: @escaping (CloudAccount?, _ needed: Int64, _ mostFree: Int64?) -> Void) {
        let asked = google.compactMap { a in googleStorage(a).map { (a, $0) } }
        DispatchQueue.global(qos: .userInitiated).async {
            let needed = paths.reduce(Int64(0)) { $0 + Self.size($1) }
            var free = [Int64?](repeating: nil, count: asked.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: asked.count) { i in
                guard let s = try? asked[i].1.space() else { return }
                let left = s.limit.map { Int64($0 > s.used ? $0 - s.used : 0) } ?? .max
                lock.withLock { free[i] = left }
            }
            let best = free.indices.filter { free[$0] != nil }.max { free[$0]! < free[$1]! }
            DispatchQueue.main.async {
                let most = best.flatMap { free[$0] }
                then(best.flatMap { free[$0]! >= needed ? asked[$0].0 : nil }, needed, most)
            }
        }
    }

    /// What a file, or everything in a folder, takes up.
    private static func size(_ path: String) -> Int64 {
        let files = FileManager.default
        guard let about = try? files.attributesOfItem(atPath: path) else { return 0 }
        guard about[.type] as? FileAttributeType == .typeDirectory else { return about[.size] as? Int64 ?? 0 }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        var total: Int64 = 0
        guard let inside = files.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: Array(keys)) else { return 0 }
        for case let url as URL in inside {
            if let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true { total += Int64(v.fileSize ?? 0) }
        }
        return total
    }

    // MARK: Keychain

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: id]
    }

    func secret(for id: String) -> String? {
        if memoryOnly { return memory[id] }
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private func setSecret(_ secret: String, for id: String) -> Bool {
        if memoryOnly { memory[id] = secret; return true }
        let data = Data(secret.utf8)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        var add = query(id)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "FiloFinder cloud account"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private func deleteSecret(for id: String) {
        if memoryOnly { memory[id] = nil; return }
        SecItemDelete(query(id) as CFDictionary)
    }

    #if DEBUG
    /// Test hook: store, read back and delete a secret in the real Keychain.
    static func debugKeychainRoundTrip() -> Bool {
        let accounts = CloudAccounts()
        let id = "filofinder-selftest-\(UUID().uuidString)"
        guard accounts.setSecret("s3cr3t ✓", for: id), accounts.secret(for: id) == "s3cr3t ✓" else { return false }
        guard accounts.setSecret("changed", for: id), accounts.secret(for: id) == "changed" else { return false }
        accounts.deleteSecret(for: id)
        return accounts.secret(for: id) == nil
    }
    #endif
}
