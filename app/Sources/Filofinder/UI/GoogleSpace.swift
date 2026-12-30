import AppKit

/// All connected Google accounts together: how much room each has left, what takes it, and the ways
/// to get some back. Free and paid accounts look the same here; only the numbers differ.
final class GoogleSpaceView: NSView {
    /// What is known of one account.
    struct Room {
        var account: CloudAccount
        var space: GoogleSpace?
        var big: [GoogleBigFile] = []
        var error: String?
    }

    var onOpen: (String) -> Void = { _ in }
    var browser: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private(set) var rooms: [Room] = []
    private var generation = 0
    private let headline = UI.label("", size: 20, weight: .semibold, color: .labelColor)
    private let detail = UI.label("", size: 12, color: .secondaryLabelColor)
    private let list = NSStackView()
    private let scroll = NSScrollView()

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    init() {
        super.init(frame: .zero)
        headline.font = .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        detail.lineBreakMode = .byWordWrapping
        detail.maximumNumberOfLines = 2
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        list.translatesAutoresizingMaskIntoConstraints = false
        let inside = Flipped()
        inside.translatesAutoresizingMaskIntoConstraints = false
        inside.addSubview(list)
        scroll.documentView = inside
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            inside.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            inside.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            inside.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: inside.topAnchor, constant: 18),
            list.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -18),
            list.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 16),
            list.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Asking Google

    /// Asks every account, all at the same time. What was known stays on screen meanwhile.
    func load() {
        generation += 1
        let old = rooms
        rooms = CloudAccounts.shared.google.map { a in
            var room = old.first { $0.account.id == a.id } ?? Room(account: a)
            room.account = a
            return room
        }
        rebuild()
        rooms.forEach { ask($0.account) }
    }

    private func ask(_ account: CloudAccount) {
        guard let storage = CloudAccounts.shared.googleStorage(account) else {
            set(account.id) { $0.error = "The keys for this account are missing. Disconnect it and connect it again." }
            return
        }
        let gen = generation
        CloudOps.run({ (try storage.space(), try storage.biggest(count: 40)) }) { [weak self] result in
            guard let self, gen == self.generation else { return }
            self.set(account.id) {
                switch result {
                case .success(let (space, big)):
                    $0.space = space
                    $0.big = big
                    $0.error = nil
                case .failure(let error): $0.error = CloudOps.text(error)
                }
            }
        }
    }

    private func set(_ id: String, _ change: (inout Room) -> Void) {
        guard let i = rooms.firstIndex(where: { $0.account.id == id }) else { return }
        change(&rooms[i])
        if let s = rooms[i].space { CloudAccounts.shared.note(s, for: id) }
        rebuild()
    }

    // MARK: Drawing

    /// The biggest files of all accounts in one list.
    private var biggest: [(account: CloudAccount, file: GoogleBigFile)] {
        Array(rooms.flatMap { r in r.big.map { (r.account, $0) } }.sorted { $0.1.bytes > $1.1.bytes }.prefix(40))
    }

    private func words() {
        let known = rooms.compactMap(\.space)
        let limited = known.compactMap { s in s.limit.map { (Int64($0), Int64($0 > s.used ? $0 - s.used : 0)) } }
        let many = rooms.count == 1 ? "1 Google account" : "\(rooms.count) Google accounts"
        if limited.isEmpty {
            headline.stringValue = known.isEmpty ? many : "\(Storage.text(known.reduce(0) { $0 + Int64($1.used) })) stored in \(many)"
        } else {
            headline.stringValue = "\(Storage.text(limited.reduce(0) { $0 + $1.1 })) free in \(many)"
        }
        let missing = rooms.filter { $0.space == nil && $0.error == nil }.count
        detail.stringValue = missing > 0 ? "Asking Google…"
            : limited.isEmpty ? "" : "Of \(Storage.text(limited.reduce(0) { $0 + $1.0 })) in all, free and paid plans together. Drive, Gmail and Photos share it."
    }

    private func rebuild() {
        words()
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ v: NSView, after space: CGFloat? = nil) {
            v.translatesAutoresizingMaskIntoConstraints = false
            list.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            if let space { list.setCustomSpacing(space, after: v) }
        }
        add(headline, after: 3)
        add(detail, after: 14)
        for room in rooms {
            let card = GoogleCard(room)
            card.onOpen = { [weak self] in self?.onOpen(room.account.id) }
            card.onEmpty = { [weak self] in self?.askToEmpty(room) }
            card.onMore = { [weak self] in self?.browser(Google.plans(room.account.owner)) }
            add(card)
        }
        let files = biggest
        guard !files.isEmpty else { return }
        list.arrangedSubviews.last.map { list.setCustomSpacing(20, after: $0) }
        add(UI.label("Biggest files in Drive", size: 13, weight: .semibold, color: .labelColor), after: 6)
        for (account, file) in files {
            let row = BigFileRow(file, owner: rooms.count > 1 ? account.name : "")
            row.onOpen = { [weak self] in
                if let url = URL(string: file.link), url.scheme == "https" { self?.browser(url) }
            }
            row.onBin = { [weak self] in self?.bin(file, in: account) }
            add(row, after: 0)
        }
    }

    // MARK: Making room

    func bin(_ file: GoogleBigFile, in account: CloudAccount) {
        guard let storage = CloudAccounts.shared.googleStorage(account) else { return }
        CloudOps.run({ try storage.bin(id: file.id) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                CloudAccounts.shared.reconnect(account.id) // its list of files is out of date
                UI.hud("“\(file.name)” is in the Trash of “\(account.name)”. Empty it to get the space back.", in: self.window)
                self.ask(account)
            case .failure(let error): UI.hud(CloudOps.text(error), in: self.window)
            }
        }
    }

    private func askToEmpty(_ room: Room) {
        guard let window, let trash = room.space?.trash else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Empty the Trash of “\(room.account.name)”?"
        alert.informativeText = "\(Storage.text(Int64(trash))) in this Google Drive is deleted for good. It cannot be brought back."
        alert.addButton(withTitle: "Empty Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.empty(room.account) }
        }
    }

    func empty(_ account: CloudAccount) {
        guard let storage = CloudAccounts.shared.googleStorage(account) else { return }
        CloudOps.run({ try storage.emptyTrash() }) { [weak self] result in
            guard let self else { return }
            // Google can take a while to count again after a big Trash.
            if case .failure(let error) = result { UI.hud(CloudOps.text(error), in: self.window) }
            else { UI.hud("The Trash of “\(account.name)” is empty. Google may need a few minutes to count the space.", in: self.window) }
            self.ask(account)
        }
    }

    #if DEBUG
    var debugHeadline: String { headline.stringValue }
    var debugDetail: String { detail.stringValue }
    var debugBig: [String] { biggest.map { "\($0.account.name): \($0.file.name)" } }
    #endif
}

/// One Google account: how full it is, and of what.
private final class GoogleCard: NSView {
    var onOpen: () -> Void = {}
    var onEmpty: () -> Void = {}
    var onMore: () -> Void = {}

    init(_ room: GoogleSpaceView.Room) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        let name = UI.label(room.account.name, size: 13.5, weight: .semibold, color: .labelColor)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        var right = ""
        if let s = room.space {
            right = s.limit.map { "\(Storage.text(Int64($0 > s.used ? $0 - s.used : 0))) free of \(Storage.text(Int64($0)))" } ?? "\(Storage.text(Int64(s.used))) stored"
        }
        let free = UI.label(right, size: 12, color: .secondaryLabelColor)
        free.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let open = UI.iconButton("chevron.right", "Open \(room.account.name)", target: self, action: #selector(openIt), size: 24)
        let top = UI.hstack([name, gap, free, open], spacing: 8)
        let stack = NSStackView(views: [top])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        var wide: [NSView] = [top]
        if let s = room.space {
            let total = CGFloat(max(s.limit ?? s.used, s.used, 1))
            let files = s.drive > s.trash ? s.drive - s.trash : 0, other = s.used > s.drive ? s.used - s.drive : 0
            let parts: [(String, UInt64, NSColor)] = [("Drive", files, AppTheme.gauge), ("Gmail, Photos, other", other, AppTheme.gauge.withAlphaComponent(0.4)),
                                                      ("Trash", s.trash, .systemOrange)].filter { $0.1 > 0 }
            let bar = UsageBar()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.parts = parts.map { (CGFloat($0.1) / total, $0.2) }
            bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
            stack.addArrangedSubview(bar)
            wide.append(bar)
            let keys: [NSView] = parts.map { title, bytes, color in
                let words = NSMutableAttributedString(string: "●  ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 8), .baselineOffset: 1.5])
                words.append(NSAttributedString(string: "\(title)  ", attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11.5)]))
                words.append(NSAttributedString(string: Storage.text(Int64(bytes)), attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)]))
                let label = UI.label("", size: 11.5)
                label.attributedStringValue = words
                return label
            }
            let push = NSView()
            push.setContentHuggingPriority(.init(1), for: .horizontal)
            var buttons: [NSView] = []
            if s.trash > 0, room.account.chosenOnly != true { buttons.append(small("Empty Trash…", #selector(emptyIt))) }
            if s.limit != nil { buttons.append(small("Get More Space…", #selector(moreIt))) }
            let legend = UI.hstack(keys, spacing: 14)
            legend.setClippingResistancePriority(.init(100), for: .horizontal)
            let bottom = UI.hstack([legend, push] + buttons, spacing: 8)
            stack.addArrangedSubview(bottom)
            wide.append(bottom)
        }
        if let error = room.error {
            let words = UI.label(error, size: 11.5, color: .secondaryLabelColor)
            words.lineBreakMode = .byWordWrapping
            words.maximumNumberOfLines = 3
            words.setContentCompressionResistancePriority(.init(100), for: .horizontal)
            stack.addArrangedSubview(words)
            wide.append(words)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 11), stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ] + wide.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func small(_ title: String, _ action: Selector) -> NSView {
        let b = KeyButton.action(title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor }

    @objc private func openIt() { onOpen() }
    @objc private func emptyIt() { onEmpty() }
    @objc private func moreIt() { onMore() }
}

/// One of the biggest files, with what can be done about it.
private final class BigFileRow: NSView {
    var onOpen: () -> Void = {}
    var onBin: () -> Void = {}

    init(_ file: GoogleBigFile, owner: String) {
        super.init(frame: .zero)
        let icon = NSImageView(image: Icons.icon(for: EntryRow(name: file.name, kind: .file, size: file.bytes, modifiedMs: 0, createdMs: 0, addedMs: 0, hidden: false, sizeKnown: true)))
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 22), icon.heightAnchor.constraint(equalToConstant: 22)])
        let name = UI.label(file.name, size: 13, color: .labelColor)
        name.lineBreakMode = .byTruncatingMiddle
        let place = [owner, file.modified > 0 ? FileDates.short(seconds: UInt32(clamping: file.modified)) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let sub = UI.label(place, size: 10.5, color: .tertiaryLabelColor)
        sub.lineBreakMode = .byTruncatingMiddle
        let titles = NSStackView(views: [name, sub])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        // The names get all the width the rest leaves.
        for v in [name, sub, titles] as [NSView] {
            v.setContentCompressionResistancePriority(.init(100), for: .horizontal)
            v.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        for v in [name, sub] { v.widthAnchor.constraint(equalTo: titles.widthAnchor).isActive = true }
        let size = UI.label(Storage.text(Int64(file.bytes)), size: 12, color: .labelColor)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.setContentHuggingPriority(.required, for: .horizontal)
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UI.hstack([icon, titles, size, UI.iconButton("arrow.up.forward.square", "Open in Browser", target: self, action: #selector(openIt), size: 24),
                             UI.iconButton("trash", "Move to the Drive’s Trash", target: self, action: #selector(binIt), size: 24)], spacing: 9)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor), heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func openIt() { onOpen() }
    @objc private func binIt() { onBin() }
}
