import AppKit
import AVKit
import UniformTypeIdentifiers

/// A video in the preview pane, played here (not by Quick Look) so the play
/// mark on its thumbnail can start and pause it and show how far it has got.
final class VideoPreview: NSView {
    private var playerView: AVPlayerView?
    // Our own controls under the video. (The player's built-in ones carry a Zoom
    // that does nothing in a pane this small.)
    private lazy var playButton = UI.iconButton("play.fill", "Play", target: self, action: #selector(playPressed), size: 22)
    private lazy var muteButton = UI.iconButton("speaker.wave.2.fill", "Sound Off", target: self, action: #selector(toggleMute), size: 22)
    private lazy var zoomButton = UI.iconButton("arrow.up.left.and.arrow.down.right", "Zoom: fill the preview with the video", target: self, action: #selector(toggleZoom), size: 22)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let clock = UI.label("0:00", size: 10.5, color: .secondaryLabelColor)
    private var bar: NSStackView?
    private static let barHeight: CGFloat = 28
    /// The video fills the pane, cut at the sides or top and bottom, instead of fitting inside it.
    private(set) var zoomed = false
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private(set) var path: String?
    /// Start as soon as the video is ready (its play mark was clicked).
    private var startWhenReady = false
    /// Called when playing starts or stops, and as it moves on.
    var onChange: () -> Void = {}
    /// Called when the video cannot be played here after all.
    var onFailure: (String) -> Void = { _ in }

    /// Whether this Mac's own player reads the file's kind (MP4, MOV, M4V…).
    private static var kinds: [String: Bool] = [:]
    static func canPlay(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if let known = kinds[ext] { return known }
        var can = false
        if let type = UTType(filenameExtension: ext), type.conforms(to: .movie) {
            can = AVURLAsset.audiovisualTypes().contains { $0.rawValue == type.identifier }
        }
        kinds[ext] = can
        return can
    }

    var isPlaying: Bool { player.map { $0.timeControlStatus != .paused } ?? false }

    /// How far the video has got, 0 to 1.
    var fraction: Double {
        guard let item = player?.currentItem else { return 0 }
        let total = item.duration.seconds, now = item.currentTime().seconds
        guard total.isFinite, total > 0, now.isFinite else { return 0 }
        return min(max(now / total, 0), 1)
    }

    func load(_ path: String, playing: Bool) {
        clear()
        self.path = path
        startWhenReady = playing
        let view = playerView ?? {
            let v = AVPlayerView()
            v.controlsStyle = .none
            v.videoGravity = zoomed ? .resizeAspectFill : .resizeAspect
            v.autoresizingMask = [.width, .height]
            v.frame = NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(bounds.height - Self.barHeight, 0))
            addSubview(v)
            playerView = v
            buildBar()
            return v
        }()
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        self.player = player
        view.player = player
        player.isMuted = muted
        refreshBar()
        observations = [
            item.observe(\.status) { [weak self] item, _ in
                DispatchQueue.main.async {
                    guard let self, self.path == path else { return }
                    if item.status == .failed { self.onFailure(path) }
                    else if item.status == .readyToPlay, self.startWhenReady { self.startWhenReady = false; self.player?.play() }
                }
            },
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                DispatchQueue.main.async { self?.changed() }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in self?.changed() }
        // At the end it goes back to the start, ready to play again.
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            self?.player?.seek(to: .zero)
            self?.changed()
        }
    }

    private var muted = false

    private func buildBar() {
        slider.target = self
        slider.action = #selector(slid)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel("Position in the video")
        clock.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        clock.setContentHuggingPriority(.required, for: .horizontal)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        let bar = NSStackView(views: [playButton, slider, clock, muteButton, zoomButton])
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        slider.setContentHuggingPriority(.init(1), for: .horizontal)
        slider.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor), bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
        ])
        self.bar = bar
    }

    private static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The controls say what the video is doing now.
    private func refreshBar() {
        guard bar != nil else { return }
        let playing = isPlaying
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: playing ? "Pause" : "Play")
        playButton.toolTip = playing ? "Pause" : "Play"
        playButton.setAccessibilityLabel(playing ? "Pause" : "Play")
        muteButton.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: nil)
        muteButton.toolTip = muted ? "Sound On" : "Sound Off"
        muteButton.setAccessibilityLabel(muted ? "Sound On" : "Sound Off")
        zoomButton.image = NSImage(systemSymbolName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        zoomButton.toolTip = zoomed ? "Zoom: show the whole video" : "Zoom: fill the preview with the video"
        zoomButton.setAccessibilityLabel(zoomed ? "Show the whole video" : "Fill the preview with the video")
        if !sliding { slider.doubleValue = fraction }
        let total = player?.currentItem?.duration.seconds ?? 0, now = player?.currentItem?.currentTime().seconds ?? 0
        clock.stringValue = Self.time(now) + " / " + Self.time(total)
    }

    private var sliding = false

    @objc private func playPressed() { toggle() }

    @objc private func slid() {
        // Follows the knob while it is dragged, and the video carries on from there.
        sliding = NSApp.currentEvent?.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseDown
        seek(slider.doubleValue)
    }

    private func seek(_ fraction: Double) {
        guard let item = player?.currentItem, item.duration.seconds.isFinite, item.duration.seconds > 0 else { return }
        let to = CMTime(seconds: item.duration.seconds * min(max(fraction, 0), 1), preferredTimescale: 600)
        player?.seek(to: to, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.changed() }
        }
    }

    @objc func toggleMute() {
        muted.toggle()
        player?.isMuted = muted
        refreshBar()
    }

    @objc func toggleZoom() {
        zoomed.toggle()
        playerView?.videoGravity = zoomed ? .resizeAspectFill : .resizeAspect
        refreshBar()
    }

    #if DEBUG
    var debugGravity: String { playerView?.videoGravity == .resizeAspectFill ? "fill" : "fit" }
    var debugMuted: Bool { player?.isMuted ?? false }
    func debugSeek(_ fraction: Double) { seek(fraction) }
    #endif

    private func changed() {
        refreshBar()
        onChange()
    }

    func toggle() {
        guard let player else { return }
        if isPlaying { player.pause() } else {
            if player.currentItem?.status == .readyToPlay { player.play() } else { startWhenReady = true }
        }
        changed()
    }

    func pause() {
        startWhenReady = false
        player?.pause()
    }

    func clear() {
        guard path != nil else { return }
        startWhenReady = false
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations = []
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        playerView?.player = nil
        player = nil
        path = nil
        changed()
    }
}
