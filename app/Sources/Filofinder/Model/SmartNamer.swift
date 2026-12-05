import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence, where the Mac has it: asked for a short title for
/// a document's text. Entirely on this Mac. Smart Rename works without
/// it; this only improves names taken from a first line.
enum SmartNamer {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// A title of a few words for `text`, or nil (no model, no answer in
    /// time, or an answer that does not look like a title). Blocking.
    static func title(for text: String, timeout: TimeInterval = 8) -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), isAvailable else { return nil }
        let excerpt = String(text.prefix(1500))
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: String? }
        let box = Box()
        Task {
            let session = LanguageModelSession(instructions: "You name files. Reply with only a short, specific title of 3 to 7 words for the document, in the document's language. No quotes, no file extension, no explanation.")
            if let answer = try? await session.respond(to: "Document text:\n\(excerpt)") { box.value = answer.content }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let raw = box.value else { return nil }
        let name = SmartRename.tidy(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ \n")))
        let words = name.split(separator: " ").count
        return (2...9).contains(words) && name.count >= 6 ? name : nil
        #else
        return nil
        #endif
    }
}
