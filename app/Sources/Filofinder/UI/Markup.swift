import AppKit
import Vision

/// What can be drawn on a picture.
enum MarkTool: Int, CaseIterable {
    case select, arrow, line, rect, ellipse, pen, highlight, text, number, blur, crop

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "scribble"
        case .highlight: return "highlighter"
        case .text: return "textformat"
        case .number: return "1.circle"
        case .blur: return "eye.slash"
        case .crop: return "crop"
        }
    }

    var tip: String {
        switch self {
        case .select: return "Select: click a mark to move it, Delete removes it"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .ellipse: return "Circle or oval"
        case .pen: return "Pen: draw freely"
        case .highlight: return "Highlighter"
        case .text: return "Text: click where it should go, then type"
        case .number: return "Numbered step: each click adds the next number"
        case .blur: return "Hide: drag over what should not be readable"
        case .crop: return "Crop: drag over the part to keep"
        }
    }
}

/// One thing drawn on the picture. Points are in the picture's own pixels, from its top left.
struct Mark {
    var tool: MarkTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""
    var number = 0

    var rect: CGRect {
        guard let a = points.first, let b = points.last else { return .zero }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var font: NSFont { .systemFont(ofSize: width * 6, weight: .semibold) }
    var radius: CGFloat { width * 3.4 }

    /// The space it takes, for selecting and moving it.
    var box: CGRect {
        switch tool {
        case .text:
            let size = (text as NSString).size(withAttributes: [.font: font])
            return CGRect(origin: points.first ?? .zero, size: size)
        case .number:
            let c = points.first ?? .zero
            return CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)
        case .pen, .highlight:
            guard let first = points.first else { return .zero }
            return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -width, dy: -width)
        default:
            return rect.insetBy(dx: -width, dy: -width)
        }
    }
}

/// Draws marks over a picture. The same drawing is used on screen and for the finished picture.
enum MarkRenderer {
    /// Draws an image upright in a context whose y axis points down.
    static func draw(_ image: CGImage, in rect: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// The part of `base` under `rect`, in big blocks: nothing in it can be read.
    static func blocks(of base: CGImage, rect: CGRect) -> CGImage? {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
        guard area.width >= 2, area.height >= 2, let part = base.cropping(to: area) else { return nil }
        let block = max(10, CGFloat(max(base.width, base.height)) / 110)
        let (w, h) = (max(1, Int(area.width / block)), max(1, Int(area.height / block)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func draw(_ mark: Mark, base: CGImage, _ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(mark.color.cgColor)
        ctx.setFillColor(mark.color.cgColor)
        ctx.setLineWidth(mark.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        guard let a = mark.points.first, let b = mark.points.last else { return }
        switch mark.tool {
        case .line:
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
        case .arrow:
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0.5 else { return }
            let head = min(mark.width * 4.5, length * 0.6)
            let (ux, uy) = ((b.x - a.x) / length, (b.y - a.y) / length)
            let neck = CGPoint(x: b.x - ux * head * 0.85, y: b.y - uy * head * 0.85)
            ctx.move(to: a); ctx.addLine(to: neck); ctx.strokePath()
            let back = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
            let half = head * 0.55
            ctx.move(to: b)
            ctx.addLine(to: CGPoint(x: back.x - uy * half, y: back.y + ux * half))
            ctx.addLine(to: CGPoint(x: back.x + uy * half, y: back.y - ux * half))
            ctx.closePath()
            ctx.fillPath()
        case .rect:
            ctx.stroke(mark.rect)
        case .ellipse:
            ctx.strokeEllipse(in: mark.rect)
        case .pen, .highlight:
            if mark.tool == .highlight {
                ctx.setAlpha(0.4)
                ctx.setLineWidth(mark.width * 5)
                ctx.setLineCap(.butt)
                ctx.setBlendMode(.multiply)
            }
            ctx.move(to: a)
            for p in mark.points.dropFirst() { ctx.addLine(to: p) }
            if mark.points.count == 1 { ctx.addLine(to: CGPoint(x: a.x + 0.1, y: a.y)) }
            ctx.strokePath()
        case .text:
            text(mark.text, at: a, font: mark.font, color: mark.color, ctx)
        case .number:
            ctx.fillEllipse(in: mark.box)
            let label = "\(mark.number)"
            let font = NSFont.systemFont(ofSize: mark.radius * 1.15, weight: .bold)
            let size = (label as NSString).size(withAttributes: [.font: font])
            // Dark digits on a light circle, light ones on a dark circle.
            let rgb = mark.color.usingColorSpace(.sRGB)
            let light = (rgb.map { 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent } ?? 0) > 0.7
            text(label, at: CGPoint(x: a.x - size.width / 2, y: a.y - size.height / 2), font: font, color: light ? .black : .white, ctx)
        case .blur:
            if let small = blocks(of: base, rect: mark.rect) {
                ctx.interpolationQuality = .none
                draw(small, in: mark.rect.integral.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height)), ctx)
            }
        case .select, .crop:
            break
        }
    }

    private static func text(_ string: String, at point: CGPoint, font: NSFont, color: NSColor, _ ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (string as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The finished picture: the original with every mark on it, cut to `crop` if there is one.
    static func flatten(_ base: CGImage, marks: [Mark], crop: CGRect?) -> CGImage? {
        let (w, h) = (base.width, base.height)
        let space = base.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        draw(base, in: full, ctx)
        for mark in marks { draw(mark, base: base, ctx) }
        guard let image = ctx.makeImage() else { return nil }
        guard let crop else { return image }
        let area = crop.integral.intersection(full)
        return area.width >= 1 && area.height >= 1 ? image.cropping(to: area) : image
    }

    /// Finds e-mail addresses, phone numbers and long numbers (cards, accounts) in the picture. Blocking.
    static func privateAreas(in image: CGImage) -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard let lines = TextReader.perform(request, on: VNImageRequestHandler(cgImage: image)) else { return [] }
        let patterns = [#"[A-Z0-9a-z._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, #"(?:\+?\d[\s\-().]{0,2}){7,}\d"#]
            .compactMap { try? NSRegularExpression(pattern: $0) }
        var found: [CGRect] = []
        let (w, h) = (CGFloat(image.width), CGFloat(image.height))
        for line in lines {
            guard let best = line.topCandidates(1).first else { continue }
            let string = best.string
            for pattern in patterns {
                for match in pattern.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
                    guard let range = Range(match.range, in: string), let box = try? best.boundingBox(for: range)?.boundingBox else { continue }
                    // Vision measures from the bottom left, in fractions of the picture.
                    let rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
                    found.append(rect.insetBy(dx: -rect.height * 0.15, dy: -rect.height * 0.15))
                }
            }
        }
        return found
    }
}

/// The picture with the marks on it; the mouse draws.
final class MarkupCanvas: NSView, NSTextFieldDelegate {
    let base: CGImage
    private let ink: Ink
    private(set) var marks: [Mark] = []
    private(set) var crop: CGRect?
    var tool: MarkTool = .arrow { didSet { commitText(); selected = nil; needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var color: NSColor = .systemRed { didSet { recolourSelected() } }
    /// 0, 1 or 2: thin, medium, thick.
    var weight = 1
    var changed: () -> Void = {}
    /// Something was drawn since the picture was last copied or saved.
    var dirty = false

    private var draft: Mark?
    private var selected: Int? { didSet { needsDisplay = true } }
    private var dragFrom: CGPoint?
    private var movedWhileDragging = false
    private var undoStack: [(marks: [Mark], crop: CGRect?)] = []
    private var redoStack: [(marks: [Mark], crop: CGRect?)] = []
    private var field: NSTextField?
    private var fieldAt: CGPoint = .zero

    init(image: CGImage) {
        base = image
        ink = Ink(image)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var imageSize: CGSize { CGSize(width: base.width, height: base.height) }

    /// Line width in the picture's pixels: the same look on a small picture and a big one.
    var lineWidth: CGFloat { max(1.5, max(imageSize.width, imageSize.height) / 600) * [1.4, 2.8, 5.2][weight] }

    /// Where the picture sits in the view, and how many view points one of its pixels takes.
    private var placement: (rect: CGRect, scale: CGFloat) {
        let room = bounds.insetBy(dx: 20, dy: 20)
        guard room.width > 0, room.height > 0 else { return (.zero, 1) }
        // Fitted to the window, and never blown up past one point to a pixel.
        let scale = min(room.width / imageSize.width, room.height / imageSize.height, 1)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return (CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height), scale)
    }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let (rect, scale) = placement
        return CGPoint(x: min(max((p.x - rect.minX) / scale, 0), imageSize.width), y: min(max((p.y - rect.minY) / scale, 0), imageSize.height))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        let (rect, scale) = placement
        guard rect.width > 0 else { return }
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: scale, y: scale)
        let full = CGRect(origin: .zero, size: imageSize)
        ctx.interpolationQuality = .high
        // Only to see it by: what was clear stays clear in the finished picture.
        if let plate = ink.plate(onDark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) {
            ctx.setFillColor(plate.cgColor)
            ctx.fill(full)
        }
        MarkRenderer.draw(base, in: full, ctx)
        for mark in marks { MarkRenderer.draw(mark, base: base, ctx) }
        if let draft, draft.tool != .crop { MarkRenderer.draw(draft, base: base, ctx) }
        // What a crop leaves out is dimmed.
        if let keep = draft?.tool == .crop ? draft?.rect : crop {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addRect(full)
            ctx.addRect(keep)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1 / scale)
            ctx.stroke(keep)
        }
        if let selected, marks.indices.contains(selected) {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 / scale)
            ctx.setLineDash(phase: 0, lengths: [5 / scale, 4 / scale])
            ctx.stroke(marks[selected].box.insetBy(dx: -4 / scale, dy: -4 / scale))
        }
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .select ? .arrow : tool == .text ? .iBeam : .crosshair)
    }

    // MARK: Changes, with Undo

    private func checkpoint() {
        undoStack.append((marks, crop))
        redoStack = []
        dirty = true
    }

    private func didChange() {
        needsDisplay = true
        changed()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasCrop: Bool { crop != nil }

    func undo() {
        commitText()
        guard let last = undoStack.popLast() else { return }
        redoStack.append((marks, crop))
        (marks, crop) = last
        selected = nil
        didChange()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((marks, crop))
        (marks, crop) = next
        selected = nil
        didChange()
    }

    func add(_ mark: Mark) {
        checkpoint()
        marks.append(mark)
        didChange()
    }

    func setCrop(_ rect: CGRect?) {
        checkpoint()
        crop = rect
        didChange()
    }

    private var nextNumber: Int { (marks.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1 }

    private func recolourSelected() {
        guard let selected, marks.indices.contains(selected), marks[selected].tool != .blur else { return }
        checkpoint()
        marks[selected].color = color
        didChange()
    }

    func deleteSelected() {
        guard let selected, marks.indices.contains(selected) else { return }
        checkpoint()
        marks.remove(at: selected)
        self.selected = nil
        didChange()
    }

    /// Hides every e-mail address, phone number and long number found in the picture.
    func hidePrivate(done: @escaping (Int) -> Void) {
        let image = base
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let areas = MarkRenderer.privateAreas(in: image)
            DispatchQueue.main.async {
                guard let self else { return }
                if !areas.isEmpty {
                    self.checkpoint()
                    self.marks += areas.map { Mark(tool: .blur, points: [$0.origin, CGPoint(x: $0.maxX, y: $0.maxY)], color: .black, width: 0) }
                    self.didChange()
                }
                done(areas.count)
            }
        }
    }

    func flattened() -> CGImage? {
        commitText()
        return MarkRenderer.flatten(base, marks: marks, crop: crop)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        commitText()
        let p = imagePoint(event)
        switch tool {
        case .select:
            selected = marks.indices.reversed().first { marks[$0].box.insetBy(dx: -6, dy: -6).contains(p) }
            dragFrom = selected == nil ? nil : p
            movedWhileDragging = false
        case .text:
            beginText(at: p)
        case .number:
            add(Mark(tool: .number, points: [p], color: color, width: lineWidth, number: nextNumber))
        default:
            draft = Mark(tool: tool, points: [p, p], color: color, width: lineWidth)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = imagePoint(event)
        if tool == .select, let selected, let from = dragFrom, marks.indices.contains(selected) {
            if !movedWhileDragging { checkpoint(); movedWhileDragging = true }
            let (dx, dy) = (p.x - from.x, p.y - from.y)
            marks[selected].points = marks[selected].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            dragFrom = p
            didChange()
            return
        }
        guard var mark = draft else { return }
        if mark.tool == .pen || mark.tool == .highlight {
            mark.points.append(p)
        } else {
            var end = p
            // Shift keeps lines straight and shapes square.
            if event.modifierFlags.contains(.shift), let a = mark.points.first {
                let (dx, dy) = (p.x - a.x, p.y - a.y)
                if mark.tool == .line || mark.tool == .arrow {
                    end = abs(dx) > abs(dy) ? CGPoint(x: p.x, y: a.y) : CGPoint(x: a.x, y: p.y)
                } else {
                    let side = max(abs(dx), abs(dy))
                    end = CGPoint(x: a.x + (dx < 0 ? -side : side), y: a.y + (dy < 0 ? -side : side))
                }
            }
            mark.points[1] = end
        }
        draft = mark
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragFrom = nil
        guard let mark = draft else { return }
        draft = nil
        let travelled = mark.tool == .pen || mark.tool == .highlight ? mark.box.width + mark.box.height : mark.rect.width + mark.rect.height
        let (_, scale) = placement
        // A click without a drag draws nothing.
        guard travelled * scale > 4 else { needsDisplay = true; return }
        if mark.tool == .crop { setCrop(mark.rect) } else { add(mark) }
    }

    // MARK: Text

    private func beginText(at p: CGPoint) {
        let (rect, scale) = placement
        let size = lineWidth * 6 * scale
        let f = NSTextField(frame: NSRect(x: rect.minX + p.x * scale, y: rect.minY + p.y * scale, width: max(160, bounds.width - (rect.minX + p.x * scale) - 12), height: size * 1.4))
        f.font = .systemFont(ofSize: size, weight: .semibold)
        f.textColor = color
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.placeholderString = "Type here"
        f.delegate = self
        f.cell?.usesSingleLineMode = true
        addSubview(f)
        field = f
        fieldAt = p
        window?.makeFirstResponder(f)
    }

    /// Typed text becomes a mark when the field is left or Return is pressed.
    func commitText() {
        guard let f = field else { return }
        field = nil
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        // The field insets its text a little: the mark lands where the letters were.
        let (_, scale) = placement
        if !text.isEmpty { add(Mark(tool: .text, points: [CGPoint(x: fieldAt.x + 2 / scale, y: fieldAt.y)], color: color, width: lineWidth, text: text)) }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            (control as? NSTextField)?.stringValue = ""
            commitText()
            return true
        }
        return false
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: deleteSelected()
        case 53: selected = nil
        default: super.keyDown(with: event)
        }
    }

    #if DEBUG
    /// Test hook: draws as the mouse would, in the picture's pixels.
    func debugDraw(_ tool: MarkTool, from a: CGPoint, to b: CGPoint, text: String = "") {
        switch tool {
        case .crop: setCrop(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
        case .number: add(Mark(tool: .number, points: [a], color: color, width: lineWidth, number: nextNumber))
        case .text: add(Mark(tool: .text, points: [a], color: color, width: lineWidth, text: text))
        default: add(Mark(tool: tool, points: [a, b], color: color, width: lineWidth))
        }
    }
    #endif
}

/// A round colour to pick.
private final class Swatch: NSButton {
    let color: NSColor
    var chosen = false { didSet { needsDisplay = true } }

    init(_ color: NSColor, name: String, target: AnyObject, action: Selector) {
        self.color = color
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        toolTip = name
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = bounds.insetBy(dx: 4, dy: 4)
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        let edge = NSBezierPath(ovalIn: dot)
        edge.lineWidth = 0.5
        edge.stroke()
        if chosen {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.25, dy: 1.25))
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

/// The Mark Up window: draw on a picture, then Copy it to paste anywhere. Nothing has to be saved.
final class MarkupWindowController: NSWindowController, NSWindowDelegate {
    private(set) static var open: [MarkupWindowController] = []

    let canvas: MarkupCanvas
    private weak var fm: FileManagerWindowController?
    private let sourcePath: String?
    private let tools: NSSegmentedControl
    private let weights: NSSegmentedControl
    private var swatches: [Swatch] = []
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var uncropButton: NSButton!
    private var hideButton: NSButton!
    /// Where the last Save Copy went (tests).
    private(set) var lastSaved: String?

    private static let colours: [(NSColor, String)] = [(.systemRed, "Red"), (.systemOrange, "Orange"), (.systemYellow, "Yellow"), (.systemGreen, "Green"),
                                                       (.systemBlue, "Blue"), (.black, "Black"), (.white, "White")]

    /// Opens the picture at `path` for marking up.
    static func show(path: String, from fm: FileManagerWindowController) {
        DispatchQueue.global(qos: .userInitiated).async {
            let image = ImageClipboard.image(at: path)
            DispatchQueue.main.async {
                guard let image else { UI.hud("This picture could not be opened for marking up", in: fm.window); return }
                MarkupWindowController(image: image, path: path, fm: fm).present()
            }
        }
    }

    /// Opens the picture on the clipboard (a screenshot taken with ⌃⇧⌘4, a copied picture).
    static func showClipboard(from fm: FileManagerWindowController) {
        guard let found = ImageClipboard.read() else { UI.hud("There is no picture on the clipboard", in: fm.window); return }
        MarkupWindowController(image: found.image, path: nil, fm: fm).present()
    }

    init(image: CGImage, path: String?, fm: FileManagerWindowController) {
        canvas = MarkupCanvas(image: image)
        sourcePath = path
        self.fm = fm
        let images = MarkTool.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.tip) ?? NSImage() }
        tools = Segments(images: images, trackingMode: .selectOne, target: nil, action: nil)
        weights = Segments(images: [3, 5.5, 9].map(Self.dot), trackingMode: .selectOne, target: nil, action: nil)

        // As big as the picture needs, within the screen.
        let screen = (fm.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let scale = (fm.window?.screen ?? NSScreen.main)?.backingScaleFactor ?? 2
        let width = min(max(CGFloat(image.width) / scale + 40, 760), screen.width * 0.86)
        let height = min(max(CGFloat(image.height) / scale + 40 + 92, 480), screen.height * 0.86)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Mark Up" + (path.map { " — " + ($0 as NSString).lastPathComponent } ?? " — Picture from Clipboard")
        window.minSize = NSSize(width: 760, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func dot(_ diameter: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 14), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - diameter / 2, y: rect.midY - diameter / 2, width: diameter, height: diameter)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func build() {
        guard let content = window?.contentView else { return }
        tools.target = self
        tools.action = #selector(pickTool)
        for tool in MarkTool.allCases {
            tools.setToolTip(tool.tip, forSegment: tool.rawValue)
            tools.setWidth(34, forSegment: tool.rawValue)
        }
        tools.selectedSegment = MarkTool.arrow.rawValue
        weights.target = self
        weights.action = #selector(pickWeight)
        for (i, tip) in ["Thin", "Medium", "Thick"].enumerated() { weights.setToolTip(tip, forSegment: i) }
        weights.selectedSegment = 1
        swatches = Self.colours.map { Swatch($0.0, name: $0.1, target: self, action: #selector(pickColour(_:))) }
        swatches.first?.chosen = true
        let top = UI.hstack([tools, UI.hstack(swatches, spacing: 1), weights], spacing: 14)

        undoButton = UI.iconButton("arrow.uturn.backward", "Undo (⌘Z)", target: self, action: #selector(undoMark))
        redoButton = UI.iconButton("arrow.uturn.forward", "Redo (⇧⌘Z)", target: self, action: #selector(redoMark))
        let hide = KeyButton.action("Hide Private Info", target: self, action: #selector(hidePrivate))
        hide.bezelStyle = .rounded
        hide.toolTip = "Finds e-mail addresses, phone numbers and card numbers in the picture and hides them"
        hideButton = hide
        uncropButton = KeyButton.action("Remove Crop", target: self, action: #selector(removeCrop))
        uncropButton.bezelStyle = .rounded
        uncropButton.isHidden = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let save = KeyButton.action("Save a Copy", target: self, action: #selector(saveCopy))
        save.bezelStyle = .rounded
        save.toolTip = "Saves the marked-up picture as a new file. The original is left as it is. (⌘S)"
        let copy = KeyButton.action("Copy", main: true, target: self, action: #selector(copyPicture))
        copy.bezelStyle = .rounded
        copy.keyEquivalent = "\r"
        copy.toolTip = "Copies the marked-up picture, ready to paste anywhere. Nothing is saved. (⌘C)"
        let bottom = UI.hstack([undoButton, redoButton, hide, uncropButton, spacer, save, copy], spacing: 8)

        let line1 = NSBox(), line2 = NSBox()
        line1.boxType = .separator
        line2.boxType = .separator
        for v in [top, line1, canvas, line2, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 9),
            top.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            line1.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 9),
            line1.leadingAnchor.constraint(equalTo: content.leadingAnchor), line1.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: line1.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor), canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: line2.topAnchor),
            line2.leadingAnchor.constraint(equalTo: content.leadingAnchor), line2.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        canvas.changed = { [weak self] in self?.refresh() }
        refresh()
    }

    private func present() {
        Self.open.append(self)
        window?.center()
        showWindow(nil)
        window?.makeFirstResponder(canvas)
    }

    private func refresh() {
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
        uncropButton.isHidden = !canvas.hasCrop
        window?.isDocumentEdited = canvas.dirty
    }

    // MARK: Actions

    @objc private func pickTool() { if let tool = MarkTool(rawValue: tools.selectedSegment) { canvas.tool = tool } }
    #if DEBUG
    func debugPick(_ tool: MarkTool) { tools.selectedSegment = tool.rawValue; pickTool() }
    #endif
    @objc private func pickWeight() { canvas.weight = weights.selectedSegment }
    @objc private func pickColour(_ sender: Swatch) {
        for s in swatches { s.chosen = s === sender }
        canvas.color = sender.color
    }
    @objc func undoMark() { canvas.undo() }
    @objc func redoMark() { canvas.redo() }
    @objc private func removeCrop() { canvas.setCrop(nil) }

    @objc func hidePrivate() {
        hideButton.isEnabled = false
        hideButton.title = "Looking…"
        TextReader.explainWait(while: { [weak self] in self?.hideButton.isEnabled == false }) { [weak self] in
            self?.hideButton.title = "First time: about a minute…"
        }
        canvas.hidePrivate { [weak self] count in
            self?.hideButton.isEnabled = true
            self?.hideButton.title = "Hide Private Info"
            UI.hud(count == 0 ? "No e-mail addresses or numbers were found. Use the Hide tool to cover anything else."
                : "Hid \(count) \(count == 1 ? "detail" : "details"). Check the picture before you share it.", in: self?.window)
        }
    }

    /// ⌘C and the Copy button: the finished picture goes to the clipboard.
    @objc func copyPicture() {
        guard let image = canvas.flattened() else { UI.hud("The picture could not be made", in: window); return }
        ImageClipboard.put(image)
        canvas.dirty = false
        refresh()
        UI.hud("Copied. Paste it anywhere.", in: window)
    }

    /// A new file beside the original (or in the open folder, for a picture from the clipboard).
    @objc func saveCopy() {
        guard let image = canvas.flattened() else { UI.hud("The picture could not be made", in: window); return }
        let folder: String
        var name: String
        var format = "png"
        if let source = sourcePath {
            let ns = (source as NSString).lastPathComponent as NSString
            folder = (source as NSString).deletingLastPathComponent
            let ext = ns.pathExtension.lowercased()
            if ["jpg", "jpeg"].contains(ext) { format = "jpeg" } else if ["heic", "heif"].contains(ext) { format = "heic" }
            name = ns.deletingPathExtension + " marked." + ImageClipboard.fileExtension(format)
        } else {
            let tab = fm?.activeTab
            folder = tab.flatMap { $0.isVirtual ? nil : $0.path } ?? Tab.home + "/Desktop"
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            name = "Marked Up Image \(f.string(from: Date())).png"
        }
        name = uniqueName(dir: folder, name: name)
        let path = (folder as NSString).appendingPathComponent(name)
        guard let data = ImageClipboard.data(image, format: format, quality: 0.92), FileManager.default.createFile(atPath: path, contents: data) else {
            UI.hud("“\(name)” could not be saved in \((folder as NSString).lastPathComponent)", in: window)
            return
        }
        lastSaved = path
        canvas.dirty = false
        refresh()
        UI.hud("Saved “\(name)”", in: window)
        if let fm, fm.activeTab.path == folder { fm.operationFinished(select: [name]) }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard canvas.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Close without copying or saving?"
        alert.informativeText = "What you drew has not been copied or saved, and will be lost."
        alert.addButton(withTitle: "Copy and Close")
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.copyPicture() }
            if response != .alertThirdButtonReturn { self?.canvas.dirty = false; sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}

extension MarkupCanvas {
    private var controller: MarkupWindowController? { window?.windowController as? MarkupWindowController }

    /// ⌘Z, ⇧⌘Z and ⌘S belong to this window while it is in front.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, event.modifierFlags.contains(.command), !(window?.firstResponder is NSTextView) else {
            return super.performKeyEquivalent(with: event)
        }
        switch (event.charactersIgnoringModifiers?.lowercased(), event.modifierFlags.contains(.shift)) {
        case ("z", false): undo(); return true
        case ("z", true): redo(); return true
        case ("s", false): controller?.saveCopy(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    /// Edit → Copy.
    @objc func copy(_ sender: Any?) { controller?.copyPicture() }
}
