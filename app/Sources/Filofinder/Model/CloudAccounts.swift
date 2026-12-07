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
        .init(id: "r2", title: "Cloudflare R2", kind: .s3, endpointHint: "https://<account id>.r2.cloudflarestorage.com", endpoint: "", region: "auto",
              freeBytes: 10_000_000_000, help: "Cloudflare dashboard → R2 → Manage API Tokens. The address is shown beside each bucket."),
        .init(id: "b2", title: "Backblaze B2", kind: .s3, endpointHint: "https://s3.us-west-004.backblazeb2.com", endpoint: "", region: "",
              freeBytes: 10_000_000_000, help: "Backblaze → Application Keys. The address is the bucket’s “Endpoint”."),
        .init(id: "s3", title: "Amazon S3", kind: .s3, endpointHint: "https://s3.eu-west-1.amazonaws.com", endpoint: "", region: "",
              freeBytes: 0, help: "AWS console → IAM → Access keys. Use the address of the bucket’s region."),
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
    /// S3: access key id. WebDAV: user name.
    var key: String
    /// S3: the one bucket this account is for, if it is tied to one.
    var bucket: String?
    /// Where uploads dropped on the account go (a folder path inside it).
    var inbox: String = ""

    var kind: CloudKind { CloudProvider.named(provider).kind }
    var symbol: String { kind == .s3 ? "cloud" : "externaldrive.connected.to.line.below" }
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
        accounts.removeAll { $0.id == id }
        clients[id] = nil
        usage[id] = nil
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
