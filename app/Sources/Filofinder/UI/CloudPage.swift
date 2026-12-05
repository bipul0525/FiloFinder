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

    func configure(_ entry: CloudEntry, bucket: Bool) {
        if bucket {
            icon.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "Bucket")
            icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
            icon.contentTintColor = .secondaryLabelColor
        } else {
            icon.image = Icons.icon(for: EntryRow(name: entry.name, kind: entry.isFolder ? .folder : .file, size: entry.size, modifiedMs: 0,
                                                 createdMs: 0, addedMs: 0, hidden: false, sizeKnown: true))
        }
        name.stringValue = entry.name
        size.stringValue = entry.isFolder ? "" : ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)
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
    private unowned let fm: FileManagerWindowController
    private let card = NSVisualEffectView()
    private let titleLabel = UI.label("Cloud", size: 15, weight: .semibold, color: .labelColor)
    private let subtitle = UI.label("", size: 11, color: .secondaryLabelColor)
    private lazy var backButton = UI.iconButton("chevron.left", "Back", target: self, action: #selector(goUp), size: 26)
    private lazy var uploadButton = UI.iconButton("arrow.up.doc", "Upload Files…", target: self, action: #selector(chooseUpload), size: 26)
    private lazy var folderButton = UI.iconButton("folder.badge.plus", "New Folder", target: self, action: #selector(newFolder), size: 26)
    private lazy var accountButton = UI.iconButton("ellipsis.circle", "Account", target: self, action: #selector(showAccountMenu(_:)), size: 26)
    private let table = CloudTable()
    private let scroll = NSScrollView()
    private let message = SearchMessage()
    private let status = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let meter = UsageBar()
    private let downloadButton = NSButton(title: "Download", target: nil, action: nil)
    private let shareButton = NSButton(title: "Share Link", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private let form = NSView()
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
    private let connectButton = NSButton(title: "Connect", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var regionRow: NSView!
    private var bucketRow: NSView!
    private var keyTitle: NSTextField!
    private var secretTitle: NSTextField!

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
        observers.append(NotificationCenter.default.addObserver(forName: CloudAccounts.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            if let a = self.account, CloudAccounts.shared.account(a.id) == nil { self.close(); return }
            self.updateFooter()
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Layout

    private func build() {
        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.shadow = NSShadow()
        shadow.layer?.shadowOpacity = 0.35
        shadow.layer?.shadowRadius = 24
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -8)
        shadow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadow)
        shadow.addSubview(card)

        let titles = NSStackView(views: [titleLabel, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 0
        subtitle.lineBreakMode = .byTruncatingHead
        titles.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let close = UI.iconButton("xmark", "Close", target: self, action: #selector(closeClicked), size: 26)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([backButton, titles, spacer, uploadButton, folderButton, accountButton, close], spacing: 8)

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
        let line2 = NSBox()
        line2.boxType = .separator
        for v in [header, line, scroll, message, form, line2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            shadow.topAnchor.constraint(equalTo: topAnchor, constant: 60),
            shadow.centerXAnchor.constraint(equalTo: centerXAnchor),
            shadow.widthAnchor.constraint(equalToConstant: 780).withPriority(.defaultHigh),
            shadow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -60),
            shadow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -36),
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
            scroll.bottomAnchor.constraint(equalTo: line2.topAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
            form.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 18),
            form.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            form.widthAnchor.constraint(equalToConstant: 520),
            line2.leadingAnchor.constraint(equalTo: card.leadingAnchor), line2.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -9),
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
            row("Service", providerPicker).0, row("Name", nameField).0, row("Address", endpointField).0,
            { let r = row("Region", regionField); regionRow = r.0; return r.0 }(),
            { let r = row("Access key ID", keyField); keyTitle = r.1; return r.0 }(),
            { let r = row("Secret key", secretField); secretTitle = r.1; return r.0 }(),
            { let r = row("Bucket", bucketField); bucketRow = r.0; return r.0 }(),
        ]
        helpLabel.lineBreakMode = .byWordWrapping
        helpLabel.maximumNumberOfLines = 2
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
        let stack = NSStackView(views: rows + [indent(helpLabel), indent(formError), indent(buttons), indent(note)])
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

    /// Lines the form's notes up with its fields.
    private func indent(_ view: NSView) -> NSView {
        let pad = NSView()
        pad.translatesAutoresizingMaskIntoConstraints = false
        pad.widthAnchor.constraint(equalToConstant: 110).isActive = true
        return UI.hstack([pad, view], spacing: 10)
    }

    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(card.superview?.convert(event.locationInWindow, from: nil) ?? .zero) { close() }
    }

    // MARK: Opening and closing

    /// Shows an account at `folder` (default: where it was left).
    func open(account id: String, folder: String? = nil) {
        guard let a = CloudAccounts.shared.account(id) else { openForm(); return }
        isHidden = false
        account = a
        form.isHidden = true
        show(folder ?? "")
        CloudAccounts.shared.refreshUsage(id)
    }

    /// Shows the form for connecting a new account.
    func openForm() {
        isHidden = false
        account = nil
        entries = []
        table.reloadData()
        titleLabel.stringValue = "Add Cloud Storage"
        subtitle.stringValue = ""
        for v in [backButton, uploadButton, folderButton, accountButton, scroll, message, status, meter, downloadButton, shareButton, deleteButton] as [NSView] { v.isHidden = true }
        form.isHidden = false
        formError.stringValue = ""
        for f in [nameField, endpointField, regionField, keyField, secretField, bucketField] { f.stringValue = "" }
        providerPicker.selectItem(at: 0)
        providerChanged()
        window?.makeFirstResponder(nameField)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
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
        regionRow.isHidden = p.kind != .s3 || p.id == "r2"
        bucketRow.isHidden = p.kind != .s3
        keyTitle.stringValue = p.kind == .s3 ? "Access key ID" : "User name"
        secretTitle.stringValue = p.kind == .s3 ? "Secret key" : "Password"
        helpLabel.stringValue = p.help
        formError.stringValue = ""
    }

    @objc func connect() {
        let p = provider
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

    // MARK: Browsing

    /// The account's top lists buckets (an S3 account not tied to one).
    private var atBuckets: Bool { path.isEmpty && account?.kind == .s3 && (account?.bucket ?? "").isEmpty }

    private func show(_ folder: String) {
        guard let a = account else { return }
        path = folder
        for v in [uploadButton, folderButton, accountButton, status, downloadButton, shareButton, deleteButton] as [NSView] { v.isHidden = false }
        backButton.isHidden = folder.isEmpty
        titleLabel.stringValue = folder.isEmpty ? a.name : (folder as NSString).lastPathComponent
        let above = (folder as NSString).deletingLastPathComponent
        subtitle.stringValue = folder.isEmpty ? CloudProvider.named(a.provider).title : ([a.name] + above.split(separator: "/").map(String.init)).joined(separator: " › ")
        uploadButton.isEnabled = !atBuckets
        folderButton.isEnabled = !atBuckets
        window?.makeFirstResponder(table)
        // Where things dropped on the account in the sidebar will go.
        if !atBuckets, var saved = CloudAccounts.shared.account(a.id), saved.inbox != folder {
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
                self.showMessage(found.isEmpty ? .note(self.atBuckets ? "No buckets" : "Nothing here yet",
                                                       self.atBuckets ? "Buckets are made on the service’s own website." : "Drop files here to upload them.") : nil)
            case .failure(let error):
                self.entries = []
                self.table.reloadData()
                self.showMessage(.note("Could not open this", CloudOps.text(error)))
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
            text = "\(u.partial ? "over " : "")\(Storage.text(u.used)) stored"
            if free > 0 {
                text += " · \(Storage.text(free)) are free"
                meter.isHidden = false
                meter.parts = [(CGFloat(u.used) / CGFloat(free), u.used > free ? .systemOrange : .controlAccentColor)]
            } else if let left = u.available {
                text += " · \(Storage.text(left)) left"
            }
        } else if path.isEmpty, picked.isEmpty, CloudAccounts.shared.isCounting(a.id) {
            text = "Counting what is stored…"
        }
        status.stringValue = text
        let canAct = !picked.isEmpty && !atBuckets
        downloadButton.isEnabled = canAct
        deleteButton.isEnabled = canAct
        shareButton.isEnabled = canAct && picked.count == 1 && !picked[0].isFolder && a.kind == .s3
        shareButton.toolTip = a.kind == .s3 ? "Copy a link that works for a set time" : "This kind of server has no share links"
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
        } else {
            CloudOps.open(entry, in: a, folder: path, window: window, opener: opener)
        }
    }

    /// How a fetched file is opened (tests replace it).
    var opener: (String) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }

    // MARK: Actions

    func upload(_ paths: [String]) {
        guard let a = account, !atBuckets else {
            UI.hud("Open a bucket first, then drop the files", in: window)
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
        alert.informativeText = "Cloud storage has no Trash: this cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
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

    @objc private func showAccountMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        add("Refresh", #selector(refreshClicked))
        add("Rename Account…", #selector(renameAccount))
        menu.addItem(.separator())
        add("Disconnect…", #selector(disconnect))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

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
        alert.informativeText = "Its keys are removed from this Mac. Everything stored in the account stays there."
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
        add("Download", #selector(downloadSelected))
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
        if selectedEntries.count == 1 { add("Rename…", #selector(renameSelected)) }
        menu.addItem(.separator())
        add("Delete…", #selector(deleteSelected))
        return menu
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: CloudCell.id, owner: self) as? CloudCell ?? CloudCell()
        cell.configure(entries[index], bucket: atBuckets)
        return cell
    }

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
    var debugShareEnabled: Bool { shareButton.isEnabled }
    func debugFill(provider id: String, name: String, endpoint: String, key: String, secret: String, bucket: String = "") {
        providerPicker.selectItem(at: CloudProvider.all.firstIndex { $0.id == id } ?? 0)
        providerChanged()
        nameField.stringValue = name
        endpointField.stringValue = endpoint
        keyField.stringValue = key
        secretField.stringValue = secret
        bucketField.stringValue = bucket
    }
    func debugSelect(_ names: [String]) {
        table.selectRowIndexes(IndexSet(entries.indices.filter { names.contains(entries[$0].name) }), byExtendingSelection: false)
        updateFooter()
    }
    func debugEntry(_ name: String) -> CloudEntry? { entries.first { $0.name == name } }
    func debugUp() { goUp() }
    #endif
}
