import AppKit

/// Settings (⌘,): the choices that used to be spread over the menus, in
/// one place. Every row takes effect at once; there is nothing to save.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    private let defaultBrowser = NSButton(checkboxWithTitle: "Open “Show in Finder” from other apps in Filofinder", target: nil, action: nil)
    private let autoUpdates = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)
    private let autoInstall = NSButton(checkboxWithTitle: "Install updates automatically", target: nil, action: nil)
    private let accessState = UI.label("", size: 12, color: .labelColor)
    private let accessButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let textValue = UI.label("", size: 12, color: .labelColor)
    private let treeValue = UI.label("", size: 12, color: .labelColor)
    private let theme = NSSegmentedControl(labels: AppTheme.all.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let hidden = NSButton(checkboxWithTitle: "Show hidden files", target: nil, action: nil)
    private let photos = NSButton(checkboxWithTitle: "Search inside pictures", target: nil, action: nil)
    private let autoPreview = NSButton(checkboxWithTitle: "Open the preview when a picture or video is clicked", target: nil, action: nil)
    private let network = NSButton(checkboxWithTitle: "Thumbnails for files on network drives", target: nil, action: nil)

    private var controllers: [FileManagerWindowController] {
        NSApp.orderedWindows.compactMap { $0.windowController as? FileManagerWindowController }
    }

    @objc func show(_ sender: Any?) {
        if window == nil { build() }
        sync()
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { sync() }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self

        func check(_ b: NSButton, _ action: Selector) -> NSButton {
            b.target = self
            b.action = action
            b.font = .systemFont(ofSize: 13)
            return b
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            return b
        }
        func note(_ text: String) -> NSTextField {
            let l = UI.label(text, size: 11, color: .secondaryLabelColor)
            l.lineBreakMode = .byWordWrapping
            l.maximumNumberOfLines = 3
            l.preferredMaxLayoutWidth = 400
            return l
        }
        func head(_ text: String) -> NSTextField { UI.label(text.uppercased(), size: 10.5, weight: .semibold, color: .tertiaryLabelColor) }
        func spring() -> NSView {
            let v = NSView()
            v.setContentHuggingPriority(.init(1), for: .horizontal)
            return v
        }

        theme.target = self
        theme.action = #selector(pickTheme)
        accessButton.target = self
        accessButton.action = #selector(openAccess)
        accessButton.bezelStyle = .rounded
        accessButton.controlSize = .small
        textValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        treeValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let smaller = button("Smaller", #selector(textSmaller))
        let larger = button("Larger", #selector(textLarger))

        let rows: [NSView] = [
            head("General"),
            check(defaultBrowser, #selector(toggleDefault)),
            note("Downloads in your browser and “Reveal” in other apps then open here. Finder, the Desktop and Open and Save windows stay as they are. Other apps notice after they are restarted."),
            UI.hstack([check(autoUpdates, #selector(toggleUpdates)), spring(), button("Check Now", #selector(checkNow))], spacing: 8),
            check(autoInstall, #selector(toggleInstall)),
            note("On: a new version is downloaded when it is found and installed when you quit. Off: you are told when there is one and shown what changed, and nothing is installed until you agree."),
            UI.hstack([UI.label("Full Disk Access:", size: 13, color: .labelColor), accessState, spring(), accessButton], spacing: 6),
            note("Lets Filofinder list and measure every folder, such as Mail and Messages. Without it those show as not readable."),
            head("Look"),
            UI.hstack([UI.label("Theme", size: 13, color: .labelColor), spring(), theme], spacing: 8),
            note("Night Glass is always dark, with folders of glass; with “Reduce transparency” on in System Settings the default look is used instead. Filo is always light, drawn like FiloFinder’s logo."),
            UI.hstack([UI.label("Name text size", size: 13, color: .labelColor), spring(), smaller, textValue, larger], spacing: 8),
            UI.hstack([UI.label("Sidebar text size", size: 13, color: .labelColor), spring(), button("Smaller", #selector(treeSmaller)), treeValue,
                       button("Larger", #selector(treeLarger))], spacing: 8),
            UI.hstack([UI.label("Background picture", size: 13, color: .labelColor), spring(), button("Choose…", #selector(background))], spacing: 8),
            check(hidden, #selector(toggleHidden)),
            head("Files"),
            check(photos, #selector(togglePhotos)),
            note("Finds pictures by what is in them (“dog”, “receipt”). Pictures are read on this Mac only; turning it off forgets what was read."),
            check(autoPreview, #selector(toggleAutoPreview)),
            note("One click on a picture or video opens the preview pane beside it. Close the pane and it stays closed until FiloFinder is opened again; close it three times and this switches itself off."),
            check(network, #selector(toggleNetwork)),
            note("Off keeps browsing a network drive fast: each thumbnail is a read over the network."),
        ]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in rows {
            if v is NSStackView { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
            if let l = v as? NSTextField, l.font?.pointSize == 10.5, v !== rows[0] { stack.setCustomSpacing(20, after: rows[rows.firstIndex(of: v)! - 1]) }
            if let l = v as? NSTextField, l.font?.pointSize == 11 { stack.setCustomSpacing(12, after: v) }
        }
        guard let content = w.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -22),
            content.widthAnchor.constraint(equalToConstant: 480),
        ])
        window = w
    }

    private func sync() {
        defaultBrowser.state = DefaultBrowser.isDefault ? .on : .off
        let updater = Updater.shared.controller.updater
        autoUpdates.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoInstall.state = updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates ? .on : .off
        // Nothing can be installed by itself if nothing looks for it.
        autoInstall.isEnabled = updater.automaticallyChecksForUpdates
        let granted = DiskAccess.isGranted
        accessState.stringValue = granted ? "On" : "Off"
        accessState.textColor = granted ? .systemGreen : .systemOrange
        let fm = controllers.first
        textValue.stringValue = "\(Int(fm?.textSize ?? 10)) pt"
        treeValue.stringValue = TreeText.size == TreeText.size.rounded() ? "\(Int(TreeText.size)) pt" : "\(TreeText.size) pt"
        theme.selectedSegment = AppTheme.all.firstIndex(of: AppTheme.chosen) ?? 0
        hidden.state = fm?.hiddenShown == true ? .on : .off
        hidden.isEnabled = fm != nil
        photos.state = PhotoIndex.shared.isEnabled ? .on : .off
        autoPreview.state = AutoPreview.enabled ? .on : .off
        network.state = fm?.networkThumbnails == true ? .on : .off
        network.isEnabled = fm != nil
    }

    var debugRows: [String: Bool] {
        ["default": defaultBrowser.state == .on, "updates": autoUpdates.state == .on, "hidden": hidden.state == .on,
         "photos": photos.state == .on, "network": network.state == .on, "preview": autoPreview.state == .on, "install": autoInstall.state == .on]
    }
    var debugTextSize: String { textValue.stringValue }
    func debugSync() { sync() }
    func debugEnabled(_ name: String) -> Bool { ["install": autoInstall, "updates": autoUpdates][name]?.isEnabled ?? false }
    var debugVisible: Bool { window?.isVisible == true }
    func debugClick(_ name: String) {
        let b: NSButton? = ["hidden": hidden, "network": network, "preview": autoPreview, "updates": autoUpdates, "install": autoInstall][name]
        b?.performClick(nil)
    }
    func debugText(larger: Bool) { if larger { textLarger() } else { textSmaller() } }
    func close() { window?.close() }

    @objc private func toggleDefault() { DefaultBrowser.set(defaultBrowser.state == .on); sync() }
    @objc private func toggleUpdates() { Updater.shared.controller.updater.automaticallyChecksForUpdates = autoUpdates.state == .on; sync() }
    @objc private func toggleInstall() { Updater.shared.controller.updater.automaticallyDownloadsUpdates = autoInstall.state == .on; sync() }
    @objc private func checkNow() { Updater.shared.showUpdate(nil) }
    @objc private func openAccess() { NSWorkspace.shared.open(DiskAccess.settingsURL) }
    @objc private func textSmaller() { controllers.first?.textSmaller(nil); sync() }
    @objc private func treeSmaller() { controllers.forEach { $0.treeTextSmaller(nil) }; sync() }
    @objc private func treeLarger() { controllers.forEach { $0.treeTextLarger(nil) }; sync() }
    var debugTreeSize: String { treeValue.stringValue }
    func debugTree(larger: Bool) { if larger { treeLarger() } else { treeSmaller() } }
    @objc private func textLarger() { controllers.first?.textLarger(nil); sync() }
    @objc private func pickTheme() { if AppTheme.all.indices.contains(theme.selectedSegment) { AppTheme.chosen = AppTheme.all[theme.selectedSegment] } }
    var debugTheme: Int { theme.selectedSegment }
    func debugPickTheme(_ segment: Int) { theme.selectedSegment = segment; pickTheme() }
    @objc private func background() { BackdropPanel.shared.show(near: window) }
    @objc private func toggleHidden() { controllers.forEach { if $0.hiddenShown != (hidden.state == .on) { $0.toggleHidden(nil) } }; sync() }
    @objc private func togglePhotos() { PhotoIndex.shared.setEnabled(photos.state == .on) }
    @objc private func toggleAutoPreview() {
        AutoPreview.enabled = autoPreview.state == .on
        // Asked for again: it starts afresh.
        if AutoPreview.enabled { AutoPreview.dismissals = 0; AutoPreview.closedByHand = false }
        sync()
    }
    @objc private func toggleNetwork() { controllers.forEach { if $0.networkThumbnails != (network.state == .on) { $0.toggleNetworkThumbnails(nil) } }; sync() }
}
