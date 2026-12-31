// words <audio file>: prints the start and end of every word, worked out on this Mac (macOS 26 or newer).
import AVFoundation
import Foundation
import Speech
@main struct Words {
    static func main() async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) else { return }
        let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]), a = SpeechAnalyzer(modules: [t])
        let task = Task { for try await r in t.results { for run in r.text.runs { if let x = run.audioTimeRange { print(String(format: "%.2f %.2f %@", x.start.seconds, x.end.seconds, String(r.text[run.range].characters))) } } } }
        if let end = try await a.analyzeSequence(from: file) { try await a.finalizeAndFinish(through: end) }
        try await task.value
    }
}
