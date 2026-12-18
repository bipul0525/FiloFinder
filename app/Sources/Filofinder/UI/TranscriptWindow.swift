import AppKit

/// The Transcript window: pick the language spoken, and what is said in a
/// video or recording appears as text, to copy or to save as subtitles.
final class TranscriptWindowController: NSWindowController, NSWindowDelegate {
    private(set) static var open: [TranscriptWindowController] = []

    private let path: String
    private weak var fm: FileManagerWindowController?
    private let languagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let startButton = NSButton(title: "Transcribe", target: nil, action: nil)
    private let status = UI.label("", size: 11.5, color: .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private let text = NSTextView()
    private let times = NSButton(checkboxWithTitle: "Show times", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let saveText = NSButton(title: "Save as Text", target: nil, action: nil)
    private let saveSubs = NSButton(title: "Save Subtitles", target: nil, action: nil)
    private var languages: [Transcription.Language] = []
    private var task: Task<Void, Never>?
    private(set) var lines: [TranscriptLine] = []
    private(set) var running = false
    /// What went wrong last, if anything (tests).
    private(set) var lastError: String?
    private(set) var lastSaved: String?

    static func show(path: String, from fm: FileManagerWindowController) {
        guard Transcription.isAvailable else {
            UI.hud("Transcribing needs macOS 26 or later", in: fm.window)
            return
        }
        if let existing = open.first(where: { $0.path == path }) { existing.window?.makeKeyAndOrderFront(nil); return }
        let controller = TranscriptWindowController(path: path, fm: fm)
        open.append(controller)
        controller.window?.center()
        controller.showWindow(nil)
    }

    init(path: String, fm: FileManagerWindowController) {
        self.path = path
        self.fm = fm
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Transcript — " + (path as NSString).lastPathComponent
        window.minSize = NSSize(width: 520, height: 320)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        Task { @MainActor [weak self] in
            let all = await Transcription.languages()
            self?.fill(all)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        let spoken = UI.label("Language spoken:", size: 13, color: .labelColor)
        languagePopup.addItem(withTitle: "Loading…")
        languagePopup.isEnabled = false
        languagePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        startButton.target = self
        startButton.action = #selector(startOrStop)
        startButton.bezelStyle = .rounded
        startButton.isEnabled = false
        let top = UI.hstack([spoken, languagePopup, startButton], spacing: 8)

        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .small
        bar.isHidden = true
        status.lineBreakMode = .byTruncatingTail
        status.stringValue = "Everything is done on this Mac. Nothing is sent anywhere."

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        text.isEditable = false
        text.isSelectable = true
        text.font = .systemFont(ofSize: 14)
        text.textContainerInset = NSSize(width: 14, height: 12)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("Transcript")
        scroll.documentView = text

        times.target = self
        times.action = #selector(timesChanged)
        for (button, action) in [(copyButton, #selector(copyAll)), (saveText, #selector(saveAsText)), (saveSubs, #selector(saveSubtitles))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.isEnabled = false
        }
        copyButton.keyEquivalent = "\r"
        saveSubs.toolTip = "Saves a .srt file beside the video. Most players show it as captions."
        saveText.toolTip = "Saves a .txt file beside the original"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = UI.hstack([times, spacer, saveSubs, saveText, copyButton], spacing: 8)

        let line1 = NSBox(), line2 = NSBox()
        line1.boxType = .separator
        line2.boxType = .separator
        for v in [top, status, bar, line1, scroll, line2, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            status.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 9),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(lessThanOrEqualTo: bar.leadingAnchor, constant: -12),
            bar.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.widthAnchor.constraint(equalToConstant: 160),
            line1.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            line1.leadingAnchor.constraint(equalTo: content.leadingAnchor), line1.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line1.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line2.topAnchor),
            line2.leadingAnchor.constraint(equalTo: content.leadingAnchor), line2.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line2.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    private func fill(_ all: [Transcription.Language]) {
        languages = all
        languagePopup.removeAllItems()
        guard !all.isEmpty else {
            languagePopup.addItem(withTitle: "No languages")
            status.stringValue = "This Mac has no languages to transcribe in."
            return
        }
        languagePopup.addItems(withTitles: all.map(\.name))
        if let first = Transcription.preferred(among: all), let i = all.firstIndex(of: first) { languagePopup.selectItem(at: i) }
        languagePopup.isEnabled = true
        startButton.isEnabled = true
        startButton.keyEquivalent = "\r"
        copyButton.keyEquivalent = ""
    }

    // MARK: Listening

    @objc private func startOrStop() {
        if running { task?.cancel(); return }
        guard languages.indices.contains(languagePopup.indexOfSelectedItem) else { return }
        start(languages[languagePopup.indexOfSelectedItem])
    }

    func start(_ language: Transcription.Language) {
        guard !running else { return }
        Transcription.remember(language)
        running = true
        lastError = nil
        lines = []
        showText()
        startButton.title = "Stop"
        languagePopup.isEnabled = false
        bar.isHidden = false
        bar.doubleValue = 0
        status.stringValue = "Getting ready…"
        let path = self.path
        task = Task { [weak self] in
            var failure: String?
            do {
                try await Transcription.run(path: path, language: language, stage: { stage in
                    DispatchQueue.main.async { self?.show(stage, language) }
                }, line: { new in
                    DispatchQueue.main.async { self?.lines += new; self?.showText(follow: true) }
                })
            } catch is CancellationError {
                failure = ""
            } catch {
                failure = Task.isCancelled ? "" : error.localizedDescription
            }
            let said = failure
            await MainActor.run { self?.finished(said) }
        }
    }

    private func show(_ stage: Transcription.Stage, _ language: Transcription.Language) {
        guard running else { return }
        switch stage {
        case .preparing:
            status.stringValue = "Getting ready…"
        case .downloading(let done):
            status.stringValue = "Downloading \(language.name) from Apple (first time only)…"
            bar.doubleValue = done
        case .listening(let done):
            status.stringValue = "Listening… \(Int(done * 100))%"
            bar.doubleValue = done
        }
    }

    /// `failure` is nil when it finished, empty when it was stopped.
    private func finished(_ failure: String?) {
        running = false
        task = nil
        startButton.title = "Transcribe Again"
        languagePopup.isEnabled = true
        bar.isHidden = true
        if let failure, !failure.isEmpty {
            lastError = failure
            status.stringValue = failure
        } else if lines.isEmpty {
            status.stringValue = failure == nil ? "No speech was found in this language. Try another language." : "Stopped."
        } else {
            let words = lines.reduce(0) { $0 + $1.text.split(separator: " ").count }
            status.stringValue = (failure == nil ? "Done" : "Stopped") + " · \(words.formatted()) words"
            startButton.keyEquivalent = ""
            copyButton.keyEquivalent = "\r"
        }
        showText()
    }

    @objc private func timesChanged() { showText(follow: false) }
    private func showText() { showText(follow: false) }

    private func showText(follow: Bool) {
        text.string = times.state == .on ? Transcription.timed(lines) : Transcription.plain(lines)
        if follow { text.scrollToEndOfDocument(nil) }
        for b in [copyButton, saveText, saveSubs] { b.isEnabled = !lines.isEmpty }
    }

    // MARK: Taking it away

    @objc func copyAll() {
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.string, forType: .string)
        UI.hud("Transcript copied", in: window)
    }

    @objc func saveAsText() { save(text.string + "\n", ext: "txt") }
    @objc func saveSubtitles() { save(Transcription.srt(lines), ext: "srt") }

    private func save(_ contents: String, ext: String) {
        guard !lines.isEmpty else { return }
        let folder = (path as NSString).deletingLastPathComponent
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = uniqueName(dir: folder, name: stem + "." + ext)
        let dest = (folder as NSString).appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: dest, contents: Data(contents.utf8)) else {
            UI.hud("“\(name)” could not be saved beside the original", in: window)
            return
        }
        lastSaved = dest
        UI.hud("Saved “\(name)” beside the original", in: window)
        if let fm, fm.activeTab.path == folder { fm.operationFinished(select: [name]) }
    }

    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        Self.open.removeAll { $0 === self }
    }
}
