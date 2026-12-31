import AppKit

/// What FiloFinder is, who made it, and a box to write to them without saying who you are.
/// Opened by the ⓘ beside the version in the sidebar and from the app menu.
final class AboutWindow: NSObject, NSWindowDelegate, NSTextViewDelegate {
    static let shared = AboutWindow()

    static let home = URL(string: "https://filofinder.bipul.site/")!
    static let source = URL(string: "https://github.com/bipul0525/FiloFinder")!
    static let maker = URL(string: "https://bipul.site/")!

    private var window: NSWindow?
    private let words = NSTextView()
    private let hint = UI.label("What do you use it for? What broke? What is missing?", size: 12.5, color: .tertiaryLabelColor)
    private let reach = NSTextField()
    private let status = UI.label("", size: 11.5)
    private lazy var send = KeyButton("Send Anonymously", symbol: "paperplane", tip: "Send it to Bipul (⌘↩)", role: .main, height: 30, target: self, action: #selector(sendIt))
    private var sending = false
    private var themes: NSObjectProtocol?

    /// The same window, with the message box ready to type in.
    @objc func write(_ sender: Any?) {
        show(sender)
        window?.makeFirstResponder(words)
    }

    @objc func show(_ sender: Any?) {
        if window == nil { build() }
        guard let window else { return }
        window.appearance = AppTheme.appearance
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    /// Words not sent yet stay in the box; a "Sent" from last time does not.
    func windowWillClose(_ notification: Notification) { if !sending { say(nil) } }

    // MARK: Layout

    private static let width: CGFloat = 380

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        w.title = "About FiloFinder"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }

        let logo = NSImageView(image: NSApp.applicationIconImage ?? Brand.mark(size: 76))
        logo.imageScaling = .scaleProportionallyUpOrDown
        let name = UI.label("FiloFinder", size: 20, weight: .semibold, color: .labelColor)
        let version = UI.label("Version \(BuildInfo.version)" + (BuildInfo.localBuild == nil ? "" : " · Local build"), size: 11.5)
        version.toolTip = BuildInfo.tip
        version.isSelectable = true

        func text(_ s: String, _ size: CGFloat, _ color: NSColor) -> NSTextField {
            let l = UI.label(s, size: size, color: color)
            l.lineBreakMode = .byWordWrapping
            l.maximumNumberOfLines = 0
            l.preferredMaxLayoutWidth = Self.width - 48
            return l
        }
        let about = text("A file manager for the Mac that finds things at once, shows where your space went, and helps you get it back. Free for everyone, at home and at work.", 12.5, .labelColor)
        about.alignment = .center
        let who = text("Made by Bipul Nath, as a side project.", 12.5, .secondaryLabelColor)
        who.alignment = .center
        let links = UI.hstack([
            KeyButton("Website", symbol: "safari", tip: "filofinder.bipul.site", height: 28, target: self, action: #selector(openHome)),
            KeyButton("Source Code", symbol: "chevron.left.forwardslash.chevron.right", tip: "github.com/bipul0525/FiloFinder", height: 28, target: self, action: #selector(openSource)),
            KeyButton("My Portfolio", symbol: "person", tip: "bipul.site: who I am and what else I made", height: 28, target: self, action: #selector(openMaker)),
        ], spacing: 8)
        for b in links.arrangedSubviews { b.setContentCompressionResistancePriority(.required, for: .horizontal) }

        let line = NSBox()
        line.boxType = .separator
        let head = UI.label("Tell me anything, anonymously", size: 14, weight: .semibold, color: .labelColor)

        words.isRichText = false
        words.allowsUndo = true
        words.font = .systemFont(ofSize: 12.5)
        words.textColor = .labelColor
        words.drawsBackground = false
        words.textContainerInset = NSSize(width: 5, height: 7)
        words.delegate = self
        words.isVerticallyResizable = true
        words.autoresizingMask = [.width]
        words.textContainer?.widthTracksTextView = true
        words.setAccessibilityLabel("Your message")
        let scroll = NSScrollView()
        scroll.documentView = words
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let box = Field()
        for v in [scroll, hint] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v) }
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 92),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 2), scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -2),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 1), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
            hint.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12), hint.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
        ])
        reach.placeholderAttributedString = NSAttributedString(string: "Email or Telegram, if you would like an answer",
                                                               attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: NSFont.systemFont(ofSize: 12.5)])
        reach.font = .systemFont(ofSize: 12.5)
        reach.isBordered = false
        reach.drawsBackground = false
        reach.focusRingType = .none
        reach.target = self
        reach.action = #selector(sendIt)
        reach.setAccessibilityLabel("How to reach you, optional")
        reach.translatesAutoresizingMaskIntoConstraints = false
        NotificationCenter.default.addObserver(self, selector: #selector(typed), name: NSControl.textDidChangeNotification, object: reach)
        let reachBox = Field()
        reachBox.addSubview(reach)
        NSLayoutConstraint.activate([
            reachBox.heightAnchor.constraint(equalToConstant: 30), reach.centerYAnchor.constraint(equalTo: reachBox.centerYAnchor),
            reach.leadingAnchor.constraint(equalTo: reachBox.leadingAnchor, constant: 10), reach.trailingAnchor.constraint(equalTo: reachBox.trailingAnchor, constant: -10),
        ])
        send.keyEquivalent = "\r"
        send.keyEquivalentModifierMask = .command
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        send.setContentHuggingPriority(.required, for: .horizontal)
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 2
        status.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        status.setContentHuggingPriority(.init(1), for: .horizontal)
        let foot = UI.hstack([status, send], spacing: 12)
        let terms = NSButton(title: "License and credits", target: self, action: #selector(openTerms))
        terms.isBordered = false
        terms.attributedTitle = NSAttributedString(string: terms.title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                                                                      .underlineStyle: NSUnderlineStyle.single.rawValue])
        terms.toolTip = "What you may do with FiloFinder, and the libraries it is built with"
        let small = text("No name, no account. It goes straight to my Telegram, with FiloFinder’s version and your country.", 11, .tertiaryLabelColor)

        let stack = NSStackView(views: [logo, name, version, about, who, head, box, reachBox, foot, small, line, links, terms])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 24, bottom: 20, right: 24)
        stack.setCustomSpacing(4, after: logo)
        stack.setCustomSpacing(1, after: name)
        stack.setCustomSpacing(14, after: version)
        stack.setCustomSpacing(20, after: who)
        stack.setCustomSpacing(16, after: small)
        stack.setCustomSpacing(16, after: line)
        stack.setCustomSpacing(12, after: links)
        stack.setCustomSpacing(12, after: reachBox)
        stack.setCustomSpacing(12, after: foot)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let back = NSVisualEffectView()
        AppTheme.surface(back, material: .windowBackground)
        back.state = .active
        back.addSubview(stack)
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 76), logo.heightAnchor.constraint(equalToConstant: 76),
            back.widthAnchor.constraint(equalToConstant: Self.width),
            stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        ])
        for v in [line, head, box, reachBox, foot, small] as [NSView] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true }
        w.contentView = back
        w.setContentSize(back.fittingSize)
        w.initialFirstResponder = words
        window = w
        themes = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.window?.appearance = AppTheme.appearance }
        typed()
    }

    /// A quiet well to type in; Filo outlines it in ink like its other controls.
    private final class Field: NSView {
        private var observer: NSObjectProtocol?
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false
            observer = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in self?.needsDisplay = true }
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = AppTheme.isStyled ? 12 : 8
            layer?.backgroundColor = (AppTheme.isFilo ? Filo.white : NSColor.labelColor.withAlphaComponent(0.05)).cgColor
            layer?.borderWidth = AppTheme.isFilo ? 1.6 : 1
            layer?.borderColor = (AppTheme.isFilo ? Filo.ink : NSColor.labelColor.withAlphaComponent(0.12)).cgColor
        }
    }

    // MARK: Links

    @objc private func openHome() { NSWorkspace.shared.open(Self.home) }
    @objc private func openSource() { NSWorkspace.shared.open(Self.source) }
    /// The license and the notices of the libraries, in one file inside the app.
    static var terms: URL? { Bundle.main.url(forResource: "License and credits", withExtension: "txt") }
    @objc private func openTerms() {
        if let file = Self.terms { NSWorkspace.shared.open(file) }
    }
    @objc private func openMaker() { NSWorkspace.shared.open(Self.maker) }

    // MARK: Writing

    private static let most = 2000

    func textDidChange(_ notification: Notification) { say(nil); typed() }

    @objc private func typed() {
        hint.isHidden = !words.string.isEmpty
        // Whoever leaves an address is no longer anonymous.
        send.word = reach.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "Send Anonymously" : "Send"
        let empty = words.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        send.isEnabled = !empty && !sending && words.string.utf16.count <= Self.most
        if words.string.utf16.count > Self.most { say("\((words.string.utf16.count - Self.most).formatted()) characters too long") }
    }

    private func say(_ text: String?) { status.stringValue = text ?? "" }

    /// The message box of bipul.site, which passes it on to Telegram. The app holds no key of its own.
    private static var box: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["FILOFINDER_MESSAGE_URL"], let url = URL(string: test) { return url }
        // A test never writes to a person.
        if ProcessInfo.processInfo.environment["FILOFINDER_TEST"] != nil { return URL(string: "http://127.0.0.1:9/")! }
        #endif
        return URL(string: "https://bipul.site/api/contact")!
    }

    @objc private func sendIt() {
        let text = words.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard send.isEnabled, !text.isEmpty else { return }
        sending = true
        typed()
        say("Sending…")
        var request = URLRequest(url: Self.box, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Only what the window says is sent: nothing about the Mac, its owner or their files.
        request.setValue("FiloFinder", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["name": "FiloFinder app \(BuildInfo.version)", "message": text,
                                                                         "contact": String(reach.stringValue.trimmingCharacters(in: .whitespaces).prefix(200))])
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            DispatchQueue.main.async { self?.sent(code: code, arrived: code == 200 && answer?["delivered"] as? String == "telegram") }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    private func sent(code: Int, arrived: Bool) {
        sending = false
        if arrived {
            words.string = ""
            reach.stringValue = ""
        }
        typed()
        say(arrived ? "Sent. Thank you!" : code == 429 ? "That is a lot of messages. Please try again in an hour."
            : "That did not go through. Your words are still here.")
    }

    #if DEBUG
    var debugWindow: NSWindow? { window }
    var debugStatus: String { status.stringValue }
    var debugWords: String { words.string }
    var debugCanSend: Bool { send.isEnabled }
    var debugSendTitle: String { send.word }
    func debugType(_ text: String, reach contact: String = "") { words.string = text; reach.stringValue = contact; textDidChange(Notification(name: NSText.didChangeNotification)) }
    func debugSend() { sendIt() }
    #endif
}
