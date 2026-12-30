import AppKit
import AVFoundation

/// A song or a recording in the preview pane: its cover, what it is called and who made it.
/// The controls are in the bar under it (VideoPreview).
final class SoundCard: NSView {
    private let cover = NSImageView()
    /// Where there is no cover: a note on a plate.
    private let note = NSImageView()
    private let plate = NSView()
    private let title = UI.label("", size: 13, weight: .semibold)
    private let artist = UI.label("", size: 11, color: .secondaryLabelColor)
    private var path: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        plate.wantsLayer = true
        plate.layer?.masksToBounds = true
        plate.layer?.cornerCurve = .continuous
        note.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        note.imageScaling = .scaleProportionallyUpOrDown
        cover.imageScaling = .scaleProportionallyUpOrDown
        for label in [title, artist] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        addSubview(plate)
        plate.addSubview(note)
        plate.addSubview(cover)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    #if DEBUG
    var debugTitle: String { title.stringValue }
    var debugArtist: String { artist.stringValue }
    var debugHasCover: Bool { cover.image != nil }
    #endif

    func show(_ path: String, asset: AVAsset) {
        self.path = path
        title.stringValue = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        artist.stringValue = ""
        cover.image = nil
        paint()
        needsLayout = true
        Task { @MainActor [weak self] in
            guard let items = try? await asset.load(.commonMetadata) else { return }
            func text(_ id: AVMetadataIdentifier) async -> String? {
                guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return nil }
                return try? await item.load(.stringValue)
            }
            let name = await text(.commonIdentifierTitle)
            let by = [await text(.commonIdentifierArtist), await text(.commonIdentifierAlbumName)].compactMap { $0 }.filter { !$0.isEmpty }
            var picture: NSImage?
            if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first {
                picture = (try? await item.load(.dataValue)).flatMap { NSImage(data: $0) }
            }
            // Another file may have been picked meanwhile.
            guard let self, self.path == path else { return }
            if let name, !name.isEmpty { self.title.stringValue = name }
            self.artist.stringValue = by.joined(separator: " · ")
            self.cover.image = picture
            self.paint()
            self.needsLayout = true
        }
    }

    func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bare = cover.image == nil
            note.isHidden = !bare
            note.contentTintColor = AppTheme.isStyled ? AppTheme.accent : .secondaryLabelColor
            plate.layer?.backgroundColor = (!bare ? .clear : AppTheme.isFilo ? Filo.white : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
            plate.layer?.borderWidth = AppTheme.isFilo ? Filo.line : 0.5
            plate.layer?.borderColor = (AppTheme.isFilo ? Filo.ink : NSColor.labelColor.withAlphaComponent(0.12)).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The cover above the words, or beside them where the preview is low.
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let lines: CGFloat = artist.stringValue.isEmpty ? 18 : 35
        let beside = h < 150
        let side = max(20, beside ? min(h - 16, w * 0.3) : min(h - lines - 26, w - 40, 260))
        let words: NSRect
        if beside {
            plate.frame = NSRect(x: 12, y: ((h - side) / 2).rounded(), width: side, height: side)
            words = NSRect(x: 12 + side + 12, y: ((h - lines) / 2).rounded(), width: max(0, w - side - 36), height: lines)
        } else {
            plate.frame = NSRect(x: ((w - side) / 2).rounded(), y: ((h - side - lines - 10) / 2).rounded(), width: side, height: side)
            words = NSRect(x: 12, y: plate.frame.maxY + 10, width: max(0, w - 24), height: lines)
        }
        title.alignment = beside ? .left : .center
        artist.alignment = title.alignment
        title.frame = NSRect(x: words.minX, y: words.minY, width: words.width, height: 18)
        artist.frame = NSRect(x: words.minX, y: words.minY + 19, width: words.width, height: 16)
        artist.isHidden = artist.stringValue.isEmpty
        plate.layer?.cornerRadius = min(12, side * 0.12)
        cover.frame = plate.bounds
        note.frame = plate.bounds.insetBy(dx: side * 0.3, dy: side * 0.3)
    }
}

/// How far a song or video has got, and where to go in it. Drawn here: the system's knob is white,
/// which nobody finds on a white pane, and its bar is blue in every theme.
final class Scrubber: NSControl {
    private(set) var dragging = false
    var fraction: Double = 0 { didSet { if fraction != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Position")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static let knob: CGFloat = 13

    override func draw(_ dirtyRect: NSRect) {
        let k = Self.knob, room = bounds.width - k
        guard room > 0 else { return }
        let x = k / 2 + room * CGFloat(min(max(fraction, 0), 1)), thick: CGFloat = 4
        func bar(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: from, y: bounds.midY - thick / 2, width: max(to - from, 0), height: thick), xRadius: thick / 2, yRadius: thick / 2).fill()
        }
        bar(k / 2, bounds.width - k / 2, NSColor.labelColor.withAlphaComponent(0.2))
        bar(k / 2, x, AppTheme.isStyled ? AppTheme.accent : .labelColor)
        let dot = NSBezierPath(ovalIn: NSRect(x: x - k / 2, y: bounds.midY - k / 2, width: k, height: k).insetBy(dx: 1, dy: 1))
        (AppTheme.isFilo ? Filo.white : AppTheme.isGlass ? AppTheme.accent : NSColor.labelColor).setFill()
        dot.fill()
        if AppTheme.isFilo { Filo.ink.setStroke(); dot.lineWidth = Filo.line; dot.stroke() }
    }

    private func follow(_ event: NSEvent) {
        let room = bounds.width - Self.knob
        guard room > 0 else { return }
        fraction = Double(min(max((convert(event.locationInWindow, from: nil).x - Self.knob / 2) / room, 0), 1))
        sendAction(action, to: target)
    }

    override func mouseDown(with event: NSEvent) { dragging = true; follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }
    override func mouseUp(with event: NSEvent) { dragging = false; follow(event) }

    override func accessibilityValue() -> Any? { "\(Int(fraction * 100)) %" }
    override func accessibilityPerformIncrement() -> Bool { step(0.05) }
    override func accessibilityPerformDecrement() -> Bool { step(-0.05) }
    private func step(_ by: Double) -> Bool {
        fraction = min(max(fraction + by, 0), 1)
        return sendAction(action, to: target)
    }
}
