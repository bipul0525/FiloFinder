import Foundation

extension SortField: @retroactive CaseIterable {
    public static var allCases: [SortField] { [.name, .kind, .size, .modified, .added, .created] }

    /// Stable key used in table columns, menus and saved settings.
    var key: String {
        switch self {
        case .name: "name"
        case .kind: "kind"
        case .size: "size"
        case .modified: "modified"
        case .added: "added"
        case .created: "created"
        }
    }

    init?(key: String) {
        guard let f = SortField.allCases.first(where: { $0.key == key }) else { return nil }
        self = f
    }

    var title: String {
        switch self {
        case .name: "Name"
        case .kind: "Kind"
        case .size: "Size"
        case .modified: "Date Modified"
        case .added: "Date Added"
        case .created: "Date Created"
        }
    }

    /// Dates and sizes read best newest / biggest first.
    var startsDescending: Bool { self == .modified || self == .added || self == .created || self == .size }
}

/// Sort order, remembered per folder (Downloads by date, everything else by
/// name). A folder without its own choice uses the default.
enum Sorting {
    struct Choice: Equatable {
        var field: SortField = .name
        var descending = false
    }

    private static let key = "folderSort"
    private static var saved: [String: String] = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]

    static func choice(for path: String) -> Choice {
        guard let raw = saved[path] else { return Choice() }
        let parts = raw.split(separator: ":")
        guard let field = parts.first.flatMap({ SortField(key: String($0)) }) else { return Choice() }
        return Choice(field: field, descending: parts.count > 1 && parts[1] == "desc")
    }

    static func set(_ choice: Choice, for path: String) {
        if choice == Choice() { saved.removeValue(forKey: path) } else { saved[path] = "\(choice.field.key):\(choice.descending ? "desc" : "asc")" }
        // Keeps the newest few hundred folders; nobody curates more than that.
        if saved.count > 600 { saved = Dictionary(uniqueKeysWithValues: Array(saved).suffix(500)) }
        UserDefaults.standard.set(saved, forKey: key)
    }
}

/// Dates as Finder shows them: "Today at 3:14 PM", "12 Mar 2026 at 09:02".
enum FileDates {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    /// Date only ("Today", "12 Mar 2026"), from Unix seconds.
    static func short(seconds: UInt32) -> String {
        seconds == 0 ? "" : shortFormatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
    }

    static func string(ms: Int64) -> String {
        ms <= 0 ? "--" : formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
}
