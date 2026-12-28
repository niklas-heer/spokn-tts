import Accelerate
import Foundation

/// The last step of the codec: two spectra, 240 times a second, become one wave. Runs on the CPU while the GPU is
/// already busy with what comes next.
final class Synthesis {
    private static let hop = 184, taps = 127
    private let branches: [Inverse]
    private let mixer: [Float], resampler: Resampler
    /// The sums of overlapping frames, from the first sample that is not final yet.
    private var sums: [[Float]] = [[], []], weights: [[Float]] = [[], []], ready: [[Float]] = [[], []]
    private var frames = 0, finished = [0, 0], mixed = 0
    private var wave: [Float] = [], waveStart = 0, blocks = 0

    init(windows: [[Float]], mixer: [Float], kernel: [Float]) {
        branches = windows.map { Inverse(window: $0) }
        self.mixer = mixer
        resampler = Resampler(kernel, rows: 735)
        reset()
    }

    func reset() {
        sums = [[], []]; weights = [[], []]
        ready = [[Float]](repeating: [Float](repeating: 0, count: Self.taps / 2), count: 2)
        frames = 0; finished = [0, 0]; mixed = 0; wave = []; waveStart = 0; blocks = 0
    }

    func push(_ spectra: [UnsafePointer<Float>], strides: [Int], count: Int) -> [Float] {
        for (i, branch) in branches.enumerated() {
            let size = branch.size, offset = frames * Self.hop - finished[i], need = offset + (count - 1) * Self.hop + size
            if sums[i].count < need {
                sums[i] += [Float](repeating: 0, count: need - sums[i].count)
                weights[i] += [Float](repeating: 0, count: need - weights[i].count)
            }
            let waves = branch.waves(spectra[i], stride: strides[i], count: count)
            waves.withUnsafeBufferPointer { waves in sums[i].withUnsafeMutableBufferPointer { sums in weights[i].withUnsafeMutableBufferPointer { weights in
                for t in 0..<count {
                    let at = offset + t * Self.hop
                    vDSP_vadd(waves.baseAddress! + t * size, 1, sums.baseAddress! + at, 1, sums.baseAddress! + at, 1, vDSP_Length(size))
                    vDSP_vadd(branch.squares, 1, weights.baseAddress! + at, 1, weights.baseAddress! + at, 1, vDSP_Length(size))
                }
            } } }
        }
        frames += count
        for i in 0..<2 { settle(i, through: frames * Self.hop) }
        return resample(mix(), isLast: false)
    }

    func end() -> [Float] {
        guard frames > 0 else { return [] }
        for i in 0..<2 {
            settle(i, through: finished[i] + sums[i].count)
            let keep = Self.taps / 2 + frames * Self.hop - mixed
            ready[i] = Array(ready[i].prefix(keep)) + [Float](repeating: 0, count: max(0, keep - ready[i].count) + Self.taps / 2)
        }
        return resample(mix(), isLast: true)
    }

    /// Samples before this one get nothing added any more.
    private func settle(_ i: Int, through end: Int) {
        let count = end - finished[i]
        guard count > 0 else { return }
        // The first frame is centered on the start, so its first half lies before it.
        let skip = min(count, max(0, branches[i].size / 2 - finished[i])), length = count - skip
        if length > 0 {
            var low: Float = 1e-12, high = Float.greatestFiniteMagnitude, divisor = [Float](repeating: 0, count: length), result = divisor
            sums[i].withUnsafeBufferPointer { sums in weights[i].withUnsafeBufferPointer { weights in
                vDSP_vclip(weights.baseAddress! + skip, 1, &low, &high, &divisor, 1, vDSP_Length(length))
                vDSP_vdiv(divisor, 1, sums.baseAddress! + skip, 1, &result, 1, vDSP_Length(length))
            } }
            ready[i] += result
        }
        sums[i].removeFirst(count); weights[i].removeFirst(count)
        finished[i] = end
    }

    private func mix() -> [Float] {
        let length = min(ready[0].count, ready[1].count) - Self.taps + 1
        guard length > 0 else { return [] }
        var out = [Float](repeating: 0, count: length), part = out
        for i in 0..<2 {
            mixer.withUnsafeBufferPointer { vDSP_conv(ready[i], 1, $0.baseAddress! + i * Self.taps, 1, &part, 1, vDSP_Length(length), vDSP_Length(Self.taps)) }
            vDSP_vadd(out, 1, part, 1, &out, 1, vDSP_Length(length))
            ready[i].removeFirst(length)
        }
        mixed += length
        return out
    }

    /// From 44160 to 44100 samples a second.
    private func resample(_ samples: [Float], isLast: Bool) -> [Float] {
        let from = 736, to = 735, width = 17, reach = 2 * width + from
        wave += samples
        let known = waveStart + wave.count, total = (to * known + from - 1) / from
        let end = isLast ? (total + to - 1) / to : (known + width >= reach ? (known + width - reach) / from + 1 : 0)
        guard end > blocks else { return [] }
        let first = blocks * from - width, last = (end - 1) * from - width + reach
        var input = [Float](repeating: 0, count: last - first)
        for at in max(first, waveStart)..<min(last, known) { input[at - first] = wave[at - waveStart] }
        var out = [Float](repeating: 0, count: (end - blocks) * to)
        input.withUnsafeBufferPointer { input in out.withUnsafeMutableBufferPointer { out in
            for block in 0..<(end - blocks) { resampler.apply(input.baseAddress! + block * from, out.baseAddress! + block * to) }
        } }
        if isLast { out.removeLast(max(0, end * to - total)) }
        blocks = end
        let keep = min(known, max(0, blocks * from - width))
        if keep > waveStart { wave.removeFirst(keep - waveStart); waveStart = keep }
        return out
    }
}

/// A matrix that is zero except for a narrow band, which moves to the right from row to row.
private struct Resampler {
    private let starts: [Int], band: [Float], width: Int
    init(_ matrix: [Float], rows: Int) {
        let columns = matrix.count / rows
        let ranges = (0..<rows).map { row in
            let numbers = matrix[(row * columns)..<((row + 1) * columns)], first = numbers.firstIndex { $0 != 0 } ?? row * columns
            return (first - row * columns)...((numbers.lastIndex { $0 != 0 } ?? first) - row * columns)
        }
        let width = ranges.map(\.count).max()!
        starts = ranges.map { min($0.lowerBound, columns - width) }
        band = starts.enumerated().flatMap { matrix[($0.offset * columns + $0.element)..<($0.offset * columns + $0.element + width)] }
        self.width = width
    }
    func apply(_ input: UnsafePointer<Float>, _ out: UnsafeMutablePointer<Float>) {
        band.withUnsafeBufferPointer { band in for (row, start) in starts.enumerated() { vDSP_dotpr(input + start, 1, band.baseAddress! + row * width, 1, out + row, vDSP_Length(width)) } }
    }
}

/// The inverse Fourier transform of a real wave whose length is 23 times a length that Accelerate can do.
private final class Inverse: @unchecked Sendable {
    let size: Int, squares: [Float]
    private let inner: Int, bins: Int, window: [Float], cosines: [Float], sines: [Float], setup: OpaquePointer

    init(window: [Float]) {
        size = window.count; self.window = window
        squares = window.map { $0 * $0 }
        inner = size / 23; bins = size / 2 + 1
        setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(inner), .INVERSE)!
        let size = size
        cosines = (0..<(12 * size)).map { Float(cos(2 * Double.pi * Double($0 / size * ($0 % size) % size) / Double(size))) }
        sines = (0..<(12 * size)).map { Float(sin(2 * Double.pi * Double($0 / size * ($0 % size) % size) / Double(size))) }
    }
    deinit { vDSP_DFT_DestroySetup(setup) }

    func waves(_ spectra: UnsafePointer<Float>, stride: Int, count: Int) -> [Float] {
        [Float](unsafeUninitializedCapacity: count * size) { buffer, length in
            nonisolated(unsafe) let out = buffer.baseAddress!, spectra = spectra
            let parts = min(count, 8)
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var scratch = Scratch(bins: bins, inner: inner)
                for t in (count * part / parts)..<(count * (part + 1) / parts) { wave(spectra + t * stride, out + t * size, &scratch) }
            }
            length = count * size
        }
    }

    private struct Scratch {
        var magnitude, sine, cosine, real, imaginary, a, b: [Float]
        init(bins: Int, inner: Int) {
            magnitude = [Float](repeating: 0, count: bins); sine = magnitude; cosine = magnitude
            real = [Float](repeating: 0, count: inner); imaginary = real; a = real; b = real
        }
    }

    private func wave(_ spectrum: UnsafePointer<Float>, _ out: UnsafeMutablePointer<Float>, _ s: inout Scratch) {
        var low = -Float.greatestFiniteMagnitude, high: Float = 4.605170249938965, n = Int32(bins)
        vDSP_vclip(spectrum, 1, &low, &high, &s.magnitude, 1, vDSP_Length(bins))
        vvexpf(&s.magnitude, s.magnitude, &n)
        vvsincosf(&s.sine, &s.cosine, spectrum + bins, &n)
        vDSP_vmul(s.magnitude, 1, s.sine, 1, &s.sine, 1, vDSP_Length(bins))
        vDSP_vmul(s.magnitude, 1, s.cosine, 1, &s.cosine, 1, vDSP_Length(bins))
        s.sine[0] = 0; s.sine[bins - 1] = 0
        vDSP_vclr(out, 1, vDSP_Length(size))
        // The remainders 1 to 11 of the frequency by 23 have mirror images, which count twice.
        for q in 0..<12 {
            for p in 0..<inner {
                let k = 23 * p + q
                if k < bins { s.a[p] = s.cosine[k]; s.b[p] = s.sine[k] } else { s.a[p] = s.cosine[size - k]; s.b[p] = -s.sine[size - k] }
            }
            vDSP_DFT_Execute(setup, s.a, s.b, &s.real, &s.imaginary)
            if q > 0 { var two: Float = 2; vDSP_vsmul(s.real, 1, &two, &s.real, 1, vDSP_Length(inner)); vDSP_vsmul(s.imaginary, 1, &two, &s.imaginary, 1, vDSP_Length(inner)) }
            cosines.withUnsafeBufferPointer { cosines in sines.withUnsafeBufferPointer { sines in s.real.withUnsafeBufferPointer { real in s.imaginary.withUnsafeBufferPointer { imaginary in
                let c = cosines.baseAddress! + q * size, d = sines.baseAddress! + q * size
                for j in 0..<23 {
                    let at = j * inner
                    vDSP_vma(real.baseAddress!, 1, c + at, 1, out + at, 1, out + at, 1, vDSP_Length(inner))
                    vDSP_vmsb(imaginary.baseAddress!, 1, d + at, 1, out + at, 1, out + at, 1, vDSP_Length(inner))
                    vDSP_vneg(out + at, 1, out + at, 1, vDSP_Length(inner))
                }
            } } } }
        }
        var scale = 1 / Float(size)
        vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(size))
        vDSP_vmul(out, 1, window, 1, out, 1, vDSP_Length(size))
    }
}
