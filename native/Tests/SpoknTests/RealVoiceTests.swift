import Testing
import AppKit
@testable import Spokn

/// Opt-in checks with the real models and the real audio clock. Set SPOKN_SILENT=1
/// to run them without sound. `SPOKN_VERIFY_VOICES=en` picks a language, `SPOKN_VERIFY_ENGINE=supertonic` an engine.
@Suite(.serialized) @MainActor struct RealVoiceTests {
    nonisolated static let language = ProcessInfo.processInfo.environment["SPOKN_VERIFY_VOICES"] ?? ""
    static var voices: [NaturalVoice] {
        let engine = ProcessInfo.processInfo.environment["SPOKN_VERIFY_ENGINE"]
        return NaturalVoice.voices(for: language).filter { engine == nil || $0.engine.rawValue == engine }
    }
    static let texts = [
        "en": "The team spent most of the autumn rebuilding the import pipeline, because the old one silently dropped rows whenever a supplier changed the order of the columns. Nobody noticed until the quarterly report came out wrong. We then compared three months of invoices by hand, which took two people the better part of a week and turned up eleven missing deliveries. The new version checks every file before it touches the database, and it tells you in plain words what it could not read.",
        "de": "Das Team hat den Import im Herbst fast komplett neu gebaut, weil die alte Version stillschweigend Zeilen verlor, sobald ein Lieferant die Reihenfolge der Spalten änderte. Niemand bemerkte es, bis der Quartalsbericht falsch war. Danach haben wir die Rechnungen aus drei Monaten von Hand verglichen, was zwei Leute fast eine Woche gekostet hat. Die neue Version prüft jede Datei, bevor sie die Datenbank anfasst, und sagt in klaren Worten, was sie nicht lesen konnte."
    ]
    private func wait(_ seconds: Double, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(2)) }
    }
    @Test(.enabled(if: !language.isEmpty)) func startsFastJumpsFastAndKeepsUp() async throws {
        let text = try #require(Self.texts[Self.language])
        let voice = try #require(Self.voices.first)
        var document = ReadingDocument(attributedText: NSAttributedString(string: text))
        let reader = NeuralReader()
        defer { reader.stop() }
        var failure: String?, finished = false
        var words: [(NSRange, Date)] = []
        reader.onError = { failure = $0.localizedDescription }
        reader.onFinish = { finished = true }
        reader.onWord = { if let word = $0 { words.append((word, Date())) } }
        func measure(_ label: String, at offset: Int, limit: Double) async throws {
            words = []
            let begin = Date()
            reader.start(document: document, offset: offset, voice: voice)
            try await wait(60) { failure != nil || (reader.soundedAt != nil && !words.isEmpty) }
            let sound = reader.soundedAt?.timeIntervalSince(begin) ?? .infinity
            let mark = words.first?.1.timeIntervalSince(begin) ?? .infinity
            #expect(failure == nil)
            try #require(sound.isFinite && mark.isFinite, "\(label): no sound or no word within a minute")
            // "Sound" is the first sample that leaves the buffer. The device adds a few milliseconds.
            print("REAL \(Self.language) \(label): sound \(Int(sound * 1000)) ms, first word marked \(Int(mark * 1000)) ms")
            #expect(sound < limit, "\(label)")
        }
        // Playing never downloads anything.
        if !reader.isInstalled(voice) { try await reader.fetch(voice) { _ in } }
        // As at launch: the voice warms up, then somebody presses the shortcut.
        let launch = Date()
        reader.warm(voice)
        try await measure("start during warm-up", at: 0, limit: 60)
        print("REAL \(Self.language) \(voice.identifier) warmed up in \(String(format: "%.1f", Date().timeIntervalSince(launch))) s")
        reader.stop()
        // A new document shares no finished speech with the first one.
        document = ReadingDocument(attributedText: NSAttributedString(string: text))
        try await measure("warm start, new audio", at: 0, limit: 0.8)
        try await Task.sleep(for: .seconds(1))
        try await measure("jump ahead of the voice", at: document.words[60].location, limit: 0.8)
        try await Task.sleep(for: .seconds(4))
        try await measure("jump into finished speech", at: document.words[64].location, limit: 0.2)
        // Double speed from a standing start is the hardest case for the generator.
        reader.stop(); reader.rate = 2; words = []
        document = ReadingDocument(attributedText: NSAttributedString(string: text)); finished = false
        let begin = Date()
        reader.start(document: document, offset: 0, voice: voice)
        try await wait(40) { finished || failure != nil }
        let places = Set(words.map(\.0.location)), marked = places.count
        print("REAL \(Self.language) without a mark:", document.words.filter { !places.contains($0.location) }.map { (document.text as NSString).substring(with: $0) }.joined(separator: ", "))
        print("REAL \(Self.language) at 2x: \(reader.underruns) underruns, \(marked)/\(document.words.count) words marked, \(String(format: "%.1f", Date().timeIntervalSince(begin))) s")
        #expect(finished)
        #expect(reader.underruns == 0)
        #expect(Double(marked) >= Double(document.words.count) * 0.9)
    }
    @Test(.enabled(if: !language.isEmpty)) func controllerPausesInPlaceAndChangesSpeed() async throws {
        let suite = "SpoknPlayback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let controller = SpeechController(preferences: defaults)
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let text = Self.language == "de" ? "Dies ist ein längerer Absatz, mit dem wir das Abspielen und das Markieren der Wörter prüfen." : "This is a longer passage to check playback, word marks and a change of speed while we listen."
        controller.load(ReadingDocument(attributedText: NSAttributedString(string: text)))
        controller.selectVoice(try #require(Self.voices.first(where: NeuralReader().isInstalled)).identifier)
        var words: [NSRange] = []
        controller.onWord = { words.append($0) }
        controller.start()
        try await wait(60) { words.count > 2 || controller.playbackError != nil }
        #expect(controller.playbackError == nil)
        controller.toggle()
        #expect(controller.state == .paused)
        let place = controller.cursor.restartOffset
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.cursor.restartOffset == place)
        controller.setRate(2); controller.toggle()
        #expect(controller.state == .speaking)
        try await wait(20) { controller.state == .finished || controller.playbackError != nil }
        #expect(controller.state == .finished)
        #expect(words.map(\.location) == words.map(\.location).sorted())
    }
}
