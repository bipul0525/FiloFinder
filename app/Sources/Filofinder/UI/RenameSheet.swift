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
    private let apply = NSButton(title: "Rename", target: nil, action: nil)
    private(set) var changes: [BatchRename.Change] = []
    private let smart: Bool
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
        let title = UI.label(smart ? "Names suggested from what is in each file" : "Rename \(paths.count) items", size: 13, weight: .semibold, color: .labelColor)

        for (id, name, width) in [("old", "Now", 230.0), ("new", "Becomes", 230.0), ("why", "", 130.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = name
            c.width = width
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        apply.keyEquivalent = "\r"
        apply.target = self
        apply.action = #selector(applyClicked)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = UI.hstack([summary, gap, cancel, apply], spacing: 8)

        let stack = NSStackView(views: [title, rule, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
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
            DispatchQueue.global(qos: .userInitiated).async {
                let plan = SmartRename.plan(paths)
                DispatchQueue.main.async { self.show(plan) }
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
        table.reloadData()
        let ready = plan.filter { $0.problem == nil && $0.new != $0.old }.count
        let blocked = plan.filter { $0.problem != nil }.count
        summary.stringValue = ready == 0 ? (smart ? "Nothing to rename: no suggestions the rules are sure of" : "Nothing changes yet")
            : "\(ready) will be renamed" + (blocked > 0 ? " · \(blocked) skipped" : "")
        apply.isEnabled = ready > 0
    }

    @objc private func applyClicked() {
        let ready = changes.filter { $0.problem == nil && $0.new != $0.old }
        fm.window?.endSheet(panel)
        fm.ops.rename(ready)
    }

    @objc private func cancelClicked() { fm.window?.endSheet(panel) }

    func numberOfRows(in tableView: NSTableView) -> Int { changes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let c = changes[row]
        let id = tableColumn?.identifier.rawValue ?? ""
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
    func debugApply() { applyClicked() }
    func debugCancel() { cancelClicked() }
    #endif
}
