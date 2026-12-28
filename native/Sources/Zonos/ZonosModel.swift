import Foundation
import Metal

/// ZONOS3-Mini by Zyphra, on the GPU of this Mac. The language model writes sound codes, 15 rows for every second. The
/// codec turns them into speech while the next ones are being written.
public final class ZonosModel {
    public static let sampleRate = 44_100.0
    public enum Failure: LocalizedError {
        case stopped, memory, silent, long
        public var errorDescription: String? {
            switch self {
            case .stopped: "The graphics processor stopped."
            case .memory: "There isn’t enough free memory for this voice."
            case .silent: "The voice stayed silent."
            case .long: "The sentence is too long for this voice."
            }
        }
    }
    /// The code for the GPU. Compiling it takes longer than loading the model, so whoever loads one again keeps this.
    public struct Kernels {
        let device: MTLDevice, backbone, codec: [String: MTLComputePipelineState]
        public init(device: MTLDevice) throws {
            self.device = device
            backbone = try Pipelines.make(BackboneKernels.source, device: device)
            codec = try Pipelines.make(CodecKernels.source, device: device)
        }
    }

    /// Speech that is ready to play, and the start and end of all words known so far, in seconds.
    public struct Piece: Sendable { public let samples: [Float], words: [Range<Double>] }

    /// A frame of silence, as the codec writes it. Three of them open every text, as in Zyphra's own settings.
    private static let silence: [Int32] = [1918, 746, 3544, 234, 1267, 2914, 3944, 2849, 326, 1337], lead = 3
    /// Steps per command buffer. Few, so that the windows on the screen and a jump to another word don't wait long.
    /// The first ones are just enough for the first piece: `firstPiece` frames need all of their codes, and `lead`
    /// frames are there already.
    private static let batch = 4, firstBatch = firstPiece - lead + books - 1
    /// Frames per piece. A voice needs about half a second before it starts, so after that much every bit counts.
    private static let firstPiece = 8, whileSilent = 4, largestPiece = 24
    private static let books = Backbone.books

    private let backbone: Backbone, codec: Codec, tokens: TextTokens

    /// Whether the GPU has all that the kernels use. Every Mac with Apple silicon does.
    public static func isSupported(by device: MTLDevice) -> Bool { device.supportsFamily(.apple7) && device.hasUnifiedMemory }

    public init(folder: URL, kernels: Kernels) throws {
        try ZonosFiles.checkSizes(in: folder)
        backbone = try Backbone(weights: folder.appendingPathComponent(ZonosFiles.model), pipelines: kernels.backbone, device: kernels.device)
        codec = try Codec(weights: folder.appendingPathComponent(ZonosFiles.codec), pipelines: kernels.codec, device: kernels.device, queue: backbone.queue)
        tokens = try TextTokens(folder.appendingPathComponent(ZonosFiles.tokenizer))
    }

    /// Speaks a text piece by piece, until `goesOn` returns false.
    /// - Parameters:
    ///   - words: where the words start, in UTF-8 bytes.
    ///   - pace: up to 30. Without one the model sometimes goes on talking after a short text.
    ///   - pause: seconds of silence at the end.
    public func speak(_ text: String, words: [Int], voice: ZonosVoice, pace: Int, pause: Double, seed: UInt32 = 100, goesOn: () -> Bool = { true }, emit: (Piece) -> Void) throws {
        let encoded = tokens.encode(text)
        guard !encoded.isEmpty else { return }
        // A voice that says nothing at all gets two more chances. With another seed it takes another way.
        for attempt in UInt32(0)..<3 where goesOn() {
            if try speak(text, tokens: encoded, words: words, voice: voice, pace: pace, pause: pause, seed: seed + attempt, goesOn: goesOn, emit: emit) { return }
        }
        if goesOn() { throw Failure.silent }
    }

    /// Returns whether there was a voice.
    private func speak(_ text: String, tokens encoded: [TextTokens.Token], words: [Int], voice: ZonosVoice, pace: Int, pause: Double, seed: UInt32, goesOn: () -> Bool, emit: (Piece) -> Void) throws -> Bool {
        let utf8 = Array(text.utf8)
        var clock = WordClock(text: utf8, words: words, tokens: encoded.map(\.range)), polish = Polish()

        // The rows of the voice and its settings, the text, and a little silence. Every book starts one row after the
        // one before it.
        let none = [Int32](repeating: Backbone.noAudio, count: Self.books)
        var rows = [[Int32]](repeating: none + [Backbone.noText], count: 4)
        rows += [none + [2]] + encoded.map { none + [$0.id + 4] } + [none + [3]]
        let start = rows.count
        rows += (0..<Self.lead).map { t in (0..<Self.books).map { $0 <= t ? Self.silence[$0] : Backbone.noAudio } + [Backbone.noText] }
        // Nobody needs that long. It only ends a voice that got lost after its text. What it said stays, and the
        // reading goes on.
        let limit = min(Backbone.capacity, rows.count + 60 + 12 * (start - 4))
        guard rows.count + Self.firstBatch < limit else { throw Failure.long }

        var decoding: Codec.Piece?
        // The buffers are used again, so the GPU has to be done with them.
        defer { backbone.drain(); decoding?.wait() }
        backbone.reset(); codec.reset()
        backbone.text = 4..<start
        let reading = try backbone.read(rows, speaker: voice.numbers, settings: [6, 10, min(max(pace, 0), 30, 2 + utf8.count / 8)])

        let ids = backbone.ids.contents().assumingMemoryBound(to: Int32.self)
        let looks = backbone.alignment.contents().assumingMemoryBound(to: SIMD2<Float>.self)
        var queued: [(commands: MTLCommandBuffer, rows: Int)] = [], step = 0
        // Rows that are written, and frames that are decoded. A frame is whole once its last code is there.
        var known = rows.count, followed = start, decoded = 0, end = Int.max, size = Self.firstPiece, hasSpoken = false

        func queue(_ most: Int) throws {
            let count = min(most, limit - rows.count - step)
            guard count > 0 else { return }
            queued.append((try backbone.steps(step..<(step + count), sampling: .init(seed: seed)), rows.count + step + count))
            step += count
        }
        /// Two batches wait for the GPU, so that it never waits for us. Until the voice is heard it is only one, because
        /// everything in the queue comes before the next piece.
        func fill() throws { while queued.count < (hasSpoken ? 2 : 1), rows.count + step < limit { try queue(Self.batch) } }
        func hand(_ ready: [Float], isLast: Bool) {
            guard let first = polish.start else { return }
            hasSpoken = true
            let times = clock.times(from: first, to: polish.end, pauses: polish.pauses, isLast: isLast)
            emit(Piece(samples: ready, words: times.map { ($0.lowerBound - first)..<($0.upperBound - first) }))
        }

        try queue(Self.firstBatch)
        while !queued.isEmpty {
            guard goesOn() else { return hasSpoken }
            let (commands, reached) = queued.removeFirst()
            commands.waitUntilCompleted()
            guard commands.status == .completed, reading.allSatisfy({ $0.status == .completed }) else { throw Failure.stopped }
            for row in known..<reached { for book in 0..<Self.books where ids[row * 11 + book] == Backbone.end { end = min(end, max(0, row - book - start)) } }
            known = reached
            while followed < known, end == .max || followed < start + end { let row = followed; clock.add { looks[row * 16 + $0].y }; followed += 1 }
            let ready = min(known - (Self.books - 1) - start, end), isLast = ready == end || queued.isEmpty && known >= limit
            if ready - decoded >= size || isLast {
                let frames = (decoded..<max(decoded, ready)).map { frame in (0..<Self.books).map { ids[(start + frame + $0) * 11 + $0] } }
                let piece = try codec.begin(frames, isLast: isLast)
                decoding = piece
                // The GPU goes on while the CPU finishes the piece.
                if !isLast { try fill() }
                hand(polish.add(try codec.finish(piece)), isLast: false)
                decoding = nil
                decoded = max(decoded, ready); size = !hasSpoken ? Self.whileSilent : min(max(Self.firstPiece, size * 2), Self.largestPiece)
            }
            if isLast { break }
            try fill()
        }
        guard goesOn() else { return hasSpoken }
        hand(polish.finish(pause: pause), isLast: true)
        return hasSpoken
    }
}
