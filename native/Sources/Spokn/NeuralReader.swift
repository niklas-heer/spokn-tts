import Foundation

/// Some speech. An engine that knows when it says each word also gives all words of the text so far.
nonisolated struct SpeechPiece: Sendable {
    var samples: [Float]
    var words: [AudioWord] = []
}

/// A synthesized voice and the recognizer that times its words.
nonisolated protocol SpeechSource: Sendable {
    /// Without `progress` nobody would see a download, so files that are missing are an error.
    func prepare(_ voice: NaturalVoice, timing: Bool, progress: (@Sendable (SpeechPreparation) -> Void)?) async throws
    /// Speech in small pieces, as fast as the voice makes it. Ending the iteration stops the work.
    func speak(_ text: SpokenText, voice: NaturalVoice) async throws -> AsyncThrowingStream<SpeechPiece, Error>
    func words(in samples: [Float], sampleRate: Double) async throws -> [WordAlignment.Heard]
    func sampleRate(of voice: NaturalVoice) -> Double
    /// Everything the voice needs is on this Mac.
    func isInstalled(_ voice: NaturalVoice) -> Bool
}

/// Reads a document with a synthesized voice. Sound starts with the first piece of
/// audio, generation runs ahead, and everything already spoken stays ready for jumps.
final class NeuralReader {
    /// True while the listener waits for sound.
    var onWaiting: ((Bool) -> Void)?
    var onWord: ((NSRange?) -> Void)?
    var onSentence: ((NSRange) -> Void)?
    var onFinish: (() -> Void)?
    var onError: ((Error) -> Void)?
    /// The device that was playing is gone. Playback stands still already.
    var onDeviceLost: (() -> Void)?
    var rate: Float = 1 { didSet { output.rate = rate } }

    private struct Placement { let clip: SpeechClip; let tape: Int; let offset: Int }
    private let source: any SpeechSource
    private let output: any SpeechOutput
    private var library = SpeechLibrary()
    private var document: ReadingDocument?
    private var voice: NaturalVoice?
    private var timing = true
    /// The word timer is loaded. Until then the borders of clips are all the reader knows about the
    /// place, so every sentence gets its own.
    private var isTiming = false
    private var session = UUID()
    private var warmup: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var generation: (clip: SpeechClip, task: Task<Void, Never>)?
    private var aligning: (id: UUID, task: Task<Void, Never>)?
    /// Clips whose speech nobody could recognize are made again, once.
    private var retried: Set<Int> = []
    private var failure: Error?
    /// What sits in the output buffer, in playing order.
    private var tape: [Placement] = []
    /// The next piece of audio to hand to the output.
    private var feed: (offset: Int, sample: Int)?
    private var paused = false
    private(set) var audible = false
    /// The voice fell behind. Playback waits until there is something to say again.
    private var refilling = false
    /// Seconds of speech to collect before playback goes on.
    private var needed: TimeInterval = 0
    /// Sound counts from here on as heard, and gaps from here on as new.
    private var silentUntil = 0, knownGaps = 0
    private var word: NSRange?
    private var sentence: NSRange?
    /// Generate at most this many seconds of listening ahead.
    private let lookahead: TimeInterval = 90
    /// Seconds of audio in the output buffer: enough to survive a busy main thread.
    private let cushion: TimeInterval = 2.5
    /// After running dry, collect this much first: one pause is better than many.
    private let reserve: TimeInterval = 0.8
    /// The eye needs a moment to arrive, so the mark leaves slightly early.
    private let lead: TimeInterval = 0.04

    // Read by the latency tests.
    private(set) var startedAt: Date?
    private(set) var soundedAt: Date?
    private(set) var underruns = 0
    /// Nothing is being generated or timed.
    var isSettled: Bool { generation == nil && aligning == nil }

    init(source: any SpeechSource = SpeechEngines(), output: any SpeechOutput = EngineOutput()) {
        self.source = source; self.output = output
        output.onDeviceLost = { [weak self] in self?.paused = true; self?.onDeviceLost?() }
        output.onInterruption = { [weak self] in self?.fail(MacIntegration.CaptureError(message: "The audio output stopped.")) }
    }

    func warm(_ voice: NaturalVoice) {
        guard warmup == nil, source.isInstalled(voice) else { return }
        let source = source
        warmup = Task { [weak self] in
            if (try? await source.prepare(voice, timing: true, progress: nil)) != nil, !voice.timesItself { self?.isTiming = true }
            // A real reading warms the models up just as well, and must not wait for this. A voice on the GPU is ready
            // after its first sound.
            try? await Self.rehearse(voice, with: source, briefly: voice.timesItself) { self?.loop == nil }
            // Building the first audio engine takes a tenth of a second. Its hardware stays off until something plays.
            if let self, self.loop == nil, self.document == nil { try? self.output.open(sampleRate: source.sampleRate(of: voice)) }
            self?.warmup = nil
        }
    }
    /// The first run makes macOS compile the models for this Mac, which takes seconds.
    /// Say something short and something long to nobody, before anyone listens.
    private static func rehearse(_ voice: NaturalVoice, with source: any SpeechSource, briefly: Bool = false, whileTrue goesOn: () -> Bool = { true }) async throws {
        for text in ["Hello there.", "This is a longer sentence that takes the voice about as long to say as most sentences in an article do."] {
            var audio: [Float] = []
            guard goesOn() else { return }
            for try await piece in try await source.speak(SpokenText(text, language: voice.language), voice: voice) {
                guard goesOn(), !briefly else { return }
                audio += piece.samples
            }
            if audio.isEmpty { throw MacIntegration.CaptureError(message: "The voice stayed silent.") }
            if !voice.timesItself { _ = try await source.words(in: audio, sampleRate: source.sampleRate(of: voice)) }
        }
    }
    func isInstalled(_ voice: NaturalVoice) -> Bool { source.isInstalled(voice) }
    /// Downloads and loads a voice without touching what plays now.
    func fetch(_ voice: NaturalVoice, progress: @escaping @Sendable (SpeechPreparation) -> Void) async throws {
        try await source.prepare(voice, timing: true, progress: progress)
        progress(SpeechPreparation(stage: .loading))
        // Only a voice that has spoken may replace one that works.
        try await Self.rehearse(voice, with: source)
        try Task.checkCancellation()
    }
    func start(document: ReadingDocument, offset: Int, voice: NaturalVoice, preview: Bool = false) {
        let sameSpeech = self.document?.id == document.id && self.voice?.identifier == voice.identifier && timing == !preview
        halt()
        startedAt = Date(); soundedAt = nil; underruns = 0
        if !sameSpeech {
            cancelGeneration(); library = SpeechLibrary(); retried = []
            self.document = document; self.voice = voice; timing = !preview
        }
        failure = nil; paused = false; audible = false; silentUntil = 0; knownGaps = 0
        // Fast reading empties the buffer as fast as a busy Mac fills it. Start with a little in hand.
        needed = rate > 1 ? 0.3 * Double(rate) : 0; refilling = needed > 0
        seekFeed(to: offset)
        do {
            try output.open(sampleRate: source.sampleRate(of: voice))
            output.rate = rate
            if refilling { try output.hold() } else { try output.play() }
        } catch { fail(error); return }
        // Finished speech plays right away, whatever the models are busy with.
        let identity = session
        fill()
        watchBuffer(document)
        guard session == identity else { return }
        // The voice does one thing at a time. Whatever isn't needed any more must not hold up the jump.
        cancelDetour(document)
        loop = Task { [weak self] in
            await self?.run(identity)
            if self?.session == identity { self?.loop = nil }
        }
    }
    func pause() { paused = true; output.pause() }
    func resume() {
        paused = false
        do { if refilling { try output.hold() } else { try output.play() } } catch { fail(error) }
    }
    func stop() { halt(); cancelGeneration(); output.pause() }

    /// Ends playback but keeps finished speech and a generation that is still useful.
    private func halt() {
        session = UUID(); loop?.cancel(); loop = nil
        tape = []; feed = nil; word = nil; sentence = nil
        output.flush()
    }
    private func cancelGeneration() {
        guard let running = generation else { return }
        running.task.cancel(); generation = nil
        if !running.clip.complete { library.remove(running.clip) }
    }
    private func fail(_ error: Error) {
        stop()
        onError?(error)
    }

    /// Points the feed at a text position, generating there first if nothing is ready.
    private func seekFeed(to offset: Int) {
        if let clip = library.clip(at: offset) {
            if let time = clip.time(for: offset) {
                feed = (clip.range.location, Int(time * clip.sampleRate)); return
            }
            // The clip is being made but hasn't reached this word. Start over right here.
            if generation?.clip === clip { cancelGeneration() } else { library.remove(clip) }
        }
        feed = (offset, 0)
    }

    private func run(_ identity: UUID) async {
        guard session == identity, let voice, let document else { return }
        do {
            // The voice alone is enough to start. The word timer loads while it speaks.
            let preparation = Task { try await source.prepare(voice, timing: false, progress: nil) }
            defer { preparation.cancel() }
            var isPrepared = false
            if output.appended > 0 || generation != nil {
                // Finished speech plays already, or the sentence is just being made. Both go on while the voice is busy.
                Task {
                    do { try await preparation.value; isPrepared = true }
                    catch { if session == identity, !(error is CancellationError) { failure = error } }
                }
            } else {
                try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
                isPrepared = true
            }
            while !Task.isCancelled, session == identity {
                if let failure { throw failure }
                if isPrepared { generateAhead(document, voice: voice) }
                fill()
                followAlong(document)
                if isFinished(document) { break }
                try await Task.sleep(for: .seconds(pauseUntilNextEvent()))
            }
            guard !Task.isCancelled, session == identity else { return }
            onWord?(nil); output.pause(); onFinish?()
        } catch is CancellationError { }
        catch {
            if session == identity { fail(error) }
        }
    }

    // MARK: - Generating
    private var playhead: (clip: SpeechClip, time: TimeInterval)? {
        let heard = output.heard
        guard let place = tape.last(where: { Double($0.tape) <= heard }) ?? tape.first else { return nil }
        return (place.clip, (Double(place.offset) + max(0, heard - Double(place.tape))) / place.clip.sampleRate)
    }
    /// The text position where playing goes on from.
    private var place: Int { playhead?.clip.range.location ?? feed?.offset ?? 0 }
    /// Ends a generation that isn't the next one the listener will reach, if something else is missing.
    private func cancelDetour(_ document: ReadingDocument) {
        guard let clip = generation?.clip, library.gap(from: place, length: document.utf16Count) != nil else { return }
        if !library.isNext(clip, from: place) { cancelGeneration() }
    }
    private func generateAhead(_ document: ReadingDocument, voice: NaturalVoice) {
        cancelDetour(document)
        let position = place
        guard generation == nil, let gap = library.gap(from: position, length: document.utf16Count) else { return }
        if let playhead, library.ready(from: playhead.clip, time: playhead.time) > lookahead * Double(max(1, rate)) { return }
        library.trim(around: position)
        // Somebody jumped to "Dezember" and back. "Am 27." needs the rest, so that part is spoken again.
        while let next = library.nextStart(after: gap), document.isInsideExpression(next), let clip = library.clip(at: next) { library.remove(clip) }
        let range = SpeechPlan.range(in: document, from: gap, before: library.nextStart(after: gap), single: timing && !isTiming && !voice.timesItself)
        guard range.length > 0 else { return }
        let spoken = SpokenText((document.text as NSString).substring(with: range), language: document.language)
        let clip = SpeechClip(range: range, spoken: spoken, sampleRate: source.sampleRate(of: voice))
        library.insert(clip)
        // Emoji, rules and bullets alone: nothing to say.
        if spoken.words.isEmpty { clip.complete = true; generateAhead(document, voice: voice); return }
        let task = Task { [weak self] in
            guard let self else { return }
            do { try await self.generate(clip, voice: voice) }
            catch is CancellationError { }
            catch { if !Task.isCancelled { self.failure = error } }
            if self.generation?.clip === clip {
                self.generation = nil
                // Nobody will finish it, and Retry must not wait for it.
                if !clip.complete { self.library.remove(clip) }
            }
        }
        generation = (clip, task)
    }
    private func generate(_ clip: SpeechClip, voice: NaturalVoice) async throws {
        for try await piece in try await source.speak(clip.spoken, voice: voice) {
            try Task.checkCancellation()
            clip.append(piece.samples)
            if timing, voice.timesItself { clip.words = piece.words.map { AudioWord(range: NSRange(location: clip.range.location + $0.range.location, length: $0.range.length), start: $0.start, end: $0.end) } }
            fill()
            if timing, !voice.timesItself, aligning == nil, needsTimes(clip) { align(clip, final: false) }
        }
        try Task.checkCancellation()
        clip.complete = true
        fill()
        guard timing, !voice.timesItself else { return }
        // Timing runs beside the next clip, so the voice never waits for it.
        align(clip, final: true)
    }
    /// Word times are urgent only where the listener is about to arrive.
    private func needsTimes(_ clip: SpeechClip) -> Bool {
        guard clip.duration - clip.timed >= 0.7 else { return false }
        guard let playhead else { return clip.range.location == feed?.offset }
        let until: TimeInterval
        if playhead.clip === clip { until = clip.timed - playhead.time }
        else if playhead.clip.end == clip.range.location { until = playhead.clip.duration - playhead.time + clip.timed }
        else { return false }
        return until < 1.2 * Double(rate)
    }
    private func align(_ clip: SpeechClip, final: Bool) {
        let previous = aligning?.task, id = UUID()
        aligning = (id, Task { [weak self] in
            await previous?.value
            await self?.time(clip, final: final)
            if self?.aligning?.id == id { self?.aligning = nil }
        })
    }
    private func time(_ clip: SpeechClip, final: Bool) async {
        guard !clip.timed.isInfinite, library.clip(at: clip.range.location) === clip else { return }
        let samples = clip.samples, rate = clip.sampleRate
        guard !samples.isEmpty, let voice else { return }
        if (try? await source.prepare(voice, timing: true, progress: nil)) != nil { isTiming = true }
        guard let heard = try? await source.words(in: samples, sampleRate: rate) else { return }
        // A final pass may have finished first.
        guard !clip.timed.isInfinite else { return }
        let duration = Double(samples.count) / rate
        // The last word of growing audio may be cut in half.
        let usable = final ? heard : heard.filter { $0.end < duration - 0.2 }
        let spoken = clip.spoken, base = clip.range.location
        let words = await Task.detached { WordAlignment.match(spoken, heard: usable, partial: !final) }.value
        guard !clip.timed.isInfinite else { return }
        if final, words.isEmpty, !tape.contains(where: { $0.clip === clip }), retried.insert(base).inserted {
            library.remove(clip); return
        }
        clip.words = words.map { AudioWord(range: NSRange(location: base + $0.range.location, length: $0.range.length), start: $0.start, end: $0.end) }
        clip.timed = final ? .infinity : max(clip.timed, usable.last?.end ?? 0, duration - 0.6)
    }

    // MARK: - Playing
    /// Moves finished audio into the output buffer, across clip borders without a gap.
    private func fill() {
        while let next = feed, let clip = library.clip(at: next.offset), clip.range.location == next.offset {
            let queued = Double(output.appended - output.consumed) / clip.sampleRate
            let room = Int((cushion * Double(max(1, rate)) - queued) * clip.sampleRate)
            guard room > 0 else { return }
            let count = min(room, clip.samples.count - next.sample)
            if count > 0 {
                if tape.last?.clip !== clip || next.sample == 0 { tape.append(Placement(clip: clip, tape: output.appended, offset: next.sample)) }
                output.append(clip.samples[next.sample..<next.sample + count])
                feed = (next.offset, next.sample + count)
            }
            guard clip.complete, next.sample + max(0, count) >= clip.samples.count else { return }
            feed = (clip.end, 0)
        }
    }
    private func followAlong(_ document: ReadingDocument) {
        // Late word times must not move the marks of a reading that stands still.
        guard !paused else { return }
        watchBuffer(document)
        let heard = output.heard
        while tape.count > 1, Double(tape[1].tape) <= heard { tape.removeFirst() }
        guard timing, output.consumed > 0, let place = tape.first else { return }
        let time = (Double(place.offset) + max(0, heard - Double(place.tape))) / place.clip.sampleRate + lead * Double(rate)
        let current = settled(place.clip.word(at: time)?.range, in: place.clip, at: time)
        let anchor = current ?? NSRange(location: word.map { NSLocationInRange($0.location, place.clip.range) ? $0.location : place.clip.range.location } ?? place.clip.range.location, length: 1)
        if let next = document.sentence(containing: anchor), next != sentence { sentence = next; onSentence?(next) }
        if current != word { word = current; onWord?(current) }
    }
    /// Word times get better as a sentence grows, and the word already marked may turn out to start a
    /// little later. The mark waits there for the voice: stepping back and forth would pull the eye along.
    private func settled(_ found: NSRange?, in clip: SpeechClip, at time: TimeInterval) -> NSRange? {
        guard let word, NSLocationInRange(word.location, clip.range), (found?.location ?? -1) < word.location,
              let start = clip.words.first(where: { $0.range.location >= word.location })?.start,
              start > time, start - time < 0.5 else { return found }
        return word
    }
    private func watchBuffer(_ document: ReadingDocument) {
        let queued = Double(output.appended - output.consumed) / (tape.last?.clip.sampleRate ?? 1)
        if refilling {
            guard isFed(document) || queued >= needed else { return }
            refilling = false
            do { try output.play() } catch { fail(error); return }
        } else if output.gaps > knownGaps, !isFed(document) {
            underruns += output.gaps - knownGaps
            if queued < reserve / 2 {
                refilling = true; needed = reserve * Double(max(1, rate)); audible = false; silentUntil = output.consumed
                do { try output.hold() } catch { fail(error); return }
                onWaiting?(true)
            }
        }
        knownGaps = output.gaps
        if !audible, !refilling, output.consumed > silentUntil {
            audible = true; soundedAt = soundedAt ?? Date(); onWaiting?(false)
        }
    }
    private func isFed(_ document: ReadingDocument) -> Bool { (feed?.offset ?? 0) >= document.utf16Count }
    private func isFinished(_ document: ReadingDocument) -> Bool {
        isFed(document) && !paused && output.heard >= Double(output.appended) - 1
    }
    /// Sleeps to the next word instead of polling at a fixed rate.
    private func pauseUntilNextEvent() -> TimeInterval {
        if paused { return 0.1 }
        guard audible, let playhead else { return 0.008 }
        guard let next = playhead.clip.nextWordStart(after: playhead.time + lead * Double(rate)) else { return 0.016 }
        return min(0.04, max(0.004, (next - playhead.time) / Double(rate) - lead))
    }
}
