import Foundation
import Metal

/// ZONOS3-Mini by Zyphra, on the GPU of this Mac. The language model writes sound codes, 15 rows for every second. The
/// codec turns them into speech while the next ones are being written.
public final class ZonosModel {
    public static let sampleRate = 44_100.0
    public struct Failure: LocalizedError { public var errorDescription: String? { "The graphics processor stopped." } }

    /// Speech that is ready to play, and the start and end of all words known so far, in seconds.
    public struct Piece: Sendable { public let samples: [Float], words: [Range<Double>] }

    /// A frame of silence, as the codec writes it. Three of them open every text, as in Zyphra's own settings.
    private static let silence: [Int32] = [1918, 746, 3544, 234, 1267, 2914, 3944, 2849, 326, 1337], lead = 3
    /// Steps per command buffer. Two are always queued, so the GPU never waits. The first two are just enough for the
    /// first piece: `firstPiece` frames need all of their codes, and `lead` frames are there already.
    private static let batch = 8, firstBatch = (firstPiece - lead + books - 1) / 2
    /// Frames per piece. A voice needs about half a second before it starts, so after that much every bit counts.
    private static let firstPiece = 8, whileSilent = 4, largestPiece = 24
    private static let books = Backbone.books

    private let backbone: Backbone, codec: Codec, tokens: TextTokens

    /// Whether the GPU has all that the kernels use. Every Mac with Apple silicon does.
    public static func isSupported(by device: MTLDevice) -> Bool { device.supportsFamily(.apple7) && device.hasUnifiedMemory }

    public init(folder: URL, device: MTLDevice) throws {
        backbone = try Backbone(weights: folder.appendingPathComponent(ZonosFiles.model), device: device)
        codec = try Codec(weights: folder.appendingPathComponent(ZonosFiles.codec), device: device, queue: backbone.queue)
        tokens = try TextTokens(folder.appendingPathComponent(ZonosFiles.tokenizer))
    }

    /// Speaks a text piece by piece. It stops early when `emit` returns false.
    /// - Parameters:
    ///   - words: where the words start, in UTF-8 bytes.
    ///   - pace: up to 30. Without one the model sometimes goes on talking after a short text.
    ///   - pause: seconds of silence at the end.
    public func speak(_ text: String, words: [Int], voice: ZonosVoice, pace: Int, pause: Double, seed: UInt32 = 100, emit: (Piece) -> Bool) throws {
        let encoded = tokens.encode(text), utf8 = Array(text.utf8)
        guard !encoded.isEmpty else { return }
        var clock = WordClock(text: utf8, words: words, tokens: encoded.map(\.range)), polish = Polish()

        // The rows of the voice and its settings, the text, and a little silence. Every book starts one row after the
        // one before it.
        let none = [Int32](repeating: Backbone.noAudio, count: Self.books)
        var rows = [[Int32]](repeating: none + [Backbone.noText], count: 4)
        rows += [none + [2]] + encoded.map { none + [$0.id + 4] } + [none + [3]]
        let start = rows.count
        rows += (0..<Self.lead).map { t in (0..<Self.books).map { $0 <= t ? Self.silence[$0] : Backbone.noAudio } + [Backbone.noText] }
        // Nobody needs that long. It only ends a voice that got lost.
        let limit = min(Backbone.capacity, rows.count + 60 + 12 * (start - 4))
        guard rows.count + Self.batch < limit else { throw Failure() }

        backbone.reset(); codec.reset()
        backbone.text = 4..<start
        try backbone.read(rows, speaker: voice.numbers, settings: [6, 10, min(pace, 2 + utf8.count / 8)])

        let ids = backbone.ids.contents().assumingMemoryBound(to: Int32.self)
        let looks = backbone.alignment.contents().assumingMemoryBound(to: SIMD2<Float>.self)
        var queued: [(commands: MTLCommandBuffer, rows: Int)] = [], step = 0
        // Rows that are written, and frames that are decoded. A frame is whole once its last code is there.
        var known = rows.count, followed = start, decoded = 0, end = Int.max, size = Self.firstPiece
        var decoding: Codec.Piece?, hasSpoken = false, goesOn = true
        // The buffers are used again, so the GPU has to be done with them.
        defer { for (commands, _) in queued { commands.waitUntilCompleted() }; decoding?.wait() }

        func queue() {
            let count = min(step < 2 * Self.firstBatch ? Self.firstBatch : Self.batch, limit - rows.count - step)
            guard count > 0 else { return }
            queued.append((backbone.steps(step..<(step + count), sampling: .init(seed: seed)), rows.count + step + count))
            step += count
        }
        func hand(_ ready: [Float], isLast: Bool) {
            guard let first = polish.start else { return }
            hasSpoken = true
            let times = clock.times(from: first, to: polish.end, pauses: polish.pauses, isLast: isLast)
            goesOn = emit(Piece(samples: ready, words: times.map { ($0.lowerBound - first)..<($0.upperBound - first) }))
        }
        func finishPiece() throws {
            guard let piece = decoding else { return }
            decoding = nil
            hand(polish.add(try codec.finish(piece)), isLast: false)
        }

        queue(); queue()
        while goesOn, !queued.isEmpty {
            let (commands, reached) = queued.removeFirst()
            commands.waitUntilCompleted()
            guard commands.status == .completed else { throw Failure() }
            for row in known..<reached { for book in 0..<Self.books where ids[row * 11 + book] == Backbone.end { end = min(end, max(0, row - book - start)) } }
            known = reached
            while followed < known, end == .max || followed < start + end { let row = followed; clock.add { looks[row * 16 + $0].y }; followed += 1 }
            let ready = min(known - (Self.books - 1) - start, end), isLast = ready == end || queued.isEmpty && known >= limit
            if ready - decoded >= size || isLast {
                try finishPiece()
                guard goesOn else { return }
                let frames = (decoded..<max(decoded, ready)).map { frame in (0..<Self.books).map { ids[(start + frame + $0) * 11 + $0] } }
                decoding = codec.begin(frames, isLast: isLast)
                decoded = max(decoded, ready); size = !hasSpoken ? Self.whileSilent : min(max(Self.batch, size * 2), Self.largestPiece)
            }
            if isLast { break }
            while queued.count < 2, rows.count + step < limit { queue() }
        }
        try finishPiece()
        if goesOn { hand(polish.finish(pause: pause), isLast: true) }
    }
}
