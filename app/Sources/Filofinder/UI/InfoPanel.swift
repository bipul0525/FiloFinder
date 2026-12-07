import AppKit

/// Get Info (⌘I): a small floating window with what there is to know
/// about the selection.
final class InfoPanel: NSObject {
    static let shared = InfoPanel()
    private var panel: NSPanel?
    private let stack = NSStackView()
    private var generation = 0
    private(set) var shown: [(String, String)] = []
    private(set) var title = ""

    func show(_ paths: [String], near window: NSWindow?) {
        guard !paths.isEmpty else { return }
        let panel = self.panel ?? make()
        self.panel = panel
        generation += 1
        let gen = generation
        title = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count.formatted()) items"
        panel.title = title + " Info"
        fill(icon: paths.count == 1 ? NSWorkspace.shared.icon(forFile: paths[0]) : NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil),
             rows: [("", "Reading…")])
        if !panel.isVisible, let w = window {
            panel.setFrameTopLeftPoint(NSPoint(x: w.frame.maxX - 340, y: w.frame.maxY - 80))
        }
        panel.orderFront(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let rows: [(String, String)]
            if paths.count == 1 {
                rows = FileInfo.load(paths[0]).rows
            } else {
                // Several things: what they add up to.
                let all = paths.map(FileInfo.load)
                let known = all.compactMap(\.size)
                let disk = all.compactMap(\.onDisk).reduce(0, +)
                var size = Storage.text(known.reduce(0, +))
                if known.count < all.count { size = "At least " + size }
                if abs(disk - known.reduce(0, +)) > 4096 { size += " (\(Storage.text(disk)) on disk)" }
                let folders = all.filter(\.isFolder).count
                rows = [("Kind", "\(folders) \(folders == 1 ? "folder" : "folders"), \(all.count - folders) \(all.count - folders == 1 ? "file" : "files")"),
                        ("Size", size), ("Where", SearchCell.tidy((paths[0] as NSString).deletingLastPathComponent))]
            }
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.fill(icon: nil, rows: rows)
            }
        }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 320),
        ])
        p.contentView = content
        return p
    }

    private var iconView: NSImageView?

    private func fill(icon: NSImage?, rows: [(String, String)]) {
        shown = rows
        let keepIcon = icon ?? iconView?.image
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let image = NSImageView(image: keepIcon ?? NSImage())
        image.translatesAutoresizingMaskIntoConstraints = false
        image.widthAnchor.constraint(equalToConstant: 48).isActive = true
        image.heightAnchor.constraint(equalToConstant: 48).isActive = true
        iconView = image
        let name = UI.label(title, size: 13, weight: .semibold, color: .labelColor)
        name.lineBreakMode = .byTruncatingMiddle
        stack.addArrangedSubview(UI.hstack([image, name], spacing: 10))
        stack.setCustomSpacing(12, after: stack.arrangedSubviews[0])
        for (label, value) in rows {
            let l = UI.label(label, size: 11, color: .secondaryLabelColor)
            l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 96).isActive = true
            let v = UI.label(value, size: 11.5, color: .labelColor)
            v.lineBreakMode = .byWordWrapping
            v.maximumNumberOfLines = 3
            v.preferredMaxLayoutWidth = 180
            v.isSelectable = true
            let row = UI.hstack([l, v], spacing: 8)
            row.alignment = .firstBaseline
            stack.addArrangedSubview(row)
        }
        panel?.layoutIfNeeded()
        if let panel, let content = panel.contentView {
            let top = panel.frame.maxY
            panel.setContentSize(content.fittingSize)
            panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
        }
    }

    func close() { panel?.close() }
}
