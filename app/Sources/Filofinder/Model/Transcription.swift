import AVFoundation
import Foundation
import Speech
import UniformTypeIdentifiers

/// One stretch of speech: when it was said, and what.
struct TranscriptLine: Equatable {
    var start: Double
    var end: Double
    var text: String
}

/// Turns what is said in a video or a recording into text, on this Mac.
/// Nothing is sent anywhere: macOS does the listening (macOS 26 and later).
enum Transcription {
    struct Language: Equatable {
        let id: String
        let name: String
        /// The keyboard-dictation engine: more languages, and Hindi in its own letters.
        let dictation: Bool
    }

    enum Stage: Equatable {
        case preparing
        /// A language is fetched from Apple the first time it is used.
        case downloading(Double)
        case listening(Double)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    static func canTranscribe(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audiovisualContent) || type.conforms(to: .audio)
    }

    /// Indian languages come back from the main engine written in Latin letters ("namaste"), not their own script.
    private static let romanised: Set<String> = ["bn", "gu", "hi", "kn", "ks", "mai", "ml", "mr", "mul", "ne", "or", "pa", "ta", "te", "ur"]

    /// Every language this Mac can listen in, by name.
    static func languages() async -> [Language] {
        guard #available(macOS 26.0, *) else { return [] }
        func name(_ locale: Locale) -> String { Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier }
        var found: [Language] = []
        let main = await SpeechTranscriber.supportedLocales
        let mainIDs = Set(main.map(\.identifier))
        for locale in main {
            let latin = locale.identifier.hasSuffix("_IN") && romanised.contains(locale.language.languageCode?.identifier ?? "")
            found.append(Language(id: locale.identifier, name: name(locale) + (latin ? ", in Latin letters" : ""), dictation: false))
        }
        for locale in await DictationTranscriber.supportedLocales {
            // Hindi is offered twice: here in Devanagari, above in Latin letters.
            if locale.identifier == "hi_IN" || !mainIDs.contains(locale.identifier) {
                found.append(Language(id: locale.identifier, name: name(locale), dictation: true))
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The language to offer first: the one used last, else the Mac's own, else English.
    static func preferred(among all: [Language]) -> Language? {
        let saved = UserDefaults.standard.string(forKey: "transcribeLanguage")
        if let saved, let hit = all.first(where: { "\($0.id)|\($0.dictation)" == saved }) { return hit }
        let mine = Locale.current
        return all.first { $0.id == mine.identifier } ?? all.first { $0.id.hasPrefix((mine.language.languageCode?.identifier ?? "en") + "_") }
            ?? all.first { $0.id == "en_US" } ?? all.first
    }

    static func remember(_ language: Language) {
        UserDefaults.standard.set("\(language.id)|\(language.dictation)", forKey: "transcribeLanguage")
    }

    /// Listens to the whole file. `line` gets each stretch as it is understood. Throws on failure or cancellation.
    static func run(path: String, language: Language, stage: @escaping @Sendable (Stage) -> Void,
                    line: @escaping @Sendable ([TranscriptLine]) -> Void) async throws {
        guard #available(macOS 26.0, *) else { throw Failure("Transcribing needs macOS 26 or later.") }
        try await Engine.run(path: path, language: language, stage: stage, line: line)
    }

    // MARK: Writing it out

    static func plain(_ lines: [TranscriptLine]) -> String {
        lines.map(\.text).joined(separator: "\n")
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func timed(_ lines: [TranscriptLine]) -> String {
        lines.map { "[\(clock($0.start))]  \($0.text)" }.joined(separator: "\n")
    }

    private static func stamp(_ seconds: Double, comma: Bool) -> String {
        let ms = Int((max(seconds, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d\(comma ? "," : ".")%03d", ms / 3_600_000, ms % 3_600_000 / 60000, ms % 60000 / 1000, ms % 1000)
    }

    /// Subtitles any video player reads (.srt).
    static func srt(_ lines: [TranscriptLine]) -> String {
        lines.enumerated().map { i, l in "\(i + 1)\n\(stamp(l.start, comma: true)) --> \(stamp(max(l.end, l.start + 0.3), comma: true))\n\(l.text)\n" }.joined(separator: "\n")
    }

    /// Words with their times become lines short enough to read as subtitles.
    static func cues(_ words: [(start: Double, end: Double, text: String)]) -> [TranscriptLine] {
        var out: [TranscriptLine] = []
        var current: TranscriptLine?
        for word in words {
            let piece = word.text
            guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if var c = current {
                let ends = c.text.last.map { ".?!।。".contains($0) } ?? false
                let long = c.text.count + piece.count > 84 || word.end - c.start > 7
                let pause = word.start - c.end > 1.2
                if long || pause || (ends && c.text.count > 24) {
                    out.append(c)
                    current = TranscriptLine(start: word.start, end: word.end, text: piece.trimmingCharacters(in: .whitespaces))
                } else {
                    c.text += piece.hasPrefix(" ") || c.text.hasSuffix(" ") ? piece : " " + piece
                    c.end = word.end
                    current = c
                }
            } else {
                current = TranscriptLine(start: word.start, end: word.end, text: piece.trimmingCharacters(in: .whitespaces))
            }
        }
        if let current { out.append(current) }
        return out.map { TranscriptLine(start: $0.start, end: $0.end, text: $0.text.replacingOccurrences(of: "  ", with: " ")) }
    }

    /// The sound of a video as a sound file of its own (.m4a) at `dest`.
    static func extractAudio(from path: String, to dest: String) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw Failure("There is no sound in this file.") }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Failure("The sound could not be taken out of this file.") }
        export.outputURL = URL(fileURLWithPath: dest)
        export.outputFileType = .m4a
        await export.export()
        if export.status != .completed {
            try? FileManager.default.removeItem(atPath: dest)
            throw Failure(export.error?.localizedDescription ?? "The sound could not be taken out of this file.")
        }
    }
}

@available(macOS 26.0, *)
private enum Engine {
    /// Opens the sound. A video whose sound cannot be read directly has it taken out first.
    static func audio(_ path: String) async throws -> (file: AVAudioFile, temp: String?) {
        if let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), file.length > 0 { return (file, nil) }
        let temp = NSTemporaryDirectory() + "filofinder-sound-\(UUID().uuidString).m4a"
        try await Transcription.extractAudio(from: path, to: temp)
        do {
            return (try AVAudioFile(forReading: URL(fileURLWithPath: temp)), temp)
        } catch {
            try? FileManager.default.removeItem(atPath: temp)
            throw Transcription.Failure("The sound in this file could not be read.")
        }
    }

    static func words(_ text: AttributedString, whole: CMTimeRange) -> [(start: Double, end: Double, text: String)] {
        var words: [(start: Double, end: Double, text: String)] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let range = run.audioTimeRange, range.start.seconds.isFinite, range.end.seconds.isFinite {
                words.append((range.start.seconds, range.end.seconds, piece))
            } else if var last = words.popLast() {
                last.text += piece
                words.append(last)
            } else {
                words.append((whole.start.seconds, whole.end.seconds, piece))
            }
        }
        // No times inside: the stretch is one line.
        if words.isEmpty || words.allSatisfy({ $0.start == whole.start.seconds && $0.end == whole.end.seconds }) {
            return [(whole.start.seconds, whole.end.seconds, String(text.characters))]
        }
        return words
    }

    static func run(path: String, language: Transcription.Language, stage: @escaping @Sendable (Transcription.Stage) -> Void,
                    line: @escaping @Sendable ([TranscriptLine]) -> Void) async throws {
        stage(.preparing)
        let locale = Locale(identifier: language.id)
        let speech = language.dictation ? nil : SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        let dictation = language.dictation ? DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation) : nil
        let module: any SpeechModule = speech ?? dictation!

        // The language, if this Mac does not have it yet.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            stage(.downloading(0))
            let watch = request.progress.observe(\.fractionCompleted) { progress, _ in stage(.downloading(progress.fractionCompleted)) }
            defer { watch.invalidate() }
            do {
                try await request.downloadAndInstall()
            } catch {
                throw Transcription.Failure("\(language.name) could not be downloaded. Check the internet connection and try again.")
            }
        }
        try Task.checkCancellation()

        let (file, temp) = try await audio(path)
        defer { if let temp { try? FileManager.default.removeItem(atPath: temp) } }
        let length = max(Double(file.length) / max(file.fileFormat.sampleRate, 1), 0.1)
        stage(.listening(0))
        let analyzer = SpeechAnalyzer(modules: [module])
        func took(_ text: AttributedString, _ range: CMTimeRange) {
            let cues = Transcription.cues(words(text, whole: range))
            if !cues.isEmpty { line(cues) }
            stage(.listening(min(range.end.seconds / length, 1)))
        }
        try await withTaskCancellationHandler {
            async let listening: Void = analyzer.start(inputAudioFile: file, finishAfterFile: true)
            if let speech {
                for try await result in speech.results where result.isFinal { took(result.text, result.range) }
            } else if let dictation {
                for try await result in dictation.results where result.isFinal { took(result.text, result.range) }
            }
            try await listening
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
        try Task.checkCancellation()
        stage(.listening(1))
    }
}
