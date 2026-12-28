import AppKit

/// Rename several items by a rule, or take Smart Rename's suggestions.
/// The table shows every old name beside its new one before anything
/// happens; rows that cannot be renamed say why and are skipped.
final class RenameSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let paths: [String]
    private unowned let fm: FileManagerWindowController
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    private let mode = NSPopUpButton()
    private let first = NSTextField()
    private let second = NSTextField()
    private let firstLabel = UI.label("", size: 12)
    private let secondLabel = UI.label("", size: 12)
    private let table = NSTableView()
    private let summary = UI.label("", size: 11.5)
    private let apply = KeyButton.action("Rename", main: true)
    private(set) var changes: [BatchRename.Change] = []
    private let smart: Bool
    /// Suggestions the user unticked: left as they are.
    private var skipped = Set<String>()
    private static var open: RenameSheet?

    /// `smart`: suggestions worked out from what is in the files.
    static func show(_ paths: [String], smart: Bool, fm: FileManagerWindowController) -> RenameSheet {
        let sheet = RenameSheet(paths, smart: smart, fm: fm)
        open = sheet
        sheet.present()
        return sheet
    }

    private init(_ paths: [String], smart: Bool, fm: FileManagerWindowController) {
        self.paths = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.smart = smart
        self.fm = fm
        super.init()
        build()
    }

    private func build() {
        for title in ["Replace Text", "Add Text Before", "Add Text After", "Name and Number"] { mode.addItem(withTitle: title) }
        mode.target = self
        mode.action = #selector(changed)
        for f in [first, second] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        }
        let rule = UI.hstack([mode, firstLabel, first, secondLabel, second], spacing: 8)
        rule.isHidden = smart
        let heading = UI.label(smart ? "Smart Rename" : "Rename \(paths.count) items", size: smart ? 15 : 13, weight: .semibold, color: .labelColor)
        let about = UI.label("Names worked out from what is in each file. Tick the ones you want; guesses start unticked.", size: 12, color: .secondaryLabelColor)
        let title = NSStackView(views: smart ? [heading, about] : [heading])
        title.orientation = .vertical
        title.alignment = .leading
        title.spacing = 3

        if smart {
            // One row per file: the new name, with the old one and the reason under it.
            let c = NSTableColumn(identifier: .init("row"))
            c.resizingMask = .autoresizingMask
            table.addTableColumn(c)
            table.headerView = nil
            table.rowHeight = 48
            table.intercellSpacing = NSSize(width: 0, height: 0)
            table.selectionHighlightStyle = .none
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.backgroundColor = .clear
            table.style = .plain
        } else {
            for (id, name, width) in [("old", "Now", 230.0), ("new", "Becomes", 230.0), ("why", "", 130.0)] {
                let c = NSTableColumn(identifier: .init(id))
                c.title = name
                c.width = width
                table.addTableColumn(c)
            }
            table.rowHeight = 22
            table.usesAlternatingRowBackgroundColors = true
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        if smart {
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            let box = RenameListBox()
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = 9
            scroll.layer?.masksToBounds = true
            box.frame = scroll.bounds
            box.autoresizingMask = [.width, .height]
            scroll.addSubview(box, positioned: .below, relativeTo: nil)
        } else {
            scroll.borderType = .bezelBorder
        }

        apply.keyEquivalent = "\r"
        apply.target = self
        apply.action = #selector(applyClicked)
        let cancel = KeyButton.action("Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = UI.hstack([summary, gap, cancel, apply], spacing: 8)

        let stack = NSStackView(views: [title, rule, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = smart ? 12 : 10
        stack.edgeInsets = NSEdgeInsets(top: smart ? 18 : 16, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        panel.contentView = content
    }

    private func present() {
        if smart {
            summary.stringValue = "Reading the files…"
            apply.isEnabled = false
            let paths = self.paths
            var waiting = true
            TextReader.explainWait(while: { waiting }) { [weak self] in self?.summary.stringValue = "Reading the files… " + TextReader.firstTime + "." }
            DispatchQueue.global(qos: .userInitiated).async {
                let plan = SmartRename.plan(paths)
                DispatchQueue.main.async { waiting = false; self.show(plan) }
            }
        } else {
            changed()
        }
        if let window = fm.window {
            window.beginSheet(panel) { _ in RenameSheet.open = nil }
        }
    }

    var rule: BatchRename.Rule {
        switch mode.indexOfSelectedItem {
        case 0: return .replace(find: first.stringValue, with: second.stringValue)
        case 1: return .add(text: first.stringValue, before: true)
        case 2: return .add(text: first.stringValue, before: false)
        default: return .number(name: first.stringValue, start: Int(second.stringValue) ?? 1)
        }
    }

    @objc private func changed() {
        let i = mode.indexOfSelectedItem
        firstLabel.stringValue = ["Find", "Text", "Text", "Name"][i]
        secondLabel.stringValue = i == 0 ? "Replace with" : "Start at"
        secondLabel.isHidden = i == 1 || i == 2
        second.isHidden = i == 1 || i == 2
        if i == 3, second.stringValue.isEmpty { second.stringValue = "1" }
        show(BatchRename.plan(paths, rule: rule))
    }

    func controlTextDidChange(_ obj: Notification) { show(BatchRename.plan(paths, rule: rule)) }

    private func show(_ plan: [BatchRename.Change]) {
        changes = plan
        if smart { skipped = Set(plan.filter(\.unsure).map(\.path)) }
        table.reloadData()
        updateSummary()
    }

    private var ready: [BatchRename.Change] { changes.filter { $0.problem == nil && $0.new != $0.old && !skipped.contains($0.path) } }

    private func updateSummary() {
        let count = ready.count
        let offered = changes.filter { $0.problem == nil && $0.new != $0.old }.count
        let blocked = changes.filter { $0.problem != nil }.count
        if smart {
            let kept = changes.count - count
            summary.stringValue = offered == 0 ? "Nothing to rename: nothing in these files suggests a better name"
                : count == 0 ? (changes.contains(where: \.unsure) ? "Guesses are left unticked: tick the ones you want" : "Nothing ticked")
                : "\(count) of \(changes.count) will be renamed" + (kept > 0 ? " · \(kept) kept as \(kept == 1 ? "it is" : "they are")" : "")
            apply.title = count > 1 ? "Rename \(count)" : "Rename"
        } else {
            summary.stringValue = count == 0 ? "Nothing changes yet" : "\(count) will be renamed" + (blocked > 0 ? " · \(blocked) skipped" : "")
        }
        apply.isEnabled = count > 0
    }

    @objc private func applyClicked() {
        let ready = self.ready
        fm.window?.endSheet(panel)
        fm.ops.rename(ready)
    }

    @objc private func cancelClicked() { fm.window?.endSheet(panel) }

    func numberOfRows(in tableView: NSTableView) -> Int { changes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let c = changes[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        if smart {
            return RenameSuggestionCell(c, ticked: !skipped.contains(c.path), last: row == changes.count - 1) { [weak self] on in
                guard let self else { return }
                if on { self.skipped.remove(c.path) } else { self.skipped.insert(c.path) }
                self.updateSummary()
            }
        }
        let unchanged = c.new == c.old
        let text = id == "old" ? c.old : id == "new" ? (unchanged ? "—" : c.new) : (c.problem ?? c.reason)
        let color: NSColor = id == "why" ? (c.problem != nil ? .systemOrange : .secondaryLabelColor) : unchanged && id == "new" ? .tertiaryLabelColor : .labelColor
        let label = UI.label(text, size: 12, color: color)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text
        let cell = NSTableCellView()
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    #if DEBUG
    func debugSet(mode index: Int, _ a: String, _ b: String = "") {
        mode.selectItem(at: index)
        first.stringValue = a
        second.stringValue = b
        changed()
    }
    var debugSummary: String { summary.stringValue }
    var debugPanel: NSPanel { panel }
    func debugSkip(_ name: String) {
        if let c = changes.first(where: { $0.old == name }) { skipped.insert(c.path); table.reloadData(); updateSummary() }
    }
    func debugApply() { applyClicked() }
    func debugCancel() { cancelClicked() }
    #endif
}

/// The quiet box the suggestions sit in.
private final class RenameListBox: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// One file in Smart Rename: its icon, the name it would get, and under it the name it has now
/// and where the new one came from. A file nothing was found for says why, dimmed.
private final class RenameSuggestionCell: NSTableCellView {
    private let onToggle: (Bool) -> Void
    private let check = Tick(checkboxWithTitle: "", target: nil, action: nil)
    private let labels: [NSView]

    init(_ c: BatchRename.Change, ticked: Bool, last: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        let offered = c.problem == nil && c.new != c.old
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: c.path))
        icon.translatesAutoresizingMaskIntoConstraints = false
        let top = UI.label(offered ? c.new : c.old, size: 13, weight: offered ? .medium : .regular, color: offered ? .labelColor : .secondaryLabelColor)
        top.lineBreakMode = .byTruncatingMiddle
        top.toolTip = offered ? c.new : c.old
        let under = NSMutableAttributedString()
        let small = NSFont.systemFont(ofSize: 11)
        if offered {
            under.append(NSAttributedString(string: c.old, attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor,
                                                                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                                                        .strikethroughColor: NSColor.tertiaryLabelColor]))
            under.append(NSAttributedString(string: "   " + c.reason, attributes: [.font: small, .foregroundColor: NSColor.tertiaryLabelColor]))
        } else {
            under.append(NSAttributedString(string: c.problem ?? c.reason, attributes: [.font: small, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        let bottom = NSTextField(labelWithAttributedString: under)
        bottom.cell?.wraps = false
        bottom.lineBreakMode = .byTruncatingTail
        bottom.maximumNumberOfLines = 1
        top.maximumNumberOfLines = 1
        bottom.toolTip = under.string
        labels = [icon, top, bottom]
        super.init(frame: .zero)
        check.target = self
        check.action = #selector(toggled)
        check.state = ticked ? .on : .off
        check.alphaValue = offered ? 1 : 0
        check.isEnabled = offered
        check.setAccessibilityLabel("Rename \(c.old) to \(c.new)")
        let text = NSStackView(views: [top, bottom])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        for v in [top, bottom] {
            v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            v.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([check, icon, text], spacing: 10)
        row.distribution = .fill
        row.setCustomSpacing(8, after: check)
        addSubview(row)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.isHidden = last
        addSubview(line)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 28), icon.heightAnchor.constraint(equalToConstant: 28),
            check.widthAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: text.leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        dim(!offered || !ticked)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func dim(_ on: Bool) { for v in labels { v.alphaValue = on ? 0.55 : 1 } }

    @objc private func toggled() {
        dim(check.state != .on)
        onToggle(check.state == .on)
    }
}
