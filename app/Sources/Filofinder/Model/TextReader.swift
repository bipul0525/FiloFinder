import AppKit
import PDFKit
import Vision

/// Reads the text in a picture or a PDF, on this Mac.
enum TextReader {
    static func canRead(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "webp", "pdf"].contains((path as NSString).pathExtension.lowercased())
    }

    /// The lines of text found, top to bottom. Blocking: off the main thread.
    static func lines(in path: String, limit: Int = 400) -> [String] {
        if (path as NSString).pathExtension.lowercased() == "pdf" {
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return [] }
            // A PDF that carries its text says it directly.
            let direct = (0..<min(doc.pageCount, 5)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            let found = direct.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !found.isEmpty { return Array(found.prefix(limit)) }
            // A scan: read the first page as a picture.
            guard let page = doc.page(at: 0) else { return [] }
            let image = page.thumbnail(of: NSSize(width: 1600, height: 2200), for: .mediaBox)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
            return recognise(VNImageRequestHandler(cgImage: cg), limit: limit)
        }
        return recognise(VNImageRequestHandler(url: URL(fileURLWithPath: path)), limit: limit)
    }

    private static func recognise(_ handler: VNImageRequestHandler, limit: Int) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).prefix(limit).compactMap { $0.topCandidates(1).first?.string }
    }

    /// The biggest line of text in a picture: usually its title.
    static func headline(in path: String) -> String? {
        guard (path as NSString).pathExtension.lowercased() != "pdf" else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        guard (try? VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])) != nil else { return nil }
        let best = (request.results ?? []).filter { ($0.topCandidates(1).first?.string.count ?? 0) >= 4 }.max { $0.boundingBox.height < $1.boundingBox.height }
        return best?.topCandidates(1).first?.string
    }
}
