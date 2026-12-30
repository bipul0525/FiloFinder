import AppKit

final class CloudCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("cloud")
    private let icon = NSImageView()
    private let name = UI.label("", size: 13, color: .labelColor)
    private let size = UI.label("", size: 12, color: .secondaryLabelColor)
    private let when = UI.label("", size: 11, color: .tertiaryLabelColor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.alignment = .right
        when.alignment = .right
        for v in [icon, name, size, when] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `symbol`: drawn in place of a file's icon, for rows that are not files (a bucket, a view).
    func configure(_ entry: CloudEntry, symbol: String?) {
        if let symbol {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
            icon.contentTintColor = .secondaryLabelColor
        } else {
            icon.image = Icons.icon(for: EntryRow(name: entry.savedName, kind: entry.isFolder ? .folder : .file, size: entry.size, modifiedMs: 0,
                                                 createdMs: 0, addedMs: 0, hidden: false, sizeKnown: true))
        }
        name.stringValue = entry.name
        size.stringValue = entry.isFolder ? "" : entry.online.map(\.kind) ?? ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)
        when.stringValue = entry.modified > 0 ? FileDates.short(seconds: UInt32(entry.modified)) : ""
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds
        icon.frame = NSRect(x: 16, y: (b.height - 22) / 2, width: 22, height: 22)
        let right = b.width - 16
        when.frame = NSRect(x: right - 110, y: (b.height - 14) / 2, width: 110, height: 14)
        size.frame = NSRect(x: right - 220, y: (b.height - 15) / 2, width: 100, height: 15)
        name.frame = NSRect(x: 48, y: (b.height - 17) / 2, width: max(0, right - 232 - 48), height: 17)
    }
}

/// Rows of a cloud account on their way somewhere else: another account, or a folder on this Mac.
struct CloudDrag {
    static let type = NSPasteboard.PasteboardType("app.filofinder.cloud-items")
    static var current: CloudDrag?
    let account: CloudAccount
    let folder: String
    let entries: [CloudEntry]

    /// What is being dragged, if it is that.
    static func from(_ info: NSDraggingInfo) -> CloudDrag? { info.draggingPasteboard.types?.contains(type) == true ? current : nil }
}

/// A table that takes files dropped on it.
final class CloudTable: SpaceTable {
    var onDrop: ([String]) -> Void = { _ in }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { DragDrop.paths(from: sender).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { DragDrop.paths(from: sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = DragDrop.paths(from: sender)
        guard !paths.isEmpty else { return false }
        onDrop(paths)
        return true
    }
}

/// Cloud accounts: connect one, look through it, and use it like a
/// folder: open, upload (drop files in), download, share, delete.
final class CloudPage: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    override func viewDidHide() { super.viewDidHide(); fm.pageChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); fm.pageChanged() }

    private unowned let fm: FileManagerWindowController
    private let card = NSVisualEffectView()
    private let titleLabel = UI.label("Cloud", size: 15, weight: .semibold, color: .labelColor)
    private let subtitle = UI.label("", size: 11, color: .secondaryLabelColor)
    private lazy var switchButton = UI.iconButton("chevron.up.chevron.down", "Go to another account, or add one", target: self, action: #selector(showAccounts(_:)), size: 22)
    private lazy var backButton = UI.iconButton("chevron.left", "Back", target: self, action: #selector(goUp), size: 26)
    private lazy var uploadButton = UI.iconButton("arrow.up.doc", "Upload Files…", target: self, action: #selector(chooseUpload), size: 26)
    private lazy var folderButton = UI.iconButton("folder.badge.plus", "New Folder", target: self, action: #selector(newFolder), size: 26)
    private lazy var accountButton = UI.iconButton("ellipsis.circle", "Account", target: self, action: #selector(showAccountMenu(_:)), size: 26)
    private let table = CloudTable()
    private let scroll = NSScrollView()
    private let message = SearchMessage()
    private let status = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let meter = UsageBar()
    private let downloadButton = KeyButton.action("Download")
    private let shareButton = KeyButton.action("Share Link")
    private let deleteButton = KeyButton.action("Delete")
    private let form = NSView()
    private let footLine = NSBox()
    /// All Google accounts together.
    let googleSpace = GoogleSpaceView()
    private var observers: [NSObjectProtocol] = []
    private var generation = 0

    // What is shown.
    private(set) var account: CloudAccount?
    /// The folder open in the account ("" is its top).
    private(set) var path = ""
    private var entries: [CloudEntry] = []
    private var loading = false

    // The form for a new account.
    private let providerPicker = NSPopUpButton()
    private let nameField = NSTextField()
    private let endpointField = NSTextField()
    private let regionField = NSTextField()
    private let keyField = NSTextField()
    private let secretField = NSSecureTextField()
    private let bucketField = NSTextField()
    private let helpLabel = UI.label("", size: 11, color: .secondaryLabelColor)
    private let formError = UI.label("", size: 11.5, color: .systemRed)
    private let connectButton = KeyButton.action("Connect", main: true)
    private let spinner = NSProgressIndicator()
    private var regionRow: NSView!
    private var bucketRow: NSView!
    private var keyTitle: NSTextField!
    private var secretTitle: NSTextField!
    private var endpointRow: NSView!
    private var keyRow: NSView!
    private var secretRow: NSView!
    private var googleRow: NSView!
    private var nameRow: NSView!
    private var wayRow: NSView!
    private var noteRow: NSView!
    private let wayPicker = NSSegmentedControl()
    private var offer: () -> Void = {}
    private var signIn: GoogleSignIn?
    /// A finished sign-in whose account could not be opened yet (the Drive API was still off, say):
    /// the next try does not send the user through the browser again.
    private var held: (key: String, secret: String, grant: GoogleGrant)?

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
        observers.append(NotificationCenter.default.addObserver(forName: CloudAccounts.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            if let a = self.account, CloudAccounts.shared.account(a.id) == nil { self.close(); return }
            if !self.googleSpace.isHidden {
                let now = CloudAccounts.shared.google.map { $0.id + $0.name }
                if now.isEmpty { self.close() } else if now != self.googleSpace.rooms.map({ $0.account.id + $0.account.name }) { self.googleSpace.load() }
                return
            }
            self.updateFooter()
        })
        // Back from Google's app, or from installing it: the form says what is there now.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden, !self.form.isHidden, self.provider.kind == .googleDrive, self.way == .app else { return }
            self.providerChanged()
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Layout

    private func build() {
        AppTheme.surface(card, material: .windowBackground)
        card.state = .active
        card.wantsLayer = true
        card.layer?.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadow)
        shadow.addSubview(card)

        let titles = NSStackView(views: [titleLabel, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 0
        subtitle.lineBreakMode = .byTruncatingHead
        titles.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let close = UI.closeButton(target: self, action: #selector(closeClicked))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([backButton, titles, switchButton, spacer, uploadButton, folderButton, accountButton, close], spacing: 8)

        let column = NSTableColumn(identifier: .init("cloud"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 34
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onUp = { [weak self] in self?.goUp() }
        table.onClose = { [weak self] in self?.close() }
        table.menuProvider = { [weak self] row in self?.menu(forRow: row) }
        table.onDrop = { [weak self] paths in self?.upload(paths) }
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        message.onOffer = { [weak self] in self?.offer() }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        status.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        meter.translatesAutoresizingMaskIntoConstraints = false
        for (button, action) in [(downloadButton, #selector(downloadSelected)), (shareButton, #selector(shareSelected(_:))), (deleteButton, #selector(deleteSelected))] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = UI.hstack([status, meter, gap, downloadButton, shareButton, deleteButton], spacing: 8)

        buildForm()
        let line = NSBox()
        line.boxType = .separator
        footLine.boxType = .separator
        googleSpace.isHidden = true
        googleSpace.onOpen = { [weak self] in self?.open(account: $0) }
        googleSpace.browser = { [weak self] in self?.browser($0) }
        for v in [header, line, scroll, message, form, googleSpace, footLine, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // A full page over the file area, not a floating card.
            shadow.topAnchor.constraint(equalTo: topAnchor), shadow.bottomAnchor.constraint(equalTo: bottomAnchor),
            shadow.leadingAnchor.constraint(equalTo: leadingAnchor), shadow.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.leadingAnchor.constraint(equalTo: shadow.leadingAnchor), card.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            card.topAnchor.constraint(equalTo: shadow.topAnchor), card.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            header.heightAnchor.constraint(equalToConstant: 34),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: card.leadingAnchor), line.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footLine.topAnchor),
            googleSpace.topAnchor.constraint(equalTo: line.bottomAnchor), googleSpace.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            googleSpace.leadingAnchor.constraint(equalTo: card.leadingAnchor), googleSpace.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
            form.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 18),
            form.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            form.widthAnchor.constraint(equalToConstant: 520),
            footLine.leadingAnchor.constraint(equalTo: card.leadingAnchor), footLine.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            footLine.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -9),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            footer.heightAnchor.constraint(equalToConstant: 22),
            meter.widthAnchor.constraint(equalToConstant: 90),
            meter.heightAnchor.constraint(equalToConstant: 5),
        ])
    }

    private func buildForm() {
        for p in CloudProvider.all { providerPicker.addItem(withTitle: p.title) }
        providerPicker.target = self
        providerPicker.action = #selector(providerChanged)
        func row(_ title: String, _ field: NSView) -> (NSView, NSTextField) {
            let label = UI.label(title, size: 12, color: .secondaryLabelColor)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 110).isActive = true
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentHuggingPriority(.init(1), for: .horizontal)
            let r = UI.hstack([label, field], spacing: 10)
            return (r, label)
        }
        for f in [nameField, endpointField, regionField, keyField, secretField, bucketField] {
            f.font = .systemFont(ofSize: 12.5)
            f.delegate = self
        }
        bucketField.placeholderString = "Optional: only if the key is for one bucket"
        nameField.placeholderString = "What to call it"
        let rows: [NSView] = [
            row("Service", providerPicker).0,
            { let r = row("Connect with", wayPicker); wayRow = r.0; return r.0 }(),
            { let r = row("Name", nameField); nameRow = r.0; return r.0 }(),
            { let r = row("Address", endpointField); endpointRow = r.0; return r.0 }(),
            { let r = row("Region", regionField); regionRow = r.0; return r.0 }(),
            { let r = row("Access key ID", keyField); keyTitle = r.1; keyRow = r.0; return r.0 }(),
            { let r = row("Secret key", secretField); secretTitle = r.1; secretRow = r.0; return r.0 }(),
            { let r = row("Bucket", bucketField); bucketRow = r.0; return r.0 }(),
        ]
        helpLabel.lineBreakMode = .byWordWrapping
        helpLabel.maximumNumberOfLines = 6
        helpLabel.preferredMaxLayoutWidth = 400
        formError.lineBreakMode = .byWordWrapping
        formError.maximumNumberOfLines = 3
        formError.preferredMaxLayoutWidth = 400
        connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"
        connectButton.target = self
        connectButton.action = #selector(connect)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let note = UI.label("Keys stay in your Mac’s Keychain. Files go straight between this Mac and the service.", size: 11, color: .tertiaryLabelColor)
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 2
        note.preferredMaxLayoutWidth = 400
        let buttons = UI.hstack([connectButton, spinner], spacing: 8)
        googleRow = indent(googleSteps())
        noteRow = indent(note)
        wayPicker.segmentCount = Way.offered.count
        for (i, way) in Way.offered.enumerated() { wayPicker.setLabel(way.title, forSegment: i) }
        wayPicker.segmentDistribution = .fillEqually
        wayPicker.selectedSegment = 0
        wayPicker.target = self
        wayPicker.action = #selector(providerChanged)
        let stack = NSStackView(views: rows + [indent(helpLabel), googleRow, indent(formError), indent(buttons), noteRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        form.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: form.leadingAnchor), stack.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            stack.topAnchor.constraint(equalTo: form.topAnchor), stack.bottomAnchor.constraint(equalTo: form.bottomAnchor),
        ])
        for r in rows { r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    /// The ways to connect a Google Drive.
    enum Way {
        /// The app's own client ID: one click, any number of accounts.
        case quick
        /// Google's own app for the Mac.
        case app
        /// A client ID the user made.
        case own

        static var offered: [Way] { (Google.isReady ? [.quick] : []) + [.app, .own] }
        var title: String {
            switch self {
            case .quick: "Quick Sign-In"
            case .app: "Google’s App"
            case .own: "Your Client ID"
            }
        }
    }
    private var way: Way { Way.offered[max(0, wayPicker.selectedSegment)] }

    /// How to get a client ID, with the two pages of Google's it takes.
    private func googleSteps() -> NSView {
        func step(_ words: String, _ title: String?, _ action: Selector?) -> NSView {
            let width: CGFloat = title == nil ? 390 : 262
            let text = UI.label(words, size: 12, color: .labelColor)
            text.lineBreakMode = .byWordWrapping
            text.maximumNumberOfLines = 3
            text.preferredMaxLayoutWidth = width
            text.widthAnchor.constraint(equalToConstant: width).isActive = true
            guard let title, let action else { return text }
            let button = KeyButton.action(title)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
            return UI.hstack([text, button], spacing: 10)
        }
        let steps = NSStackView(views: [
            step("1.  Choose “Desktop app”, then Continue.", "Make a Client ID…", #selector(openMakeID)),
            step("2.  Copy the client ID and secret into the fields above.", nil, nil),
            step("3.  Switch on the Drive API for it.", "Switch On Drive…", #selector(openSwitchOn)),
        ])
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 6
        return steps
    }

    @objc private func openMakeID() { browser(Google.makeID) }
    @objc private func openSwitchOn() { browser(Google.switchOn(keyField.stringValue.trimmingCharacters(in: .whitespaces))) }

    /// How a web page is opened (tests replace it).
    var browser: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Lines the form's notes up with its fields.
    private func indent(_ view: NSView) -> NSView {
        let pad = NSView()
        pad.translatesAutoresizingMaskIntoConstraints = false
        pad.widthAnchor.constraint(equalToConstant: 110).isActive = true
        return UI.hstack([pad, view], spacing: 10)
    }

    // Clicks on the page stay on the page (the files are underneath).
    override func mouseDown(with event: NSEvent) {}

    // MARK: Opening and closing

    /// The folder each account was left at, so going from one to another and back loses nothing.
    private var places: [String: String] = [:]

    /// Shows an account at `folder` (default: where it was left; its top, if it is the one already showing).
    func open(account id: String, folder: String? = nil) {
        if id == Google.all, !CloudAccounts.shared.google.isEmpty { openGoogleSpace(); return }
        guard let a = CloudAccounts.shared.account(id) else { openForm(); return }
        let folder = folder ?? (!isHidden && account?.id == id ? "" : places[id] ?? "")
        stopSignIn()
        entries = []
        table.reloadData()
        isHidden = false
        account = a
        googleSpace.isHidden = true
        fm.pageChanged()
        form.isHidden = true
        show(folder)
        CloudAccounts.shared.refreshUsage(id)
    }

    /// The account on screen, or `Google.all`; nil for the form.
    var shownID: String? { googleSpace.isHidden ? account?.id : Google.all }
    var shownTitle: String? { googleSpace.isHidden ? account?.name : Google.allTitle }

    /// All Google accounts together.
    private func openGoogleSpace() {
        stopSignIn()
        generation += 1
        isHidden = false
        account = nil
        googleSpace.isHidden = false
        fm.pageChanged()
        entries = []
        table.reloadData()
        titleLabel.stringValue = Google.allTitle
        subtitle.isHidden = true
        for v in [form, footLine, backButton, uploadButton, folderButton, accountButton, scroll, message, status, meter, downloadButton, shareButton, deleteButton] as [NSView] { v.isHidden = true }
        switchButton.isHidden = false
        googleSpace.load()
    }

    /// Shows the form for connecting a new account.
    func openForm(_ provider: String? = nil) {
        isHidden = false
        account = nil
        googleSpace.isHidden = true
        stopSignIn()
        held = nil
        fm.pageChanged()
        entries = []
        table.reloadData()
        titleLabel.stringValue = "Add Cloud Storage"
        subtitle.isHidden = true
        for v in [footLine, backButton, switchButton, uploadButton, folderButton, accountButton, scroll, message, status, meter, downloadButton, shareButton, deleteButton] as [NSView] { v.isHidden = true }
        form.isHidden = false
        formError.stringValue = ""
        for f in [nameField, endpointField, regionField, keyField, secretField, bucketField] { f.stringValue = "" }
        providerPicker.selectItem(at: CloudProvider.all.firstIndex { $0.id == provider } ?? 0)
        providerChanged()
        window?.makeFirstResponder(nameField)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        stopSignIn()
        held = nil
        generation += 1
        window?.makeFirstResponder(fm.focusTarget)
    }

    @objc private func closeClicked() { close() }

    // MARK: The form

    private var provider: CloudProvider { CloudProvider.all[max(0, providerPicker.indexOfSelectedItem)] }

    @objc private func providerChanged() {
        let p = provider
        endpointField.placeholderString = p.endpointHint
        endpointField.stringValue = p.endpoint
        regionField.stringValue = p.region
        regionField.placeholderString = p.kind == .s3 ? "us-east-1" : ""
        stopSignIn()
        let google = p.kind == .googleDrive
        endpointRow.isHidden = google
        let way = google ? self.way : nil
        wayRow.isHidden = !google
        nameRow.isHidden = way == .app
        noteRow.isHidden = way == .app
        for v in [keyRow, secretRow] as [NSView] { v.isHidden = way == .quick || way == .app }
        googleRow.isHidden = way != .own
        connectButton.title = connectTitle
        regionRow.isHidden = p.kind != .s3 || p.id == "r2"
        bucketRow.isHidden = p.kind != .s3
        keyTitle.stringValue = google ? "Client ID" : p.kind == .s3 ? "Access key ID" : "User name"
        secretTitle.stringValue = google ? "Client secret" : p.kind == .s3 ? "Secret key" : "Password"
        // One client ID in Personal mode serves one Google account.
        let another = google && CloudAccounts.shared.accounts.contains { $0.kind == .googleDrive }
        switch way {
        case .quick where Google.ownIsReviewed:
            helpLabel.stringValue = "Google’s page opens in your browser: pick an account there, and that is all. Free and paid accounts, as many as you like."
        case .quick:
            helpLabel.stringValue = "Google’s page opens in your browser: pick an account there, and that is all. Free and paid accounts, as many as you like.\n\nFiloFinder sees the files you upload from here and the ones you choose, nothing else in the Drive."
        case .app:
            let here = SyncedFolder.googleAccounts
            helpLabel.stringValue = "Google’s free app keeps your Drives on this Mac as folders: free and paid accounts, up to 4 at once, with every file. Each one shows up under Cloud in the sidebar."
                + " How full they are shows in Google’s app, not here."
                + (here.isEmpty ? "" : "\n\nAlready here: \(here.joined(separator: ", ")).")
                + (Google.app == nil ? "" : "\n\nTo add an account, open the app’s menu, click your picture, then “Add another account”.")
        case .own:
            helpLabel.stringValue = "Every file, with a key that is yours alone. " + (another ? "For another Google account, sign in to that one on Google’s page first, and make its client ID there."
                : "It is free, made once, and works only for the Google account that made it.")
        case nil: helpLabel.stringValue = p.help
        }
        nameField.placeholderString = google ? "Optional: otherwise its email address" : "What to call it"
        formError.stringValue = ""
    }

    @objc func connect() {
        let p = provider
        if p.kind == .googleDrive { connectGoogle(); return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var region = regionField.stringValue.trimmingCharacters(in: .whitespaces)
        let endpoint = endpointField.stringValue.trimmingCharacters(in: .whitespaces)
        if p.kind == .s3, region.isEmpty {
            // "s3.eu-west-1.amazonaws.com" names its region.
            let host = endpoint.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            let parts = host.split(separator: ".")
            region = parts.count >= 3 && parts[0] == "s3" ? String(parts[1]) : "us-east-1"
        }
        let bucket = bucketField.stringValue.trimmingCharacters(in: .whitespaces)
        let account = CloudAccount(id: UUID().uuidString, name: name.isEmpty ? p.title : name, provider: p.id, endpoint: endpoint, region: region,
                                   key: keyField.stringValue.trimmingCharacters(in: .whitespaces), bucket: bucket.isEmpty ? nil : bucket)
        let secret = secretField.stringValue
        guard !endpoint.isEmpty, !account.key.isEmpty, !secret.isEmpty else {
            formError.stringValue = "The address and both keys are needed."
            return
        }
        formError.stringValue = ""
        connectButton.isEnabled = false
        spinner.startAnimation(nil)
        // Nothing is saved until the service has accepted the keys.
        let client = CloudClient(config: CloudAccounts.config(account, secret: secret))
        CloudOps.run({ try client.list(path: "") }) { [weak self] result in
            guard let self else { return }
            self.connectButton.isEnabled = true
            self.spinner.stopAnimation(nil)
            switch result {
            case .success:
                CloudAccounts.shared.add(account, secret: secret)
                self.secretField.stringValue = ""
                self.open(account: account.id)
            case .failure(let error):
                self.formError.stringValue = CloudOps.text(error)
            }
        }
    }

    // MARK: Google

    private func stopSignIn() {
        guard let s = signIn else { return }
        s.cancel()
        signIn = nil
        waiting(false)
    }

    private var connectTitle: String {
        guard provider.kind == .googleDrive else { return "Connect" }
        return way != .app ? "Sign In with Google…" : Google.app == nil ? "Get Google Drive…" : "Open Google Drive"
    }

    private func waiting(_ on: Bool) {
        connectButton.title = on ? "Cancel" : connectTitle
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    /// Sends the user to Google in their browser and waits for the answer. nil: they said no, or gave up.
    private func askGoogle(key: String, secret: String, chosenOnly: Bool, pickFrom: String? = nil, then: @escaping (Result<GoogleGrant, Error>?) -> Void) {
        stopSignIn()
        let started: GoogleSignIn
        do { started = try GoogleSignIn(standIn: endpointField.stringValue, clientId: key, clientSecret: secret, chosenOnly: chosenOnly, pickFrom: pickFrom) } catch { then(.failure(error)); return }
        signIn = started
        guard let url = URL(string: started.url()) else { return }
        CloudOps.run({ try started.wait(seconds: 600) }) { [weak self] result in
            guard let self, self.signIn === started else { return } // stopped meanwhile
            self.signIn = nil
            NSApp.activate(ignoringOtherApps: true)
            if case .failure(CloudFailure.Cancelled) = result { then(nil) } else { then(result) }
        }
        browser(url)
    }

    private func connectGoogle() {
        if signIn != nil { stopSignIn(); return } // the button says Cancel meanwhile
        if way == .app { browser(Google.app ?? Google.getApp); return }
        let quick = way == .quick, few = quick && !Google.ownIsReviewed
        let key = quick ? Google.ownID : keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = quick ? Google.ownSecret : secretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !secret.isEmpty else {
            formError.stringValue = "The client ID and the client secret are both needed."
            return
        }
        formError.stringValue = ""
        if let h = held, h.key == key, h.secret == secret { finishGoogle(h.grant, key: key); return }
        held = nil
        askGoogle(key: key, secret: secret, chosenOnly: few) { [weak self] result in
            guard let self else { return }
            self.waiting(false)
            switch result {
            case .success(let grant)?:
                self.held = (key, secret, grant)
                self.finishGoogle(grant, key: key)
            case .failure(let error)?: self.formError.stringValue = CloudOps.text(error)
            case nil: self.formError.stringValue = "Access was not given, so nothing is connected."
            }
        }
        if signIn != nil { waiting(true) }
    }

    /// Signed in: the account is kept once its files can be listed.
    private func finishGoogle(_ grant: GoogleGrant, key: String) {
        let typed = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var new = CloudAccount(id: UUID().uuidString, name: typed, provider: provider.id, endpoint: endpointField.stringValue, region: "", key: key, bucket: nil,
                               chosenOnly: way == .quick && !Google.ownIsReviewed ? true : nil)
        let config = CloudAccounts.config(new, secret: grant.secret)
        connectButton.isEnabled = false
        spinner.startAnimation(nil)
        CloudOps.run({ () -> String in
            _ = try CloudClient(config: config).list(path: "")
            return grant.email.isEmpty ? (try? googleEmail(config: config)) ?? "" : grant.email
        }) { [weak self] result in
            guard let self else { return }
            self.connectButton.isEnabled = true
            self.spinner.stopAnimation(nil)
            guard !self.form.isHidden, !self.isHidden else { return }
            switch result {
            case .success(let email):
                self.held = nil
                self.secretField.stringValue = ""
                new.owner = email.isEmpty ? nil : email
                let drives = CloudAccounts.shared.accounts.filter { $0.kind == .googleDrive }
                // The same Google account again: it keeps its place and gets the new key.
                if let known = drives.first(where: { $0.owner != nil && $0.owner == new.owner }) {
                    // A key for a few files does not take the place of one for all of them.
                    if new.chosenOnly == true, known.chosenOnly != true {
                        self.open(account: known.id)
                        UI.hud("\(email) is already connected, with all its files.", in: self.window)
                        return
                    }
                    new.id = known.id
                    new.inbox = known.inbox
                    if typed.isEmpty { new.name = known.name }
                    CloudAccounts.shared.add(new, secret: grant.secret)
                    self.open(account: new.id)
                    UI.hud("\(email) was already connected. It is signed in afresh.", in: self.window)
                    return
                }
                // One Drive is "Google Drive"; several go by whose they are.
                if typed.isEmpty { new.name = drives.isEmpty ? self.provider.title : new.owner ?? self.provider.title }
                for var other in drives where other.name == self.provider.title {
                    guard let owner = other.owner else { continue }
                    other.name = owner
                    CloudAccounts.shared.update(other)
                }
                CloudAccounts.shared.add(new, secret: grant.secret)
                self.open(account: new.id)
            case .failure(let error): self.formError.stringValue = CloudOps.text(error)
            }
        }
    }

    /// Google ended the access (it was taken back, or not used for months): the same account, a new key.
    @objc func signInAgain() {
        askAgain(pick: false)
    }

    /// Google shows the account's files, and the ones picked there turn up here.
    @objc func chooseFromGoogle() { askAgain(pick: true) }

    private func askAgain(pick: Bool) {
        guard let a = account, a.kind == .googleDrive else { return }
        let old = CloudAccounts.shared.secret(for: a.id) ?? ""
        let secret = a.key == Google.ownID ? Google.ownSecret : String(old.prefix { $0 != "\n" })
        endpointField.stringValue = a.endpoint
        showMessage(.note("Waiting for your browser…", pick ? "Choose files or folders there, then come back." : "Sign in to Google there, then come back."))
        askGoogle(key: a.key, secret: secret, chosenOnly: a.chosenOnly == true, pickFrom: pick ? a.owner ?? "" : nil) { [weak self] result in
            guard let self, self.account?.id == a.id else { return }
            switch result {
            case .success(let grant)?:
                // Another Google account would show other files under this one's name.
                if let owner = a.owner, !grant.email.isEmpty, owner != grant.email {
                    UI.hud("That was \(grant.email). This account is \(owner): add the other one as a new account.", in: self.window)
                } else {
                    CloudAccounts.shared.add(a, secret: grant.secret)
                    if pick { self.show(""); return } // what was picked is at the top
                }
            case .failure(let error)?: UI.hud(CloudOps.text(error), in: self.window)
            case nil: break
            }
            self.reload()
        }
    }

    /// What Google calls these views; everything else at the top is a real folder or file.
    private func symbol(for entry: CloudEntry) -> String? {
        if atBuckets { return "shippingbox" }
        guard account?.kind == .googleDrive, path.isEmpty, entry.isFolder else { return nil }
        return ["Shared with me": "person.2", "Shared drives": "person.3"][entry.name]
    }

    // MARK: Browsing

    /// The account's top lists buckets (an S3 account not tied to one).
    private var atView: Bool { account?.kind == .googleDrive && CloudAccount.googleViews.contains(path) }
    private var atBuckets: Bool { path.isEmpty && account?.kind == .s3 && (account?.bucket ?? "").isEmpty }

    private func show(_ folder: String) {
        guard let a = account else { return }
        path = folder
        places[a.id] = folder
        subtitle.isHidden = false
        switchButton.isHidden = false
        for v in [footLine, uploadButton, folderButton, accountButton, status, downloadButton, shareButton, deleteButton] as [NSView] { v.isHidden = false }
        backButton.isHidden = folder.isEmpty
        titleLabel.stringValue = folder.isEmpty ? a.name : (folder as NSString).lastPathComponent
        let above = (folder as NSString).deletingLastPathComponent
        subtitle.stringValue = folder.isEmpty ? [CloudProvider.named(a.provider).title, a.owner ?? "", a.chosenOnly == true ? "files added or chosen here" : ""].filter { !$0.isEmpty }.joined(separator: " · ") : ([a.name] + above.split(separator: "/").map(String.init)).joined(separator: " › ")
        uploadButton.isEnabled = !atBuckets && !atView
        folderButton.isEnabled = !atBuckets && !atView
        window?.makeFirstResponder(table)
        // Where things dropped on the account in the sidebar will go.
        if !atBuckets, !atView, var saved = CloudAccounts.shared.account(a.id), saved.inbox != folder {
            saved.inbox = folder
            account = saved
            CloudAccounts.shared.update(saved)
        }
        reload()
    }

    func reload() {
        guard let a = account, let client = CloudAccounts.shared.client(for: a.id) else {
            showMessage(.note("The keys for this account are missing", "Disconnect it and connect it again."))
            return
        }
        generation += 1
        let gen = generation
        let folder = path
        loading = true
        if entries.isEmpty { showMessage(.note("Loading…", nil)) }
        CloudOps.run({ try client.list(path: folder) }) { [weak self] result in
            guard let self, gen == self.generation, !self.isHidden else { return }
            self.loading = false
            switch result {
            case .success(let found):
                self.entries = found.sorted {
                    $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                self.table.reloadData()
                if found.isEmpty, folder.isEmpty, a.chosenOnly == true {
                    self.offer = { [weak self] in self?.chooseFromGoogle() }
                    self.showMessage(.offer("Nothing here yet", "Drop files here to upload them. Files already in this Drive show up once you choose them.", "Choose From Google Drive…"))
                    self.updateFooter()
                    return
                }
                self.showMessage(found.isEmpty ? .note(self.atBuckets ? "No buckets" : "Nothing here yet",
                                                       self.atBuckets ? "Buckets are made on the service’s own website." : self.atView ? nil : "Drop files here to upload them.") : nil)
            case .failure(let error):
                self.entries = []
                self.table.reloadData()
                if case CloudFailure.Denied(let words) = error, a.kind == .googleDrive, words.contains("sign in again") {
                    self.offer = { [weak self] in self?.signInAgain() }
                    self.showMessage(.offer("Google wants you to sign in again", "It asks for this when access was taken back, or was not used for a long time.", "Sign In Again…"))
                } else {
                    self.showMessage(.note("Could not open this", CloudOps.text(error)))
                }
            }
            self.updateFooter()
        }
    }

    private func showMessage(_ state: SearchMessage.State?) {
        message.state = state
        // The table stays in place under a message, so files can still be dropped on it.
        message.isHidden = state == nil
        scroll.isHidden = false
    }

    private var selectedEntries: [CloudEntry] { table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil } }

    private func updateFooter() {
        guard let a = account else { return }
        let picked = selectedEntries
        let files = entries.filter { !$0.isFolder }
        var text = entries.isEmpty ? "" : "\(entries.count.formatted()) \(entries.count == 1 ? "item" : "items")"
        if !picked.isEmpty { text = "\(picked.count.formatted()) selected" }
        let bytes = (picked.isEmpty ? files : picked.filter { !$0.isFolder }).reduce(Int64(0)) { $0 + Int64($1.size) }
        if bytes > 0 { text += " · " + Storage.text(bytes) }
        // At the top of the account: what all of it holds, against what is free.
        meter.isHidden = true
        if path.isEmpty, picked.isEmpty, let u = CloudAccounts.shared.usage[a.id] {
            let free = CloudProvider.named(a.provider).freeBytes
            text = "\(u.partial ? "over " : "")\(Storage.text(u.used)) stored" + (a.kind == .googleDrive ? ", Gmail and Photos included" : "")
            if free > 0 {
                text += " · \(Storage.text(free)) are free"
                meter.isHidden = false
                meter.parts = [(CGFloat(u.used) / CGFloat(free), u.used > free ? .systemOrange : AppTheme.gauge)]
            } else if let left = u.available {
                text += " · \(Storage.text(left)) left"
                if a.kind == .googleDrive, u.used + left > 0 {
                    meter.isHidden = false
                    meter.parts = [(CGFloat(u.used) / CGFloat(u.used + left), left == 0 ? .systemOrange : AppTheme.gauge)]
                }
            }
        } else if path.isEmpty, picked.isEmpty, CloudAccounts.shared.isCounting(a.id) {
            text = "Counting what is stored…"
        }
        status.stringValue = text
        let canAct = !picked.isEmpty && !atBuckets
        downloadButton.isEnabled = canAct
        deleteButton.isEnabled = canAct
        shareButton.title = a.kind == .googleDrive ? "Copy Link" : "Share Link"
        shareButton.isEnabled = canAct && picked.count == 1 && (a.kind == .googleDrive || !picked[0].isFolder && a.kind == .s3)
        shareButton.toolTip = switch a.kind {
        case .s3: "Copy a link that works for a set time"
        case .googleDrive: "Copy the item’s own link. It opens for people who already have access."
        case .webDav: "This kind of server has no share links"
        }
    }

    @objc private func goUp() {
        guard account != nil, !path.isEmpty else { return }
        entries = []
        show((path as NSString).deletingLastPathComponent)
    }

    @objc func openSelected() {
        guard let a = account, let entry = selectedEntries.first else { return }
        if entry.isFolder {
            entries = []
            table.reloadData()
            show(CloudOps.join(path, entry.name))
        } else if let online = entry.online {
            // There is no file to fetch: it lives on Google's website.
            openPage(online.link)
        } else {
            CloudOps.open(entry, in: a, folder: path, window: window, opener: opener)
        }
    }

    /// How a fetched file is opened (tests replace it).
    var opener: (String) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }

    private func openPage(_ link: String) {
        guard let url = URL(string: link), url.scheme == "https" else { return }
        browser(url)
    }

    @objc private func openInBrowser() {
        guard let a = account, let entry = selectedEntries.first, let client = CloudAccounts.shared.client(for: a.id) else { return }
        let target = CloudOps.join(path, entry.name)
        CloudOps.run({ try client.shareLink(path: target, seconds: 0) }) { [weak self] result in
            if case .success(let link?) = result { self?.openPage(link) }
        }
    }

    // MARK: Actions

    func upload(_ paths: [String]) {
        guard let a = account, !atBuckets else {
            UI.hud("Open a bucket first, then drop the files", in: window)
            return
        }
        guard !atView else {
            UI.hud("“\(path)” is only a list. Open a folder in it, or one of your own.", in: window)
            return
        }
        let folder = path
        CloudOps.upload(paths, to: a, folder: folder) { [weak self] job in
            guard let self else { return }
            if job.state == .failed { self.fm.ops.showCloudErrors(job.result.errors) }
            if self.account?.id == a.id, self.path == folder, !self.isHidden { self.reload() }
        }
    }

    @objc private func chooseUpload() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.upload(panel.urls.map(\.path)) }
        }
    }

    @objc func downloadSelected() {
        guard let a = account else { return }
        let picked = selectedEntries
        guard !picked.isEmpty else { return }
        // Into the folder that is open behind this page.
        let dest = fm.activeTab.isVirtual ? Tab.home + "/Downloads" : fm.activeTab.path
        download(picked, from: a, into: dest)
    }

    func download(_ picked: [CloudEntry], from a: CloudAccount, into dest: String) {
        let window = self.window
        CloudOps.download(picked, from: a, folder: path, into: dest) { [weak self] job, landed in
            guard let self else { return }
            if job.state == .failed { self.fm.ops.showCloudErrors(job.result.errors) }
            if job.state == .done { UI.hud("Downloaded to “\((dest as NSString).lastPathComponent)”", in: window) }
            self.fm.operationFinished(select: self.fm.activeTab.path == dest ? landed : [])
        }
    }

    @objc private func shareSelected(_ sender: NSButton) {
        if account?.kind == .googleDrive { copyShareLink(seconds: 0); return }
        let menu = NSMenu()
        for (title, seconds) in [("Link for 1 Hour", 3600), ("Link for 1 Day", 86_400), ("Link for 7 Days", 604_800)] {
            let item = menu.addItem(withTitle: title, action: #selector(copyLink(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func copyLink(_ sender: NSMenuItem) { copyShareLink(seconds: sender.tag) }

    func copyShareLink(seconds: Int, done: ((String?) -> Void)? = nil) {
        guard let a = account, let entry = selectedEntries.first, let client = CloudAccounts.shared.client(for: a.id) else { return }
        let target = CloudOps.join(path, entry.name)
        let window = self.window
        CloudOps.run({ try client.shareLink(path: target, seconds: UInt32(seconds)) }) { result in
            switch result {
            case .success(let link?):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                if a.kind == .googleDrive {
                    UI.hud("Link copied. It opens for people who already have access.", in: window)
                    done?(link)
                    return
                }
                let span = seconds >= 86_400 ? "\(seconds / 86_400) \(seconds == 86_400 ? "day" : "days")" : "1 hour"
                UI.hud("Link copied. Anyone with it can open the file for \(span).", in: window)
                done?(link)
            case .success(nil):
                UI.hud("This kind of server has no share links", in: window)
                done?(nil)
            case .failure(let error):
                UI.hud(CloudOps.text(error), in: window)
                done?(nil)
            }
        }
    }

    @objc private func deleteSelected() {
        guard let window, let a = account else { return }
        let picked = selectedEntries
        guard !picked.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = picked.count == 1 ? "Delete “\(picked[0].name)” from “\(a.name)”?" : "Delete \(picked.count) items from “\(a.name)”?"
        alert.informativeText = a.kind == .googleDrive ? "It goes to the Trash of your Google Drive, where Google keeps it for 30 days."
            : "Cloud storage has no Trash: this cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.delete(picked) }
        }
    }

    func delete(_ picked: [CloudEntry], done: (() -> Void)? = nil) {
        guard let a = account, let client = CloudAccounts.shared.client(for: a.id) else { return }
        let folder = path
        status.stringValue = "Deleting…"
        CloudOps.run({
            for entry in picked { try client.delete(path: CloudOps.join(folder, entry.name), isFolder: entry.isFolder) }
        }) { [weak self] result in
            if case .failure(let error) = result { UI.hud(CloudOps.text(error), in: self?.window) }
            CloudAccounts.shared.refreshUsage(a.id)
            self?.reload()
            done?()
        }
    }

    @objc private func newFolder() {
        ask("New folder", value: "untitled folder", button: "Create") { [weak self] name in self?.makeFolder(name) }
    }

    func makeFolder(_ name: String, done: (() -> Void)? = nil) {
        guard let a = account, let client = CloudAccounts.shared.client(for: a.id) else { return }
        let target = CloudOps.join(path, name)
        CloudOps.run({ try client.makeFolder(path: target) }) { [weak self] result in
            if case .failure(let error) = result { UI.hud(CloudOps.text(error), in: self?.window) }
            self?.reload()
            done?()
        }
    }

    @objc private func renameSelected() {
        guard let entry = selectedEntries.first else { return }
        ask("Rename “\(entry.name)”", value: entry.name, button: "Rename") { [weak self] name in self?.rename(entry, to: name) }
    }

    func rename(_ entry: CloudEntry, to name: String, done: (() -> Void)? = nil) {
        guard let a = account, let client = CloudAccounts.shared.client(for: a.id), name != entry.name else { return }
        let (from, to) = (CloudOps.join(path, entry.name), CloudOps.join(path, name))
        if entries.contains(where: { $0.name == name }) {
            UI.hud("“\(name)” is already here", in: window)
            return
        }
        CloudOps.run({ try client.rename(from: from, to: to, isFolder: entry.isFolder) }) { [weak self] result in
            if case .failure(let error) = result { UI.hud(CloudOps.text(error), in: self?.window) }
            self?.reload()
            done?()
        }
    }

    /// A small sheet asking for one name.
    private func ask(_ title: String, value: String, button: String, then: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty, !name.contains("/") { then(name) }
        }
    }

    // MARK: Several accounts

    /// Every account, one click away, with how full it is; and the way to add another.
    @objc private func showAccounts(_ sender: NSButton) {
        accountsMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func accountsMenu() -> NSMenu {
        let menu = NSMenu()
        for a in CloudAccounts.shared.accounts {
            let item = menu.addItem(withTitle: a.name, action: #selector(goToAccount(_:)), keyEquivalent: "")
            let words = NSMutableAttributedString(string: a.name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
            if let u = CloudAccounts.shared.usage[a.id] {
                let left = u.available.map { " · \(Storage.text($0)) left" } ?? ""
                words.append(NSAttributedString(string: "   \(Storage.text(u.used))\(left)", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            item.attributedTitle = words
            item.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
            item.toolTip = [CloudProvider.named(a.provider).title, a.owner ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            item.state = a.id == account?.id ? .on : .off
            item.representedObject = a.id
            item.target = self
        }
        menu.addItem(.separator())
        if !CloudAccounts.shared.google.isEmpty {
            let all = menu.addItem(withTitle: Google.allTitle, action: #selector(goToAccount(_:)), keyEquivalent: "")
            all.image = NSImage(systemSymbolName: "chart.pie", accessibilityDescription: nil)
            all.representedObject = Google.all
            all.state = shownID == Google.all ? .on : .off
            all.target = self
            let more = menu.addItem(withTitle: "Add Another Google Drive…", action: #selector(addAccount(_:)), keyEquivalent: "")
            more.representedObject = "gdrive"
            more.target = self
        }
        menu.addItem(withTitle: "Add Cloud Storage…", action: #selector(addAccount(_:)), keyEquivalent: "").target = self
        return menu
    }

    @objc private func goToAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != shownID else { return }
        open(account: id)
    }
    @objc private func addAccount(_ sender: NSMenuItem) { openForm(sender.representedObject as? String) }

    @objc private func copyToAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let a = account else { return }
        copy(CloudDrag(account: a, folder: path, entries: selectedEntries), to: id)
    }

    /// Copies things of one account into the folder last open in another.
    func copy(_ what: CloudDrag, to id: String) {
        guard let target = CloudAccounts.shared.account(id), id != what.account.id else { return }
        guard target.takesFiles else {
            UI.hud("Open a bucket in “\(target.name)” first: copies then go to the folder last open", in: window)
            return
        }
        CloudOps.copy(what.entries, from: what.account, folder: what.folder, to: target) { [weak self] job in
            guard let self else { return }
            if job.state == .failed { self.fm.ops.showCloudErrors(job.result.errors) }
            if job.state == .done { UI.hud("Copied to “\(target.inboxTitle)”", in: self.window ?? NSApp.keyWindow) }
            if self.account?.id == id, !self.isHidden { self.reload() }
        }
    }

    @objc private func showAccountMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        add("Refresh", #selector(refreshClicked))
        add("Rename Account…", #selector(renameAccount))
        if account?.kind == .googleDrive {
            if account?.chosenOnly == true { add("Choose From Google Drive…", #selector(chooseFromGoogle)) }
            add("See What Takes Space", #selector(seeSpace))
            add("Sign In Again…", #selector(signInAgain))
        }
        menu.addItem(.separator())
        add("Disconnect…", #selector(disconnect))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func seeSpace() { open(account: Google.all) }

    @objc private func refreshClicked() {
        if let a = account { CloudAccounts.shared.refreshUsage(a.id) }
        reload()
    }

    @objc private func renameAccount() {
        guard let a = account else { return }
        ask("Rename this account", value: a.name, button: "Rename") { [weak self] name in
            var changed = a
            changed.name = name
            CloudAccounts.shared.update(changed)
            self?.account = changed
            self?.show(self?.path ?? "")
        }
    }

    @objc private func disconnect() {
        guard let window, let a = account else { return }
        let alert = NSAlert()
        alert.messageText = "Disconnect “\(a.name)”?"
        alert.informativeText = a.kind == .googleDrive ? "FiloFinder’s access to this Google account ends. Everything in the Drive stays there."
            : "Its keys are removed from this Mac. Everything stored in the account stays there."
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { CloudAccounts.shared.remove(a.id) }
        }
    }

    private func menu(forRow row: Int) -> NSMenu? {
        guard entries.indices.contains(row), let a = account, !atBuckets else { return nil }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        add("Open", #selector(openSelected))
        add(entries[row].online?.savesAs.map { "Download as .\($0)" } ?? "Download", #selector(downloadSelected))
        if a.kind == .googleDrive, selectedEntries.count == 1, symbol(for: entries[row]) == nil {
            if entries[row].online == nil { add("Open in Browser", #selector(openInBrowser)) }
            add("Copy Link", #selector(shareSelected(_:)))
        }
        if a.kind == .s3, selectedEntries.count == 1, !entries[row].isFolder {
            let share = NSMenuItem(title: "Copy Share Link", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (title, seconds) in [("For 1 Hour", 3600), ("For 1 Day", 86_400), ("For 7 Days", 604_800)] {
                let item = sub.addItem(withTitle: title, action: #selector(copyLink(_:)), keyEquivalent: "")
                item.target = self
                item.tag = seconds
            }
            share.submenu = sub
            menu.addItem(share)
        }
        let others = CloudAccounts.shared.accounts.filter { $0.id != a.id }
        if !others.isEmpty {
            let copy = NSMenuItem(title: "Copy to", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for other in others {
                let item = sub.addItem(withTitle: other.inboxTitle, action: #selector(copyToAccount(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: other.symbol, accessibilityDescription: nil)
                item.representedObject = other.id
            }
            copy.submenu = sub
            menu.addItem(copy)
        }
        if selectedEntries.count == 1 { add("Rename…", #selector(renameSelected)) }
        menu.addItem(.separator())
        add("Delete…", #selector(deleteSelected))
        return menu
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: CloudCell.id, owner: self) as? CloudCell ?? CloudCell()
        cell.configure(entries[index], symbol: symbol(for: entries[index]))
        return cell
    }

    // Rows can be dragged to another account in the sidebar, or to a folder there.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard entries.indices.contains(row), !atBuckets, symbol(for: entries[row]) == nil else { return nil }
        let item = NSPasteboardItem()
        item.setString(entries[row].name, forType: CloudDrag.type)
        return item
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rows: IndexSet) {
        guard let a = account else { return }
        CloudDrag.current = CloudDrag(account: a, folder: path, entries: rows.compactMap { entries.indices.contains($0) ? entries[$0] : nil })
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { CloudDrag.current = nil }

    func tableViewSelectionDidChange(_ notification: Notification) { updateFooter() }

    // MARK: Test hooks

    #if DEBUG
    var debugNames: [String] { entries.map { $0.isFolder ? $0.name + "/" : $0.name } }
    var debugTitle: String { titleLabel.stringValue }
    var debugStatus: String { status.stringValue }
    var debugMessage: String { message.debugText }
    var debugFormError: String { formError.stringValue }
    var debugFormShown: Bool { !form.isHidden }
    var debugLoading: Bool { loading }
    var debugWaiting: Bool { signIn != nil }
    var debugShareEnabled: Bool { shareButton.isEnabled }
    func debugFill(provider id: String, name: String, endpoint: String, key: String, secret: String, bucket: String = "") {
        providerPicker.selectItem(at: CloudProvider.all.firstIndex { $0.id == id } ?? 0)
        wayPicker.selectedSegment = Way.offered.firstIndex(of: .own) ?? 0
        providerChanged()
        nameField.stringValue = name
        endpointField.stringValue = endpoint
        keyField.stringValue = key
        secretField.stringValue = secret
        bucketField.stringValue = bucket
    }
    /// Picks a way to connect a Google Drive, as a click on it does.
    func debugWay(_ way: Way) {
        wayPicker.selectedSegment = Way.offered.firstIndex(of: way) ?? 0
        providerChanged()
    }
    var debugHelp: String { helpLabel.stringValue }
    var debugConnectTitle: String { connectButton.title }
    func debugEndpoint(_ address: String) { endpointField.stringValue = address
    }
    func debugSelect(_ names: [String]) {
        table.selectRowIndexes(IndexSet(entries.indices.filter { names.contains(entries[$0].name) }), byExtendingSelection: false)
        updateFooter()
    }
    func debugEntry(_ name: String) -> CloudEntry? { entries.first { $0.name == name } }
    func debugUp() { goUp() }
    #endif
}
