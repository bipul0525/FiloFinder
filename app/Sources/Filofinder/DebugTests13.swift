#if DEBUG
import AppKit

/// Test hooks, development builds only.
///   svg       an SVG drawing is shown, converted at several sizes and marked up like any other picture
///   svgcopy   and it is copied: as it is, as PNG and JPEG, and as its code
extension DebugTests {
    private static let badge = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 24"><rect x="4" y="4" width="40" height="16" rx="4" fill="#111"/><circle cx="36" cy="12" r="5" fill="#e4356b"/></svg>
        """

    /// What is at a point of a picture file, counted from the top left in shares of its size.
    private static func color(_ path: String, _ x: Double, _ y: Double) -> [Int] {
        guard let image = ImageClipboard.image(at: path) else { return [] }
        return color(image, x, y)
    }
    private static func color(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
        guard let one = image.cropping(to: CGRect(x: Int(Double(image.width) * x), y: Int(Double(image.height) * y), width: 1, height: 1)),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let p = ctx.data?.bindMemory(to: UInt8.self, capacity: 4) else { return [] }
        return (0..<4).map { Int(p[$0]) }
    }
    private static func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == 4 && zip(a, b).allSatisfy { abs($0 - $1) < 14 } }
    private static func pixelSize(_ path: String) -> String { ImageClipboard.image(at: path).map { "\($0.width)x\($0.height)" } ?? "none" }

    static func svgTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "svg"), svg = dir + "/badge.svg", files = FileManager.default
        files.createFile(atPath: svg, contents: Data(badge.utf8))
        files.createFile(atPath: dir + "/white.svg", contents: Data(badge.replacingOccurrences(of: "#111", with: "#fff").replacingOccurrences(of: "#e4356b", with: "#fff").utf8))
        files.createFile(atPath: dir + "/broken.svg", contents: Data("<svg xmlns='http://www.w3.org/2000/svg' width='20'".utf8))
        let wasShown = fm.showPreview, look = fm.window?.appearance
        var pane: PreviewPaneView { fm.debugInspector }
        var menu: [String] { pane.convertItems().items.map(\.title) }
        var made = "", failed = false
        func pick(_ name: String) { fm.activeTab.selection = [name]; fm.debugPanel.applySelection(); fm.selectionDidChange() }
        debugOnTimeout = { log("svg: shows \(pane.debugPreview), buttons \(pane.debugButtons), menu \(menu), more \(pane.debugMore), headings \(pane.debugHeadings), made \(made) \(pixelSize(made)), plate \(pane.debugPlate)") }
        run([
            ("svg: (the folder lists its files)", { fm.refresh(nil) }, { fm.activeTab.rows.count == 3 }),
            ("svg: a drawing is shown by the pane itself, sharp whatever size it says it has", { if !fm.showPreview { fm.togglePreview(nil) }; pick("badge.svg") }, { pane.debugPreview == "picture 1800x900" }),
            ("svg: with the keys of a picture, but no Rotate", {}, { ["Mark Up", "Convert", "Copy"].allSatisfy(pane.debugButtons.contains) && !pane.debugButtons.contains("Rotate") && !pane.debugMore.contains("Make a Lighter Copy") }),
            ("svg: and its size, not how many lines of text it has", {}, { pane.inspection.drawing == CGSize(width: 48, height: 24) && pane.debugHeadings.contains("MEDIA") && !pane.debugHeadings.contains("LENGTH") }),
            ("svg: a black one gets something light behind it on a dark window", { fm.window?.appearance = NSAppearance(named: .darkAqua) }, { pane.debugPlate }),
            ("svg: and nothing on a light one", { fm.window?.appearance = NSAppearance(named: .aqua) }, { !pane.debugPlate }),
            ("svg: a white one the other way round", { pick("white.svg") }, { pane.debugPreview == "picture 1800x900" && pane.debugPlate }),
            ("svg: (dark)", { fm.window?.appearance = NSAppearance(named: .darkAqua) }, { !pane.debugPlate }),
            ("svg: a white one as JPEG can still be seen", { after(0.6) { pane.picture(.convert(to: "jpeg")) { made = $0 ?? "" } } },
             { made == dir + "/white.jpg" && near(color(made, 0.01, 0.01), [41, 41, 41, 255]) && near(color(made, 0.3, 0.5), [255, 255, 255, 255]) }),
            ("svg: Convert says what size it makes", { fm.window?.appearance = look; pick("badge.svg") },
             { pane.inspection.title == "badge.svg" && menu == ["To PNG, 1024 × 512", "To JPEG, 1024 × 512", "To HEIC, 1024 × 512", "", "PNG in Another Size", "JPEG in Another Size"]
                && pane.convertItems().items[4].submenu?.items.map(\.title) == ["48 × 24 (its own size)", "256 × 128", "512 × 256", "2048 × 1024", "4096 × 2048"] }),
            ("svg: to PNG, and what was clear stays clear", { pane.picture(.convert(to: "png")) { made = $0 ?? "" } },
             { made == dir + "/badge.png" && pixelSize(made) == "1024x512" && near(color(made, 0.01, 0.01), [0, 0, 0, 0]) && near(color(made, 0.75, 0.5), [228, 53, 107, 255]) }),
            ("svg: a picture made is an ordinary picture", { pick("badge.png") }, { pane.debugButtons.contains("Rotate") && pane.inspection.drawing == nil && pane.debugPreview == "picture 1024x512" }),
            ("svg: to JPEG, on white", { pick("badge.svg"); after(0.8) { pane.picture(.convert(to: "jpeg")) { made = $0 ?? "" } } },
             { made == dir + "/badge.jpg" && pixelSize(made) == "1024x512" && near(color(made, 0.01, 0.01), [255, 255, 255, 255]) }),
            ("svg: to HEIC", { pick("badge.svg"); after(0.8) { pane.picture(.convert(to: "heic")) { made = $0 ?? "" } } }, { made == dir + "/badge.heic" && pixelSize(made) == "1024x512" }),
            ("svg: in another size, chosen from the menu", { pick("badge.svg"); after(0.8) { pane.convertItems().items[4].submenu?.performActionForItem(at: 4) } },
             { made = dir + "/badge 4096px.png"; return fm.activeTab.selection == ["badge 4096px.png"] && pixelSize(made) == "4096x2048" && near(color(made, 0.75, 0.5), [228, 53, 107, 255]) }),
            ("svg: Mark Up opens it", { pick("badge.svg"); after(0.8) { fm.markUp(nil) } }, { MarkupWindowController.open.first?.canvas.base.width == 1024 }),
            ("svg: and saves a PNG beside it", { MarkupWindowController.open.first?.saveCopy() }, { pixelSize(dir + "/badge marked.png") == "1024x512" }),
            ("svg: (Mark Up closed)", { MarkupWindowController.open.first?.window?.close() }, { MarkupWindowController.open.isEmpty }),
            ("svg: a broken one makes no file and says so", { made = "x"; pick("broken.svg"); after(0.8) { pane.picture(.convert(to: "png")) { failed = $0 == nil } } },
             { failed && !files.fileExists(atPath: dir + "/broken.png") }),
            ("svg: the drawing itself was never changed", {}, { files.contents(atPath: svg) == Data(badge.utf8) }),
            ("svg: (put back)", { if fm.showPreview != wasShown { fm.togglePreview(nil) } }, { true }),
        ], clipboard: false)
    }

    static func svgCopyTest(_ fm: FileManagerWindowController) {
        let dir = emptyFolder(fm, "svgcopy"), svg = dir + "/badge.svg", pb = NSPasteboard.general
        FileManager.default.createFile(atPath: svg, contents: Data(badge.utf8))
        try? FileManager.default.createDirectory(atPath: dir + "/to", withIntermediateDirectories: true)
        let wasShown = fm.showPreview
        var pane: PreviewPaneView { fm.debugInspector }
        func has(_ type: NSPasteboard.PasteboardType) -> CGImage? {
            pb.data(forType: type).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
        debugOnTimeout = { log("svgcopy: clipboard \(pb.types?.map(\.rawValue) ?? []), file \(ImageClipboard.file ?? "-"), folder \((try? FileManager.default.contentsOfDirectory(atPath: dir + "/to")) ?? [])") }
        run([
            ("svgcopy: (the drawing is selected)", { fm.refresh(nil); if !fm.showPreview { fm.togglePreview(nil) }
                after(0.6) { fm.activeTab.selection = ["badge.svg"]; fm.debugPanel.applySelection(); fm.selectionDidChange() } }, { pane.inspection.drawing != nil }),
            ("svgcopy: Copy takes the drawing, a picture of it and the file", { pane.copyFile() },
             { pb.data(forType: .init("public.svg-image")) == Data(badge.utf8) && has(.png)?.width == 1024 && has(.tiff)?.width == 1024 && pb.string(forType: .fileURL) != nil }),
            ("svgcopy: so it can be pasted as a PNG", { fm.ops.pasteLoose(into: dir + "/to", format: "png") }, { pixelSize(dir + "/to/badge.png") == "1024x512" }),
            ("svgcopy: Copy as PNG", { fm.copyPicture(svg, format: "png") }, { pb.types?.first == .png && has(.png).map { near(color($0, 0.75, 0.5), [228, 53, 107, 255]) && near(color($0, 0.01, 0.01), [0, 0, 0, 0]) } == true }),
            ("svgcopy: Copy as JPEG", { fm.copyPicture(svg, format: "jpeg") }, { pb.types?.first == ImageClipboard.jpegType && has(ImageClipboard.jpegType).map { near(color($0, 0.01, 0.01), [255, 255, 255, 255]) } == true }),
            ("svgcopy: Copy SVG Code", { pane.copyCode() }, { pb.string(forType: .string) == badge }),
            ("svgcopy: (put back)", { if fm.showPreview != wasShown { fm.togglePreview(nil) } }, { true }),
        ])
    }
}
#endif
