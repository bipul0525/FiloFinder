import AppKit

/// Says what is being done to files right now, where it is seen: over the foot of the file area.
/// Every job that takes longer than a blink shows here, with how far it is and a way to stop it;
/// what went to the Trash can be put back from here for a few seconds.
final class WorkCard: NSVisualEffectView {
    /// A job that is over sooner than this only says that it is done: nothing flashes.
    static let showAfter: TimeInterval = 0.2
    static let stayAfter: TimeInterval = 6

    private unowned let fm: FileManagerWindowController
    private let glyph = WorkGlyph()
    private let title = UI.label("", size: 12.5, weight: .semibold, color: .labelColor)
    private let detail = UI.label("", size: 11)
    private let bar = WorkBar()
    private lazy var pause = KeyButton("", symbol: "pause.fill", tip: "Pause", height: 26, width: 28, target: self, action: #selector(togglePause))
    private lazy var resume = KeyButton("", symbol: "play.fill", tip: "Resume", height: 26, width: 28, target: self, action: #selector(togglePause))
    private lazy var stop = KeyButton("Cancel", symbol: nil, tip: "Stop here. What is done stays done.", height: 26, target: self, action: #selector(cancel))
    private lazy var undo = KeyButton("Undo", symbol: "arrow.uturn.backward", tip: "Put it back (⌘Z)", height: 26, target: self, action: #selector(undoIt))
    private var timer: Timer?
    private var leave: Timer?
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var observer: NSObjectProtocol?
    private var transfersSince: CFTimeInterval = 0
    private(set) var ending: WorkList.Ending?
    /// Its distance from the foot, set by the window: it stands clear of the copied-picture card.
    var foot: NSLayoutConstraint?
    var isOut: Bool { !isHidden && alphaValue > 0 && !leaving }
    private var leaving = false

    init(fm: FileManagerWindowController) {
        self.fm = fm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        let plate = GlassPane.add(to: self)
        plate.radius = 18
        plate.filoOnly = true

        title.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingMiddle
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for l in [title, detail] {
            l.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            l.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        let words = NSStackView(views: [title, bar, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 5
        for v in [title, bar, detail] as [NSView] { v.widthAnchor.constraint(equalTo: words.widthAnchor).isActive = true }
        for b in [stop, undo] {
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        let row = NSStackView(views: [glyph, words, pause, resume, stop, undo])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.setCustomSpacing(12, after: glyph)
        row.setCustomSpacing(14, after: words)
        row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let wide = widthAnchor.constraint(equalToConstant: 420)
        wide.priority = .init(700)
        NSLayoutConstraint.activate([
            wide, heightAnchor.constraint(equalToConstant: 68),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("What is being done")
        fm.work.onChange = { [weak self] in self?.update() }
        fm.work.onEnd = { [weak self] work, ending in self?.ended(work, ending) }
        observer = NotificationCenter.default.addObserver(forName: Transfers.changed, object: nil, queue: .main) { [weak self] _ in self?.update() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(AppTheme.isFilo ? 0 : 0.16).cgColor
    }

    // MARK: What it shows

    private var transfer: TransferJob? { Transfers.shared.active.first }

    private func update() {
        let work = fm.work.active.first
        let job = work == nil ? transfer : nil
        if job != nil { if transfersSince == 0 { transfersSince = CACurrentMediaTime() } } else { transfersSince = 0 }
        guard work != nil || job != nil else {
            timer?.invalidate()
            timer = nil
            if ending == nil { goAway() }
            return
        }
        if timer == nil {
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.update() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        guard CACurrentMediaTime() - (work?.began ?? transfersSince) >= Self.showAfter else { return }
        ending = nil
        leave?.invalidate()
        let waiting = fm.work.active.count + Transfers.shared.active.count - 1
        var line = work?.detail ?? job?.detail ?? ""
        if waiting > 0 { line += (line.isEmpty ? "" : " · ") + "\(waiting) more after this" }
        title.stringValue = work?.title ?? job?.title ?? ""
        detail.stringValue = line
        detail.isHidden = line.isEmpty
        bar.isHidden = false
        bar.fraction = work != nil ? work?.fraction : job.flatMap { $0.bytes > 0 ? $0.fraction : nil }
        bar.isStill = job?.state == .paused
        pause.isHidden = job == nil || job?.state == .paused
        resume.isHidden = job?.state != .paused
        stop.isHidden = !(job != nil || work?.control != nil)
        stop.isEnabled = !(work?.isCancelled ?? job?.control.isCancelled() ?? false)
        undo.isHidden = true
        glyph.show(work?.kind ?? .other, moving: job != nil, file: work?.files.first ?? job?.items.first?.source, running: job?.state != .paused)
        comeOut()
    }

    private func ended(_ work: Work, _ ending: WorkList.Ending?) {
        self.ending = nil
        guard let ending else { return }
        // Short and nothing to undo: the usual message is enough.
        guard ending.undo || isOut else { UI.hud(ending.text, in: fm.window); return }
        self.ending = ending
        title.stringValue = ending.text
        detail.stringValue = ending.undo ? "Undo brings it back" : ""
        detail.isHidden = detail.stringValue.isEmpty
        bar.isHidden = true
        pause.isHidden = true
        resume.isHidden = true
        stop.isHidden = true
        undo.isHidden = !ending.undo
        glyph.finish(ending.kind, stopped: ending.stopped)
        comeOut()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: ending.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        leaveLater()
    }

    // MARK: Coming and going

    private func comeOut() {
        let clear = fm.clipboardCard.isHidden || fm.clipboardCard.isChip
        foot?.constant = clear ? -40 : -110
        guard isHidden || leaving else { return }
        leaving = false
        isHidden = false
        superview?.layoutSubtreeIfNeeded()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { alphaValue = 1; return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = 1 }
        let rise = CASpringAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -26
        rise.toValue = 0
        rise.damping = 17
        rise.stiffness = 260
        rise.duration = rise.settlingDuration
        layer?.add(rise, forKey: "rise")
    }

    private func leaveLater() {
        leave?.invalidate()
        guard ending != nil, !hovering else { return }
        let t = Timer(timeInterval: ending?.undo == true ? Self.stayAfter : 2.4, repeats: false) { [weak self] _ in
            self?.ending = nil
            self?.goAway()
        }
        RunLoop.main.add(t, forMode: .common)
        leave = t
    }

    private func goAway() {
        guard !isHidden, !leaving else { return }
        leaving = true
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; animator().alphaValue = 0 }, completionHandler: { [weak self] in
            guard let self, self.leaving else { return }
            self.leaving = false
            self.isHidden = true
            self.glyph.rest()
        })
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    // It does not leave from under the pointer.
    override func mouseEntered(with event: NSEvent) { hovering = true; leave?.invalidate() }
    override func mouseExited(with event: NSEvent) { hovering = false; leaveLater() }
    /// A click on the card is not a click on the files under it.
    override func mouseDown(with event: NSEvent) {}

    // MARK: Buttons

    @objc private func togglePause() {
        if let job = transfer { Transfers.shared.setPaused(job, job.state != .paused) }
    }

    @objc func cancel() {
        if let work = fm.work.active.first { work.control?.cancel() } else if let job = transfer { Transfers.shared.cancel(job) }
        update()
    }

    @objc func undoIt() {
        guard ending?.undo == true else { return }
        ending = nil
        leave?.invalidate()
        goAway()
        fm.ops.undo()
    }

    #if DEBUG
    var debugText: (title: String, detail: String) { (title.stringValue, detail.isHidden ? "" : detail.stringValue) }
    var debugFraction: Double? { bar.isHidden ? nil : bar.fraction }
    var debugKeys: [String] { [("Pause", pause), ("Resume", resume), ("Cancel", stop), ("Undo", undo)].filter { !$0.1.isHidden }.map(\.0) }
    #endif
}

/// The bar: filled as far as the job is, with a light running along it so it never looks stuck,
/// even while one very large file takes its time. Not known how far: a piece runs to and fro.
final class WorkBar: NSView {
    private let fill = CALayer()
    private let shine = CAGradientLayer()
    var fraction: Double? { didSet { if fraction != oldValue { place() } } }
    /// Paused: grey, and nothing moves.
    var isStill = false { didSet { if isStill != oldValue { place(); run() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        fill.masksToBounds = true
        fill.anchorPoint = .zero
        shine.startPoint = CGPoint(x: 0, y: 0.5)
        shine.endPoint = CGPoint(x: 1, y: 0.5)
        shine.colors = [0, 0.55, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
        layer?.addSublayer(fill)
        fill.addSublayer(shine)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
        fill.cornerRadius = bounds.height / 2
        fill.backgroundColor = (isStill ? NSColor.systemGray : AppTheme.gauge).cgColor
    }

    override func layout() {
        super.layout()
        place()
        run()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); run() }
    override func viewDidUnhide() { super.viewDidUnhide(); run() }

    private var wasKnown = true
    private func place() {
        setAccessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "Under way")
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        let part = fraction.map { max(0.03, min(1, $0)) } ?? 0.32
        fill.bounds = CGRect(x: 0, y: 0, width: bounds.width * part, height: bounds.height)
        fill.position = .zero
        CATransaction.commit()
        needsDisplay = true
        if (fraction != nil) != wasKnown { wasKnown = fraction != nil; run() }
    }

    private func run() {
        fill.removeAnimation(forKey: "sweep")
        shine.removeAnimation(forKey: "shine")
        shine.isHidden = isStill
        guard bounds.width > 0, window != nil, !isStill, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { shine.isHidden = true; return }
        if fraction == nil {
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = 0
            sweep.toValue = bounds.width * 0.68
            sweep.duration = 0.9
            sweep.autoreverses = true
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fill.add(sweep, forKey: "sweep")
        }
        let w: CGFloat = 90
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shine.frame = CGRect(x: -w, y: 0, width: w, height: bounds.height)
        CATransaction.commit()
        let glide = CABasicAnimation(keyPath: "position.x")
        glide.fromValue = -w / 2
        glide.toValue = bounds.width + w / 2
        glide.duration = 1.5
        glide.repeatCount = .infinity
        shine.add(glide, forKey: "shine")
    }
}

/// The picture on the card: the file itself dropping into the Trash (or the zip, or the folder),
/// over and over while it goes on, and a tick when it is through. What is put back comes out again.
final class WorkGlyph: NSView {
    private let clip = CALayer()
    private let file = CALayer()
    private let target = CALayer()
    private var shown = ""

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 44), heightAnchor.constraint(equalToConstant: 46)])
        setContentHuggingPriority(.required, for: .horizontal)
        clip.frame = CGRect(x: 0, y: 14, width: 44, height: 32)
        clip.masksToBounds = true
        file.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        file.contentsGravity = .resizeAspect
        file.position = CGPoint(x: 22, y: 20)
        target.contentsGravity = .center
        target.frame = CGRect(x: 0, y: 0, width: 44, height: 26)
        layer?.addSublayer(clip)
        clip.addSublayer(file)
        layer?.addSublayer(target)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func symbol(_ name: String, _ size: CGFloat, _ colors: NSColor...) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold).applying(.init(paletteColors: colors)))
    }

    private func set(_ layer: CALayer, _ image: NSImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = image.map { $0.layerContents(forContentsScale: scale) }
        CATransaction.commit()
    }

    func show(_ kind: Work.Kind, moving: Bool, file path: String?, running: Bool) {
        let key = "\(kind)|\(moving)|\(path ?? "")|\(running)|\(AppTheme.chosen.rawValue)|\(effectiveAppearance.name.rawValue)"
        guard key != shown else { return }
        shown = key
        let name = switch kind {
        case .trash: "trash.fill"
        case .delete: "xmark.bin.fill"
        case .zip: "archivebox.fill"
        case .unzip: "shippingbox.fill"
        case .back: "folder.fill"
        case .other: moving ? "folder.fill" : "gearshape.fill"
        }
        layer?.removeAllAnimations()
        target.removeAllAnimations()
        effectiveAppearance.performAsCurrentDrawingAppearance { set(target, symbol(name, 21, .labelColor)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.frame = CGRect(x: 0, y: 0, width: 44, height: 26)
        file.isHidden = false
        CATransaction.commit()
        set(file, path.map { NSWorkspace.shared.icon(forFile: $0) } ?? symbol("doc.fill", 15, .secondaryLabelColor))
        file.removeAllAnimations()
        guard running, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // What is put back, or unpacked, comes out instead of going in.
        let out = kind == .unzip || kind == .back
        func way(_ v: [NSNumber]) -> [NSNumber] { out ? v.reversed() : v }
        func times(_ t: [NSNumber]) -> [NSNumber] { out ? t.reversed().map { NSNumber(value: 1 - $0.doubleValue) } : t }
        let fall = CAKeyframeAnimation(keyPath: "position.y")
        fall.values = way([34, 22, 20, -10])
        fall.keyTimes = times([0, 0.3, 0.45, 1])
        fall.timingFunctions = [.init(name: .easeOut), .init(name: .linear), .init(name: .easeIn)]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = way([0, 1, 1, 0.9])
        fade.keyTimes = times([0, 0.2, 0.8, 1])
        let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
        shrink.values = way([1, 1, 0.7])
        shrink.keyTimes = times([0, 0.45, 1])
        let all = CAAnimationGroup()
        all.animations = [fall, fade, shrink]
        all.duration = 1.05
        all.repeatCount = .infinity
        file.add(all, forKey: "drop")
        // The target gives a little each time something lands in it.
        if !out {
            let give = CAKeyframeAnimation(keyPath: "transform.scale.y")
            give.values = [1, 1, 0.9, 1.04, 1]
            give.keyTimes = [0, 0.02, 0.1, 0.22, 0.34]
            give.duration = 1.05
            give.repeatCount = .infinity
            target.add(give, forKey: "give")
        }
    }

    func finish(_ kind: Work.Kind, stopped: Bool) {
        shown = ""
        file.removeAllAnimations()
        target.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        file.isHidden = true
        target.frame = bounds.isEmpty ? CGRect(x: 0, y: 0, width: 44, height: 46) : bounds
        CATransaction.commit()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            set(target, symbol(stopped ? "stop.circle.fill" : "checkmark.circle.fill", 27, .white, stopped ? .systemGray : AppTheme.isStyled ? AppTheme.accent : .systemGreen))
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.4
        pop.toValue = 1
        pop.damping = 11
        pop.stiffness = 300
        pop.duration = pop.settlingDuration
        target.add(pop, forKey: "pop")
    }

    /// Off screen: nothing keeps running.
    func rest() {
        shown = ""
        file.removeAllAnimations()
        target.removeAllAnimations()
    }
}
