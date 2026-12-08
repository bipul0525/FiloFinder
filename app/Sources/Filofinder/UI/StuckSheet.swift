import AppKit

/// Something that could not go to the Trash. It keeps its full path so the
/// person can find it in Finder, which can ask an administrator (password or
/// Touch ID) for things FiloFinder is not allowed to move.
struct StuckItem {
    let path: String
    let reason: String
    /// Part of macOS (System Integrity Protection): nobody can remove it.
    let partOfMacOS: Bool

    init(path: String, error: Error) {
        self.path = path
        var st = stat()
        partOfMacOS = lstat(path, &st) == 0 && st.st_flags & UInt32(SF_RESTRICTED) != 0
        if partOfMacOS {
            reason = "Part of macOS. It can’t be removed, not even in Finder."
        } else if Self.isPermission(error) {
            reason = "Needs your password or Touch ID, in Finder."
        } else {
            reason = error.localizedDescription
        }
    }

    private static func isPermission(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(e.code) { return true }
        if e.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(e.code) { return true }
        if let inner = e.userInfo[NSUnderlyingErrorKey] as? Error { return isPermission(inner) }
        return false
    }
}

/// "These couldn't be moved to the Trash": each one with its place on disk,
/// a Show in Finder button and a Copy Path button.
enum StuckSheet {
    static func show(_ items: [StuckItem], in window: NSWindow?) {
        guard let window, !items.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        let name = (items[0].path as NSString).lastPathComponent
        alert.messageText = items.count == 1 ? "“\(name)” couldn’t be moved to the Trash"
            : "\(items.count) items couldn’t be moved to the Trash"
        let movable = items.filter { !$0.partOfMacOS }
        alert.informativeText = movable.isEmpty
            ? "macOS keeps these. They are listed so you know where they are."
            : "Show \(items.count == 1 ? "it" : "them") in Finder to remove \(items.count == 1 ? "it" : "them") there. Finder asks for your password or Touch ID when it needs to."
        if !movable.isEmpty { alert.addButton(withTitle: items.count == 1 ? "Show in Finder" : "Show All in Finder") }
        alert.addButton(withTitle: "Done")
        alert.accessoryView = list(items, window: window)
        current = alert
        alert.beginSheetModal(for: window) { response in
            current = nil
            if !movable.isEmpty, response == .alertFirstButtonReturn { Finder.reveal(movable.map(\.path)) }
        }
    }

    /// The sheet on screen, for tests.
    private(set) static var current: NSAlert?

    private static func list(_ items: [StuckItem], window: NSWindow) -> NSView {
        let width: CGFloat = 420
        let rowHeight: CGFloat = 62
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for (i, item) in items.enumerated() {
            if i > 0 { stack.addArrangedSubview(Hairline(width: width)) }
            let row = Row(item, showButton: items.count > 1, window: window)
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            stack.addArrangedSubview(row)
        }
        let height = min(CGFloat(items.count) * (rowHeight + 1), rowHeight * 4.5)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = items.count > 4
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let doc = FlippedDoc(frame: NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height))
        stack.frame = doc.bounds
        stack.autoresizingMask = [.width, .height]
        doc.addSubview(stack)
        scroll.documentView = doc
        return scroll
    }

    private final class FlippedDoc: NSView { override var isFlipped: Bool { true } }

    private final class Hairline: NSBox {
        init(width: CGFloat) {
            super.init(frame: NSRect(x: 0, y: 0, width: width, height: 1))
            boxType = .separator
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    private final class Row: NSView {
        private let path: String
        private weak var host: NSWindow?

        init(_ item: StuckItem, showButton: Bool, window: NSWindow) {
            path = item.path
            host = window
            super.init(frame: .zero)
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.path))
            icon.imageScaling = .scaleProportionallyUpOrDown
            let name = NSTextField(labelWithString: (item.path as NSString).lastPathComponent)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.lineBreakMode = .byTruncatingMiddle
            let place = NSTextField(labelWithString: item.path)
            place.font = .systemFont(ofSize: 11)
            place.textColor = .secondaryLabelColor
            place.lineBreakMode = .byTruncatingMiddle
            place.toolTip = item.path
            let why = NSTextField(labelWithString: item.reason)
            why.font = .systemFont(ofSize: 11)
            why.textColor = .secondaryLabelColor
            why.lineBreakMode = .byTruncatingTail
            why.toolTip = item.reason
            let copy = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy Path")!,
                                target: self, action: #selector(copyPath))
            copy.bezelStyle = .accessoryBarAction
            copy.isBordered = false
            copy.toolTip = "Copy Path"
            var buttons: [NSView] = [copy]
            if showButton, !item.partOfMacOS {
                let show = NSButton(title: "Show", target: self, action: #selector(showInFinder))
                show.controlSize = .small
                show.bezelStyle = .push
                show.toolTip = "Show in Finder"
                buttons.insert(show, at: 0)
            }
            let text = NSStackView(views: [name, place, why])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 1
            let side = NSStackView(views: buttons)
            side.spacing = 4
            for v in [icon, text, side] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
            for t in [name, place, why] {
                t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                t.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 32),
                icon.heightAnchor.constraint(equalToConstant: 32),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
                text.centerYAnchor.constraint(equalTo: centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: side.leadingAnchor, constant: -8),
                side.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                side.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("\((item.path as NSString).lastPathComponent), \(item.path). \(item.reason)")
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func copyPath() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
            UI.hud("Path copied", in: host)
        }

        @objc private func showInFinder() { Finder.reveal([path]) }
    }
}

/// Shows items in Finder itself, even when FiloFinder is the default file
/// browser (then the usual "reveal" request would come back to FiloFinder).
enum Finder {
    static func reveal(_ paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        guard DefaultBrowser.isDefault else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return
        }
        // Finder's answer can take a moment: wait for it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let failed = askFinder(urls) != nil
            DispatchQueue.main.async {
                if failed { openFolder(of: urls[0]) }
                else { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate() }
            }
        }
    }

    /// The same "make visible" event NSWorkspace sends, addressed to Finder.
    /// Returns the error when Finder could not be asked.
    @discardableResult
    static func askFinder(_ urls: [URL]) -> Error? {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAEMiscStandards), eventID: AEEventID(kAEMakeObjectsVisible),
                                           targetDescriptor: finder, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for (i, url) in urls.enumerated() { list.insert(NSAppleEventDescriptor(fileURL: url), at: i + 1) }
        event.setParam(list, forKeyword: keyDirectObject)
        do {
            _ = try event.sendEvent(options: [.waitForReply], timeout: 5)
            return nil
        } catch {
            return error
        }
    }

    /// Finder could not be asked (not running, or not allowed): open the
    /// enclosing folder with Finder instead, which also starts it.
    private static func openFolder(of url: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else { return }
        NSWorkspace.shared.open([url.deletingLastPathComponent()], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
