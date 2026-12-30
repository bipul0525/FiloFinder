import AppKit

/// A bar split into coloured parts: what fills a disk.
final class UsageBar: NSView {
    var parts: [(fraction: CGFloat, color: NSColor)] = [] {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 10) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let track = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        track.fill()
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        var x = r.minX
        for part in parts where part.fraction > 0 {
            // Every part stays visible, however small; a hairline keeps neighbours apart.
            let w = max(2, r.width * min(1, part.fraction))
            part.color.setFill()
            NSRect(x: x, y: r.minY, width: w - (parts.count > 1 ? 1 : 0), height: r.height).fill()
            x += w
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// One line of what fills a place: name, what it is, its share, its size.
/// Click to look inside.
final class ShareRow: NSView {
    var onClick: () -> Void = {}
    private let clickable: Bool
    private var hovered = false { didSet { needsDisplay = true } }

    /// `fraction`: its size against the biggest row's.
    /// `compact`: for a narrow place (the inspector): no description, a short bar.
    init(title: String, about: String, bytes: Int64, fraction: CGFloat, color: NSColor, clickable: Bool, tip: String = "", compact: Bool = false, amount: String? = nil) {
        self.clickable = clickable
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = tip.isEmpty ? nil : tip
        let name = UI.label(title, size: 13, color: .labelColor)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let what = UI.label(about, size: 11.5, color: .secondaryLabelColor)
        what.lineBreakMode = .byTruncatingTail
        what.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        what.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = UsageBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.parts = [(max(0, min(1, fraction)), color)]
        let size = UI.label(amount ?? Storage.text(bytes), size: 12, color: .labelColor)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.alignment = .right
        let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
        arrow.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        arrow.contentTintColor = .tertiaryLabelColor
        arrow.alphaValue = clickable ? 1 : 0
        if compact {
            name.font = .systemFont(ofSize: 11.5)
            name.lineBreakMode = .byTruncatingMiddle
            name.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            name.setContentHuggingPriority(.init(1), for: .horizontal)
            size.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            size.textColor = .secondaryLabelColor
        }
        let row = UI.hstack(compact ? [name, bar, size] : [name, what, bar, size, arrow], spacing: compact ? 8 : 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: compact ? 24 : 30),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: compact ? 6 : 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: compact ? -6 : -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant: compact ? 44 : 150), bar.heightAnchor.constraint(equalToConstant: compact ? 4 : 6),
            size.widthAnchor.constraint(equalToConstant: compact ? 62 : 76),
        ])
        if !compact {
            NSLayoutConstraint.activate([name.widthAnchor.constraint(equalToConstant: 156), arrow.widthAnchor.constraint(equalToConstant: 10)])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard clickable else { return }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if clickable, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// One place on the Storage page: how full it is, then what fills it in
/// three parts (yours, apps, macOS), each opened up into plain rows.
final class PlaceCard: NSView {
    let place: StoragePlace
    /// Look inside: a folder's path, or nil for the whole place.
    var onOpen: (String?) -> Void = { _ in }
    /// Read the place so its contents can be shown.
    var onAnalyze: () -> Void = {}
    /// Go to what can be cleared.
    var onFreeUp: () -> Void = {}
    private let segments: [Storage.Segment]

    /// `progress`: items read so far while the place is being indexed.
    /// `clearable`: what could be cleared without losing anything.
    init(place: StoragePlace, segments: [Storage.Segment], areas: [Storage.Area], progress: UInt64?, needsAccess: Bool, clearable: Int64 = 0,
         growth: (since: Date, items: [Growth.Change])? = nil) {
        self.place = place
        self.segments = segments
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSImage(systemSymbolName: place.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let name = UI.label(place.name, size: 15, weight: .semibold, color: .labelColor)
        let used = UI.label(place.capacity > 0 ? "\(Storage.text(place.used)) used of \(Storage.text(place.capacity))" : "", size: 11.5)
        used.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let titles = NSStackView(views: [name, used])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        // The one number that matters most, said big.
        let free = NSStackView()
        free.orientation = .vertical
        free.alignment = .trailing
        free.spacing = 0
        if place.online {
            let amount = UI.label(Storage.text(place.available), size: 20, weight: .semibold, color: .labelColor)
            amount.font = .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
            free.addArrangedSubview(amount)
            free.addArrangedSubview(UI.label("free", size: 11, color: .secondaryLabelColor))
        } else {
            free.addArrangedSubview(UI.label("Not connected", size: 12, color: .secondaryLabelColor))
            free.addArrangedSubview(UI.label(place.lastSeen, size: 11, color: .tertiaryLabelColor))
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var head: [NSView] = [icon, titles, spacer, free]
        if place.indexed {
            head.append(UI.iconButton("chevron.right", "See what is on \(place.name)", target: self, action: #selector(openRoot), size: 26))
        }
        let top = UI.hstack(head, spacing: 10)

        let bar = UsageBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let capacity = CGFloat(max(place.capacity, 1))
        let groups = Storage.Group.allCases.map { g in (g, segments.filter { $0.group == g }) }.filter { !$0.1.isEmpty }
        func total(_ list: [Storage.Segment]) -> Int64 { list.reduce(0) { $0 + $1.bytes } }
        if segments.isEmpty {
            bar.parts = [(CGFloat(place.used) / capacity, place.online ? AppTheme.gauge : .systemGray)]
        } else {
            // A stand-in root has no capacity of its own: the bar is then what is in it.
            let whole = place.capacity > 0 ? capacity : CGFloat(max(total(segments), 1))
            bar.parts = groups.map { (CGFloat(total($0.1)) / whole, $0.0.color) }
        }

        let stack = NSStackView(views: [top, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        func full(_ v: NSView) {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if !segments.isEmpty {
            // What the three colours are, with their totals.
            var keys: [NSView] = groups.map { key($0.0.title, Storage.text(total($0.1)), $0.0.color) }
            if place.capacity > 0 { keys.append(key("Free", Storage.text(place.available), .secondaryLabelColor, hollow: true)) }
            let legend = UI.hstack(keys, spacing: 22)
            stack.addArrangedSubview(legend)
            stack.setCustomSpacing(8, after: bar)

            if clearable > 0 {
                stack.setCustomSpacing(14, after: legend)
                full(callout(clearable))
            }
            let largest = CGFloat(max(segments.map(\.bytes).max() ?? 1, 1))
            for (group, list) in groups {
                let title = heading(group.title.uppercased(), Storage.text(total(list)))
                full(title)
                stack.setCustomSpacing(4, after: title)
                let rows = NSStackView()
                rows.orientation = .vertical
                rows.alignment = .leading
                rows.spacing = 0
                for s in list.sorted(by: { $0.bytes > $1.bytes }) {
                    let row = ShareRow(title: s.title, about: s.about, bytes: s.bytes, fraction: CGFloat(s.bytes) / largest, color: group.color,
                                       clickable: s.path != nil, tip: s.path == nil ? "" : "See what is in \(s.title)")
                    let path = s.path
                    row.onClick = { [weak self] in if let path { self?.onOpen(path) } }
                    rows.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                }
                full(rows)
            }
        } else if let progress {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let text = progress == 0 ? "Reading what is on it…" : "Reading what is on it… \(progress.formatted()) items"
            stack.addArrangedSubview(UI.hstack([spinner, UI.label(text, size: 11.5)], spacing: 6))
        } else if needsAccess {
            let button = KeyButton.action("Open Privacy Settings", target: self, action: #selector(openSettings))
            button.controlSize = .small
            button.bezelStyle = .rounded
            stack.addArrangedSubview(UI.hstack([UI.label("Seeing what fills this Mac needs Full Disk Access.", size: 11.5), button], spacing: 8))
        } else if place.online && !place.indexed {
            let button = KeyButton.action("See What’s Using Space", target: self, action: #selector(analyze))
            button.controlSize = .small
            button.bezelStyle = .rounded
            stack.addArrangedSubview(button)
        }

        if let growth, !growth.items.isEmpty {
            // Where the space went lately. Also inside the parts above.
            let title = heading("GREW THE MOST", "since " + Self.day.string(from: growth.since))
            full(title)
            stack.setCustomSpacing(4, after: title)
            let largest = CGFloat(max(growth.items.map(\.grew).max() ?? 1, 1))
            let rows = NSStackView()
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = 0
            for item in growth.items.prefix(5) {
                let row = ShareRow(title: item.name, about: "in " + SearchCell.tidy((item.path as NSString).deletingLastPathComponent) + " · now " + Storage.text(item.bytes),
                                   bytes: item.grew, fraction: CGFloat(item.grew) / largest, color: .systemOrange, clickable: true,
                                   tip: SearchCell.tidy(item.path), amount: "+" + Storage.text(item.grew))
                let path = item.path
                row.onClick = { [weak self] in self?.onOpen(path) }
                rows.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            }
            full(rows)
            debugGrowth = growth.items.prefix(5).map { "\($0.name) +\($0.grew)" }
        }

        if !areas.isEmpty {
            // These are inside the parts above (mostly App Data), not on top of them.
            let title = heading("LARGE PLACES YOU DON’T NORMALLY SEE", "already counted above")
            full(title)
            stack.setCustomSpacing(4, after: title)
            let largest = CGFloat(max(areas.map(\.bytes).max() ?? 1, 1))
            let rows = NSStackView()
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = 0
            for area in areas.prefix(8) {
                let row = ShareRow(title: area.title, about: area.about, bytes: area.bytes, fraction: CGFloat(area.bytes) / largest,
                                   color: .tertiaryLabelColor, clickable: true, tip: SearchCell.tidy(area.path))
                let path = area.path
                row.onClick = { [weak self] in self?.onOpen(path) }
                rows.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            }
            full(rows)
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.heightAnchor.constraint(equalToConstant: 8),
        ])
        alphaValue = place.online ? 1 : 0.7
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
    }

    /// "● Your files  90 GB"
    /// A coloured dot, the name and the amount. Free space gets an empty ring.
    private func key(_ title: String, _ amount: String, _ color: NSColor, hollow: Bool = false) -> NSView {
        let text = NSMutableAttributedString(string: hollow ? "○ " : "● ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 9)])
        text.append(NSAttributedString(string: title + "  ", attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11.5)]))
        text.append(NSAttributedString(string: amount, attributes: [
            .foregroundColor: NSColor.labelColor, .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
        ]))
        let label = NSTextField(labelWithAttributedString: text)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    /// A small heading over a group of rows, its total at the right.
    private(set) var debugGrowth: [String] = []
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMM")
        return f
    }()

    private func heading(_ title: String, _ detail: String) -> NSView {
        let name = UI.label(title, size: 10, weight: .semibold, color: .tertiaryLabelColor)
        let amount = UI.label(detail, size: 10.5, color: .tertiaryLabelColor)
        amount.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([name, gap, amount], spacing: 6)
        row.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 0, right: 30)
        return row
    }

    /// The answer to "what can go": a row like System Settings' storage recommendations, set off by
    /// hairlines, with no coloured box of its own.
    private func callout(_ bytes: Int64) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = UI.label("\(Storage.text(bytes)) can be cleared safely", size: 13, weight: .medium, color: .labelColor)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        let detail = UI.label("Caches, logs and leftovers that apps make again. Nothing of yours is lost.", size: 11.5, color: .secondaryLabelColor)
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let words = NSStackView(views: [title, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        words.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        // The words take the width the button leaves.
        words.setContentHuggingPriority(.init(1), for: .horizontal)
        detail.setContentHuggingPriority(.init(1), for: .horizontal)
        let button = KeyButton.action("Review…", target: self, action: #selector(freeUp))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        let row = UI.hstack([icon, words, button], spacing: 10)
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        var lines: [NSLayoutConstraint] = []
        for top in [true, false] {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(line)
            lines += [line.leadingAnchor.constraint(equalTo: box.leadingAnchor), line.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                      top ? line.topAnchor.constraint(equalTo: box.topAnchor) : line.bottomAnchor.constraint(equalTo: box.bottomAnchor)]
        }
        NSLayoutConstraint.activate(lines + [
            icon.widthAnchor.constraint(equalToConstant: 22),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
        ])
        return box
    }

    @objc private func openRoot() { onOpen(nil) }
    @objc private func analyze() { onAnalyze() }
    @objc private func freeUp() { onFreeUp() }
    @objc private func openSettings() { NSWorkspace.shared.open(DiskAccess.settingsURL) }

    #if DEBUG
    /// Each part as it reads: "● Documents  1.2 MB".
    var debugLegend: [String] { segments.map { "● \($0.title)  \(Storage.text($0.bytes))" } }
    #endif
}

/// A cloud account on the Storage page: what it holds, against what the
/// service gives for free where it has such a tier.
final class CloudCard: NSView {
    var onOpen: () -> Void = {}

    init(account: CloudAccount, usage: CloudAccounts.Usage?, counting: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        translatesAutoresizingMaskIntoConstraints = false
        let provider = CloudProvider.named(account.provider)
        let icon = NSImageView(image: NSImage(systemSymbolName: account.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let name = UI.label(account.name, size: 14, weight: .semibold, color: .labelColor)
        var detail = provider.title
        if let u = usage {
            detail = "\(u.partial ? "over " : "")\(Storage.text(u.used)) stored"
            if u.objects > 0 { detail += " · \(u.objects.formatted()) files" }
        } else if counting {
            detail = "Counting what is stored…"
        }
        let sub = UI.label(detail, size: 11.5)
        sub.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let titles = NSStackView(views: [name, sub])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        var right = usage == nil ? "" : provider.title
        if let u = usage, provider.freeBytes > 0 {
            right = u.used <= provider.freeBytes ? "\(Storage.text(provider.freeBytes - u.used)) of the free \(Storage.text(provider.freeBytes)) left"
                : "\(Storage.text(u.used - provider.freeBytes)) over the free \(Storage.text(provider.freeBytes))"
        } else if let left = usage?.available {
            right = "\(Storage.text(left)) free"
        }
        let free = UI.label(right, size: 12, color: .secondaryLabelColor)
        free.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let browse = UI.iconButton("chevron.right", "Open \(account.name)", target: self, action: #selector(open), size: 26)
        let top = UI.hstack([icon, titles, spacer, free, browse], spacing: 10)
        let stack = NSStackView(views: [top])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // A bar only where there is something to measure against.
        let total: Int64? = provider.freeBytes > 0 ? provider.freeBytes : usage.flatMap { u in u.available.map { $0 + u.used } }
        if let u = usage, let total, total > 0 {
            let bar = UsageBar()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.parts = [(CGFloat(u.used) / CGFloat(total), u.used > total ? .systemOrange : AppTheme.gauge)]
            stack.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            bar.heightAnchor.constraint(equalToConstant: 10).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 13),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -13),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
    }

    @objc private func open() { onOpen() }
}

/// One row of the Space view.
struct SpaceRow {
    let name: String
    let path: String
    let isFolder: Bool
    let isPackage: Bool
    var bytes: UInt64
    let files: UInt64
    let hidden: Bool
    /// Where it is (largest-files mode).
    let place: String
}

class SpaceTable: NSTableView {
    var onOpen: () -> Void = {}
    var onUp: () -> Void = {}
    var onClose: () -> Void = {}
    /// ⌘C on a row; nil where there is nothing to copy.
    var onCopy: (() -> Void)?
    @objc func copy(_ sender: Any?) { if let onCopy { onCopy() } else { NSSound.beep() } }
    var menuProvider: (Int) -> NSMenu? = { _ in nil }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 124: onOpen() // Return, Enter, →
        case 51, 123: onUp() // Delete, ←
        case 53: onClose()
        case 126 where event.modifierFlags.contains(.command): onUp()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        // A right-click on one of several selected rows is about all of them.
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return menuProvider(row)
    }
}

final class SpaceCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("space")
    private let icon = NSImageView()
    private let name = UI.label("", size: 13, color: .labelColor)
    private let place = UI.label("", size: 10.5, color: .tertiaryLabelColor)
    private let size = UI.label("", size: 12, color: .labelColor)
    private let count = UI.label("", size: 10.5, color: .tertiaryLabelColor)
    private let bar = UsageBar()
    private let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.alignment = .right
        count.alignment = .right
        place.lineBreakMode = .byTruncatingHead
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        for v in [icon, name, place, size, count, bar, chevron] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: SpaceRow, largest: UInt64) {
        let kind: EntryKind = row.isPackage ? .package : row.isFolder ? .folder : .file
        icon.image = Icons.icon(for: EntryRow(name: row.name, kind: kind, size: row.bytes, modifiedMs: 0, createdMs: 0, addedMs: 0,
                                             hidden: row.hidden, sizeKnown: true))
        name.stringValue = row.name
        place.stringValue = row.place
        size.stringValue = ByteCountFormatter.string(fromByteCount: Int64(row.bytes), countStyle: .file)
        count.stringValue = row.isFolder ? "\(row.files.formatted()) \(row.files == 1 ? "item" : "items")" : ""
        bar.parts = [(largest > 0 ? CGFloat(row.bytes) / CGFloat(largest) : 0, AppTheme.isStyled ? AppTheme.accent.withAlphaComponent(0.75) : NSColor.labelColor.withAlphaComponent(0.45))]
        chevron.isHidden = !(row.isFolder && !row.isPackage)
        alphaValue = row.hidden ? 0.75 : 1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds
        icon.frame = NSRect(x: 14, y: (b.height - 22) / 2, width: 22, height: 22)
        chevron.frame = NSRect(x: b.width - 22, y: (b.height - 10) / 2, width: 8, height: 10)
        let right = b.width - 32
        let two = !count.stringValue.isEmpty
        size.frame = NSRect(x: right - 90, y: two ? b.height / 2 - 2 : (b.height - 15) / 2, width: 90, height: 15)
        count.frame = NSRect(x: right - 110, y: b.height / 2 - 15, width: 110, height: 13)
        let barWidth = min(220, max(60, b.width * 0.26))
        bar.frame = NSRect(x: right - 104 - barWidth, y: (b.height - 6) / 2, width: barWidth, height: 6)
        let left: CGFloat = 46
        let textWidth = max(0, bar.frame.minX - 14 - left)
        if place.stringValue.isEmpty {
            name.frame = NSRect(x: left, y: (b.height - 17) / 2, width: textWidth, height: 17)
            place.frame = .zero
        } else {
            name.frame = NSRect(x: left, y: b.height / 2 - 2, width: textWidth, height: 17)
            place.frame = NSRect(x: left, y: b.height / 2 - 16, width: textWidth, height: 13)
        }
    }
}

/// The Storage page (⇧⌘S): every place files live and how full it is;
/// from there, the Space view walks down through what fills a place,
/// biggest first. Looking only: nothing here deletes or moves anything.
final class StoragePage: NSView, NSTableViewDataSource, NSTableViewDelegate {
    override func viewDidHide() { super.viewDidHide(); fm.pageChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); fm.pageChanged() }

    private unowned let fm: FileManagerWindowController
    private let card = NSVisualEffectView()
    private let titleLabel = UI.label("Storage", size: 15, weight: .semibold, color: .labelColor)
    private let subtitle = UI.label("", size: 11, color: .secondaryLabelColor)
    private let totalLabel = UI.label("", size: 13, weight: .medium, color: .labelColor)
    private lazy var backButton = UI.iconButton("chevron.left", "Back", target: self, action: #selector(goUp), size: 26)
    private let archiveButton = KeyButton("Free Up Space", symbol: "internaldrive", tip: "What can go, and what it costs you", role: .main, height: 30, target: nil, action: nil)
    private let modeControl = Segments(labels: ["Folders", "Largest Files"], trackingMode: .selectOne, target: nil, action: nil)
    private let overviewScroll = NSScrollView()
    private let cards = NSStackView()
    private let table = SpaceTable()
    private let tableScroll = NSScrollView()
    private let footer = UI.label("", size: 11, color: .tertiaryLabelColor)
    private let message = UI.label("", size: 13, weight: .medium, color: .secondaryLabelColor)
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "app.filofinder.storage", qos: .userInitiated)
    private var generation = 0

    // What is shown.
    private var places: [StoragePlace] = []
    /// The place being looked into; nil on the overview.
    private var place: StoragePlace?
    private var path = ""
    /// Where the page is, as a place a tab can go back to.
    var location: String {
        guard let place else { return Tab.storagePage }
        return [Tab.storagePage, place.id, path].joined(separator: Tab.pageSeparator)
    }
    private var rows: [SpaceRow] = []
    private var largest: UInt64 = 0
    private var showsFiles: Bool { modeControl.selectedSegment == 1 }
    /// Segments and hidden areas of the Mac card, worked out off the main thread.
    private var macSegments: [Storage.Segment] = []
    private var macAreas: [Storage.Area] = []
    /// What could be cleared on the Mac without losing anything.
    private var macClearable: Int64 = 0
    private var macGrowth: (since: Date, items: [Growth.Change])?

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: IndexService.changed, object: nil, queue: .main) { [weak self] note in
            // Only a change of state (reading started, finished): not every file that changes.
            guard let self, !self.isHidden, self.place == nil, note.userInfo == nil else { return }
            self.reloadOverview()
        })
        observers.append(center.addObserver(forName: DriveRegistry.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden, self.place == nil else { return }
            self.reloadOverview()
        })
        observers.append(center.addObserver(forName: CloudAccounts.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isHidden, self.place == nil else { return }
            self.rebuildCards()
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
        totalLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        totalLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        modeControl.selectedSegment = 0
        modeControl.controlSize = .small
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        let close = UI.closeButton(target: self, action: #selector(closeClicked))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        archiveButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        archiveButton.setContentHuggingPriority(.required, for: .horizontal)
        archiveButton.target = fm
        archiveButton.action = #selector(FileManagerWindowController.showArchive(_:))
        let header = UI.hstack([backButton, titles, spacer, archiveButton, modeControl, totalLabel, close], spacing: 10)

        cards.orientation = .vertical
        cards.alignment = .leading
        cards.spacing = 10
        cards.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        cards.translatesAutoresizingMaskIntoConstraints = false
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(cards)
        overviewScroll.documentView = flipped
        overviewScroll.drawsBackground = false
        overviewScroll.hasVerticalScroller = true
        overviewScroll.autohidesScrollers = true

        let column = NSTableColumn(identifier: .init("space"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 40
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onUp = { [weak self] in self?.goUp() }
        table.onClose = { [weak self] in self?.close() }
        table.menuProvider = { [weak self] row in self?.menu(forRow: row) }
        tableScroll.documentView = table
        tableScroll.drawsBackground = false
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true

        let line = NSBox()
        line.boxType = .separator
        message.alignment = .center
        for v in [header, line, overviewScroll, tableScroll, footer, message] as [NSView] {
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
            overviewScroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            overviewScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            overviewScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            overviewScroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            tableScroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            tableScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            tableScroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            message.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: tableScroll.centerYAnchor),

            flipped.leadingAnchor.constraint(equalTo: overviewScroll.contentView.leadingAnchor),
            flipped.trailingAnchor.constraint(equalTo: overviewScroll.contentView.trailingAnchor),
            flipped.topAnchor.constraint(equalTo: overviewScroll.contentView.topAnchor),
            cards.leadingAnchor.constraint(equalTo: flipped.leadingAnchor), cards.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            cards.topAnchor.constraint(equalTo: flipped.topAnchor), cards.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }

    // Clicks on the page stay on the page (the files are underneath).
    override func mouseDown(with event: NSEvent) {}

    // MARK: Opening and closing

    /// The overview: every place.
    func open() {
        isHidden = false
        // Opening Storage is asking what fills the disk: start reading it (once), if that is allowed.
        if DiskAccess.isGranted || IndexService.shared.boot.root != "/" { IndexService.shared.ensureBootIndex() }
        showOverview()
        // What each cloud account holds, if that was not counted lately.
        let cloud = CloudAccounts.shared
        for account in cloud.accounts where cloud.usage[account.id].map({ Date().timeIntervalSince($0.asOf) > 600 }) ?? true {
            cloud.refreshUsage(account.id)
        }
    }

    /// Straight into a folder (or a place's top, when `path` is nil).
    func open(place id: String, path: String? = nil) {
        isHidden = false
        places = Storage.places()
        guard let p = places.first(where: { $0.id == id }), p.indexed else { showOverview(); return }
        show(p, path ?? p.root)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        generation += 1
        window?.makeFirstResponder(fm.focusTarget)
    }

    @objc private func closeClicked() { close() }

    // MARK: Overview

    private func showOverview() {
        place = nil
        titleLabel.stringValue = "Storage"
        subtitle.stringValue = ""
        totalLabel.stringValue = ""
        backButton.isHidden = true
        archiveButton.isHidden = false
        modeControl.isHidden = true
        tableScroll.isHidden = true
        footer.isHidden = true
        message.isHidden = true
        overviewScroll.isHidden = false
        window?.makeFirstResponder(self)
        reloadOverview()
        fm.pageChanged()
    }

    private func reloadOverview() {
        places = Storage.places()
        rebuildCards()
        // The Mac's parts need the index: worked out off the main thread, then drawn.
        guard let mac = places.first(where: { $0.isMac }), mac.indexed else {
            macSegments = []
            macAreas = []
            macClearable = 0
            macGrowth = nil
            return
        }
        generation += 1
        let gen = generation
        let service = IndexService.shared
        let root = mac.root
        let home = root == "/" ? Tab.home : root
        queue.async { [weak self] in
            // A stand-in root (tests) has no capacity of its own: its total is what is used.
            let used = root == "/" ? mac.used : Int64(service.folderSize(root)?.disk ?? 0)
            let segments = Storage.macSegments(root: root, home: home, used: used)
            let areas = root == "/" ? Storage.hiddenAreas(home: home) : []
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.place == nil else { return }
                self.macSegments = segments
                self.macAreas = areas
                self.rebuildCards()
            }
            // Which folders grew since last week; and today's sizes are remembered for next time.
            let growth = Growth.changes(root: root, home: home, minBytes: root == "/" ? 100_000_000 : 1)
            Growth.record(root: root, home: home)
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.place == nil else { return }
                let had = self.macGrowth?.items ?? []
                self.macGrowth = growth
                if had != (growth?.items ?? []) { self.rebuildCards() }
            }
            // What can go takes longer to add up: it follows.
            let clearable = Cleanup.items(home: home).filter { $0.tier == .safe }.reduce(Int64(0)) { $0 + $1.bytes }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.place == nil, clearable != self.macClearable else { return }
                self.macClearable = clearable
                self.rebuildCards()
            }
        }
    }

    private func rebuildCards() {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let service = IndexService.shared
        for p in places {
            var progress: UInt64?
            if case .building(let items) = service.states[p.id], !p.indexed { progress = items }
            let card = PlaceCard(place: p, segments: p.isMac && p.indexed ? macSegments : [], areas: p.isMac && p.indexed ? macAreas : [],
                                 progress: progress, needsAccess: p.isMac && service.bootState == .needsAccess,
                                 clearable: p.isMac && p.indexed ? macClearable : 0, growth: p.isMac && p.indexed ? macGrowth : nil)
            card.onFreeUp = { [weak self] in self?.fm.showArchive(nil) }
            card.onOpen = { [weak self] path in self?.show(p, path ?? p.root) }
            card.onAnalyze = { [weak self] in
                if p.isMac { IndexService.shared.ensureBootIndex() } else { IndexService.shared.setIndexed(p.id, true) }
                self?.reloadOverview()
            }
            cards.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cards.widthAnchor, constant: -32).isActive = true
        }
        let cloud = CloudAccounts.shared
        for account in cloud.accounts {
            let card = CloudCard(account: account, usage: cloud.usage[account.id], counting: cloud.isCounting(account.id))
            card.onOpen = { [weak self] in
                self?.close()
                self?.fm.showCloud(account: account.id)
            }
            cards.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cards.widthAnchor, constant: -32).isActive = true
        }
    }

    // MARK: Space view

    private func show(_ p: StoragePlace, _ folder: String) {
        place = p
        path = folder
        overviewScroll.isHidden = true
        tableScroll.isHidden = false
        footer.isHidden = false
        backButton.isHidden = false
        archiveButton.isHidden = true
        modeControl.isHidden = false
        let atTop = folder == p.root
        titleLabel.stringValue = atTop ? p.name : (folder as NSString).lastPathComponent
        subtitle.stringValue = atTop ? (p.online ? "" : "Not connected · \(p.lastSeen)") : p.name + " › " + inside(p, (folder as NSString).deletingLastPathComponent)
        window?.makeFirstResponder(table)
        loadRows()
        fm.pageChanged()
    }

    /// A path as it reads inside a place: "Users › me › Library".
    private func inside(_ p: StoragePlace, _ full: String) -> String {
        let rel = full == p.root ? "" : String(full.dropFirst(p.root == "/" ? 1 : p.root.count + 1))
        return rel.split(separator: "/").joined(separator: " › ")
    }

    @objc private func modeChanged() { loadRows() }

    private func loadRows() {
        guard let p = place else { return }
        generation += 1
        let gen = generation
        let folder = path, files = showsFiles
        let store = IndexService.shared.store
        queue.async { [weak self] in
            var rows: [SpaceRow] = []
            var total = FolderSize(size: 0, disk: 0, files: 0)
            var rest = ""
            if files {
                let q = SearchQuery(text: "", foldersOnly: false, filesOnly: true, classes: [], exts: [], minSize: 0, maxSize: 0, after: 0,
                                    before: 0, under: folder == p.root ? "" : folder, volumes: [p.id], skipBuried: true, sort: .size,
                                    limit: 200, boost: [], home: "", now: 0)
                let found = store.search(query: q)
                rows = found.rows.map {
                    SpaceRow(name: $0.name, path: SearchPanel.path(of: $0), isFolder: $0.isFolder, isPackage: $0.isPackage, bytes: $0.size,
                             files: 0, hidden: $0.hidden, place: SearchCell.tidy($0.parent))
                }
                total = store.folderSizeIn(volume: p.id, path: folder) ?? total
            } else {
                let listing = store.spaceIn(path: folder, volume: p.id, limit: 300)
                total = listing.total
                rows = listing.children.map {
                    SpaceRow(name: $0.name, path: folder == "/" ? "/" + $0.name : folder + "/" + $0.name, isFolder: $0.isFolder,
                             isPackage: $0.isPackage, bytes: $0.disk, files: $0.files, hidden: $0.hidden, place: "")
                }
                if listing.restCount > 0 {
                    rest = "and \(listing.restCount.formatted()) smaller items · \(Storage.text(Int64(listing.restDisk)))"
                }
            }
            // The index keeps a file's length; what it takes on disk is asked of the disk.
            if p.online {
                for i in rows.indices where !rows[i].isFolder {
                    if let real = Storage.onDisk(rows[i].path) { rows[i].bytes = real }
                }
            }
            rows.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, !self.isHidden else { return }
                self.rows = rows
                self.largest = rows.first?.bytes ?? 0
                self.totalLabel.stringValue = Storage.text(Int64(total.disk))
                self.footer.stringValue = rest
                self.message.stringValue = files ? "No files here" : "Nothing here"
                self.message.isHidden = !rows.isEmpty
                self.table.reloadData()
                if !rows.isEmpty {
                    self.table.selectRowIndexes([0], byExtendingSelection: false)
                    self.table.scrollRowToVisible(0)
                }
            }
        }
    }

    @objc private func goUp() {
        guard let p = place else { return }
        if path == p.root { showOverview() } else { show(p, (path as NSString).deletingLastPathComponent) }
    }

    @objc func openSelected() {
        guard let p = place, rows.indices.contains(table.selectedRow) else { return }
        let row = rows[table.selectedRow]
        if row.isFolder && !row.isPackage {
            modeControl.selectedSegment = 0
            show(p, row.path)
        } else {
            showInFolder()
        }
    }

    @objc private func showInFolder() {
        guard let p = place, rows.indices.contains(table.selectedRow) else { return }
        guard p.online else { UI.hud("Connect “\(p.name)” to show this", in: window); return }
        let target = rows[table.selectedRow].path
        close()
        fm.reveal([target])
    }

    @objc private func copyPath() {
        guard rows.indices.contains(table.selectedRow) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rows[table.selectedRow].path, forType: .string)
        UI.hud("Path copied", in: window)
    }

    private func menu(forRow row: Int) -> NSMenu? {
        guard rows.indices.contains(row), let p = place else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
        }
        if rows[row].isFolder && !rows[row].isPackage { add("Look Inside", #selector(openSelected)) }
        add("Show in Folder", #selector(showInFolder), enabled: p.online)
        add("Copy Path", #selector(copyPath))
        return menu
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: SpaceCell.id, owner: self) as? SpaceCell ?? SpaceCell()
        cell.configure(rows[index], largest: largest)
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].place.isEmpty ? 36 : 42 }

    // MARK: Test hooks

    #if DEBUG
    var debugPlaces: [StoragePlace] { places }
    var debugCards: [PlaceCard] { cards.arrangedSubviews.compactMap { $0 as? PlaceCard } }
    var debugCloudCards: Int { cards.arrangedSubviews.filter { $0 is CloudCard }.count }
    var debugRows: [SpaceRow] { rows }
    var debugTitle: String { titleLabel.stringValue }
    var debugTotal: String { totalLabel.stringValue }
    var debugPath: String { place == nil ? "" : path }
    func debugSelect(_ name: String) {
        if let i = rows.firstIndex(where: { $0.name == name }) { table.selectRowIndexes([i], byExtendingSelection: false) }
    }
    func debugUp() { goUp() }
    func debugShowFiles(_ on: Bool) { modeControl.selectedSegment = on ? 1 : 0; loadRows() }
    #endif
}
