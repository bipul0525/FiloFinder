import AppKit
import Quartz

/// One fact in the inspector: a small caption over its value. A click
/// copies the value.
final class InspectorRow: NSView {
    private let label = UI.label("", size: 9.5, weight: .medium, color: .tertiaryLabelColor)
    private let value = UI.label("", size: 11.5, color: .labelColor)
    private let icon = NSImageView(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy") ?? NSImage())
    private let copy: String
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { icon.isHidden = !hovered; needsDisplay = true } }
    /// Too long for half the pane: it takes a line of its own.
    let wide: Bool

    init(_ row: Inspection.Row) {
        copy = row.copy ?? row.value
        wide = row.value.count > 17
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = row.label.uppercased()
        value.stringValue = row.value
        value.lineBreakMode = .byTruncatingMiddle
        value.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        icon.symbolConfiguration = .init(pointSize: 9, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.isHidden = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Click to copy: \(copy)"
        for v in [label, value, icon] as [NSView] { addSubview(v) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: icon.leadingAnchor, constant: -2),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            value.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            value.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            value.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { copyValue() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(hovered ? 0.1 : 0.045).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }

    func copyValue() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copy, forType: .string)
        UI.hud("Copied", in: window)
    }
}

/// One action in the inspector: a symbol over a word, on a tile.
final class ActionTile: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    private let symbol: NSImage?
    private let word: String

    init(_ title: String, symbol: String, tip: String, target: AnyObject?, action: Selector) {
        self.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        word = title
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        toolTip = tip
        setAccessibilityLabel(tip)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = isHighlighted
        NSColor.labelColor.withAlphaComponent(pressed ? 0.16 : hovered ? 0.1 : 0.045).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        let tint: NSColor = hovered ? .controlAccentColor : .labelColor
        if let image = symbol?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular).applying(.init(paletteColors: [tint]))) {
            let size = image.size
            image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: 17 - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor])
        let size = text.size()
        text.draw(at: NSPoint(x: max(2, (bounds.width - size.width) / 2), y: bounds.height - size.height - 6))
    }
}

/// The inspector pane: the Quick Look preview, and under it everything
/// worth knowing about the selection, each value one click from the
/// clipboard, with the actions that fit it.
final class PreviewPaneView: NSView {
    private unowned let fm: FileManagerWindowController
    private let counter = UI.label("Preview", size: 10)
    private let name = UI.label("", size: 13, weight: .semibold, color: .labelColor)
    private let ql: QLPreviewView
    private let placeholder = UI.label("Select a file to preview", size: 12, color: .tertiaryLabelColor)
    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private var shownPath: String?
    private var shownPaths: [String] = []
    private var generation = 0
    private(set) var inspection = Inspection()
    private let queue = DispatchQueue(label: "app.filofinder.inspector", qos: .userInitiated)
    private var cache: [String: (stamp: Date, text: [String])] = [:]
    private var menuPaths: [String?] = []

    init(fm: FileManagerWindowController) {
        self.fm = fm
        ql = QLPreviewView(frame: .zero, style: .normal)!
        super.init(frame: .zero)
        ql.autostarts = false
        ql.shouldCloseWithWindow = false
        counter.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        placeholder.alignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        let close = UI.iconButton("xmark", "Close Preview", target: fm, action: #selector(FileManagerWindowController.togglePreview(_:)), size: 22)
        let prev = UI.iconButton("chevron.left", "Previous item", target: self, action: #selector(prevItem), size: 22)
        let next = UI.iconButton("chevron.right", "Next item", target: self, action: #selector(nextItem), size: 22)
        let open = UI.iconButton("arrow.up.forward.app", "Open with default app", target: self, action: #selector(openItem), size: 22)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([counter, spacer, prev, next, open, close], spacing: 4)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 16, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let flipped = Flipped()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(stack)
        scroll.documentView = flipped
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        for v in [header, ql, placeholder, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            ql.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            ql.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            ql.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            // The preview takes the upper part; what there is to know, the rest.
            ql.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.34),
            scroll.topAnchor.constraint(equalTo: ql.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: ql.centerYAnchor),
            flipped.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            flipped.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            flipped.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: flipped.leadingAnchor), stack.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            stack.topAnchor.constraint(equalTo: flipped.topAnchor), stack.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])
    }

    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    // MARK: Following the selection

    /// Tests drive `show(paths:)` themselves: the selection is then not followed.
    var followsSelection = true

    func update() {
        guard followsSelection else { return }
        let tab = fm.activeTab
        let selected = fm.selectedPaths()
        guard let previewName = fm.previewName, let index = tab.listing?.indexOf(name: previewName) else {
            counter.stringValue = "Preview"
            placeholder.isHidden = false
            ql.isHidden = true
            if shownPath != nil { ql.previewItem = nil; shownPath = nil }
            show(paths: [])
            return
        }
        placeholder.isHidden = true
        ql.isHidden = false
        counter.stringValue = "\(Int(index) + 1) / \(tab.rows.count)"
        let path = tab.fullPath(previewName)
        if shownPath != path {
            shownPath = path
            ql.previewItem = URL(fileURLWithPath: path) as NSURL
        }
        show(paths: selected.count > 1 ? selected : [path])
    }

    /// Fills the lower part for `paths` (test hook too).
    func show(paths: [String]) {
        guard paths != shownPaths else { return }
        shownPaths = paths
        generation += 1
        let gen = generation
        guard !paths.isEmpty else {
            inspection = Inspection()
            rebuild()
            return
        }
        queue.async { [weak self] in
            let found = Inspector.load(paths)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.inspection = found
                self.rebuild()
                self.readText(gen)
            }
        }
    }

    /// Reading text takes a moment: only once the selection has rested, and once per file.
    private func readText(_ gen: Int) {
        guard inspection.paths.count == 1, let path = inspection.paths.first, TextReader.canRead(path) else { return }
        let stamp = ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date) ?? .distantPast
        if let hit = cache[path], hit.stamp == stamp {
            inspection.text = hit.text
            rebuild()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.queue.async {
                let lines = Inspector.text(path)
                DispatchQueue.main.async {
                    self.cache[path] = (stamp, lines)
                    if self.cache.count > 200 { self.cache.removeAll() }
                    guard gen == self.generation else { return }
                    self.inspection.text = lines
                    self.rebuild()
                }
            }
        }
    }

    func reloadNow() {
        let paths = shownPaths
        shownPaths = []
        show(paths: paths)
    }

    // MARK: Building the sections

    private var shownHeadings: [String] = []
    private var shownRows: [(String, InspectorRow)] = []

    private func add(_ view: NSView, gapBefore: CGFloat = 0, full: Bool = true) {
        if gapBefore > 0, let last = stack.arrangedSubviews.last { stack.setCustomSpacing(gapBefore, after: last) }
        stack.addArrangedSubview(view)
        if full { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true }
    }

    /// A titled group: its heading, then its views one under another.
    private func group(_ title: String, _ views: [NSView], spacing: CGFloat = 4) {
        shownHeadings.append(title.uppercased())
        let heading = UI.label(title, size: 11.5, weight: .semibold, color: .secondaryLabelColor)
        add(heading, gapBefore: 16)
        stack.setCustomSpacing(6, after: heading)
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = spacing
        for v in views { v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        add(column)
    }

    /// Views side by side in rows of `per`, each the same width.
    private func grid(_ views: [NSView], per: Int) -> [NSView] {
        stride(from: 0, to: views.count, by: per).map { start in
            var cells = Array(views[start..<min(start + per, views.count)])
            while cells.count < per { cells.append(NSView()) }
            let row = NSStackView(views: cells)
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 4
            return row
        }
    }

    /// Facts two to a line; long ones get a line each.
    private func facts(_ rows: [Inspection.Row]) -> [NSView] {
        var out: [NSView] = []
        var pending: [NSView] = []
        func flush() {
            if !pending.isEmpty { out += grid(pending, per: 2); pending = [] }
        }
        for row in rows {
            let tile = InspectorRow(row)
            shownRows.append((row.label, tile))
            if tile.wide { flush(); out.append(tile) } else { pending.append(tile) }
        }
        flush()
        return out
    }

    private func tile(_ title: String, _ symbol: String, _ tip: String, _ action: Selector) -> ActionTile {
        ActionTile(title, symbol: symbol, tip: tip, target: self, action: action)
    }

    private func link(_ title: String, _ action: Selector, tag: Int = 0, tip: String = "") -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.alignment = .left
        b.font = .systemFont(ofSize: 11.5)
        b.tag = tag
        b.toolTip = tip.isEmpty ? nil : tip
        return b
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        shownHeadings = []
        shownRows = []
        let i = inspection
        guard !i.paths.isEmpty else { return }
        let single = i.paths.count == 1

        // Who it is: name (click to copy it), kind and size, where its bytes are.
        name.stringValue = i.title
        add(InspectorTitle(i.title, copy: single ? i.title : i.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")))
        add(UI.label(i.subtitle, size: 11.5, color: .secondaryLabelColor))
        if !i.place.isEmpty {
            let place = UI.label(i.place, size: 11, color: .tertiaryLabelColor)
            place.lineBreakMode = .byTruncatingMiddle
            place.toolTip = i.place
            add(place)
        }

        if !i.suggestedName.isEmpty {
            add(SuggestedNameCard(name: i.suggestedName, why: i.suggestedWhy, target: self, action: #selector(acceptSuggestion)), gapBefore: 12)
        }

        // What is done most, first: one click each.
        var quick = [
            tile("Copy", "doc.on.doc", "Copy the file" + (single ? "" : "s") + ", to paste somewhere else", #selector(copyFile)),
            tile(single ? "Name" : "Names", "textformat", "Copy the name" + (single ? "" : "s"), #selector(copyNames)),
            tile(single ? "Path" : "Paths", "point.topleft.down.to.point.bottomright.curvepath", "Copy the full path" + (single ? "" : "s"), #selector(copyPaths)),
            tile("Share", "square.and.arrow.up", "Share", #selector(share(_:))),
            tile("Rename", "pencil", single ? "Rename" : "Rename them together", #selector(rename)),
            tile("Zip", "archivebox", "Compress into a zip", #selector(compress)),
        ]
        if single, !(i.title as NSString).pathExtension.isEmpty {
            quick.insert(tile("No Ext.", "textformat.abc", "Copy the name without its extension", #selector(copyStem)), at: 2)
        }
        if !single || !i.suggestedName.isEmpty || !i.isFolder {
            quick.append(tile("Smart", "wand.and.stars", "Rename from what is inside: a title, a headline, the date taken", #selector(smartRename)))
        }
        if single, !i.isFolder { quick.append(tile("Checksum", "number", "Work out the file’s SHA-256 and copy it, to check a download against what its site lists", #selector(checksum))) }
        if !Archive.destinations().isEmpty { quick.append(tile("Archive", "externaldrive", "Move to another drive and remember where it went", #selector(archiveMenu(_:)))) }
        if !CloudAccounts.shared.accounts.isEmpty { quick.append(tile("Upload", "cloud", "Upload to a cloud account", #selector(uploadMenu(_:)))) }
        let tiles = grid(quick, per: 4)
        for (n, row) in tiles.enumerated() { add(row, gapBefore: n == 0 ? 12 : 0) }

        if single {
            let tags = TagStrip(paths: i.paths)
            tags.translatesAutoresizingMaskIntoConstraints = false
            tags.widthAnchor.constraint(equalToConstant: 210).isActive = true
            tags.heightAnchor.constraint(equalToConstant: 28).isActive = true
            add(tags, gapBefore: 10, full: false)
        }

        if single, i.isImage {
            var picture = [
                tile("Convert", "arrow.triangle.2.circlepath", "Make a copy as PNG, JPEG or HEIC", #selector(convertMenu(_:))),
                tile("Resize", "arrow.down.right.and.arrow.up.left", "Make a smaller copy by its longest side", #selector(resizeMenu(_:))),
                tile("Lighter", "arrow.down.to.line", "Make a copy that takes less space", #selector(compressImage)),
                tile("Rotate", "rotate.right", "Turn the picture a quarter to the right", #selector(rotatePicture)),
            ]
            if i.hasLocation {
                picture.append(tile("No Place", "location.slash", "Make a copy without where it was taken, to share without giving away the place", #selector(removeLocation)))
            }
            let note = UI.label("Rotate turns the picture itself. The others make a new file.", size: 10, color: .tertiaryLabelColor)
            group("Picture", grid(picture, per: 4) + [note])
        }

        for section in i.sections where section.title != "Downloaded From" {
            group(section.title, facts(section.rows))
        }

        if !i.sourcePage.isEmpty {
            let site = UI.label(i.sourceName, size: 12, weight: .medium, color: .labelColor)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let open = link("Open Page", #selector(openSource))
            open.contentTintColor = .controlAccentColor
            group("Downloaded From", [UI.hstack([site, spacer, open], spacing: 6)]
                + facts(i.sections.first(where: { $0.title == "Downloaded From" })?.rows ?? []))
        }

        if !i.biggest.isEmpty {
            let top = CGFloat(max(i.biggest.first?.bytes ?? 1, 1))
            var views: [NSView] = i.biggest.enumerated().map { n, item in
                let row = ShareRow(title: item.name, about: "", bytes: item.bytes, fraction: CGFloat(item.bytes) / top,
                                   color: NSColor.controlAccentColor.withAlphaComponent(0.8), clickable: true, compact: true)
                row.onClick = { [weak self] in
                    guard let self, self.inspection.biggest.indices.contains(n) else { return }
                    let item = self.inspection.biggest[n]
                    if item.isFolder { self.fm.navigate(to: item.path) } else { self.fm.reveal([item.path]) }
                }
                return row
            }
            let more = link("See what’s using space", #selector(showSpace))
            more.contentTintColor = .controlAccentColor
            views.append(more)
            group("Biggest Inside", views, spacing: 0)
        }

        if !i.copies.isEmpty {
            group("Same File Elsewhere", i.copies.prefix(4).enumerated().map { n, copy in
                let b = link(SearchCell.tidy(copy), #selector(revealCopy(_:)), tag: n, tip: "Show this copy")
                b.lineBreakMode = .byTruncatingHead
                return b
            })
        }

        if !i.text.isEmpty {
            let text = UI.label(i.text.prefix(6).joined(separator: "\n"), size: 11.5, color: .labelColor)
            text.lineBreakMode = .byWordWrapping
            text.maximumNumberOfLines = 6
            text.preferredMaxLayoutWidth = 220
            text.isSelectable = true
            let copy = link("Copy Text", #selector(copyText))
            copy.contentTintColor = .controlAccentColor
            group("Text", [text, copy])
        }
    }

    // MARK: Actions

    private var paths: [String] { inspection.paths }

    private func put(_ text: String, _ said: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        UI.hud(said, in: window)
    }

    @objc func copyNames() { put(paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n"), paths.count == 1 ? "Name copied" : "\(paths.count) names copied") }
    @objc func copyPaths() { put(paths.joined(separator: "\n"), paths.count == 1 ? "Path copied" : "\(paths.count) paths copied") }
    @objc func copyStem() { put(((inspection.title as NSString).deletingPathExtension), "Name copied") }
    @objc func copyFile() { fm.ops.copy(paths) }
    @objc func copyText() { put(inspection.text.joined(separator: "\n"), "Text copied") }
    @objc private func openSource() { if let url = URL(string: inspection.sourcePage) { NSWorkspace.shared.open(url) } }
    @objc private func rename() { if paths.count == 1 { fm.ops.rename(paths[0]) } else { fm.rename(paths, smart: false) } }
    @objc private func smartRename() { fm.rename(paths, smart: true) }
    @objc private func compress() { fm.createZip(nil) }
    @objc private func share(_ sender: NSButton) { fm.shareSelection(sender) }
    @objc private func showSpace() { if let p = paths.first { fm.showSpace(folder: p) } }

    @objc func acceptSuggestion() {
        guard let path = paths.first, !inspection.suggestedName.isEmpty else { return }
        fm.ops.rename([.init(path: path, old: inspection.title, new: inspection.suggestedName)])
    }

    @objc private func openBig(_ sender: NSButton) {
        guard inspection.biggest.indices.contains(sender.tag) else { return }
        let item = inspection.biggest[sender.tag]
        if item.isFolder { fm.navigate(to: item.path) } else { fm.reveal([item.path]) }
    }

    @objc private func revealCopy(_ sender: NSButton) {
        if inspection.copies.indices.contains(sender.tag) { fm.reveal([inspection.copies[sender.tag]]) }
    }

    private func pop(_ items: [(String, String)], _ action: Selector, from sender: NSButton) {
        let menu = NSMenu()
        for (title, id) in items {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func archiveMenu(_ sender: NSButton) { pop(Archive.destinations().map { ($0.name, $0.id) }, #selector(archiveTo(_:)), from: sender) }
    @objc private func uploadMenu(_ sender: NSButton) { pop(CloudAccounts.shared.accounts.map { ($0.name, $0.id) }, #selector(uploadTo(_:)), from: sender) }
    @objc private func convertMenu(_ sender: NSButton) { pop([("To PNG", "png"), ("To JPEG", "jpeg"), ("To HEIC", "heic")], #selector(convertTo(_:)), from: sender) }
    @objc private func resizeMenu(_ sender: NSButton) {
        pop([("Longest Side 2560", "2560"), ("Longest Side 1920", "1920"), ("Longest Side 1280", "1280"), ("Longest Side 640", "640")], #selector(resizeTo(_:)), from: sender)
    }

    @objc private func archiveTo(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let drive = DriveRegistry.shared.drive(id) else { return }
        let window = self.window
        Archive.shared.archive(paths, to: drive, ops: fm.ops) { added in
            if !added.isEmpty { UI.hud("Archived to “\(drive.name)”. The originals are in the Trash: empty it to free the space.", in: window) }
        }
    }

    @objc private func uploadTo(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { fm.uploadToCloud(paths, account: id) }
    }

    @objc private func convertTo(_ sender: NSMenuItem) { if let to = sender.representedObject as? String { picture(.convert(to: to)) } }
    @objc private func resizeTo(_ sender: NSMenuItem) { if let side = (sender.representedObject as? String).flatMap(Int.init) { picture(.resize(maxSide: side)) } }
    @objc private func compressImage() { picture(.compress) }
    @objc private func rotatePicture() { picture(.rotate) }
    @objc private func removeLocation() { picture(.removeLocation) }

    /// Works out the file's SHA-256, copies it and shows it with the other facts.
    @objc func checksum() {
        guard let path = paths.first, !inspection.isFolder else { return }
        if inspection.sections.contains(where: { $0.title == "Checksum" }) == false { UI.hud("Working out the checksum…", in: window) }
        queue.async { [weak self] in
            let sum = Inspector.sha256(path)
            DispatchQueue.main.async {
                guard let self, self.paths.first == path else { return }
                guard let sum else { UI.hud("The file could not be read", in: self.window); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(sum, forType: .string)
                self.inspection.sections.removeAll { $0.title == "Checksum" }
                self.inspection.sections.append(.init(title: "Checksum", rows: [.init(label: "SHA-256", value: sum)]))
                self.rebuild()
                UI.hud("SHA-256 copied", in: self.window)
            }
        }
    }

    /// Makes a changed copy of the picture beside it and selects it.
    func picture(_ action: ImageActions.Action, done: ((String?) -> Void)? = nil) {
        guard let path = paths.first else { return }
        queue.async { [weak self] in
            let result = Result { try ImageActions.perform(action, on: path) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let made):
                    let name = (made as NSString).lastPathComponent
                    if made == path {
                        // Changed in place: draw it again everywhere it shows.
                        ThumbnailLoader.shared.forget(path)
                        self.ql.previewItem = nil
                        self.shownPath = nil
                        self.shownPaths = []
                        UI.hud("Turned “\(name)”", in: self.window)
                        self.fm.operationFinished(select: [name])
                        done?(made)
                        return
                    }
                    let (before, after) = (Storage.onDisk(path) ?? 0, Storage.onDisk(made) ?? 0)
                    UI.hud("Made “\(name)” · \(Storage.text(Int64(after)))" + (action == .compress && before > 0 ? " (was \(Storage.text(Int64(before))))" : ""), in: self.window)
                    self.fm.operationFinished(select: [name])
                    done?(made)
                case .failure(let error):
                    UI.hud(error.localizedDescription, in: self.window)
                    done?(nil)
                }
            }
        }
    }

    /// Stops media playback when the pane hides.
    func stop() {
        ql.previewItem = nil
        shownPath = nil
    }

    @objc private func prevItem() { fm.stepPreview(-1) }
    @objc private func nextItem() { fm.stepPreview(1) }
    @objc private func openItem() {
        if let n = fm.previewName { NSWorkspace.shared.open(URL(fileURLWithPath: fm.activeTab.fullPath(n))) }
    }

    #if DEBUG
    /// Test hook: the headings shown, in order.
    var debugHeadings: [String] { shownHeadings }
    var debugSuggestionCard: Bool { stack.arrangedSubviews.contains { $0 is SuggestedNameCard } }
    var debugButtons: [String] {
        func walk(_ v: NSView) -> [String] { ((v as? NSButton).map { [$0.title.isEmpty ? $0.attributedTitle.string : $0.title] } ?? []) + v.subviews.flatMap(walk) }
        return walk(stack)
    }
    func debugRow(_ label: String) -> InspectorRow? { shownRows.last { $0.0 == label }?.1 }
    #endif
}

/// The selection's name, big; a click copies it.
final class InspectorTitle: NSView {
    private let label: NSTextField
    private let copy: String

    init(_ title: String, copy: String) {
        self.copy = copy
        label = UI.label(title, size: 15, weight: .semibold, color: .labelColor)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 2
        label.cell?.wraps = true
        toolTip = "Click to copy the name"
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor), label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor), label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copy, forType: .string)
        UI.hud("Name copied", in: window)
    }
}

/// A better name for a file whose name says nothing: the name, where it came from, and one
/// button to take it.
final class SuggestedNameCard: NSView {
    init(name: String, why: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        let caption = UI.label("Suggested name", size: 11, weight: .medium, color: .secondaryLabelColor)
        let head = UI.hstack([icon, caption], spacing: 5)
        let title = UI.label(name, size: 13, weight: .medium, color: .labelColor)
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 2
        title.cell?.wraps = true
        title.cell?.truncatesLastVisibleLine = true
        title.toolTip = name
        title.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let reason = UI.label(why, size: 11, color: .tertiaryLabelColor)
        reason.lineBreakMode = .byWordWrapping
        reason.maximumNumberOfLines = 2
        reason.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let button = NSButton(title: "Rename", target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = "Rename to “\(name)”"
        button.setAccessibilityLabel("Rename to \(name)")
        let column = NSStackView(views: [head, title, reason, button])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 3
        column.setCustomSpacing(6, after: head)
        column.setCustomSpacing(9, after: reason)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11), column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 10), column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            title.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor), reason.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor }
}
