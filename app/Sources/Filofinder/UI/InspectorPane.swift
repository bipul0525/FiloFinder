import AppKit
import Quartz
import UniformTypeIdentifiers

/// One fact in the inspector: a small caption over its value. A click
/// copies the value.
final class InspectorRow: NSView {
    private let label = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let value = UI.label("", size: 12, color: .labelColor)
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
        label.stringValue = row.label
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
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: icon.leadingAnchor, constant: -2),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            value.leadingAnchor.constraint(equalTo: leadingAnchor),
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
        // Flat: this is there to be read. Under the pointer the value lights up, and a click copies it.
        value.textColor = hovered ? AppTheme.accent : .labelColor
    }

    func copyValue() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copy, forType: .string)
        UI.hud("Copied", in: window)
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
    private let pictureView = PicturePreview()
    /// What the file looked like when it was last drawn: a change on disk draws it again.
    private var shownStamp = ""
    /// A file Quick Look has still to be given, once the pane is on screen with a size.
    private var qlWaiting: String?
    /// Sounds, and videos this Mac can play itself, are played here, with controls that follow the theme.
    private let videoView = VideoPreview()
    /// Markdown is shown formatted, or as its plain text when asked.
    private let markdownView = MarkdownPreview()
    /// A folder shows what is in it.
    private let folderView = FolderPreview()
    private var showsFolder = false
    private static let plainKey = "markdownAsText"
    private var asPlainText = UserDefaults.standard.bool(forKey: plainKey)
    private lazy var plainButton = KeyButton("", symbol: "chevron.left.forwardslash.chevron.right", tip: "Show the plain Markdown text", height: 25, width: 32, target: self, action: #selector(switchMarkdown))
    private lazy var formattedButton = KeyButton("", symbol: "doc.richtext", tip: "Show it formatted", height: 25, width: 32, target: self, action: #selector(switchMarkdown))
    /// Dragged to make the preview taller or shorter.
    private let grip = PaneGrip()
    private var previewHeight: NSLayoutConstraint!
    private var heightAtStart: CGFloat = 0
    /// Something to read gets more of the pane than something to glance at, and each keeps the height it was given.
    private var isReading = false { didSet { if isReading != oldValue { placeGrip() } } }
    private var qlPath: String?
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
        let close = KeyButton("", symbol: "xmark", tip: "Close Preview (⌘P)", height: 25, width: 28, target: fm, action: #selector(FileManagerWindowController.togglePreview(_:)))
        let steps = KeyButton.pair(KeyButton("", symbol: "chevron.left", tip: "Previous item", joint: .left, height: 25, width: 28, target: self, action: #selector(prevItem)),
                                   KeyButton("", symbol: "chevron.right", tip: "Next item", joint: .right, height: 25, width: 28, target: self, action: #selector(nextItem)))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([counter, spacer, plainButton, formattedButton, steps, close], spacing: 6)
        plainButton.isHidden = true
        formattedButton.isHidden = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 16, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let flipped = Flipped()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(stack)
        scroll.documentView = flipped
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        pictureView.isHidden = true
        videoView.isHidden = true
        folderView.isHidden = true
        folderView.onOpen = { [weak fm] folder, file in
            if let file { fm?.open(folder, on: file) } else { fm?.navigate(to: folder) }
        }
        markdownView.isHidden = true
        markdownView.onFile = { [weak self] in self?.follow($0) }
        videoView.onChange = { [weak fm] in fm?.playbackChanged() }
        videoView.onFailure = { [weak self] path in
            // Not a video the player reads after all: Quick Look shows it.
            guard let self, self.shownPath == path else { return }
            self.quickLook(path)
        }
        for v in [header, ql, pictureView, videoView, markdownView, folderView, placeholder, scroll, grip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        grip.isHidden = true
        grip.onStart = { [weak self] in self.map { $0.heightAtStart = $0.previewHeight.constant } }
        NotificationCenter.default.addObserver(forName: CloudBadge.changed, object: nil, queue: .main) { [weak self] note in self?.cloudChanged(note.object as? Set<String>) }
        grip.onDrag = { [weak self] down in self.map { $0.previewHeight.constant = $0.allowed($0.heightAtStart + down) } }
        grip.onEnd = { [weak self] in
            guard let self, self.bounds.height > 0 else { return }
            UserDefaults.standard.set(Double(self.previewHeight.constant / self.bounds.height), forKey: self.heightKey)
        }
        grip.onReset = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.removeObject(forKey: self.heightKey)
            self.placeGrip()
        }
        // The preview takes the upper part; what there is to know, the rest.
        previewHeight = ql.heightAnchor.constraint(equalToConstant: 260)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            ql.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            ql.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            ql.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            previewHeight,
            grip.topAnchor.constraint(equalTo: ql.bottomAnchor), grip.heightAnchor.constraint(equalToConstant: PaneGrip.thickness),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1), grip.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: grip.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            pictureView.topAnchor.constraint(equalTo: ql.topAnchor), pictureView.bottomAnchor.constraint(equalTo: ql.bottomAnchor),
            pictureView.leadingAnchor.constraint(equalTo: ql.leadingAnchor), pictureView.trailingAnchor.constraint(equalTo: ql.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: ql.topAnchor), videoView.bottomAnchor.constraint(equalTo: ql.bottomAnchor),
            videoView.leadingAnchor.constraint(equalTo: ql.leadingAnchor), videoView.trailingAnchor.constraint(equalTo: ql.trailingAnchor),
            markdownView.topAnchor.constraint(equalTo: ql.topAnchor), markdownView.bottomAnchor.constraint(equalTo: ql.bottomAnchor),
            markdownView.leadingAnchor.constraint(equalTo: ql.leadingAnchor), markdownView.trailingAnchor.constraint(equalTo: ql.trailingAnchor),
            folderView.topAnchor.constraint(equalTo: ql.topAnchor), folderView.bottomAnchor.constraint(equalTo: ql.bottomAnchor),
            folderView.leadingAnchor.constraint(equalTo: ql.leadingAnchor), folderView.trailingAnchor.constraint(equalTo: ql.trailingAnchor),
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
            placeholder.stringValue = "Select a file to preview"
            placeholder.isHidden = false
            if shownPath != nil { clearPreview() }
            ql.isHidden = true
            pictureView.isHidden = true
            videoView.isHidden = true
            leaveMarkdown()
            leaveFolder()
            show(paths: [])
            return
        }
        placeholder.isHidden = true
        counter.stringValue = "\(Int(index) + 1) / \(tab.rows.count)"
        var path = tab.fullPath(previewName)
        // In an archive: a real copy is made to look at. What can be done with a file is not offered for it.
        let packed = tab.archive != nil, row = tab.row(Int(index))
        showsFolder = row?.kind == .folder
        if packed, !showsFolder {
            if (row?.size ?? 0) > 200_000_000 {
                nothing("Open it to see it: it is large")
                return
            }
            guard let real = Packed.readyCopy(path) else {
                nothing("Reading…")
                Packed.copies(of: [path], fm: fm, asking: false) { [weak self] real in
                    guard let self, self.fm.activeTab === tab, self.fm.previewName == previewName else { return }
                    if real.isEmpty { self.nothing("Open it to see it") } else { self.update() }
                }
                return
            }
            path = real
        }
        // The same name can be a different picture a moment later: a screenshot still
        // being written, a download finishing, an edit in another app.
        let stamp = Self.stamp(path) + (showsFolder ? "folder \(fm.showsHidden)" : "")
        if shownPath != path || shownStamp != stamp {
            shownPath = path
            shownStamp = stamp
            draw(path)
        }
        show(paths: packed ? [] : selected.count > 1 ? selected : [path])
    }

    /// Words where the preview would be.
    private func nothing(_ text: String) {
        placeholder.stringValue = text
        placeholder.isHidden = false
        if shownPath != nil { clearPreview() }
        ql.isHidden = true
        pictureView.isHidden = true
        videoView.isHidden = true
        leaveMarkdown()
        leaveFolder()
        show(paths: [])
    }

    private func leaveFolder() {
        if folderView.path != nil { folderView.clear() }
        folderView.isHidden = true
    }

    var debugShown: String? { shownPath }

    private static func stamp(_ path: String) -> String {
        var st = stat()
        guard lstat(path, &st) == 0 else { return "" }
        return "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec).\(st.st_size)"
    }

    // MARK: How tall the preview is

    private static func isDocument(_ path: String) -> Bool {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension) else { return false }
        return [.text, .compositeContent, .spreadsheet, .presentation, .epub].contains { type.conforms(to: $0) } || MarkdownPreview.canShow(path)
    }

    private var heightKey: String { isReading ? "previewShareDocuments" : "previewShareOther" }

    /// Neither part can be dragged away: the header and the file's name with its buttons stay in reach.
    private func allowed(_ height: CGFloat) -> CGFloat { max(110, min(height, bounds.height - 200)) }

    private func placeGrip() {
        let share = UserDefaults.standard.double(forKey: heightKey)
        previewHeight.constant = allowed(bounds.height * (share > 0 ? share : isReading ? 0.62 : 0.34))
    }

    /// The share of the pane is what is kept, so it fits a window of any height.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeGrip()
    }

    private func leaveMarkdown() {
        if markdownView.path != nil { markdownView.clear() }
        markdownView.isHidden = true
        plainButton.isHidden = true
        formattedButton.isHidden = true
    }

    /// Formatted, or as the plain text it is written in: kept for the next file too.
    @objc func switchMarkdown() {
        asPlainText.toggle()
        UserDefaults.standard.set(asPlainText, forKey: Self.plainKey)
        if let path = shownPath { draw(path) }
    }

    /// A link in a Markdown file to something on this Mac.
    private func follow(_ path: String) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
            UI.hud("“\((path as NSString).lastPathComponent)” is not there", in: window)
            return
        }
        if isFolder.boolValue { fm.navigate(to: path) } else { fm.reveal([path]) }
    }

    /// Folders, pictures, videos, sounds and Markdown are drawn here; everything else goes to Quick Look.
    private func draw(_ path: String) {
        isReading = showsFolder || Self.isDocument(path)
        grip.isHidden = false
        if showsFolder {
            videoView.clear()
            videoView.isHidden = true
            pictureView.clear()
            pictureView.isHidden = true
            ql.isHidden = true
            if qlPath != nil { ql.previewItem = nil; qlPath = nil }
            qlWaiting = nil
            leaveMarkdown()
            folderView.isHidden = false
            let tab = fm.activeTab
            folderView.load(path, showHidden: fm.showsHidden, readsDisk: fm.loadsThumbnails(for: tab), packed: tab.archive != nil, labelSize: fm.textSize)
            return
        }
        leaveFolder()
        if MarkdownPreview.canShow(path) {
            plainButton.isHidden = asPlainText
            formattedButton.isHidden = !asPlainText
            if asPlainText {
                markdownView.clear()
                markdownView.isHidden = true
                quickLook(path)
                return
            }
            videoView.clear()
            videoView.isHidden = true
            pictureView.clear()
            pictureView.isHidden = true
            ql.isHidden = true
            if qlPath != nil { ql.previewItem = nil; qlPath = nil }
            qlWaiting = nil
            markdownView.isHidden = false
            markdownView.load(path) { [weak self] in
                guard let self, self.shownPath == path else { return }
                self.leaveMarkdown()
                self.quickLook(path)
            }
            return
        }
        leaveMarkdown()
        if VideoPreview.canPlay(path) || VideoPreview.isSound(path) {
            ql.isHidden = true
            if qlPath != nil { ql.previewItem = nil; qlPath = nil }
            qlWaiting = nil
            pictureView.clear()
            pictureView.isHidden = true
            videoView.isHidden = false
            videoView.load(path, playing: playNext == path)
            if playNext == path { startedPlaying = path }
            playNext = nil
            return
        }
        guard Inspector.isImage(path) else { quickLook(path); return }
        videoView.clear()
        videoView.isHidden = true
        ql.isHidden = true
        if qlPath != nil { ql.previewItem = nil; qlPath = nil }
        qlWaiting = nil
        pictureView.isHidden = false
        pictureView.load(path) { [weak self] in
            // Not a picture this Mac can decode here: let Quick Look try.
            guard let self, self.shownPath == path else { return }
            self.quickLook(path)
        }
    }

    private func quickLook(_ path: String) {
        videoView.clear()
        videoView.isHidden = true
        pictureView.clear()
        pictureView.isHidden = true
        ql.isHidden = false
        qlWaiting = path
        giveQuickLook()
    }

    /// Quick Look draws from another process and shows nothing if it is handed a file
    /// while the pane is hidden or has no size yet. It waits until the pane is really there.
    private func giveQuickLook() {
        guard let path = qlWaiting else { return }
        guard window != nil, !isHiddenOrHasHiddenAncestor, ql.bounds.width > 1, ql.bounds.height > 1 else { return }
        qlWaiting = nil
        // A video starts by itself only when its play mark was clicked.
        ql.autostarts = playNext == path
        if playNext == path { startedPlaying = path }
        playNext = nil
        if qlPath == path { ql.refreshPreviewItem() } else { ql.previewItem = URL(fileURLWithPath: path) as NSURL }
        qlPath = path
    }

    private var playNext: String?
    /// The last file handed to Quick Look to start playing (test hook too).
    private(set) var startedPlaying: String?

    /// Shows `path` and starts playing it. The file is the previewed one already, or about to be.
    func play(_ path: String) {
        if videoView.path == path, !videoView.isHidden {
            if !videoView.isPlaying { startedPlaying = path }
            videoView.toggle()
            return
        }
        playNext = path
        guard shownPath == path else { return } // `update()` draws it next
        ql.previewItem = nil
        qlPath = nil
        quickLook(path)
    }

    /// The video in the pane: how far it has got (0 to 1) and whether it is running.
    func playback(for path: String) -> (fraction: Double, playing: Bool)? {
        videoView.path == path ? (videoView.fraction, videoView.isPlaying) : nil
    }

    /// Hidden behind split view or a page: a video or a song does not go on playing unseen.
    override func viewDidHide() {
        super.viewDidHide()
        videoView.pause()
    }

    private func clearPreview() {
        videoView.clear()
        leaveMarkdown()
        leaveFolder()
        ql.previewItem = nil
        qlPath = nil
        qlWaiting = nil
        pictureView.clear()
        shownPath = nil
        shownStamp = ""
        grip.isHidden = true
    }

    override func layout() {
        super.layout()
        giveQuickLook()
        // Dragged past the width where the keys change rows.
        if isNarrow != builtNarrow, !inspection.paths.isEmpty {
            builtNarrow = isNarrow
            DispatchQueue.main.async { [weak self] in self?.rebuild() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        giveQuickLook()
    }

    /// Back from split view or a page: what Quick Look drew before it was hidden may be gone.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        if qlWaiting == nil, let path = qlPath, !ql.isHidden { qlWaiting = path }
        DispatchQueue.main.async { [weak self] in self?.giveQuickLook() }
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
                self.suggestName(gen)
                self.readText(gen)
            }
        }
    }

    /// What is shown went up to the cloud, or did not: its line says so.
    private func cloudChanged(_ paths: Set<String>?) {
        guard shownPaths.count == 1, !inspection.cloud.isEmpty, paths?.contains(shownPaths[0]) ?? true else { return }
        let path = shownPaths[0], gen = generation, before = inspection.cloud
        queue.async { [weak self] in
            let now = CloudSync.state(path).map { CloudBadge.short($0, place: CloudSync.place(of: path)?.name ?? "iCloud Drive") } ?? before
            DispatchQueue.main.async {
                guard let self, gen == self.generation, now != before else { return }
                self.inspection.cloud = now
                self.inspection.place = now
                self.rebuild()
            }
        }
    }

    /// Work that can wait on the text recogniser has a queue of its own, so the facts
    /// about the next file are never held up behind it.
    private let slowQueue = DispatchQueue(label: "app.filofinder.inspector.slow", qos: .utility)

    private func suggestName(_ gen: Int) {
        guard inspection.paths.count == 1, let path = inspection.paths.first, !inspection.isFolder else { return }
        slowQueue.async { [weak self] in
            guard let found = Inspector.suggestion(for: path) else { return }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.inspection.suggestedName = found.name
                self.inspection.suggestedWhy = found.why
                self.rebuild()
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
            self.slowQueue.async {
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

    /// A key with its name written on it; `menu` adds the mark that says it opens a list.
    private func key(_ title: String, _ symbol: String, _ tip: String, _ action: Selector, role: KeyButton.Role = .plain,
                     joint: KeyButton.Joint = .none, menu: Bool = false) -> KeyButton {
        KeyButton(title, symbol: symbol, tip: tip, role: role, joint: joint, opensMenu: menu, target: self, action: action)
    }

    /// Too narrow for three keys with their names beside one another.
    private var isNarrow: Bool { bounds.width < 330 }
    private var builtNarrow = false

    /// The keys in rows that are always full: four are two and two, five are two and three. In a
    /// narrow pane two to a row, and an odd one out comes first, as wide as the pane.
    private func deck(_ keys: [NSView]) -> [NSView] {
        builtNarrow = isNarrow
        var rows: [[NSView]] = []
        if isNarrow {
            let odd = keys.count % 2
            if odd == 1 { rows.append([keys[0]]) }
            rows += stride(from: odd, to: keys.count, by: 2).map { Array(keys[$0..<$0 + 2]) }
        } else {
            let first = keys.count > 3 ? keys.count / 2 : keys.count
            rows = [Array(keys.prefix(first)), Array(keys.dropFirst(first))].filter { !$0.isEmpty }
        }
        return rows.map { cells in
            let row = NSStackView(views: cells)
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 7
            return row
        }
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

        // Who it is: the name (click to copy it), then kind and size, then where it is with Copy beside that.
        name.stringValue = i.title
        var head: [NSView] = [InspectorTitle(i.title, copy: single ? i.title : i.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n"))]
        head.append(KeyButton("", symbol: "ellipsis", tip: "More: copy the name, zip, checksum and other things to do with " + (single ? "this" : "these"), height: 25, width: 32,
                              target: self, action: #selector(moreMenu(_:))))
        // The name takes the room, so the key stands in line with the ones below it.
        head[0].setContentHuggingPriority(.init(1), for: .horizontal)
        let titleRow = UI.hstack(head, spacing: 10)
        titleRow.distribution = .fill
        titleRow.alignment = .top
        add(titleRow)
        let about = UI.label(i.place.isEmpty ? i.subtitle : i.subtitle + " · " + i.place, size: 11.5, color: .secondaryLabelColor)
        about.toolTip = about.stringValue
        add(about)
        if let whereRow = i.sections.lazy.flatMap(\.rows).first(where: { $0.label == "Where" }) {
            let full = single ? (i.paths.first ?? whereRow.copy ?? whereRow.value) : (whereRow.copy ?? whereRow.value)
            // One plate holds the path and its Copy button, so the two read as one control.
            let field = PathField(SearchCell.tidy(full), tip: single ? "Click to show it in its folder" : "The folder they are in",
                                  copyTip: single ? "Copy the full path" : "Copy the full paths", target: self, copy: #selector(copyPaths)) { [weak self] in
                guard let self else { return }
                self.fm.reveal(self.paths)
            }
            add(field, gapBefore: 8)
        }

        if !i.suggestedName.isEmpty {
            add(SuggestedNameCard(name: i.suggestedName, why: i.suggestedWhy, target: self, action: #selector(acceptSuggestion)), gapBefore: 12)
        }

        // The keys. First what this kind of file is mostly opened for, in colour; then what else
        // fits it; then what is done with any file. The rest is behind the ••• beside the name.
        var keys: [NSView] = []
        let speech = single && !i.isFolder && (i.paths.first.map(Transcription.canTranscribe) ?? false)
        let rename = key("Rename", "pencil", single ? "Give it another name" : "Rename them together", #selector(rename), joint: .left)
        let smart = KeyButton("", symbol: "wand.and.stars", tip: "Smart Rename: a name from what is inside (a title, a headline, the date taken)",
                              joint: .right, width: 32, target: self, action: #selector(smartRename))
        let naming: NSView = !single || !i.suggestedName.isEmpty || !i.isFolder ? KeyButton.pair(rename, smart)
            : key("Rename", "pencil", "Give it another name", #selector(self.rename))
        if single, i.isImage {
            keys = [
                key("Mark Up", "pencil.tip.crop.circle", "Draw arrows, circles and text on it, hide private details, then copy it", #selector(markUp), role: .main),
                key("Convert", "arrow.triangle.2.circlepath", "Make a copy as PNG, JPEG or HEIC", #selector(convertMenu(_:)), menu: true),
            ]
            // A drawing (SVG) is text, not pixels: there is nothing to turn in it.
            if !Svg.isSvg(i.paths[0]) { keys.insert(key("Rotate", "rotate.right", "Turn the picture a quarter to the right. This changes the picture itself.", #selector(rotatePicture)), at: 1) }
        } else if speech {
            keys = [key("Transcribe", "captions.bubble", "Write out what is said, in the language spoken. Copy it or save subtitles.", #selector(transcribe), role: .main)]
            if i.sections.contains(where: { $0.rows.contains { $0.label == "Dimensions" } }) {
                keys.append(key("Save Sound", "waveform", "Save the sound as a file of its own (.m4a), beside the video", #selector(extractAudio)))
            }
        } else if single {
            keys = [key("Open", "arrow.up.forward", i.isFolder ? "Open this folder" : "Open it with its usual app", #selector(openItem), role: .main)]
        }
        let copying: NSView = single && i.isImage
            ? KeyButton.pair(key("Copy", "doc.on.doc", "Copy the picture as it is, to paste into a chat, a document or a folder", #selector(copyFile), joint: .left),
                             KeyButton("", symbol: "chevron.down", tip: "Copy the picture as PNG, JPEG or HEIC", joint: .right, width: 26, target: self, action: #selector(copyAsMenu(_:))))
            : key("Copy", "doc.on.doc", "Copy the file" + (single ? "" : "s") + ", to paste somewhere else", #selector(copyFile))
        keys += [
            naming,
            copying,
            key("Share", "square.and.arrow.up", "Share", #selector(share(_:))),
        ]
        for (n, row) in deck(keys).enumerated() { add(row, gapBefore: n == 0 ? 14 : 0) }

        if single {
            let tags = TagStrip(paths: i.paths, lead: 0)
            tags.translatesAutoresizingMaskIntoConstraints = false
            tags.widthAnchor.constraint(equalToConstant: 210).isActive = true
            tags.heightAnchor.constraint(equalToConstant: 28).isActive = true
            add(tags, gapBefore: 10, full: false)
        }

        for section in i.sections where section.title != "Downloaded From" {
            // Where it is has its own line at the top.
            let rows = section.rows.filter { $0.label != "Where" }
            if !rows.isEmpty { group(section.title, facts(rows)) }
        }

        if !i.sourcePage.isEmpty {
            let site = UI.label(i.sourceName, size: 12, weight: .medium, color: .labelColor)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let open = link("Open Page", #selector(openSource))
            open.contentTintColor = AppTheme.accent
            group("Downloaded From", [UI.hstack([site, spacer, open], spacing: 6)]
                + facts(i.sections.first(where: { $0.title == "Downloaded From" })?.rows ?? []))
        }

        if !i.biggest.isEmpty {
            let top = CGFloat(max(i.biggest.first?.bytes ?? 1, 1))
            var views: [NSView] = i.biggest.enumerated().map { n, item in
                let row = ShareRow(title: item.name, about: "", bytes: item.bytes, fraction: CGFloat(item.bytes) / top,
                                   color: AppTheme.accent.withAlphaComponent(0.8), clickable: true, compact: true)
                row.onClick = { [weak self] in
                    guard let self, self.inspection.biggest.indices.contains(n) else { return }
                    let item = self.inspection.biggest[n]
                    if item.isFolder { self.fm.navigate(to: item.path) } else { self.fm.reveal([item.path]) }
                }
                return row
            }
            let more = link("See what’s using space", #selector(showSpace))
            more.contentTintColor = AppTheme.accent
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
            copy.contentTintColor = AppTheme.accent
            // More than fits here: the rest opens beside the pane.
            if i.text.count > 6 || i.text.reduce(0, { $0 + $1.count }) > 240 {
                let all = link("Show All", #selector(showAllText(_:)), tip: "Shows all the text, to read it or copy a part of it")
                all.contentTintColor = AppTheme.accent
                let row = NSStackView(views: [copy, all, NSView()])
                row.orientation = .horizontal
                row.spacing = 14
                textLink = all
                group("Text", [text, row])
            } else {
                textLink = nil
                group("Text", [text, copy])
            }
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
    private weak var textLink: NSButton?
    var debugShowAll: Bool { textLink?.window != nil }
    @objc func showAllText(_ sender: Any?) {
        guard let anchor = (sender as? NSView) ?? textLink, !inspection.text.isEmpty else { return }
        FullTextPopover.show(inspection.text, name: inspection.title, from: anchor)
    }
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

    /// Everything else there is to do with the selection, each with its full name.
    private func moreItems() -> NSMenu {
        let i = inspection
        let single = i.paths.count == 1
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ id: String? = nil, to m: NSMenu? = nil) {
            let item = (m ?? menu).addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        func sub(_ title: String, _ items: [(String, String)], _ action: Selector) {
            guard !items.isEmpty else { return }
            let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            parent.submenu = NSMenu(title: title)
            for (t, id) in items { add(t, action, id, to: parent.submenu) }
        }
        add(single ? "Copy Name" : "Copy Names", #selector(copyNames))
        if single, !(i.title as NSString).pathExtension.isEmpty { add("Copy Name Without Extension", #selector(copyStem)) }
        add(single ? "Copy Path" : "Copy Paths", #selector(copyPaths))
        menu.addItem(.separator())
        if single, i.isImage, !Svg.isSvg(i.paths[0]) {
            sub("Resize a Copy", [("Longest Side 2560", "2560"), ("Longest Side 1920", "1920"), ("Longest Side 1280", "1280"), ("Longest Side 640", "640")], #selector(resizeTo(_:)))
            add("Make a Lighter Copy", #selector(compressImage))
            if i.hasLocation { add("Make a Copy Without Location", #selector(removeLocation)) }
            menu.addItem(.separator())
        }
        add("Compress into Zip", #selector(compress))
        if single, !i.isFolder { add("Copy Checksum (SHA-256)", #selector(checksum)) }
        sub("Archive to", Archive.destinations().map { ($0.name, $0.id) }, #selector(archiveTo(_:)))
        sub("Upload to", CloudAccounts.shared.uploadTargets, #selector(uploadTo(_:)))
        return menu
    }

    @objc private func moreMenu(_ sender: NSButton) {
        moreItems().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    #if DEBUG
    /// Test hook: what the More button lists.
    var debugMore: [String] { moreItems().items.map(\.title) }
    #endif

    @objc private func archiveMenu(_ sender: NSButton) { pop(Archive.destinations().map { ($0.name, $0.id) }, #selector(archiveTo(_:)), from: sender) }
    @objc private func uploadMenu(_ sender: NSButton) { pop(CloudAccounts.shared.uploadTargets, #selector(uploadTo(_:)), from: sender) }
    @objc private func convertMenu(_ sender: NSButton) { convertItems().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender) }
    /// A drawing (SVG) can become a picture of any size: the menu says which it will be, and offers others.
    func convertItems() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ id: String, to m: NSMenu) {
            let item = m.addItem(withTitle: title, action: #selector(convertTo(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        func size(_ side: Int) -> String { inspection.drawing.map { let p = Svg.pixels($0, side: side); return "\(p.w) × \(p.h)" } ?? "" }
        let usual = inspection.drawing.map(Svg.usualSide)
        for (name, id) in [("PNG", "png"), ("JPEG", "jpeg"), ("HEIC", "heic")] { add("To \(name)" + (usual.map { ", \(size($0))" } ?? ""), id, to: menu) }
        guard let drawing = inspection.drawing, let usual else { return menu }
        menu.addItem(.separator())
        let own = max(1, Int(max(drawing.width, drawing.height).rounded()))
        for (name, id) in [("PNG", "png"), ("JPEG", "jpeg")] {
            let other = NSMenu(title: name)
            for side in Set([own, 256, 512, 1024, 2048, 4096]).sorted() where side != usual && side <= 8192 {
                add(size(side) + (side == own ? " (its own size)" : ""), "\(id) \(side)", to: other)
            }
            menu.addItem(withTitle: "\(name) in Another Size", action: nil, keyEquivalent: "").submenu = other
        }
        return menu
    }
    @objc private func transcribe() { if let path = paths.first { TranscriptWindowController.show(path: path, from: fm) } }
    @objc private func extractAudio() { if let path = paths.first { fm.extractAudio(path) } }
    @objc private func markUp() { if let path = paths.first { MarkupWindowController.show(path: path, from: fm) } }
    @objc private func copyAsMenu(_ sender: NSButton) {
        pop([("Copy as PNG", "png"), ("Copy as JPEG", "jpeg"), ("Copy as HEIC", "heic")] + (paths.first.map(Svg.isSvg) == true ? [("Copy SVG Code", "code")] : []), #selector(copyAs(_:)), from: sender)
    }
    /// The text a drawing is written in, for a web page or an editor.
    func copyCode() {
        guard let path = paths.first, let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { UI.hud("This drawing could not be read", in: window); return }
        put(text, "SVG code copied")
    }
    @objc private func copyAs(_ sender: NSMenuItem) {
        if sender.representedObject as? String == "code" { copyCode(); return }
        if let format = sender.representedObject as? String, let path = paths.first { fm.copyPicture(path, format: format) }
    }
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

    @objc private func convertTo(_ sender: NSMenuItem) {
        guard let parts = (sender.representedObject as? String)?.split(separator: " "), let to = parts.first else { return }
        picture(.convert(to: String(to), side: parts.count > 1 ? Int(parts[1]) : nil))
    }
    @objc private func resizeTo(_ sender: NSMenuItem) { if let side = (sender.representedObject as? String).flatMap(Int.init) { picture(.resize(maxSide: side)) } }
    @objc private func compressImage() { picture(.compress) }
    @objc private func rotatePicture() { picture(.rotate) }
    @objc private func removeLocation() { picture(.removeLocation) }

    /// Works out the file's SHA-256, copies it and shows it with the other facts.
    @objc func checksum() {
        guard let path = paths.first, !inspection.isFolder else { return }
        var job: Work?
        if inspection.sections.contains(where: { $0.title == "Checksum" }) == false { job = fm.work.begin("Working out the checksum of “\((path as NSString).lastPathComponent)”", files: [path]) }
        queue.async { [weak self] in
            let sum = Inspector.sha256(path)
            DispatchQueue.main.async {
                guard let self else { return }
                if let job { self.fm.work.end(job) }
                guard self.paths.first == path else { return }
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
        let job = fm.work.begin("Working on “\((path as NSString).lastPathComponent)”", files: [path])
        queue.async { [weak self] in
            let result = Result { try ImageActions.perform(action, on: path) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.fm.work.end(job)
                switch result {
                case .success(let made):
                    let name = (made as NSString).lastPathComponent
                    if made == path {
                        // Changed in place: draw it again everywhere it shows.
                        ThumbnailLoader.shared.forget(path)
                        self.clearPreview()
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
    func stop() { clearPreview() }

    @objc private func prevItem() { fm.stepPreview(-1) }
    @objc private func nextItem() { fm.stepPreview(1) }
    @objc private func openItem() {
        guard let path = paths.first else { return }
        if inspection.isFolder, !NSWorkspace.shared.isFilePackage(atPath: path) { fm.navigate(to: path) } else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    #if DEBUG
    /// Test hook: what the upper part shows: "picture 600x300", "picture loading", "quicklook", "quicklook waiting" or "none".
    var debugVideo: VideoPreview { videoView }
    var debugMarkdown: MarkdownPreview { markdownView }
    var debugGrip: PaneGrip { grip }
    var debugFolder: FolderPreview { folderView }
    var debugPlate: Bool { pictureView.debugPlate }
    var debugPreviewHeight: CGFloat { ql.frame.height }
    var debugPreview: String {
        if !pictureView.isHidden { return pictureView.shownPixels.map { "picture \(Int($0.width))x\(Int($0.height))" } ?? "picture loading" }
        if !videoView.isHidden, videoView.path != nil { return "video" }
        if !folderView.isHidden { return "folder" }
        if !markdownView.isHidden { return markdownView.isReady ? "markdown" : "markdown loading" }
        if qlWaiting != nil { return "quicklook waiting" }
        return qlPath != nil && !ql.isHidden ? "quicklook" : "none"
    }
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

/// Where the selection is: the path on a plate, with a Copy button at its end.
/// A click on the path shows the item in its folder.
final class PathField: NSView {
    private let onClick: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }

    init(_ path: String, tip: String, copyTip: String, target: AnyObject, copy: Selector, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = UI.label(path, size: 11.5, color: .labelColor)
        // The end of a path says the most: the start is cut when it is too long.
        label.lineBreakMode = .byTruncatingHead
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        toolTip = path + "\n" + tip
        let button = KeyButton("", symbol: "doc.on.doc", tip: copyTip, height: 25, width: 32, target: target, action: copy)
        for v in [icon, label, button] as [NSView] { addSubview(v) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5), button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(false)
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
        // Sunk into the pane, as the keys stand out of it.
        let filo = AppTheme.isFilo, inset: CGFloat = filo ? 0.8 : 0.5
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 10, yRadius: 10)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (filo ? Filo.blush : NSColor.black.withAlphaComponent((dark ? 0.24 : 0.045) + (hovered ? 0.05 : 0))).setFill()
        plate.fill()
        if !filo {
            // A shadow falls in from the upper edge.
            NSGraphicsContext.saveGraphicsState()
            plate.addClip()
            let shade = NSBezierPath(roundedRect: bounds.insetBy(dx: -0.5, dy: -0.5).offsetBy(dx: 0, dy: isFlipped ? 1.5 : -1.5), xRadius: 10, yRadius: 10)
            shade.lineWidth = 2
            NSColor.black.withAlphaComponent(dark ? 0.35 : 0.07).setStroke()
            shade.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        (filo ? Filo.ink : NSColor.labelColor.withAlphaComponent(0.13)).setStroke()
        plate.lineWidth = filo ? 1.6 : 1
        plate.stroke()
    }

    override func mouseDown(with event: NSEvent) { onClick() }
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
        let button = KeyButton("Use This Name", symbol: "checkmark", tip: "Rename to “\(name)”", role: .main, height: 28, target: target, action: action)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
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
