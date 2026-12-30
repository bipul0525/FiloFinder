import AppKit

/// Toolbar button for copies and moves under way: a ring that fills as
/// they progress. Click for the list.
final class TransfersButton: NSButton {
    var fraction: Double = 0 {
        didSet { needsDisplay = true }
    }
    /// The arrow points up: the files are here, and on their way to the cloud.
    var isUploading = false {
        didSet { if isUploading != oldValue { needsDisplay = true } }
    }

    init(target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        toolTip = "Copies and moves"
        setAccessibilityLabel("Copies and moves")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 26), heightAnchor.constraint(equalToConstant: 24)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let side: CGFloat = 17
        let r = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let track = NSBezierPath(ovalIn: r)
        track.lineWidth = 2
        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: r.midX, y: r.midY), radius: side / 2, startAngle: 90,
                      endAngle: 90 - 360 * CGFloat(max(0.03, min(1, fraction))), clockwise: true)
        arc.lineWidth = 2
        arc.lineCapStyle = .round
        AppTheme.gauge.setStroke()
        arc.stroke()
        // A small arrow in the middle says what the ring is about.
        let config = NSImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)
        if let arrow = NSImage(systemSymbolName: isUploading ? "arrow.up" : "arrow.down", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let tinted = NSImage(size: arrow.size, flipped: false) { rect in
                arrow.draw(in: rect)
                NSColor.secondaryLabelColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: r.midX - arrow.size.width / 2, y: r.midY - arrow.size.height / 2, width: arrow.size.width, height: arrow.size.height))
        }
    }
}

/// One copy or move in the list.
final class TransferRow: NSView {
    let job: TransferJob
    private let title = UI.label("", size: 12, weight: .medium, color: .labelColor)
    private let detail = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let bar = UsageBar()
    private lazy var pause = UI.iconButton("pause.fill", "Pause", target: self, action: #selector(togglePause), size: 24)
    private lazy var stop = UI.iconButton("xmark", "Cancel", target: self, action: #selector(cancel), size: 24)
    private let mark = NSImageView()

    init(job: TransferJob) {
        self.job = job
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        detail.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        detail.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        bar.translatesAutoresizingMaskIntoConstraints = false
        mark.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        mark.translatesAutoresizingMaskIntoConstraints = false
        pause.isBordered = false
        stop.isBordered = false
        let text = NSStackView(views: [title, bar, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        // The marks stand in one line at the right.
        text.setHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([text, mark, pause, stop], spacing: 6)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            bar.widthAnchor.constraint(equalTo: text.widthAnchor),
            bar.heightAnchor.constraint(equalToConstant: 5),
            title.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        title.stringValue = job.title
        detail.stringValue = job.detail
        detail.isHidden = detail.stringValue.isEmpty
        let active = job.isActive
        bar.isHidden = !active
        bar.parts = [(CGFloat(job.fraction), job.state == .paused ? NSColor.systemGray : AppTheme.gauge)]
        pause.isHidden = !(job.state == .running || job.state == .paused)
        pause.image = NSImage(systemSymbolName: job.state == .paused ? "play.fill" : "pause.fill", accessibilityDescription: nil)
        pause.toolTip = job.state == .paused ? "Resume" : "Pause"
        stop.isHidden = !active
        mark.isHidden = active
        switch job.state {
        case .done:
            mark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")
            mark.contentTintColor = .systemGreen
        case .failed:
            mark.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Some items failed")
            mark.contentTintColor = .systemOrange
        default:
            mark.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Cancelled")
            mark.contentTintColor = .secondaryLabelColor
        }
    }

    @objc private func togglePause() { Transfers.shared.setPaused(job, job.state != .paused) }
    @objc private func cancel() { Transfers.shared.cancel(job) }
}

/// Files that Google Drive, Dropbox and the like are sending, once they are in their folder. There is
/// nothing to pause or stop here: that app does the work.
final class UploadRow: NSView {
    let batch: UploadWatch.Batch
    private let title: NSTextField

    init(_ batch: UploadWatch.Batch) {
        self.batch = batch
        title = UI.label(batch.title, size: 12, weight: .medium, color: .labelColor)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let detail = UI.label(batch.detail, size: 10.5, color: .secondaryLabelColor)
        detail.maximumNumberOfLines = 3
        detail.lineBreakMode = .byWordWrapping
        detail.cell?.wraps = true
        detail.preferredMaxLayoutWidth = 310
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let bar = UsageBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.parts = [(CGFloat(batch.fraction), AppTheme.gauge)]
        bar.isHidden = batch.left == 0 || batch.total == 1
        let state: CloudSync.State = batch.left == 0 ? .uploaded : batch.problem.map { .failed($0) } ?? .uploading
        let look = CloudBadge.look(state, place: batch.place)
        let mark = NSImageView(image: CloudBadge.image(look.symbol, size: 14) ?? NSImage())
        mark.contentTintColor = batch.left == 0 ? .systemGreen : look.tint
        mark.toolTip = look.words
        mark.setContentHuggingPriority(.required, for: .horizontal)
        mark.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = NSStackView(views: [title, bar, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        // The marks stand in one line at the right.
        text.setHuggingPriority(.init(1), for: .horizontal)
        let row = UI.hstack([text, mark], spacing: 8)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            bar.widthAnchor.constraint(equalTo: text.widthAnchor), bar.heightAnchor.constraint(equalToConstant: 5),
            title.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The list behind the toolbar's transfers button.
final class TransfersPopover: NSViewController {
    private let stack = NSStackView()
    private var rows: [TransferRow] = []
    private var observer: NSObjectProtocol?, uploads: NSObjectProtocol?
    private let clear = NSButton(title: "Clear Finished", target: nil, action: nil)

    override func loadView() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        clear.controlSize = .small
        clear.bezelStyle = .rounded
        clear.target = self
        clear.action = #selector(clearFinished)
        clear.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        root.addSubview(clear)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 380),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            clear.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4),
            clear.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            clear.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        rebuild()
        observer = NotificationCenter.default.addObserver(forName: Transfers.changed, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
        uploads = NotificationCenter.default.addObserver(forName: UploadWatch.changed, object: nil, queue: .main) { [weak self] _ in self?.rebuild() }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let uploads { NotificationCenter.default.removeObserver(uploads) }
        observer = nil
        uploads = nil
    }

    private func update() {
        let jobs = Transfers.shared.jobs
        if jobs.map(\.id) != rows.map(\.job.id) { rebuild() } else { rows.forEach { $0.refresh() } }
        clear.isHidden = nothingFinished
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        // Newest first.
        rows = Transfers.shared.jobs.reversed().map(TransferRow.init)
        let sent = UploadWatch.shared.batches.reversed().map(UploadRow.init)
        for (i, row) in (sent as [NSView] + rows).enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if rows.isEmpty, sent.isEmpty {
            let none = UI.label("No copies or moves", size: 12)
            stack.addArrangedSubview(none)
            stack.setCustomSpacing(10, after: none)
        }
        rows = rows.reversed() // same order as Transfers.shared.jobs
        clear.isHidden = nothingFinished
    }

    private var nothingFinished: Bool { Transfers.shared.jobs.allSatisfy(\.isActive) && UploadWatch.shared.batches.allSatisfy { $0.left > 0 } }

    @objc private func clearFinished() {
        Transfers.shared.clearFinished()
        UploadWatch.shared.clearFinished()
        if Transfers.shared.jobs.isEmpty, UploadWatch.shared.batches.isEmpty { dismiss(nil) }
    }
}
