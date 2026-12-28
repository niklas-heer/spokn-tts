import Accelerate
import Foundation

/// Gets raw speech ready to play, while it still grows: no silence before it, an even pause after it, no distortion.
struct Polish {
    /// Silence shorter than this is part of a word, for example before a "t".
    static let shortestPause = 0.12
    private static let block = 441, blocksPerSecond = 100.0
    /// In decibels. Speech is at about -16, a breath below the first of these, and an "f" or "h" above the second.
    private static let pauseLevel: Float = -38, edgeLevel: Float = -52
    /// Blocks in front of the first loud one that may belong to its word. More would be a breath.
    private static let softest = 10
    /// Zyphra leaves this much room, too. What is still louder gets rounded off.
    private static let gain: Float = 0.708, knee: Float = 0.89

    /// Silence between the words, in seconds of the raw sound.
    private(set) var pauses: [Range<Double>] = []
    /// Where the speech starts in the raw sound.
    private(set) var start: Double?
    private var waiting: [Float] = [], soft = 0, measured = 0, blocks = 0, quietSince: Int? = 0, loudUntil = 0, lastLoud = 0

    /// Where the speech ends so far.
    var end: Double { Double(lastLoud) / Self.blocksPerSecond }

    /// Takes raw sound and returns what can be played. Silence stays here until something follows.
    mutating func add(_ samples: [Float]) -> [Float] {
        waiting += samples
        while measured + Self.block <= waiting.count {
            var power: Float = 0
            waiting.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + measured, 1, &power, vDSP_Length(Self.block)) }
            let level = 10 * log10(power + 1e-10)
            measured += Self.block; blocks += 1
            if level < Self.pauseLevel { quietSince = quietSince ?? blocks - 1 } else { endPause(before: blocks - 1) }
            guard level >= Self.edgeLevel else { soft = 0; continue }
            if start == nil {
                guard level >= Self.pauseLevel else { soft += 1; continue }
                let kept = min(measured, Self.block * (min(soft, Self.softest) + 3))
                start = Double(blocks) / Self.blocksPerSecond - Double(kept) / ZonosModel.sampleRate
                waiting.removeFirst(measured - kept); measured = kept
                for i in 0..<Self.block { waiting[i] *= Float(i) / Float(Self.block) }
            }
            loudUntil = measured; lastLoud = blocks
        }
        return take(loudUntil)
    }

    /// The rest, followed by as much silence as asked for.
    mutating func finish(pause: Double) -> [Float] {
        guard start != nil else { return [] }
        let length = Int(pause * ZonosModel.sampleRate), fade = min(Self.block * 2, waiting.count, length)
        var rest = Array(waiting.prefix(length)) + [Float](repeating: 0, count: max(0, length - waiting.count))
        let end = min(waiting.count, length)
        for i in 0..<fade { rest[end - fade + i] *= Float(fade - i) / Float(fade) }
        waiting = rest; measured = length
        return take(length)
    }

    private mutating func endPause(before block: Int) {
        guard let since = quietSince else { return }
        quietSince = nil
        let pause = Double(since) / Self.blocksPerSecond..<Double(block) / Self.blocksPerSecond
        if pause.upperBound - pause.lowerBound > Self.shortestPause - 0.005 { pauses.append(pause) }
    }
    private mutating func take(_ count: Int) -> [Float] {
        guard count > 0 else { return [] }
        let ready = waiting.prefix(count).map { sample -> Float in
            let value = sample * Self.gain, size = abs(value)
            return size <= Self.knee ? value : copysign(Self.knee + (1 - Self.knee) * tanh((size - Self.knee) / (1 - Self.knee)), value)
        }
        waiting.removeFirst(count); measured -= count; loudUntil = 0
        return ready
    }
}
