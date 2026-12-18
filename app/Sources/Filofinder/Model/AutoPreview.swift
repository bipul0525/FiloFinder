import AppKit
import UniformTypeIdentifiers

/// The rule for opening the preview pane by itself: one plain click on a picture
/// or a video. It can be switched off in Settings.
enum AutoPreview {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoPreview") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoPreview") }
    }

    /// The pane was closed by hand since the app was opened.
    static var closedByHand = false
    /// The pane that is open now was opened by a click on a file, not asked for.
    static var openedByItself = false

    /// How many times a pane that opened by itself was closed by hand. After the third,
    /// the answer is taken as "no": it stops opening by itself until Settings says otherwise.
    static var dismissals: Int {
        get { UserDefaults.standard.integer(forKey: "autoPreviewDismissals") }
        set { UserDefaults.standard.set(newValue, forKey: "autoPreviewDismissals") }
    }
    static let dismissalsBeforeOff = 3

    /// The pane is being closed by hand. Returns what to tell the person, if anything.
    static func noteClosedByHand() -> String? {
        closedByHand = true
        guard openedByItself else { return nil }
        openedByItself = false
        dismissals += 1
        if dismissals >= dismissalsBeforeOff {
            enabled = false
            return "The preview will no longer open by itself. Settings can turn that back on."
        }
        return dismissals == 1 ? "Preview closed. The Preview tab at the right edge opens it again." : nil
    }

    /// A single click with no Command, Shift, Control or Option held (those build a selection).
    static func isPlainClick(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp, event.clickCount == 1 else { return false }
        return event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
    }

    private static var kinds: [String: Bool] = [:]
    static func wants(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if let known = kinds[ext] { return known }
        let type = UTType(filenameExtension: ext)
        let yes = type.map { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? false
        kinds[ext] = yes
        return yes
    }
}
