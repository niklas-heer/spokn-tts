import FluidAudio
import Foundation

/// All natural voices behind one door: finds the engine for a voice and times its words.
/// Inference lives on actors, away from AppKit's event loop.
nonisolated final class SpeechEngines: SpeechSource {
    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("Spokn/Models", isDirectory: true) }
    private let pocket = PocketEngine(), supertonic = SupertonicEngine(), timer = WordTimer()
    private let turns = Turns()

    func isInstalled(_ voice: NaturalVoice) -> Bool {
        WordTimer.isInstalled && (voice.engine == .pocket ? PocketEngine.isInstalled(voice) : SupertonicEngine.isInstalled(voice))
    }
    func prepare(_ voice: NaturalVoice, timing: Bool, progress: @escaping @Sendable (SpeechPreparation) -> Void) async throws {
        let reporter = PreparationReporter(progress)
        switch voice.engine {
        case .pocket: try await turns.take("pocket.\(voice.language)") { [pocket] in try await pocket.prepare(voice, reporter: reporter) }
        case .supertonic: try await turns.take("supertonic") { [supertonic] in try await supertonic.prepare(voice, reporter: reporter) }
        }
        if timing { try await turns.take("timing") { [timer] in try await timer.prepare(reporter: reporter) } }
    }
    func sampleRate(of voice: NaturalVoice) -> Double { voice.engine == .pocket ? 24_000 : Double(Supertonic3Constants.sampleRate) }
    func speak(_ text: String, voice: NaturalVoice) async throws -> AsyncThrowingStream<[Float], Error> {
        switch voice.engine {
        case .pocket: try await pocket.speak(text, voice: voice)
        case .supertonic: await supertonic.speak(text, voice: voice)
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
    private let callback: @Sendable (SpeechPreparation) -> Void
    init(_ callback: @escaping @Sendable (SpeechPreparation) -> Void) { self.callback = callback }
    func report(_ stage: SpeechPreparation.Stage, _ fraction: Double? = nil) {
        let message = SpeechPreparation(stage: stage, fraction: fraction.map { ($0 * 100).rounded(.down) / 100 })
        let changed = lock.withLock {
            guard previous != message else { return false }
            previous = message; return true
        }
        if changed { callback(message) }
    }
}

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
                reporter.report(.voice)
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
    func speak(_ text: String, voice: NaturalVoice) async throws -> AsyncThrowingStream<[Float], Error> {
        guard let manager = managers[voice.pack] else { throw NotLoaded() }
        let frames = try await manager.synthesizeStreaming(text: text, voice: voice.key)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var softener = SibilanceFilter()
                do {
                    for try await frame in frames { continuation.yield(softener.process(frame.samples)) }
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
            reporter.report(.voice)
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
    func speak(_ text: String, voice: NaturalVoice) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let manager, let style = styles[voice.key] else { throw NotLoaded() }
                    for (index, clause) in ClauseSplitter.split(text).enumerated() {
                        try Task.checkCancellation()
                        let speech = try await manager.synthesize(text: clause, language: voice.language, style: style)
                        if index > 0 { continuation.yield(Array(repeating: 0, count: Supertonic3Constants.sampleRate / 20)) }
                        continuation.yield(speech.samples)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Cuts text into pieces an engine can say in one breath, at the calmest places available.
nonisolated enum ClauseSplitter {
    static func split(_ text: String, limit: Int = 110) -> [String] {
        var rest = Substring(text), pieces: [String] = []
        func cut(_ window: Substring, after marks: Set<Character>) -> String.Index? {
            var index = window.endIndex
            // Leave more than a scrap in front of the cut.
            let earliest = window.index(window.startIndex, offsetBy: min(20, window.count))
            while index > earliest {
                let previous = window.index(before: index)
                if marks.contains(window[previous]), index == window.endIndex || window[index].isWhitespace { return index }
                index = previous
            }
            return nil
        }
        while rest.count > limit {
            // A space at the front would be the best place to cut again and again.
            rest = rest.drop { $0.isWhitespace }
            let window = rest.prefix(limit)
            let end = cut(window, after: [".", "!", "?", "…"]) ?? cut(window, after: [",", ";", ":", "–", "—"])
                ?? window.lastIndex(where: \.isWhitespace) ?? window.endIndex
            pieces.append(String(rest[..<end])); rest = rest[end...]
        }
        pieces.append(String(rest))
        return pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { piece in piece.contains { $0.isLetter || $0.isNumber } }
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
        reporter.report(ready ? .loading : .timing)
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
