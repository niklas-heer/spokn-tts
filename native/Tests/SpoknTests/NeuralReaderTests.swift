import Testing
import AVFoundation
@testable import Spokn

/// Says each word as 0.1 s of audio whose samples carry the word's place in the text,
/// so a test can tell exactly what was played.
nonisolated final class FakeSource: SpeechSource, @unchecked Sendable {
    static let rate = 1_000.0
    private let lock = NSLock()
    private var spokenTexts: [String] = []
    private var cancelled = 0
    private var spelled: [Int: [String]] = [:]
    var delay: Duration = .zero
    /// The voice stops after this many words until the test raises it.
    var allowed: Int { get { lock.withLock { allowance } } set { lock.withLock { allowance = newValue } } }
    private var allowance = Int.max
    /// The recognizer hears nothing in the first recordings.
    var unheard = 0
    var failing = false
    /// The recognizer now hears every word this much later.
    var lag: TimeInterval = 0
    /// This voice arrives but can't speak.
    var mute: String?
    /// The engine finds a broken file of this voice and throws it away.
    var damaged: String?
    var texts: [String] { lock.withLock { spokenTexts } }
    var cancellations: Int { lock.withLock { cancelled } }
    /// Voices by key that still have to be downloaded.
    var missing: Set<String> = []
    /// The recognizer is still loading.
    var holdsTiming = false
    var holdsDownloads = false, failsDownloads = false
    /// Like a voice with a thread of its own: it answers nobody while it speaks.
    var isSingleMinded = false
    private var speaking = 0
    func prepare(_ voice: NaturalVoice, timing: Bool, progress: (@Sendable (SpeechPreparation) -> Void)?) async throws {
        while isSingleMinded, lock.withLock({ speaking > 0 }) { try await Task.sleep(for: .milliseconds(2)) }
        while timing, holdsTiming { try await Task.sleep(for: .milliseconds(2)) }
        if damaged == voice.key { damaged = nil; missing.insert(voice.key); throw MacIntegration.CaptureError(message: "damaged") }
        guard missing.contains(voice.key) else { return }
        guard let progress else { throw MacIntegration.CaptureError(message: "missing") }
        progress(SpeechPreparation(stage: .voice, fraction: 0.5))
        while holdsDownloads { try await Task.sleep(for: .milliseconds(2)) }
        if failsDownloads { throw MacIntegration.CaptureError(message: "offline") }
        missing.remove(voice.key)
    }
    func sampleRate(of voice: NaturalVoice) -> Double { Self.rate }
    /// Not every Mac can run them, so tests that need them say so.
    var hasZonos = false
    func isInstalled(_ voice: NaturalVoice) -> Bool { (hasZonos || voice.engine != .zonos) && !missing.contains(voice.key) }
    func speak(_ text: SpokenText, voice: NaturalVoice) async throws -> AsyncThrowingStream<SpeechPiece, Error> {
        if failing || mute == voice.key { throw MacIntegration.CaptureError(message: "no voice") }
        let names = text.words.map { (text.text as NSString).substring(with: $0.spoken) }
        let words = voice.timesItself ? text.words.enumerated().map { AudioWord(range: $0.element.source, start: Double($0.offset) / 10, end: Double($0.offset) / 10 + 0.09) } : []
        let number = lock.withLock { spokenTexts.append(text.phrased); spelled[spokenTexts.count] = names; return spokenTexts.count }
        let delay = delay
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                self?.lock.withLock { self?.speaking += 1 }
                defer { self?.lock.withLock { self?.speaking -= 1 } }
                for index in names.indices {
                    if delay != .zero { try? await Task.sleep(for: delay) }
                    while let self, self.allowed <= index, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
                    if Task.isCancelled { break }
                    continuation.yield(SpeechPiece(samples: Array(repeating: Float(number) + Float(index) / 1_000, count: 100), words: Array(words.prefix(index + 1))))
                }
                continuation.finish()
            }
            continuation.onTermination = { [weak self] end in
                if case .cancelled = end { self?.lock.withLock { self?.cancelled += 1 } }
                task.cancel()
            }
        }
    }
    func words(in samples: [Float], sampleRate: Double) async throws -> [WordAlignment.Heard] {
        guard let first = samples.first, Int(first) > unheard else { return [] }
        let names = lock.withLock { spelled[Int(first)] ?? [] }
        return names.prefix(samples.count / 100).enumerated().map {
            WordAlignment.Heard(word: $0.element, start: Double($0.offset) / 10 + lag, end: Double($0.offset) / 10 + lag + 0.09)
        }
    }
}

final class FakeOutput: SpeechOutput {
    private(set) var appended = 0
    private(set) var consumed = 0
    private(set) var flushes = 0
    private(set) var playing = false
    var heard: Double { Double(consumed) }
    var rate: Float = 1
    var onInterruption: (() -> Void)?
    var onDeviceLost: (() -> Void)?
    private(set) var gaps = 0
    private var starved = true
    /// The device is broken.
    var refuses = false
    private var buffer: [Float] = []
    private(set) var played: [Float] = []
    func open(sampleRate: Double) throws {}
    func append(_ samples: ArraySlice<Float>) { buffer += samples; appended += samples.count }
    func play() throws {
        if refuses { throw MacIntegration.CaptureError(message: "no output") }
        playing = true; holding = false
    }
    private(set) var holding = false
    func hold() throws { if refuses { throw MacIntegration.CaptureError(message: "no output") }; playing = false; holding = true }
    func pause() { playing = false; holding = false }
    func flush() { buffer = []; appended = 0; consumed = 0; flushes += 1; gaps = 0; starved = true }
    func close() {}
    /// Lets the listener hear up to this much.
    func listen(_ seconds: Double) {
        guard playing else { return }
        let wanted = Int(seconds * FakeSource.rate), count = min(wanted, buffer.count)
        if count < wanted, count > 0 || !starved { gaps += 1 }
        starved = count < wanted
        played += buffer.prefix(count); buffer.removeFirst(count); consumed += count
    }
}

@Suite @MainActor struct NeuralReaderTests {
    let voice = NaturalVoice(engine: .pocket, name: "Test", key: "test", language: "en", character: "Test")
    static let text = "The first sentence has quite a few words in it so that it easily fills one clip all alone by itself. The second sentence also carries enough words to become a clip of its very own in this small test. The third sentence ends the text and it is just as long as the two that came before it today."
    func document(_ text: String = text) -> ReadingDocument { ReadingDocument(attributedText: NSAttributedString(string: text)) }
    /// How many clips the text is spoken in.
    var clips: Int { VoiceReviewTests.plan(document()).count }
    func eventually(_ message: Comment? = nil, _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), message)
    }

    @Test func everyWordIsSaidOnceInOrderWithoutGaps() async {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        let document = document()
        var words: [NSRange] = [], sentences: [NSRange] = [], finished = false, failure: String?
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.onSentence = { sentences.append($0) }
        reader.onFinish = { finished = true }
        reader.onError = { failure = $0.localizedDescription }
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { output.appended > 100 }
        output.listen(0.05)
        for count in 1...document.words.count {
            await eventually("Word \(count)") { words.count == count }
            await eventually { output.appended - output.consumed >= 100 || count >= document.words.count - 1 }
            output.listen(0.1)
        }
        await eventually { finished }
        #expect(failure == nil)
        #expect(source.texts.joined().filter { !$0.isWhitespace } == document.text.filter { !$0.isWhitespace })
        #expect(output.played.count == document.words.count * 100)
        #expect(output.played == output.played.sorted(), "Clips must play in reading order")
        #expect(words == document.words)
        #expect(sentences == document.sentences)
    }
    @Test func soundStartsBeforeTheSentenceIsFinished() async {
        let source = FakeSource(), output = FakeOutput()
        source.allowed = 3
        let reader = NeuralReader(source: source, output: output)
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually("The first pieces play while the rest is still being made") { output.appended == 300 }
        reader.stop()
    }
    @Test func aJumpDoesNotWaitForTheOldSentence() async {
        let source = FakeSource(), output = FakeOutput(); source.isSingleMinded = true; source.allowed = 3
        let reader = NeuralReader(source: source, output: output), document = document()
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { output.appended == 300 }
        reader.start(document: document, offset: document.words[40].location, voice: voice)
        await eventually("The old sentence never ends by itself") { source.texts.count == 2 && output.appended == 300 }
        reader.stop()
    }
    @Test func aSentenceThatIsJustBeginningPlaysBeforeItIsFinished() async {
        let source = FakeSource(), output = FakeOutput(); source.isSingleMinded = true; source.hasZonos = true; source.allowed = 0
        let june = NaturalVoice(engine: .zonos, name: "June", key: "June", language: "en", character: "Test")
        let reader = NeuralReader(source: source, output: output), document = document()
        var words: [NSRange] = []
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.rate = 2
        reader.start(document: document, offset: 0, voice: june)
        await eventually { source.texts.count == 1 }
        // Somebody clicks its first word before there is any sound.
        reader.start(document: document, offset: 0, voice: june)
        source.allowed = 8
        await eventually("0.8 s are enough at double speed") { output.playing }
        output.listen(0.05)
        await eventually { !words.isEmpty }
        #expect(source.texts.count == 1)
        reader.stop()
    }
    @Test func finishedSpeechIsMarkedWhileTheVoiceIsBusy() async {
        let source = FakeSource(), output = FakeOutput(); source.isSingleMinded = true; source.hasZonos = true; source.delay = .milliseconds(2)
        let june = NaturalVoice(engine: .zonos, name: "June", key: "June", language: "en", character: "Test")
        let reader = NeuralReader(source: source, output: output), document = document()
        var words: [NSRange] = []
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.start(document: document, offset: 0, voice: june)
        await eventually { source.texts.count == 2 }
        // The second sentence never ends, and somebody goes back to the first one.
        source.allowed = 1; words = []
        reader.start(document: document, offset: document.words[2].location, voice: june)
        output.listen(0.05)
        await eventually { words.first == document.words[2] }
        reader.stop()
    }
    @Test func aHoleBetweenFinishedSentencesIsFilledOnce() async {
        let source = FakeSource(), output = FakeOutput(); source.delay = .milliseconds(2)
        let names = ["red", "green", "blue", "black", "white", "brown", "grey", "pink", "gold", "silver"]
        let document = document(names.map { "The \($0) sentence has quite a few words in it so that it easily fills one clip all alone by itself without any help from others." }.joined(separator: " "))
        let reader = NeuralReader(source: source, output: output)
        // Something later is finished, and what comes after it isn't. Then somebody goes back.
        reader.start(document: document, offset: document.sentences[1].location, voice: voice)
        await eventually { source.texts.count == 3 }
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { source.texts.contains { $0.contains("silver") } || source.texts.count > 20 }
        #expect(source.texts.filter { $0.contains("red") }.count == 1)
        reader.stop()
    }
    @Test func aVoiceThatTimesItselfNeedsNoRecognizer() async {
        let source = FakeSource(), output = FakeOutput(); source.hasZonos = true; source.holdsTiming = true; source.unheard = .max
        let reader = NeuralReader(source: source, output: output), document = document()
        var words: [NSRange] = []
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.start(document: document, offset: 0, voice: NaturalVoice(engine: .zonos, name: "June", key: "June", language: "en", character: "Test"))
        await eventually { output.appended > 100 }
        output.listen(0.05)
        for count in 1...document.words.count {
            await eventually("Word \(count)") { words.count == count }
            await eventually { output.appended - output.consumed >= 100 || count >= document.words.count - 1 }
            output.listen(0.1)
        }
        #expect(words == document.words)
        // Without a recognizer the others would get one clip per sentence. This one keeps short sentences together.
        #expect(source.texts.count == clips)
        reader.stop()
    }
    @Test func theVoiceDoesNotWaitForTheWordTimer() async {
        let source = FakeSource(), output = FakeOutput()
        source.holdsTiming = true
        let reader = NeuralReader(source: source, output: output)
        var word: NSRange?
        reader.onWord = { if let range = $0 { word = range } }
        // As at launch: warming up is still busy when the first reading starts.
        reader.warm(voice)
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually { output.appended > 1_000 }
        output.listen(0.25)
        #expect(word == nil)
        source.holdsTiming = false
        await eventually("The marks catch up") { word != nil }
        reader.stop()
    }
    @Test func jumpsInsideFinishedSpeechReuseIt() async throws {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        let document = document()
        var word: NSRange?
        reader.onWord = { if let range = $0 { word = range } }
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { source.texts.count == clips && reader.isSettled }
        output.listen(0.2)
        for index in [30, 4, 45, 0, 21] {
            let target = document.words[index]
            reader.start(document: document, offset: target.location, voice: voice)
            #expect(output.appended > 0, "Finished speech is queued before start returns")
            output.listen(0.03)
            await eventually("Jump to word \(index)") { word == target }
        }
        #expect(source.texts.count == clips, "Nothing is generated twice")
        reader.stop()
    }
    @Test func jumpAheadOfTheVoiceStartsThereAndFillsTheRestLater() async {
        let source = FakeSource(), output = FakeOutput()
        source.allowed = 5
        let reader = NeuralReader(source: source, output: output)
        let document = document()
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { source.texts.count == 1 && output.appended > 0 }
        let target = document.words[50].location
        reader.start(document: document, offset: target, voice: voice)
        await eventually { source.texts.count == 2 }
        #expect(source.texts[1] == (document.text as NSString).substring(from: target))
        await eventually("The voice stops working on the part nobody listens to") { source.cancellations == 1 }
        source.allowed = .max
        reader.start(document: document, offset: 0, voice: voice)
        var finished = false
        reader.onFinish = { finished = true }
        for _ in 0..<2_000 where !finished { output.listen(0.02); try? await Task.sleep(for: .milliseconds(3)) }
        #expect(finished)
        #expect(source.texts.dropFirst().filter { $0 == (document.text as NSString).substring(from: target) }.count == 1)
    }
    /// Whoever jumps to "December" and then back must still hear the whole date.
    @Test func aJumpIntoADateDoesNotCutItLater() async {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        let document = document("Am 27. Dezember geht es endlich los. " + "Danach ist das ganze Haus für viele Wochen wieder still und leer.")
        reader.start(document: document, offset: (document.text as NSString).range(of: "Dezember").location, voice: voice)
        await eventually { source.texts.joined().contains("leer.") && reader.isSettled }
        let count = source.texts.count
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { source.texts.count > count && reader.isSettled }
        #expect(source.texts.dropFirst(count).first?.hasPrefix("Am siebenundzwanzigsten Dezember geht") == true, "\(source.texts)")
        reader.stop()
    }
    @Test func pauseKeepsThePlaceAndStopSilencesLateResults() async throws {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        var words: [NSRange] = [], finished = false
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.onFinish = { finished = true }
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually { output.appended > 500 }
        for count in 1...3 { output.listen(count == 1 ? 0.03 : 0.1); await eventually { words.count == count } }
        reader.pause()
        #expect(!output.playing)
        let before = words
        output.listen(1); try await Task.sleep(for: .milliseconds(150))
        #expect(words == before)
        reader.resume()
        output.listen(0.2)
        await eventually { words.count > before.count }
        reader.stop()
        let count = words.count
        output.listen(5); try await Task.sleep(for: .milliseconds(100))
        #expect(words.count == count)
        #expect(!finished)
    }
    @Test func anotherVoiceOrTextNeverPlaysOldAudio() async {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        let first = document()
        reader.start(document: first, offset: 0, voice: voice)
        await eventually { source.texts.count == clips }
        reader.start(document: first, offset: 0, voice: NaturalVoice(engine: .pocket, name: "Other", key: "other", language: "en", character: "Test"))
        await eventually { source.texts.count == clips * 2 }
        await eventually { output.appended > 0 }
        output.listen(0.1)
        #expect(output.played.last.map { Int($0) } == clips + 1)
        reader.start(document: document(), offset: 0, voice: NaturalVoice(engine: .pocket, name: "Other", key: "other", language: "en", character: "Test"))
        await eventually { source.texts.count == clips * 3 }
        reader.stop()
    }
    @Test func speechNobodyCanRecognizeIsMadeAgainOnlyBeforeItIsHeard() async {
        let source = FakeSource(), output = FakeOutput()
        source.unheard = 2
        let reader = NeuralReader(source: source, output: output)
        // Long enough that the second clip waits outside the output buffer.
        let long = document("This sentence is so long that nobody could listen to all of it before the voice has finished the next one, because it goes on and on and simply does not want to come to its end. The second sentence also carries enough words to become a clip of its very own in this small test.")
        reader.start(document: long, offset: 0, voice: voice)
        await eventually { source.texts.count == 3 }
        #expect(source.texts.filter { $0 == source.texts[0] }.count == 1, "Never replace what already plays")
        #expect(source.texts.filter { $0 == source.texts[1] }.count == 2)
        reader.stop()
    }
    @Test func aVoiceThatFailsReportsOnceAndCanBeRetried() async {
        let source = FakeSource(), output = FakeOutput()
        source.failing = true
        let reader = NeuralReader(source: source, output: output), document = document()
        var failures: [String] = []
        reader.onError = { failures.append($0.localizedDescription) }
        reader.start(document: document, offset: 0, voice: voice)
        await eventually { !failures.isEmpty }
        #expect(failures.count == 1)
        source.failing = false
        var finished = false
        reader.onFinish = { finished = true }
        reader.start(document: document, offset: 0, voice: voice)
        for _ in 0..<2_000 where !finished { output.listen(0.1); try? await Task.sleep(for: .milliseconds(2)) }
        #expect(finished, "Retry reads the same text to its end")
        #expect(output.played.count == document.words.count * 100)
        #expect(failures.count == 1)
    }
    @Test func aSlowVoicePausesOnceAndCollectsAReserve() async {
        let source = FakeSource(), output = FakeOutput()
        source.allowed = 3
        let reader = NeuralReader(source: source, output: output)
        var waiting: [Bool] = []
        reader.onWaiting = { waiting.append($0) }
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually { output.appended == 300 }
        output.listen(0.2); await eventually { waiting == [false] }
        output.listen(0.2)
        await eventually { waiting == [false, true] }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(waiting == [false, true]); #expect(reader.underruns == 1)
        #expect(!output.playing); #expect(output.holding, "The listener still expects sound")
        source.allowed = 6
        await eventually { output.appended == 600 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!output.playing, "A few words would only run dry again")
        source.allowed = .max
        await eventually { output.playing }
        output.listen(0.2); await eventually { waiting == [false, true, false] }
        #expect(reader.underruns == 1)
        reader.stop()
    }
    @Test func aBrokenOutputEndsTheReadingForGood() async {
        let source = FakeSource(), output = FakeOutput()
        let reader = NeuralReader(source: source, output: output)
        let long = document(Array(repeating: Self.text, count: 20).joined(separator: " "))
        var failures = 0
        reader.onError = { _ in failures += 1 }
        reader.rate = 2
        reader.start(document: long, offset: long.words[5].location, voice: voice)
        await eventually { output.appended > 2_000 }
        output.refuses = true
        reader.start(document: long, offset: long.words[8].location, voice: voice)
        #expect(failures == 1)
        try? await Task.sleep(for: .milliseconds(50))
        let count = source.texts.count
        try? await Task.sleep(for: .milliseconds(150))
        #expect(source.texts.count == count, "Nobody listens anymore"); #expect(failures == 1)
    }
    @Test func lateWordTimesDoNotMoveAPausedReading() async {
        let source = FakeSource(), output = FakeOutput()
        source.allowed = 6
        let reader = NeuralReader(source: source, output: output)
        var words: [NSRange] = []
        reader.onWord = { if let word = $0 { words.append(word) } }
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually { output.appended == 600 }
        output.listen(0.35); reader.pause()
        let before = words
        source.allowed = .max
        await eventually { reader.isSettled }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(words == before)
        reader.resume()
        await eventually { words.count > before.count }
        reader.stop()
    }
    @Test(arguments: [0.06, 0.6]) func betterWordTimesNeverPullTheMarkBackAndForth(lag: TimeInterval) async {
        let source = FakeSource(), output = FakeOutput()
        source.allowed = 9
        let reader = NeuralReader(source: source, output: output)
        var words: [NSRange?] = []
        reader.onWord = { words.append($0) }
        reader.start(document: document(), offset: 0, voice: voice)
        await eventually { output.appended == 900 }
        output.listen(0.28)
        let marked = document().words[3], next = document().words[4]
        await eventually { (words.last ?? nil) == marked }
        source.lag = lag; source.allowed = .max
        await eventually { reader.isSettled }
        try? await Task.sleep(for: .milliseconds(60))
        // A small correction leaves the mark where it is. A wrong mark goes away.
        let mark = words.last ?? nil
        #expect(lag < 0.5 ? mark == marked : mark == nil)
        if lag < 0.5 {
            output.listen(0.15)
            await eventually { (words.last ?? nil) == next }
            let places = words.compactMap { $0?.location }
            #expect(places == places.sorted())
        }
        reader.stop()
    }
    /// Random listening sessions: whatever the reader does, clips stay in order and the end is reached.
    @Test(arguments: 1...12) func randomSessionsAlwaysReachTheEnd(seed: Int) async {
        var random = SystemRandomNumberGenerator.seeded(seed)
        let source = FakeSource(), output = FakeOutput()
        source.delay = .milliseconds(seed % 3)
        let reader = NeuralReader(source: source, output: output)
        let document = document()
        var finished = false, failure: String?, last: NSRange?
        reader.onFinish = { finished = true }
        reader.onError = { failure = $0.localizedDescription }
        reader.onWord = { if let word = $0 { last = word } }
        reader.start(document: document, offset: 0, voice: voice)
        for _ in 0..<25 {
            switch Int.random(in: 0..<5, using: &random) {
            case 0: reader.pause(); reader.resume()
            case 1: reader.rate = Float.random(in: 0.5...2, using: &random)
            case 2: reader.start(document: document, offset: document.words.randomElement(using: &random)!.location, voice: voice)
            default: output.listen(Double.random(in: 0...0.6, using: &random))
            }
            try? await Task.sleep(for: .milliseconds(Int.random(in: 0...6, using: &random)))
        }
        finished = false
        reader.start(document: document, offset: document.words[40].location, voice: voice)
        for _ in 0..<2_000 where !finished { output.listen(0.03); try? await Task.sleep(for: .milliseconds(3)) }
        #expect(failure == nil)
        #expect(finished)
        #expect(last == document.words.last)
    }
}

nonisolated struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
nonisolated extension SystemRandomNumberGenerator { static func seeded(_ seed: Int) -> SeededGenerator { SeededGenerator(state: UInt64(seed)) } }

@Suite @MainActor struct SpeechLibraryTests {
    func clip(_ location: Int, _ length: Int, seconds: Double = 1, complete: Bool = true) -> SpeechClip {
        let clip = SpeechClip(range: NSRange(location: location, length: length), spoken: SpokenText("", language: "en"), sampleRate: 1_000)
        clip.append(Array(repeating: 0, count: Int(seconds * 1_000))); clip.complete = complete
        return clip
    }
    @Test func gapsAndReserveFollowTheClips() {
        var library = SpeechLibrary()
        #expect(library.gap(from: 0, length: 100) == 0)
        library.insert(clip(40, 20)); library.insert(clip(0, 30, seconds: 2))
        #expect(library.gap(from: 0, length: 100) == 30)
        #expect(library.nextStart(after: 30) == 40)
        library.insert(clip(30, 10))
        #expect(library.gap(from: 5, length: 100) == 60)
        #expect(library.gap(from: 0, length: 60) == nil)
        #expect(abs(library.ready(from: library.clip(at: 0)!, time: 0.5) - 3.5) < 0.001)
    }
    @Test func aPlaceWithoutATimeIsSpokenAgainInsteadOfGuessed() {
        let clip = clip(100, 200, seconds: 10)
        #expect(clip.time(for: 100) == 0)
        #expect(clip.time(for: 180) == nil, "Nothing was recognized")
        clip.words = [AudioWord(range: NSRange(location: 110, length: 5), start: 1, end: 1.4), AudioWord(range: NSRange(location: 200, length: 5), start: 6, end: 6.4)]
        #expect(clip.time(for: 112) == 0.97)
        #expect(clip.time(for: 125) == 0.97, "One word missed: a little early is fine")
        #expect(clip.time(for: 180) == nil)
        #expect(clip.time(for: 290) == nil)
        #expect(clip.time(for: 105) == 0)
    }
    @Test func memoryStaysBoundedAndKeepsWhatIsNear() {
        var library = SpeechLibrary(byteLimit: 5 * 4_000)
        for index in 0..<10 { library.insert(clip(index * 10, 10)) }
        library.trim(around: 45)
        #expect(library.bytes <= library.byteLimit)
        #expect(library.clip(at: 45) != nil)
        #expect(library.clip(at: 55) != nil)
        #expect(library.clip(at: 5) == nil)
    }
    @Test(arguments: ["en", "de"]) func plansCoverTheTextExactlyInWholeSentences(language: String) {
        let sentence = language == "de" ? "Der Zug hält heute nicht in Hanau, weil dort gebaut wird. Bitte steigen Sie um. " : "The train will not stop here today, because of works. Please change. "
        let text = String(repeating: sentence, count: 30) + String(repeating: "ein sehr langer Satz ohne Ende ", count: 30) + String(repeating: "x", count: 700)
        let document = ReadingDocument(attributedText: NSAttributedString(string: text))
        var position = 0, joined = ""
        while position < document.utf16Count {
            let range = SpeechPlan.range(in: document, from: position)
            #expect(range.length > 0 && range.length <= SpeechPlan.longest)
            guard range.length > 0 else { return }
            joined += (text as NSString).substring(with: range); position = NSMaxRange(range)
        }
        #expect(joined == text)
        let bounded = SpeechPlan.range(in: document, from: 0, before: 25)
        #expect(bounded == NSRange(location: 0, length: 25))
    }
}

@Suite struct TurnsTests {
    /// Two readings that need the same model load it once, also when the first one gives up.
    @Test func oneCallerAtATime() async throws {
        actor Log { var running = 0, most = 0, done = 0; func enter() { running += 1; most = max(most, running) }; func leave() { running -= 1; done += 1 } }
        let turns = Turns(), log = Log()
        let work: @Sendable () async throws -> Void = { await log.enter(); try? await Task.sleep(for: .milliseconds(10)); await log.leave(); try Task.checkCancellation() }
        let tasks = (0..<5).map { _ in Task { try await turns.take("a", work) } }
        tasks[0].cancel(); tasks[2].cancel()
        for task in tasks { _ = await task.result }
        #expect(await log.most == 1); #expect(await log.done >= 3)
        try await turns.take("a", work)
        #expect(await log.done >= 4)
        // Whoever gives up doesn't wait for the one in front.
        let first = Task { try await turns.take("b") { try await Task.sleep(for: .seconds(20)) } }
        try await Task.sleep(for: .milliseconds(20))
        let second = Task { try await turns.take("b", work) }, begin = Date()
        try await Task.sleep(for: .milliseconds(20)); second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(Date().timeIntervalSince(begin) < 5)
        first.cancel(); _ = await first.result
        try await turns.take("b", work)
    }
}

@Suite struct WordAlignmentTests {
    func heard(_ words: [String]) -> [WordAlignment.Heard] {
        words.enumerated().map { .init(word: $0.element, start: Double($0.offset), end: Double($0.offset) + 0.5) }
    }
    func matched(_ text: String, _ words: [String], partial: Bool = false) -> [(String, Double)] {
        WordAlignment.match(SpokenText(text, language: "en"), heard: heard(words), partial: partial).map { ((text as NSString).substring(with: $0.range), $0.start) }
    }
    @Test func repeatedWordsAndMisspellingsKeepTheirPlace() {
        let result = matched("Hello 👋 world. Hello brave new world.", ["Hello", "world", "Hello", "grave", "new", "world"])
        #expect(result.map(\.0) == ["Hello", "world", "Hello", "brave", "new", "world"])
        #expect(result.map(\.1) == [0, 1, 2, 3, 4, 5])
    }
    @Test func namesTheRecognizerRespellsStillGetTheirTime() {
        #expect(matched("Then Kyutai shipped it", ["Then", "Qtai", "shipped", "it"]).map(\.0) == ["Then", "Kyutai", "shipped", "it"])
        #expect(matched("I waited 12 days", ["I", "waited", "twelve", "days"]).map(\.0) == ["I", "waited", "12", "days"])
    }
    @Test func somethingElseEntirelyGetsNoTimes() {
        #expect(matched("cat dog", ["ink", "pen"]).isEmpty)
        #expect(matched("one two cat dog fox five six", ["one", "two", "ink", "pen", "rug", "five", "six"]).map(\.0) == ["one", "two", "five", "six"])
    }
    @Test func missedWordsStayWithoutATime() {
        #expect(matched("one two three four five six", ["one", "two", "five", "six"]).map(\.0) == ["one", "two", "five", "six"])
    }
    @Test func growingAudioDoesNotReachAhead() {
        let result = matched("The train and the bus and the car and the train again", ["The", "train"], partial: true)
        #expect(result.map(\.0) == ["The", "train"])
        #expect(result.map(\.1) == [0, 1])
    }
    @Test func nonsenseIsIgnored() {
        #expect(WordAlignment.match(SpokenText("Hello", language: "en"), heard: [.init(word: "Hello", start: .nan, end: 1), .init(word: "Hello", start: 2, end: 1)]).isEmpty)
        #expect(matched("", ["Hello"]).isEmpty)
    }
}

@Suite struct ClauseSplitterTests {
    @Test func cutsAtTheCalmestPlaceAndLosesNothing() {
        let text = "Danach haben wir die Rechnungen aus drei Monaten verglichen, was zwei Leute fast eine Woche gekostet hat. Die neue Version prüft jede Datei, bevor sie die Datenbank anfasst, und sagt in klaren Worten, was fehlt."
        let pieces = ClauseSplitter.split(text)
        #expect(pieces.joined(separator: " ") == text)
        #expect(pieces.allSatisfy { $0.count <= 110 })
        #expect(pieces[0].hasSuffix("gekostet hat."))
        #expect(ClauseSplitter.split("Kurz.") == ["Kurz."])
        #expect(ClauseSplitter.split("My younger sister just turned 25. Her friends organized a wonderful surprise dinner at her favorite place in town.")[0].hasSuffix("25."))
        #expect(ClauseSplitter.split("Here are the rules. 1. The first rule is very long and has lots of words so it must be split somewhere in the middle of the sentence.").allSatisfy { !$0.hasSuffix("1.") })
        #expect(ClauseSplitter.split(" … ").isEmpty)
        let endless = String(repeating: "a", count: 250)
        #expect(ClauseSplitter.split(endless).joined() == endless)
        #expect(ClauseSplitter.split("Text " + endless + "  " + endless).joined() == "Text" + endless + endless)
        #expect(ClauseSplitter.split("Version 1.75 " + String(repeating: "läuft gut ", count: 12)).allSatisfy { !$0.hasSuffix("1.") })
    }
    @Test func noFewWordsAreLeftBehind() {
        for text in ["Als wir am Abend endlich in dem kleinen Dorf an der Küste ankamen, war die lange Suche nach einem Zimmer endlich beendet.",
                     "Die Kolleginnen und Kollegen aus der Verwaltung haben die Unterlagen für das kommende Jahr schon vor drei Wochen beendet.",
                     "Niemand hatte gedacht, dass die vielen kleinen Schritte der letzten Monate am Ende zu so einem schönen Ergebnis führen, endlich."] {
            let pieces = ClauseSplitter.split(text)
            #expect(pieces.joined(separator: " ") == text)
            #expect(pieces.count == 2 && pieces.allSatisfy { $0.count >= 40 }, "\(pieces)")
        }
        #expect(ClauseSplitter.split("Als wir am Abend endlich in dem kleinen Dorf an der Küste ankamen, war die lange Suche nach einem Zimmer endlich beendet.")[0].hasSuffix("ankamen,"))
    }
    @Test func everyPieceFitsTheModel() {
        // Umlauts count twice, so 110 characters can be too much.
        let umlauts = String(repeating: "Übergrößen für höhere Bäume ", count: 14), mixed = String(repeating: "Größe ändern, prüfen … ", count: 20), endless = String(repeating: "ä", count: 300)
        for text in [umlauts, mixed, endless, "Ja. " + umlauts] {
            for piece in ClauseSplitter.split(text) {
                #expect(piece.count <= 110)
                #expect("<de>\(piece).</de>".decomposedStringWithCompatibilityMapping.unicodeScalars.count <= 128)
            }
        }
        #expect(ClauseSplitter.split(endless).joined() == endless)
    }
    @Test func aCharacterTheModelCannotHoldIsLeftOut() {
        let tower = "a" + String(repeating: "\u{301}", count: 200)
        #expect(ClauseSplitter.split("Vorher " + tower + " nachher") == ["Vorher", "nachher"] || ClauseSplitter.split("Vorher " + tower + " nachher") == ["Vorher " + "nachher"])
        #expect(ClauseSplitter.split(tower).isEmpty)
    }
    @Test func datesAndTitlesStayInOnePiece() {
        for text in ["Wir reisen gemeinsam mit unseren Freunden und der ganzen Familie am siebenundzwanzigsten Dezember in ein kleines Dorf in den bayerischen Alpen und kommen erst im Frühling zurück.",
                     "Die meisten aus unserer Gruppe kommen schon seit vielen Jahren mit der 14. Generation von Rechnern gut zurecht und wollen auch in Zukunft keine neuen kaufen müssen."] {
            #expect(ClauseSplitter.split(text).allSatisfy { !$0.hasSuffix("siebenundzwanzigsten") && !$0.hasSuffix("14.") })
        }
    }
    @Test func numbersAndNamesStayInOnePiece() {
        let number = "eins\u{A0}Komma\u{A0}sieben\u{A0}fünf"
        for padding in 0..<60 {
            let text = String(repeating: "a", count: padding) + " " + String(repeating: "wort ", count: 16) + "am 5. mai um \(number) Prozent bei Dr. Müller und noch einmal weiter bis zum Ende der Straße"
            let pieces = ClauseSplitter.split(text)
            #expect(pieces.contains { $0.contains(number) } && pieces.contains { $0.contains("5. mai") } && pieces.contains { $0.contains("Dr. Müller") }, "\(pieces)")
        }
        let long = Array(repeating: "sieben", count: 40).joined(separator: "\u{A0}")
        #expect(ClauseSplitter.split(long).flatMap { $0.split(separator: "\u{A0}") }.allSatisfy { $0 == "sieben" })
    }
}

@Suite struct SpeechRingTests {
    func render(_ ring: SpeechRing, _ count: Int) -> [Float] {
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: count); defer { buffer.deallocate() }
        _ = ring.render(buffer, count: count, hostTime: 1)
        return Array(UnsafeBufferPointer(start: buffer, count: count))
    }
    @Test func playsEverySampleOnceAcrossTheSeam() {
        let ring = SpeechRing(capacity: 1_000)
        ring.setPlaying(true)
        var next: Float = 1, output: [Float] = []
        for _ in 0..<20 {
            ring.write((0..<300).map { _ in defer { next += 1 }; return next }[...])
            output += render(ring, 300)
        }
        #expect(ring.reading.consumed == 6_000)
        #expect(Array(output.dropFirst(192)) == (193...6_000).map(Float.init))
    }
    @Test func runningDryAddsSilenceWithoutLosingThePlace() {
        let ring = SpeechRing(capacity: 1_000)
        ring.setPlaying(true)
        ring.write(Array(repeating: 1, count: 400)[...])
        let output = render(ring, 500)
        #expect(output.suffix(100).allSatisfy { $0 == 0 })
        #expect(ring.reading.consumed == 400)
        #expect(ring.reading.starved)
    }
    @Test func silenceAfterTheLastWordKeepsTheClockRunning() {
        let ring = SpeechRing(capacity: 1_000)
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 300); defer { buffer.deallocate() }
        ring.setPlaying(true)
        ring.write(Array(repeating: 1, count: 400)[...])
        for time in 1...6 { _ = ring.render(buffer, count: 300, hostTime: UInt64(time)) }
        // The last sound left with the second block. Time since then counts as listening.
        #expect(ring.reading.before == 300)
        #expect(ring.reading.hostTime == 2)
    }
    @Test func pausingAfterTheLastSampleStillReachesTheEnd() {
        let ring = SpeechRing(capacity: 1_000)
        ring.setPlaying(true)
        ring.write(Array(repeating: 1, count: 300)[...])
        _ = render(ring, 300)
        ring.setPlaying(false); ring.setPlaying(true)
        #expect(ring.reading.hostTime > 0, "Nothing more will be rendered, so the clock has to run by itself")
        #expect(ring.reading.before == 300)
    }
    @Test func gapsCountOnceEach() {
        let ring = SpeechRing(capacity: 1_000)
        ring.setPlaying(true)
        for _ in 0..<3 { _ = render(ring, 100) }
        #expect(ring.reading.gaps == 0, "Waiting for the first sound is no gap")
        for _ in 0..<2 {
            ring.write(Array(repeating: 1, count: 150)[...])
            for _ in 0..<4 { _ = render(ring, 100) }
        }
        #expect(ring.reading.gaps == 2)
        // Too little for every block: each one ends in silence.
        for _ in 0..<3 { ring.write(Array(repeating: 1, count: 60)[...]); _ = render(ring, 100) }
        #expect(ring.reading.gaps == 5)
    }
    @Test func aLostDeviceRepeatsWhatNobodyHeard() {
        let ring = SpeechRing(capacity: 1_000)
        ring.setPlaying(true)
        ring.write((0..<600).map(Float.init)[...])
        _ = render(ring, 500)
        ring.rewind(to: 250)
        #expect(ring.reading.consumed == 250)
        #expect(render(ring, 300).last == 549)
        ring.rewind(to: 900)
        #expect(ring.reading.consumed == 550, "Never skips ahead")
    }
    @Test func pausingAndJumpingFadeInsteadOfClicking() {
        for jump in [true, false] {
            let ring = SpeechRing(capacity: 2_000)
            ring.setPlaying(true)
            ring.write(Array(repeating: 0.8, count: 1_500)[...])
            _ = render(ring, 500)
            if jump { ring.flush() } else { ring.setPlaying(false) }
            let output = [Float(0.8)] + render(ring, 400)
            let steps = zip(output, output.dropFirst()).map { abs($0 - $1) }
            #expect(steps.max()! < 0.02)
            #expect(output.last == 0)
            #expect(ring.reading.consumed == (jump ? 0 : 500))
        }
    }
    @Test func clockMovesEvenlyThroughUnevenBlocks() {
        var clock = SmoothClock()
        var host: UInt64 = mach_absolute_time()
        let frame = AVAudioTime.hostTime(forSeconds: 1.0 / 60)
        var positions: [Double] = []
        for index in 0..<240 {
            host += frame
            // The speed unit reports positions that are up to 40 ms off.
            let truth = Double(index) * 24_000 / 60
            positions.append(clock.advance(to: truth + Double((index * 7919) % 5 - 2) * 480, speed: 24_000, limit: .infinity, now: host))
        }
        let steps = zip(positions, positions.dropFirst()).map { $1 - $0 }.dropFirst(30)
        #expect(steps.allSatisfy { $0 >= 0 && $0 < 800 })
        #expect(abs(positions.last! - 239 * 400) < 1_000)
    }
}
