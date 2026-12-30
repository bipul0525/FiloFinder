import AppKit
import Quartz

/// captools SplitStatusBar, single-mode variant (UI-SPEC §10).
final class StatusBarView: NSView {
    private let count = UI.label("", size: 10)
    private let selected = Chip()
    /// "3 files still uploading", in a cloud folder.
    private let uploads = Chip()
    private let info = UI.label("", size: 10, color: .tertiaryLabelColor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        info.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        // Short of room, the note on the right is shortened, never the count.
        info.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        let row = UI.hstack([count, selected, uploads, spacer, info], spacing: 8)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    #if DEBUG
    /// Test hook: the "N selected" chip's text, nil while it is hidden.
    var debugSelectedText: String? { selected.isHidden ? nil : selectedText }
    #endif
    #if DEBUG
    var debugUploads: String? { uploads.isHidden ? nil : uploads.debugText }
    #endif
    private var selectedText = ""
    private var selectedSize = ""
    #if DEBUG
    /// Test hook: the size part of the chip (" · 12 KB"), "" when not shown.
    var debugSelectedSize: String { selectedSize }
    #endif

    func update(tab: Tab, note: String, tone: Tone = .left) {
        guard let listing = tab.listing else {
            count.stringValue = ""
            selected.isHidden = true
            uploads.isHidden = true
            info.stringValue = ""
            return
        }
        let visible = Int(listing.count()), total = Int(listing.total())
        let c = listing.counts()
        // captools says "images" when every entry is an image.
        let noun = (c.images > 0 && c.files == 0 && c.folders == 0) ? "image" : "item"
        let plural = total == 1 ? noun : noun + "s"
        count.stringValue = visible == total ? "\(total.formatted()) \(plural)" : "\(visible.formatted()) of \(total.formatted()) \(plural)"
        let going = UploadWatch.shared.summary(under: tab.path)
        uploads.isHidden = going == nil
        uploads.set(going ?? "")
        selected.isHidden = tab.selection.isEmpty
        selectedText = "\(tab.selection.count.formatted()) selected"
        // How much the selection holds, when that is known and quick to add up.
        var size = ""
        let n = tab.selection.count
        if n > 0, n <= 2000 || n == visible {
            let s = listing.selectionSize(names: n == visible ? [] : Array(tab.selection))
            if s.unknown == 0 { size = " · " + ByteCountFormatter.string(fromByteCount: Int64(s.bytes), countStyle: .file) }
        }
        selectedSize = size
        selected.set(selectedText + size)
        // Only what there is: "3 images · 9 files · 1 folder". How long it took is in the tooltip.
        let kinds = [(Int(c.images), "image"), (Int(c.files), "file"), (Int(c.folders), "folder")].filter { $0.0 > 0 }
            .map { "\($0.0.formatted()) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " · ")
        info.stringValue = [kinds, note].filter { !$0.isEmpty }.joined(separator: "   ")
        info.toolTip = tab.timing.isEmpty ? nil : tab.timing
    }
}

/// A quiet pill ("N selected", what a search was narrowed to).
final class Chip: NSView {
    private let label = UI.label("", size: 10, weight: .medium, color: .labelColor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 7
        addSubview(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 15),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    var debugText: String { label.stringValue }
    #endif

    func set(_ text: String) { label.stringValue = text }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (AppTheme.isFilo ? Filo.ink.withAlphaComponent(0.1) : NSColor.labelColor.withAlphaComponent(0.1)).cgColor
    }
}

