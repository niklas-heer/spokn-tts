import FluidAudio
import Foundation
import Metal
import Zonos

/// All natural voices behind one door: finds the engine for a voice and, if it needs that, times its words.
/// Inference lives on actors, away from AppKit's event loop.
nonisolated final class SpeechEngines: SpeechSource {
    /// `SPOKN_MODELS` names another folder, for example to check a download without touching the real one.
    static let directory = ProcessInfo.processInfo.environment["SPOKN_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? URL.applicationSupportDirectory.appendingPathComponent("Spokn/Models", isDirectory: true)
    private let pocket = PocketEngine(), supertonic = SupertonicEngine(), zonos = ZonosEngine(), timer = WordTimer()
    private let turns = Turns()

    func isInstalled(_ voice: NaturalVoice) -> Bool {
        switch voice.engine {
        case .pocket: WordTimer.isInstalled && PocketEngine.isInstalled(voice)
        case .supertonic: WordTimer.isInstalled && SupertonicEngine.isInstalled(voice)
        case .zonos: ZonosEngine.isInstalled
        }
    }
    func prepare(_ voice: NaturalVoice, timing: Bool, progress: (@Sendable (SpeechPreparation) -> Void)?) async throws {
        let reporter = PreparationReporter(progress)
        switch voice.engine {
        case .pocket: try await turns.take("pocket.\(voice.language)") { [pocket] in try await pocket.prepare(voice, reporter: reporter) }
        case .supertonic: try await turns.take("supertonic") { [supertonic] in try await supertonic.prepare(voice, reporter: reporter) }
        case .zonos: try await turns.take("zonos") { [zonos] in try await zonos.prepare(voice, reporter: reporter) }
        }
        if timing, !voice.timesItself { try await turns.take("timing") { [timer] in try await timer.prepare(reporter: reporter) } }
    }
    func sampleRate(of voice: NaturalVoice) -> Double {
        switch voice.engine {
        case .pocket: 24_000
        case .supertonic: Double(Supertonic3Constants.sampleRate)
        case .zonos: ZonosModel.sampleRate
        }
    }
    func speak(_ text: SpokenText, voice: NaturalVoice) async throws -> AsyncThrowingStream<SpeechPiece, Error> {
        switch voice.engine {
        case .pocket: try await pocket.speak(text.phrased, voice: voice)
        case .supertonic: await supertonic.speak(text.phrased, voice: voice)
        case .zonos: zonos.speak(text, voice: voice)
        }
    }
    func words(in samples: [Float], sampleRate: Double) async throws -> [WordAlignment.Heard] {
        try await timer.words(in: samples, sampleRate: sampleRate)
    }
}

/// Loading a model takes seconds. Whoever asks for it meanwhile waits and finds it ready,
/// instead of loading it a second time.
actor Turns {
    private var waiting: [String: [(id: UUID, turn: CheckedContinuation<Bool, Never>)]] = [:]
    func take(_ key: String, _ work: @Sendable () async throws -> Void) async throws {
        if waiting[key] == nil { waiting[key] = [] }
        else {
            let id = UUID()
            let isMyTurn = await withTaskCancellationHandler {
                await withCheckedContinuation { turn in
                    if Task.isCancelled || waiting[key] == nil { turn.resume(returning: false) } else { waiting[key]?.append((id, turn)) }
                }
            } onCancel: { Task { await self.giveUp(id, key) } }
            guard isMyTurn else { throw CancellationError() }
        }
        defer {
            if waiting[key]?.isEmpty == false { waiting[key]?.removeFirst().turn.resume(returning: true) } else { waiting[key] = nil }
        }
        try Task.checkCancellation()
        try await work()
    }
    private func giveUp(_ id: UUID, _ key: String) {
        guard let index = waiting[key]?.firstIndex(where: { $0.id == id }) else { return }
        waiting[key]?.remove(at: index).turn.resume(returning: false)
    }
}

/// Download callbacks can arrive for every network buffer. Coalesce equal labels
/// before hopping to the UI so first-use downloads do not flood the event loop.
nonisolated final class PreparationReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: SpeechPreparation?
    private let callback: (@Sendable (SpeechPreparation) -> Void)?
    init(_ callback: (@Sendable (SpeechPreparation) -> Void)?) { self.callback = callback }
    /// Comes before every download. Nothing that big happens unless somebody can see it.
    func beginDownload(_ stage: SpeechPreparation.Stage) throws {
        guard callback != nil else { throw FilesMissing() }
        report(stage)
    }
    func report(_ stage: SpeechPreparation.Stage, _ fraction: Double? = nil) {
        let message = SpeechPreparation(stage: stage, fraction: fraction.map { ($0 * 100).rounded(.down) / 100 })
        let changed = lock.withLock {
            guard previous != message else { return false }
            previous = message; return true
        }
        if changed { callback?(message) }
    }
}

private nonisolated struct FilesMissing: LocalizedError { var errorDescription: String? { "Files of this voice are missing. Retry downloads them again." } }
private nonisolated struct NotLoaded: LocalizedError { var errorDescription: String? { "The voice isn't loaded yet." } }

/// Kyutai's Pocket TTS. Speaks while it thinks, one 80 ms frame at a time.
/// Only the two most recently used language packs stay in memory.
actor PocketEngine {
    private var managers: [PocketTtsLanguage: PocketTtsManager] = [:]
    private var recent: [PocketTtsLanguage] = []

    nonisolated static func isInstalled(_ voice: NaturalVoice) -> Bool {
        let root = SpeechEngines.directory.appendingPathComponent("Models/pocket-tts/\(voice.pack.repoSubdirectory)")
        let required = ModelNames.PocketTTS.requiredModels(precision: .int8)
            .union(["constants_bin/\(voice.key).safetensors", "constants_bin/bos_before_voice.bin"])
        return required.allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }
    func prepare(_ voice: NaturalVoice, reporter: PreparationReporter) async throws {
        if managers[voice.pack] == nil {
            // Evict before loading to keep peak residency bounded as well.
            if recent.count >= 2 { managers.removeValue(forKey: recent.removeFirst()) }
            if !Self.isInstalled(voice) {
                try reporter.beginDownload(.voice)
                _ = try await PocketTtsResourceDownloader.ensureModels(language: voice.pack, directory: SpeechEngines.directory, precision: .int8) {
                    reporter.report(.voice, $0.fractionCompleted)
                }
                try Task.checkCancellation()
            }
            reporter.report(.loading)
            // The Neural Engine has crashed with these models, so they stay on GPU and CPU.
            let next = PocketTtsManager(language: voice.pack, directory: SpeechEngines.directory, precision: .int8, computeUnits: .avoidNeuralEngine)
            try await next.initialize()
            managers[voice.pack] = next
        }
        recent.removeAll { $0 == voice.pack }; recent.append(voice.pack)
    }
    func speak(_ text: String, voice: NaturalVoice) async throws -> AsyncThrowingStream<SpeechPiece, Error> {
        guard let manager = managers[voice.pack] else { throw NotLoaded() }
        let frames = try await manager.synthesizeStreaming(text: text.replacingOccurrences(of: "\u{A0}", with: " "), voice: voice.key)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var softener = SibilanceFilter()
                do {
                    for try await frame in frames { continuation.yield(SpeechPiece(samples: softener.process(frame.samples))) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Supertone's Supertonic 3: one small model for every language it knows. It speaks a clause
/// at a time, but so fast that the first clause is ready almost at once.
actor SupertonicEngine {
    private var manager: Supertonic3Manager?
    private var styles: [String: Supertonic3VoiceStyle] = [:]
    nonisolated private static let variant = "ane-int6"

    nonisolated static func isInstalled(_ voice: NaturalVoice) -> Bool {
        guard let preset = Supertonic3Voice(name: voice.key) else { return false }
        let root = SpeechEngines.directory.appendingPathComponent(Repo.supertonic3.folderName)
        return ModelNames.Supertonic3.requiredFiles(veVariant: variant).union([preset.fileName])
            .allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }
    func prepare(_ voice: NaturalVoice, reporter: PreparationReporter) async throws {
        guard let preset = Supertonic3Voice(name: voice.key) else { throw NotLoaded() }
        if manager != nil, styles[voice.key] != nil { return }
        if !Self.isInstalled(voice) {
            try reporter.beginDownload(.voice)
            try await Supertonic3ResourceDownloader.ensureModels(directory: SpeechEngines.directory, veVariant: Self.variant) {
                reporter.report(.voice, $0.fractionCompleted)
            }
            // The other voices are tiny next to the model. Take them along, so changing voices never waits.
            for other in NaturalVoice.voices(for: voice.language) where other.engine == .supertonic && other.key != voice.key {
                if let preset = Supertonic3Voice(name: other.key) { _ = try? await Supertonic3ResourceDownloader.downloadVoiceStyle(preset, directory: SpeechEngines.directory) }
            }
            try Task.checkCancellation()
        }
        styles[voice.key] = try await Supertonic3ResourceDownloader.loadVoiceStyle(preset, directory: SpeechEngines.directory)
        if manager == nil {
            reporter.report(.loading)
            let next = Supertonic3Manager(directory: SpeechEngines.directory)
            try await next.initialize()
            manager = next
        }
    }
    func speak(_ text: String, voice: NaturalVoice) -> AsyncThrowingStream<SpeechPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let manager, let style = styles[voice.key] else { throw NotLoaded() }
                    for (index, clause) in ClauseSplitter.split(SupertonicText.prepared(text, language: voice.language)).enumerated() {
                        try Task.checkCancellation()
                        let speech = try await manager.synthesize(text: clause, language: voice.language, style: style, speed: SupertonicText.speed(for: voice.language))
                        if index > 0 { continuation.yield(SpeechPiece(samples: Array(repeating: 0, count: Supertonic3Constants.sampleRate / 20))) }
                        continuation.yield(SpeechPiece(samples: speech.samples))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Zyphra's ZONOS3-Mini on the GPU. It streams, and it knows itself when it says each word.
actor ZonosEngine {
    private var model: ZonosModel?, kernels: ZonosModel.Kernels?
    private var release: Task<Void, Never>?, uses = 0
    private var pressure: (any DispatchSourceMemoryPressure)?
    /// The model waits for the GPU while it speaks, so it gets a thread of its own.
    private nonisolated let queue = DispatchSerialQueue(label: "de.niklas-heer.spokn.zonos", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    nonisolated private static let device = MTLCreateSystemDefaultDevice()
    nonisolated static let isSupported = device.map(ZonosModel.isSupported) ?? false
    nonisolated private static var folder: URL { SpeechEngines.directory.appendingPathComponent("zonos3-mini") }
    nonisolated static var isInstalled: Bool { ZonosFiles.areInstalled(in: folder) }
    /// The weights take 1.1 GB of memory while they are in use, and loading them again takes a tenth of a second.
    private static let patience: Duration = .seconds(600)

    func prepare(_ voice: NaturalVoice, reporter: PreparationReporter) async throws {
        if !Self.isInstalled {
            try reporter.beginDownload(.voice)
            try await ZonosFiles.install(in: Self.folder) { reporter.report(.voice, $0) }
        }
        if model == nil { reporter.report(.loading); _ = try load() }
    }
    private func load() throws -> ZonosModel {
        uses += 1
        release?.cancel()
        release = Task { [weak self, uses] in
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { await self?.forget(unlessUsedAfter: uses) }
        }
        if let model { return model }
        guard let device = Self.device, Self.isInstalled else { throw NotLoaded() }
        let kernels = try kernels ?? ZonosModel.Kernels(device: device)
        self.kernels = kernels
        do {
            let next = try ZonosModel(folder: Self.folder, kernels: kernels)
            model = next
            if pressure == nil { watchMemory() }
            return next
        } catch let damage as ZonosFiles.Damage { damage.discard(); throw damage }
    }
    /// A timer that has just ended must not take away the model from somebody who came at the same moment.
    private func forget(unlessUsedAfter use: Int) { if use == uses { model = nil } }
    private func giveMemoryBack() { model = nil }
    /// On a small Mac others may need the memory sooner.
    private func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler { @Sendable [weak self] in Task { await self?.giveMemoryBack() } }
        source.activate()
        pressure = source
    }

    nonisolated func speak(_ text: SpokenText, voice: NaturalVoice) -> AsyncThrowingStream<SpeechPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do { try await self.speak(text, voice: voice, to: continuation); continuation.finish() }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    private func speak(_ spoken: SpokenText, voice: NaturalVoice, to continuation: AsyncThrowingStream<SpeechPiece, Error>.Continuation) throws {
        try Task.checkCancellation()
        guard let sound = ZonosVoice.named(voice.key) else { throw NotLoaded() }
        let marks = ZonosText.marks(of: spoken)
        try load().speak(spoken.text, words: marks.map(\.start), voice: sound, pace: ZonosText.pace(for: voice.language), pause: ZonosText.pause(after: spoken.text), goesOn: { !Task.isCancelled }) { piece in
            let words = zip(marks, piece.words).map { AudioWord(range: $0.source, start: $1.lowerBound, end: $1.upperBound) }
            continuation.yield(SpeechPiece(samples: piece.samples, words: words))
        }
    }
}

/// How Spokn talks to ZONOS3-Mini. It reads ordinary text, line breaks and loanwords included, so nothing is respelled.
nonisolated enum ZonosText {
    /// Where the model should note the time, in UTF-8 bytes, and which place on screen that belongs to. "Command Shift S"
    /// is one place.
    static func marks(of spoken: SpokenText) -> [(start: Int, source: NSRange)] {
        let text = spoken.text.utf16
        var marks: [(start: Int, source: NSRange)] = [], index = text.startIndex, units = 0, bytes = 0
        for word in spoken.words where word.source != marks.last?.source {
            let next = text.index(index, offsetBy: word.spoken.location - units)
            bytes += spoken.text.utf8.distance(from: index, to: next)
            index = next; units = word.spoken.location
            marks.append((bytes, word.source))
        }
        return marks
    }
    /// On a scale up to 30. We compared several: these sound natural, and the voice stops where the text does.
    static func pace(for language: String) -> Int { language == "de" ? 6 : 10 }
    /// The silence before the next sentence. A long sentence may be cut at a comma or between words.
    static func pause(after text: String) -> TimeInterval {
        switch text.last(where: { !$0.isWhitespace && !"\"'”“’»«)]".contains($0) }) {
        case ",", ";", "–", "—": 0.2
        case let last? where last.isLetter || last.isNumber: 0.3
        default: 0.4
        }
    }
}

/// Cuts text into pieces Supertonic can say in one breath, at the calmest places available.
nonisolated enum ClauseSplitter {
    /// Above this FluidAudio cuts the text itself, and its cuts leave single words behind.
    static let longest = Supertonic3Constants.maxChunkLengthLatinLong
    /// The model sees 128 characters, counted with accents apart from their letters. The language
    /// tags take nine of them and FluidAudio may add a period.
    static let window = Supertonic3Constants.textTFixed - 10

    private struct Part { let range: Range<String.Index>; let cut: Cut }
    /// What it costs to stop behind a word.
    private enum Cut: Double { case sentence = 0, clause = 10, phrase = 45, word = 60, never = 400 }

    static func split(_ text: String) -> [String] {
        let parts = parts(of: text)
        guard !parts.isEmpty else { return [] }
        // The cheapest way to say everything up to each part, and where its last piece begins.
        var best = [(cost: 0.0, from: 0)]
        for end in parts.indices {
            var choice = (cost: Double.infinity, from: end)
            for start in stride(from: end, through: 0, by: -1) {
                let piece = text[parts[start].range.lowerBound..<parts[end].range.upperBound]
                guard fits(piece) || start == end else { break }
                let opens = start == 0 || parts[start - 1].cut == .sentence, closes = end == parts.count - 1 || parts[end].cut == .sentence
                let cost = best[start].cost + price(of: piece.count, isWhole: opens && closes) + (end == parts.count - 1 ? 0 : parts[end].cut.rawValue)
                if cost < choice.cost { choice = (cost, start) }
            }
            best.append(choice)
        }
        var pieces: [String] = [], end = parts.count
        while end > 0 {
            pieces.append(String(text[parts[best[end].from].range.lowerBound..<parts[end - 1].range.upperBound])); end = best[end].from
        }
        return pieces.reversed().filter { piece in piece.contains { $0.isLetter || $0.isNumber } }
    }
    static func fits(_ piece: Substring) -> Bool {
        // Counting all characters of a long text for every piece would take far too long.
        (piece.index(piece.startIndex, offsetBy: longest, limitedBy: piece.endIndex) ?? piece.endIndex) == piece.endIndex && String(piece).decomposedStringWithCompatibilityMapping.unicodeScalars.count <= window
    }
    /// Few pieces of a similar length sound best. A scrap of a sentence has no melody; a short sentence has.
    private static func price(of count: Int, isWhole: Bool) -> Double {
        let length = Double(count), missing = max(0, 40 - length)
        return 25 + length * length / 600 + missing * (isWhole ? 0.5 : 3)
    }
    /// The words of the text. One that is longer than a breath is cut wherever it has to be.
    private static func parts(of text: String) -> [Part] {
        var parts: [Part] = [], start = text.startIndex
        while let first = text[start...].firstIndex(where: { !breaks($0) }) {
            let end = text[first...].firstIndex(where: breaks) ?? text.endIndex
            let next = text[end...].firstIndex { !breaks($0) }
            var from = first
            while !fits(text[from..<end]) {
                var to = text.index(from, offsetBy: longest, limitedBy: end) ?? end
                while to > from, !fits(text[from..<to]) { to = text.index(before: to) }
                // One character with more accents than the model can see.
                guard to > from else { from = text.index(after: from); continue }
                // Things that belong together, but don't fit: "eins Komma zwei drei …"
                if let gap = text[from..<to].lastIndex(where: \.isWhitespace), gap > from { to = gap }
                parts.append(Part(range: from..<to, cut: .word)); from = to
                if from < end, text[from].isWhitespace { from = text.index(after: from) }
            }
            if from < end { parts.append(Part(range: from..<end, cut: cut(after: text[from..<end], before: next.map { text[$0...] }, opens: parts.last.map { $0.cut == .sentence } ?? true))) }
            start = end
        }
        return parts
    }
    /// A no-break space holds an expression together.
    private static func breaks(_ character: Character) -> Bool { character.isWhitespace && character != "\u{A0}" && character != "\u{202F}" }
    private static let conjunctions: Set<Substring> = ["und", "oder", "aber", "denn", "sondern", "weil", "dass", "wenn", "and", "or", "but", "because", "that", "when", "which", "et", "ou", "mais", "que", "y", "o", "pero", "e", "ma", "che", "mas"]
    private static func cut(after word: Substring, before rest: Substring?, opens: Bool) -> Cut {
        guard let next = rest?.first else { return .sentence }
        let closers: Set<Character> = ["\"", "'", ")", "]", "”", "“", "’", "»", "«"]
        let bare = word.prefix(through: word.lastIndex { !closers.contains($0) } ?? word.index(before: word.endIndex))
        switch bare.last {
        case "!", "?", "…": return .sentence
        case ".":
            // "Dr. Müller", "J. Smith" and "5. mal" go on.
            let name = bare.dropLast().drop { !$0.isLetter && !$0.isNumber }
            // "She turned 25. Her friends …", but "1. The first rule"
            if (1...2).contains(name.count), name.allSatisfy(\.isNumber) { return !opens && SpokenText.startsSentence(String(rest!.drop { !$0.isLetter && !$0.isWhitespace && !$0.isNumber }.prefix { $0.isLetter })) ? .sentence : .never }
            return next.isLowercase || name.count == 1 || ["Dr", "Prof", "Hr", "Fr", "St", "Mr", "Mrs", "Ms", "Nr"].contains(name) ? .never : .sentence
        case ",", ";", ":", "–", "—": return .clause
        case "-" where word.count == 1: return .clause
        default: break
        }
        if word.last == ")" { return .clause }
        // "1 000 000"
        if word.last?.isNumber == true, next.isNumber { return .never }
        let following = rest!.prefix { $0.isLetter }
        // "am siebenundzwanzigsten Dezember"
        if SpokenText.months.contains(String(following)) { return .never }
        return conjunctions.contains(following) ? .phrase : .word
    }
}

/// Listens to finished speech and notes when each word was said. One model serves all voices.
actor WordTimer {
    private var recognizer: AsrManager?
    nonisolated private static var folder: URL { SpeechEngines.directory.appendingPathComponent("Alignment") }
    nonisolated static var isInstalled: Bool { AsrModels.modelsExist(at: folder, version: .v3, encoderPrecision: .int8) }
    func prepare(reporter: PreparationReporter) async throws {
        guard recognizer == nil else { return }
        let ready = Self.isInstalled
        if ready { reporter.report(.loading) } else { try reporter.beginDownload(.timing) }
        // On the Neural Engine it's faster and leaves the GPU to Pocket. macOS compiles it once, for
        // about 15 seconds. That happens after the download, and a voice never waits for it.
        let models = try await AsrModels.downloadAndLoad(to: Self.folder, version: .v3, encoderPrecision: .int8, encoderComputeUnits: .cpuAndNeuralEngine) {
            if !ready { reporter.report(.timing, $0.fractionCompleted) }
        }
        recognizer = AsrManager(models: models)
    }
    func words(in samples: [Float], sampleRate: Double) async throws -> [WordAlignment.Heard] {
        guard let recognizer else { return [] }
        var decoder = try TdtDecoderState()
        // Silence gives the recognizer context at both edges of short sentences.
        // Subtract that padding so timestamps still address the original audio.
        let audio = try AudioConverter(sampleRate: 16_000).resample(samples, from: sampleRate)
        let padding = Array(repeating: Float(0), count: 8_000)
        let result = try await recognizer.transcribe(padding + audio + padding, decoderState: &decoder)
        let length = Double(audio.count) / 16_000
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            WordAlignment.Heard(word: $0.word, start: max(0, $0.startTime - 0.5), end: min(length, $0.endTime - 0.5))
        }
    }
}

/// Takes the edge off "s" and "sh". Same high-shelf filter FluidAudio applies to
/// finished recordings, but it keeps its state so it can run on a stream.
nonisolated struct SibilanceFilter: Sendable {
    private let b0, b1, b2, a1, a2: Float
    private var z1: Float = 0, z2: Float = 0
    init(sampleRate: Float = 24_000, cutoff: Float = 6_000, decibels: Float = -3) {
        let gain = powf(10, decibels / 40), omega = 2 * Float.pi * cutoff / sampleRate
        let cosine = cos(omega), alpha = sin(omega) / (2 * 0.707), root = 2 * sqrt(gain) * alpha
        let a0 = (gain + 1) - (gain - 1) * cosine + root
        b0 = gain * ((gain + 1) + (gain - 1) * cosine + root) / a0
        b1 = -2 * gain * ((gain - 1) + (gain + 1) * cosine) / a0
        b2 = gain * ((gain + 1) + (gain - 1) * cosine - root) / a0
        a1 = 2 * ((gain - 1) - (gain + 1) * cosine) / a0
        a2 = ((gain + 1) - (gain - 1) * cosine - root) / a0
    }
    mutating func process(_ samples: [Float]) -> [Float] {
        var result = samples
        for index in result.indices {
            let x = result[index], y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            result[index] = y
        }
        return result
    }
}
