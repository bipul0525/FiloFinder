import Foundation

/// How many people use FiloFinder, and in which countries. On unless switched off in Settings;
/// the README's Privacy section says so.
///
/// Once a day the app says "one more", with its version and the number of macOS. The country is
/// read from the connection where it arrives. There is no name and no number that would tell one
/// Mac from another: the copy itself knows whether this is its first time ever, this week or this
/// month, and says so, which is enough to count people instead of launches.
enum HeadCount {
    private static let defaults = UserDefaults.standard

    static var allowed: Bool {
        get { defaults.object(forKey: "countMe") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "countMe") }
    }

    /// Copies built from source are nobody's daily use, so they do not count.
    private static var address: URL? {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["FILOFINDER_COUNT_URL"] { return URL(string: test) }
        #endif
        return BuildInfo.localBuild == nil ? URL(string: "https://filofinder.bipul.site/count") : nil
    }

    struct Note: Codable, Equatable {
        let version: String
        let macos: String
        /// The first time ever, this week, this month for this copy.
        let new: Bool, week: Bool, month: Bool
    }

    private static var calendar: Calendar = {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// What to say now, given when it was last said; nil when today has been counted.
    static func note(last: Date?, now: Date) -> Note? {
        if let last, last >= now || calendar.isDate(last, inSameDayAs: now) { return nil }
        func since(_ part: Calendar.Component) -> Bool { last.map { !calendar.isDate($0, equalTo: now, toGranularity: part) } ?? true }
        return Note(version: BuildInfo.version, macos: String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
                    new: last == nil, week: since(.weekOfYear), month: since(.month))
    }

    private static var tried = Date.distantPast

    /// At launch and whenever the app comes to the front, as it can stay open for weeks. Main thread.
    static func tick(now: Date = Date()) {
        guard let address, allowed else { return }
        // Without a connection: again in an hour at the earliest.
        guard now.timeIntervalSince(tried) > 3600, let note = note(last: defaults.object(forKey: "countedAt") as? Date, now: now) else { return }
        tried = now
        var request = URLRequest(url: address, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("FiloFinder", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try? JSONEncoder().encode(note)
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { _, response, _ in
            guard let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return }
            DispatchQueue.main.async { defaults.set(now, forKey: "countedAt") }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    #if DEBUG
    static let debugKeys = ["countMe", "countedAt"]
    static func debugRetry() { tried = .distantPast }
    #endif
}
