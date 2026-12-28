import Testing
import AppKit
import AVFoundation
import FluidAudio
@testable import Spokn

/// An opt-in diagnostic corpus, not a claim that ASR measures naturalness.
@Suite(.serialized) @MainActor struct VoiceReviewTests {
    private struct Example {
        let category: String
        let raw: String
    }
    private struct Clip: Codable {
        let language: String
        let voice: String
        let category: String
        let variant: String
        let trial: Int
        let chunk: Int
        let text: String
        let detectedLanguage: String
        let transcript: String
        let duration: Double
        let generationSeconds: Double
        let peak: Float
        let rms: Double
        let clippedFraction: Double
        let matchedWords: Int
        let sourceWords: Int
        let file: String
        let error: String?
    }

    static func plan(_ document: ReadingDocument) -> [NSRange] {
        var ranges: [NSRange] = [], position = 0
        while position < document.utf16Count {
            let range = SpeechPlan.range(in: document, from: position)
            guard range.length > 0 else { break }
            ranges.append(range); position = NSMaxRange(range)
        }
        return ranges
    }
    static func speak(_ text: String, voice: NaturalVoice, with source: SpeechEngines) async throws -> [Float] {
        var samples: [Float] = []
        for try await piece in try await source.speak(SpokenText(verbatim: text), voice: voice) { samples += piece.samples }
        return samples
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPOKN_REVIEW_VOICES"] == "1"))
    func generatePronunciationCorpus() async throws {
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/voice-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let english = [
            Example(category: "ordinary", raw: "This is a quiet moment to listen. The words should sound clear and natural, with a short pause between sentences."),
            Example(category: "speed-symbols", raw: "Jürgen now prepares audio ahead; sustained 2× playback passed without generation stalls. Set the speed to 1.75×."),
            Example(category: "shortcut", raw: "Select a paragraph and press ⌘⇧S. Press ⌘V to paste it, or Esc to dismiss."),
            Example(category: "technical", raw: "Pocket TTS runs on macOS. The API uses UTF-16. Version 0.3.0 uses 450 MB of storage."),
            Example(category: "names", raw: "Jürgen and Alba meet Niklas in München. They discuss Spokn, Raycast, and Kyutai over coffee."),
            Example(category: "bullets", raw: "Installed and verified.\n\t•\tThe first paragraph stays separate.\n\t•\tThe next sentence uses a natural pause.\n\nBack to your day."),
            Example(category: "long-sentence", raw: "When you select a longer passage containing several related ideas, the reader should preserve the flow of the sentence while preparing enough audio to continue smoothly, even when the reading speed increases and the original text includes a subordinate clause that continues beyond the boundary of the first generated chunk, because stopping in the middle of that thought would make the explanation harder to follow.")
        ]
        let german = [
            Example(category: "ordinary", raw: "Nimm dir einen ruhigen Moment zum Zuhören. Die Stimme sollte klar und natürlich klingen, mit einer kurzen Pause zwischen den Sätzen."),
            Example(category: "speed-symbols", raw: "Jürgen bereitet die nächsten Sätze vor. Die Wiedergabe läuft mit 2× Geschwindigkeit. Stelle das Tempo auf 1,75×."),
            Example(category: "shortcut", raw: "Markiere einen Absatz und drücke ⌘⇧S. Mit ⌘V fügst du den Text ein. Drücke Esc zum Schließen."),
            Example(category: "technical", raw: "Pocket TTS läuft unter macOS. Die API verwendet UTF-16. Version 0.3.0 benötigt 450 MB Speicherplatz."),
            Example(category: "names", raw: "Jürgen und Alba treffen Niklas in München. Sie sprechen über Spokn, Raycast und Kyutai und trinken einen Kaffee."),
            Example(category: "bullets", raw: "Installiert und geprüft.\n\t•\tDer erste Absatz bleibt erhalten.\n\t•\tDer nächste Satz bekommt eine natürliche Pause.\n\nZurück an die Arbeit."),
            Example(category: "long-sentence", raw: "Wenn du einen längeren Abschnitt mit mehreren zusammenhängenden Gedanken auswählst, sollte die Stimme den Zusammenhang des Satzes bewahren und gleichzeitig genügend Audio vorbereiten, damit die Wiedergabe auch bei höherer Geschwindigkeit gleichmäßig weiterläuft, obwohl ein eingeschobener Nebensatz über die Grenze des ersten erzeugten Abschnitts hinausreicht und erst später zum eigentlichen Gedanken zurückführt.")
        ]
        let resources = SpeechEngines()
        // Some voices don't need the recognizer, but this review does.
        let judge = WordTimer()
        try await judge.prepare(reporter: PreparationReporter { print($0) })
        var clips: [Clip] = []
        for (language, examples) in [("en", english), ("de", german)] {
            let voice = try #require(NaturalVoice.voices(for: language).first)
            try await resources.prepare(voice, timing: true) { print($0) }
            let rate = resources.sampleRate(of: voice)
            for example in examples {
                var variants = [("raw", example.raw)]
                // What the app really sends to the voice, wherever it differs from the screen.
                let spoken = SpokenText(example.raw, language: language).text
                if spoken != example.raw { variants.append(("expanded", spoken)) }
                for (variant, fullText) in variants {
                    let document = ReadingDocument(attributedText: NSAttributedString(string: fullText))
                    for trial in 1...2 {
                        for (chunk, range) in Self.plan(document).enumerated() {
                            let text = (fullText as NSString).substring(with: range)
                            let file = "\(language)-\(example.category)-\(variant)-\(trial)-\(chunk + 1).wav"
                            let started = Date()
                            do {
                                let samples = try await Self.speak(text, voice: voice, with: resources)
                                let heard = try await judge.words(in: samples, sampleRate: rate)
                                let elapsed = Date().timeIntervalSince(started)
                                let url = output.appendingPathComponent(file)
                                try AudioWAV.data(from: samples, sampleRate: rate, normalize: false).write(to: url)
                                let peak = samples.map { abs($0) }.max() ?? 0
                                let rms = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count)))
                                let clipped = Double(samples.filter { abs($0) >= 0.999 }.count) / Double(max(1, samples.count))
                                let said = SpokenText(text, language: language)
                                let matched = WordAlignment.match(said, heard: heard)
                                let transcript = heard.map { $0.word }.joined(separator: " ")
                                clips.append(Clip(language: language, voice: voice.name, category: example.category, variant: variant, trial: trial, chunk: chunk + 1, text: text, detectedLanguage: document.language, transcript: transcript, duration: Double(samples.count) / rate, generationSeconds: elapsed, peak: peak, rms: rms, clippedFraction: clipped, matchedWords: matched.count, sourceWords: said.words.count, file: file, error: nil))
                                #expect(samples.allSatisfy { $0.isFinite })
                                #expect(rms > 0.00001)
                                print("REVIEW \(file): \(transcript)")
                            } catch {
                                clips.append(Clip(language: language, voice: voice.name, category: example.category, variant: variant, trial: trial, chunk: chunk + 1, text: text, detectedLanguage: document.language, transcript: "", duration: 0, generationSeconds: Date().timeIntervalSince(started), peak: 0, rms: 0, clippedFraction: 0, matchedWords: 0, sourceWords: 0, file: file, error: error.localizedDescription))
                                print("REVIEW FAILED \(file): \(error.localizedDescription)")
                            }
                            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                            try encoder.encode(clips).write(to: output.appendingPathComponent("results.json"), options: .atomic)
                        }
                    }
                }
            }
        }
        #expect(!clips.isEmpty)
        #expect(clips.contains { !$0.transcript.isEmpty })
        print("REVIEW COMPLETE: \(clips.count) clips, \(clips.filter { $0.error != nil }.count) failures")
    }
}
