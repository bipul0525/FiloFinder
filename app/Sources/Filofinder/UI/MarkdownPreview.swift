import AppKit
import UniformTypeIdentifiers
import WebKit

/// A Markdown file as it is meant to be read: headings, lists, tables, code, pictures.
/// The page runs no scripts, and nothing is fetched from the web before the user says so.
final class MarkdownPreview: NSView, WKNavigationDelegate {
    /// A link to a file on this Mac was clicked.
    var onFile: (String) -> Void = { _ in }
    /// How a web address is opened (tests replace it).
    var browser: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private(set) var path: String?
    private var web: WKWebView?
    private let pictures = PictureFiles()
    private lazy var webPictures = KeyButton("Load Web Pictures", symbol: "photo", tip: "This file shows pictures from the internet. They are fetched only when you ask: the server they come from can see that.",
                                             height: 25, target: self, action: #selector(loadWebPictures))
    private var generation = 0
    /// The address of the page this view put there, the only one it lets in. Known by its address and not
    /// by a mark for "the next one": clearing and loading can be milliseconds apart, and both ask.
    private var base: URL?
    /// Where the reader was, for a file that changed while it was open.
    private var keepPlace: Double?
    /// Files whose web pictures were asked for, until the app quits.
    private var allowed = Set<String>()
    private var observer: NSObjectProtocol?
    private(set) var isReady = false

    private static let queue = DispatchQueue(label: "app.filofinder.markdown", qos: .userInitiated)
    private static let largest = 2_000_000

    /// Whether the file is shown here. Not one that is only in the cloud: it would have to be downloaded first.
    static func canShow(_ path: String) -> Bool {
        guard ["md", "markdown", "mdown", "mkd", "mkdn"].contains((path as NSString).pathExtension.lowercased()) else { return false }
        var st = stat()
        return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG && st.st_size <= largest && st.st_flags & UInt32(SF_DATALESS) == 0
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        webPictures.isHidden = true
        addSubview(webPictures)
        NSLayoutConstraint.activate([
            webPictures.centerXAnchor.constraint(equalTo: centerXAnchor),
            webPictures.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            webPictures.widthAnchor.constraint(equalToConstant: 160),
        ])
        observer = NotificationCenter.default.addObserver(forName: AppTheme.changed, object: nil, queue: .main) { [weak self] _ in
            // The new look settles first: the colours are read from it.
            DispatchQueue.main.async { if let self, let path = self.path { self.load(path) } }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// The page ends above the button, so the two never lie on each other.
    private func fit() {
        let strip: CGFloat = webPictures.isHidden ? 0 : 37
        web?.frame = NSRect(x: 0, y: strip, width: bounds.width, height: max(0, bounds.height - strip))
    }
    override func layout() { super.layout(); fit() }

    // MARK: Showing

    /// Shows the file at `path`. `failed` is called if it cannot be read as text.
    func load(_ path: String, failed: @escaping () -> Void = {}) {
        generation += 1
        let gen = generation
        let again = self.path == path && isReady
        self.path = path
        let view = webView()
        func go(from place: Double?) {
            Self.queue.async { [weak self] in
                let page = Self.read(path).map { markdownPage(text: $0) }
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    guard let page else { self.clear(); failed(); return }
                    self.show(page, of: path, at: place)
                }
            }
        }
        guard again else { go(from: nil); return }
        view.evaluateJavaScript("window.scrollY") { [weak self] y, _ in
            if let self, gen == self.generation { go(from: y as? Double) }
        }
    }

    private static func read(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        return data.contains(0) ? nil : String(data: data, encoding: .windowsCP1252)
    }

    private func show(_ page: MarkdownPage, of path: String, at place: Double?) {
        let fromWeb = allowed.contains(path)
        webPictures.isHidden = !page.webPictures || fromWeb
        fit()
        var c = URLComponents()
        c.scheme = PictureFiles.scheme
        c.host = "file"
        c.path = (path as NSString).deletingLastPathComponent + "/"
        base = c.url
        keepPlace = place
        isReady = false
        webView().loadHTMLString(document(page.html, webPictures: fromWeb), baseURL: base)
    }

    @objc func loadWebPictures() {
        guard let path else { return }
        allowed.insert(path)
        load(path)
    }

    func clear() {
        generation += 1
        path = nil
        isReady = false
        webPictures.isHidden = true
        base = nil
        guard web != nil else { return }
        web?.loadHTMLString("", baseURL: nil)
        // Its helper process goes too, once Markdown was not looked at for a while.
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.web?.removeFromSuperview()
            self.web = nil
        }
    }

    private func webView() -> WKWebView {
        if let web { return web }
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = .nonPersistent()
        setup.defaultWebpagePreferences.allowsContentJavaScript = false
        setup.setURLSchemeHandler(pictures, forURLScheme: PictureFiles.scheme)
        let view = WKWebView(frame: bounds, configuration: setup)
        view.navigationDelegate = self
        view.allowsLinkPreview = false
        // The pane's own background shows through, in every theme.
        view.setValue(false, forKey: "drawsBackground")
        addSubview(view, positioned: .below, relativeTo: webPictures)
        web = view
        fit()
        return view
    }

    // MARK: The page

    private func document(_ body: String, webPictures: Bool) -> String {
        var accent = "#0a84ff"
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let c = AppTheme.accent.usingColorSpace(.sRGB) {
                accent = String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
        }
        let from = "\(PictureFiles.scheme): data:" + (webPictures ? " https:" : "")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src \(from); form-action 'none'; base-uri 'none'">
        <style>:root { --accent: \(accent) }\(Self.style)</style></head><body>\(body)</body></html>
        """
    }

    private static let style = """
    :root { color-scheme: light dark; --text: rgba(0,0,0,.86); --soft: rgba(0,0,0,.56); --line: rgba(0,0,0,.14); --plate: rgba(0,0,0,.05) }
    @media (prefers-color-scheme: dark) { :root { --text: rgba(255,255,255,.88); --soft: rgba(255,255,255,.56); --line: rgba(255,255,255,.16); --plate: rgba(255,255,255,.07) } }
    * { box-sizing: border-box }
    html { background: transparent }
    body { margin: 0; padding: 6px 14px 40px; font: 13px/1.55 -apple-system, sans-serif; color: var(--text); overflow-wrap: break-word; -webkit-text-size-adjust: none }
    body > :first-child { margin-top: 0 }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.35em 0 .55em; font-weight: 650 }
    h1 { font-size: 1.65em } h2 { font-size: 1.35em } h3 { font-size: 1.15em } h4, h5, h6 { font-size: 1em } h6 { color: var(--soft) }
    h1, h2 { padding-bottom: .3em; border-bottom: 1px solid var(--line) }
    p, ul, ol, table, pre, blockquote, dl { margin: 0 0 .85em }
    ul, ol { padding-left: 1.6em } li + li { margin-top: .2em } li > ul, li > ol { margin: .2em 0 0 }
    li:has(> input[type=checkbox]), li:has(> p > input[type=checkbox]) { list-style: none; margin-left: -1.45em }
    input[type=checkbox] { margin: 0 .45em 0 0; vertical-align: -1px; accent-color: var(--accent) }
    a { color: var(--accent); text-decoration: none } a:hover { text-decoration: underline }
    code, pre, kbd, samp { font-family: ui-monospace, Menlo, monospace; font-size: .9em }
    code { background: var(--plate); border-radius: 4px; padding: .12em .35em }
    pre { background: var(--plate); border-radius: 8px; padding: 10px 12px; overflow-x: auto; line-height: 1.45 }
    pre code { background: none; padding: 0; font-size: 1em; white-space: pre; overflow-wrap: normal }
    kbd { border: 1px solid var(--line); border-bottom-width: 2px; border-radius: 4px; padding: 0 .35em }
    blockquote { border-left: 3px solid var(--line); padding-left: 12px; color: var(--soft) }
    blockquote > :last-child { margin-bottom: 0 }
    blockquote[class^=markdown-alert] { border-left-color: var(--accent); color: var(--text) }
    blockquote[class^=markdown-alert]::before { display: block; font-weight: 650; margin-bottom: .2em }
    .markdown-alert-note::before { content: "Note" } .markdown-alert-tip::before { content: "Tip" } .markdown-alert-important::before { content: "Important" }
    .markdown-alert-warning::before { content: "Warning" } .markdown-alert-caution::before { content: "Caution" }
    table { display: block; width: max-content; max-width: 100%; overflow-x: auto; border-collapse: collapse }
    th, td { border: 1px solid var(--line); padding: 5px 10px; text-align: left } th { background: var(--plate); font-weight: 600 }
    img, video { max-width: 100%; height: auto }
    pre::-webkit-scrollbar, table::-webkit-scrollbar { height: 5px } pre::-webkit-scrollbar-thumb, table::-webkit-scrollbar-thumb { background: var(--line); border-radius: 3px }
    hr { border: 0; border-top: 1px solid var(--line); margin: 1.4em 0 }
    .footnote-definition { font-size: .9em; color: var(--soft); margin-bottom: .5em } .footnote-definition p { display: inline }
    """

    // MARK: Links

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .other, action.targetFrame?.isMainFrame == true, let asked = action.request.url,
           asked == base ?? URL(string: "about:blank") {
            decisionHandler(.allow)
            return
        }
        // Everything else is a click, or a page trying to go somewhere: only clicks count.
        guard action.navigationType == .linkActivated, let url = action.request.url else { decisionHandler(.cancel); return }
        if url.fragment != nil, let base, url.absoluteString.split(separator: "#").first.map(String.init) == base.absoluteString {
            decisionHandler(.allow) // further down this same page
            return
        }
        decisionHandler(.cancel)
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": browser(url)
        case PictureFiles.scheme: onFile(url.path)
        default: break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard path != nil, webView.url == base else { return } // or the empty page before it
        if let y = keepPlace, y > 0 { webView.evaluateJavaScript("window.scrollTo(0, \(y))") }
        keepPlace = nil
        isReady = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let path { load(path) }
    }

    #if DEBUG
    /// Test hook: asks the page something ("document.body.innerText").
    func debugAsk(_ question: String, _ then: @escaping (Any?) -> Void) {
        guard let web else { then(nil); return }
        web.evaluateJavaScript(question) { answer, _ in then(answer) }
    }
    var debugOffersWebPictures: Bool { !webPictures.isHidden }
    /// Snapshot hook: a web page is drawn by another process, so a picture of it is put in its place first.
    func debugBake(_ then: @escaping () -> Void) {
        guard let web, !isHidden else { then(); return }
        web.takeSnapshot(with: nil) { [weak self] image, _ in
            if let self, let image {
                let still = NSImageView(image: image)
                still.frame = web.frame
                self.addSubview(still, positioned: .above, relativeTo: web)
            }
            then()
        }
    }
    #endif
}

/// Hands the page the pictures that lie beside the Markdown file. Pictures only, and none that
/// would have to be downloaded from a cloud first.
private final class PictureFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "filo-md"
    private static let queue = DispatchQueue(label: "app.filofinder.markdown.pictures", qos: .userInitiated, attributes: .concurrent)
    private static let largest = 60_000_000
    /// Asked for and not taken back since. Main thread only.
    private var open = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        open.insert(id)
        guard let url = task.request.url else { return }
        Self.queue.async { [weak self] in
            let found = Self.picture(url.path)
            DispatchQueue.main.async {
                guard let self, self.open.remove(id) != nil else { return }
                guard let (data, type) = found else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
                task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { open.remove(ObjectIdentifier(task)) }

    private static func picture(_ path: String) -> (Data, String)? {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension), type.conforms(to: .image), let mime = type.preferredMIMEType else { return nil }
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= largest, st.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        return FileManager.default.contents(atPath: path).map { ($0, mime) }
    }
}
