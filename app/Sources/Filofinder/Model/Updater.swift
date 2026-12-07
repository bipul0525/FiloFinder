import AppKit
import Sparkle
import UserNotifications

/// Updates via Sparkle, on the user's terms.
///
/// FiloFinder checks GitHub Releases (appcast.xml) every 6 hours and verifies
/// each update's EdDSA signature. It never downloads or installs one by
/// itself. When an update is found it says so quietly: a button appears in
/// the toolbar and one notification is posted. Clicking either opens the
/// update window with what changed and three choices: install, later, or
/// skip this version.
final class Updater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updater()
    /// Posted when `pendingVersion` changes.
    static let changed = Notification.Name("FilofinderUpdateStateChanged")

    private(set) lazy var controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                                    userDriverDelegate: self)
    /// The version waiting for the user's decision, if any.
    private(set) var pendingVersion: String? {
        didSet { if pendingVersion != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) } }
    }

    func start() { _ = controller }

    /// Opens the update window (version, what changed, the three choices).
    /// With nothing pending it checks now and reports the result.
    @objc func showUpdate(_ sender: Any?) { controller.checkForUpdates(sender) }

    // MARK: Quiet reminders (Sparkle "gentle reminders")

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A scheduled check found an update: don't put a window in the user's
    /// face. The toolbar button and one notification say it's there.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        pendingVersion = update.displayVersionString
        notify(version: update.displayVersionString)
        #if DEBUG
        FileHandle.standardError.write(Data("[test] update: found \(update.displayVersionString), shown as a quiet reminder, notes \(update.itemDescription?.isEmpty == false ? "included" : "MISSING") → OK\n".utf8))
        #endif
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingVersion = nil
    }

    private static let notificationID = "filofinder.update"

    private func notify(version: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "FiloFinder \(version) is available"
            content.body = "Open FiloFinder to see what changed and choose when to update."
            center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil))
        }
    }

    #if DEBUG
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error { FileHandle.standardError.write(Data("[updater] check finished: \(error)\n".utf8)) }
    }

    /// Test hook: FILOFINDER_FEED=<url> points the updater at another feed.
    func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["FILOFINDER_FEED"]
    }
    #endif
}
