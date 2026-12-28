import AppKit

/// Keeps the window's close / minimise / zoom buttons on the centre line of
/// our own toolbar.
///
/// The window has no system toolbar (ours is a plain view under a transparent
/// title bar), so macOS lays the buttons out for a short 28 pt title bar and
/// they sit too high and too close to the corner. A system toolbar would fix
/// the layout but its view covers ours and takes every click, so the buttons
/// are placed by hand instead, and put back whenever AppKit moves them
/// (resize, title change, becoming key, leaving full screen).
final class TrafficLights {
    private weak var window: NSWindow?
    private let barHeight: CGFloat
    private var observers: [NSObjectProtocol] = []
    private var keyValueObservers: [NSKeyValueObservation] = []
    private var placing = false
    /// Left edge of the close button and the step between buttons, as in
    /// Mac apps that have a toolbar. The glassy buttons of macOS 26 stand
    /// a little further apart.
    private static let leading: CGFloat = 13
    private static let step: CGFloat = if #available(macOS 26.0, *) { 23 } else { 20 }
    /// Where the toolbar's own buttons can begin.
    static let end: CGFloat = leading + 2 * step + 14 + 13

    init(window: NSWindow, barHeight: CGFloat) {
        self.window = window
        self.barHeight = barHeight
        let nc = NotificationCenter.default
        // The buttons, and the title bar that holds them: AppKit puts the
        // title bar back to its own height when the appearance changes
        // (light/dark), which moves the buttons with it.
        var watched: [NSView] = buttons
        if let titlebar = buttons.first?.superview {
            watched.append(titlebar)
            if let container = titlebar.superview { watched.append(container) }
        }
        for view in watched {
            view.postsFrameChangedNotifications = true
            observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { [weak self] _ in
                self?.place()
            })
        }
        // didUpdate arrives at the end of every pass of the event loop,
        // before the window is redrawn. It is the safety net: AppKit can
        // swap a button for a new one (it does so for the zoom button when
        // the title changes), and a new button has no frame observer on it.
        // Checking three frames costs next to nothing.
        for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didUpdateNotification] {
            observers.append(nc.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in self?.place() })
        }
        // Setting the title or the represented file makes AppKit put the
        // zoom button back where it wants it, without a frame notification.
        keyValueObservers = [
            window.observe(\.title) { [weak self] _, _ in self?.place() },
            window.observe(\.representedURL) { [weak self] _, _ in self?.place() },
        ]
        place()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var buttons: [NSButton] {
        [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
    }

    func place() {
        // In full screen the buttons live in the system's own title bar.
        guard !placing, let window, !window.styleMask.contains(.fullScreen) else { return }
        let buttons = self.buttons
        guard buttons.count == 3, let titlebar = buttons[0].superview, let container = titlebar.superview else { return }
        placing = true
        defer { placing = false }
        // The title bar becomes as tall as our toolbar, so the buttons can
        // be centred in it without being clipped.
        var frame = container.frame
        if frame.height != barHeight, let host = container.superview {
            frame.size.height = barHeight
            frame.origin.y = host.bounds.height - barHeight
            container.frame = frame
        }
        for (i, button) in buttons.enumerated() {
            let origin = NSPoint(x: Self.leading + CGFloat(i) * Self.step, y: ((titlebar.bounds.height - button.frame.height) / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
