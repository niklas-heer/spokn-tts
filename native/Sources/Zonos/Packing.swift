import Accelerate
import Foundation

/// Rewrites a downloaded weight file once, so that the GPU can read it where it lies: every tensor starts at a round
/// address, tables and scales take 16 bits per number, and the biggest matrix 8 bits. Zyphra's own server uses 8 bits there too.
enum Packing {
    static let alignment = 256

    static func pack(_ source: URL, to target: URL, halves: (String) -> Bool, bytes: (String) -> Bool = { _ in false }) throws {
        let file = try RawWeights(source)
        var entries: [String: Any] = [:], jobs: [(String, RawWeights.Tensor, Bool, Bool)] = [], size = 0
        func place(_ name: String, _ type: String, _ shape: [Int], _ width: Int) {
            let length = shape.reduce(1, *) * width
            entries[name] = ["dtype": type, "shape": shape, "data_offsets": [size, size + length]]
            // The kernels read matrices in tiles of 16 rows, so the last tile gets room to be whole.
            let room = shape.count > 1 ? length / shape[0] * ((shape[0] + 15) / 16 * 16) : length
            size += (room + alignment - 1) / alignment * alignment
        }
        for (name, tensor) in file.tensors.sorted(by: { $0.key < $1.key }) {
            let half = tensor.type == "F32" && (halves(name) || name.hasSuffix(".scales") || name.hasSuffix(".biases")), byte = tensor.type == "F16" && bytes(name)
            jobs.append((name, tensor, half, byte))
            if byte {
                let base = String(name.dropLast(".weight".count)), outer = Array(tensor.shape.dropLast()), last = tensor.shape.last!
                place(name, "U32", outer + [last / 4], 4)
                place(base + ".scales", "F16", outer + [last / 32], 2)
                place(base + ".biases", "F16", outer + [last / 32], 2)
            } else { place(name, half ? "F16" : tensor.type, tensor.shape, half || tensor.type == "F16" ? 2 : 4) }
        }
        var header = try JSONSerialization.data(withJSONObject: entries, options: .sortedKeys)
        header.append(Data(repeating: 0x20, count: alignment - (header.count + 8) % alignment))

        // Ordinary writes, because they report a full disk. Writing to a mapped file would end the app instead.
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        try output.write(contentsOf: withUnsafeBytes(of: UInt64(header.count)) { Data($0) } + header)
        func place(of name: String) -> Int { ((entries[name] as! [String: Any])["data_offsets"] as! [Int])[0] }
        for (i, (name, tensor, half, byte)) in jobs.enumerated() {
            let first = place(of: name), length = (i + 1 < jobs.count ? place(of: jobs[i + 1].0) : size) - first, from = file.start + tensor.offset
            var part = Data(count: length)
            part.withUnsafeMutableBytes { part in
                let to = part.baseAddress!
                if half {
                    var a = vImage_Buffer(data: from, height: 1, width: vImagePixelCount(tensor.count), rowBytes: tensor.count * 4)
                    var b = vImage_Buffer(data: to, height: 1, width: vImagePixelCount(tensor.count), rowBytes: tensor.count * 2)
                    vImageConvert_PlanarFtoPlanar16F(&a, &b, 0)
                } else if byte {
                    let base = String(name.dropLast(".weight".count))
                    shrink(from, count: tensor.count / 32, weights: to.assumingMemoryBound(to: UInt8.self), scales: (to + place(of: base + ".scales") - first).assumingMemoryBound(to: Float16.self), biases: (to + place(of: base + ".biases") - first).assumingMemoryBound(to: Float16.self))
                } else { memcpy(to, from, tensor.count * (tensor.type == "F16" ? 2 : 4)) }
            }
            try output.write(contentsOf: part)
        }
        try output.synchronize()
    }

    /// 32 numbers share a scale and an offset, as in MLX.
    private static func shrink(_ halves: UnsafeRawPointer, count: Int, weights: UnsafeMutablePointer<UInt8>, scales: UnsafeMutablePointer<Float16>, biases: UnsafeMutablePointer<Float16>) {
        nonisolated(unsafe) let halves = halves, weights = weights, scales = scales, biases = biases
        let parts = 64
        DispatchQueue.concurrentPerform(iterations: parts) { part in
            let range = (count * part / parts)..<(count * (part + 1) / parts)
            var input = [UInt16](repeating: 0, count: range.count * 32), x = [Float](repeating: 0, count: range.count * 32)
            memcpy(&input, halves + range.lowerBound * 64, input.count * 2)
            input.withUnsafeMutableBytes { a in x.withUnsafeMutableBytes { b in
                var a = vImage_Buffer(data: a.baseAddress!, height: 1, width: vImagePixelCount(range.count * 32), rowBytes: range.count * 64)
                var b = vImage_Buffer(data: b.baseAddress!, height: 1, width: vImagePixelCount(range.count * 32), rowBytes: range.count * 128)
                vImageConvert_Planar16FtoPlanarF(&a, &b, 0)
            } }
            for (i, group) in range.enumerated() {
                var low = Float.infinity, high = -Float.infinity
                for k in 0..<32 { low = min(low, x[i * 32 + k]); high = max(high, x[i * 32 + k]) }
                var scale = max((high - low) / 255, 1e-7)
                if abs(low) <= abs(high) { scale = -scale }
                let edge = abs(low) > abs(high) ? low : high, zero = (edge / scale).rounded(.toNearestOrEven)
                if zero != 0 { scale = edge / zero }
                // The numbers are fitted to the scale and the offset as the GPU will see them.
                let half = Float16(scale), offset = Float16(zero == 0 ? 0 : edge), bias = Float(offset)
                scale = Float(half)
                for k in 0..<32 { weights[group * 32 + k] = UInt8(min(max(((x[i * 32 + k] - bias) / scale).rounded(.toNearestOrEven), 0), 255)) }
                scales[group] = half; biases[group] = offset
            }
        }
    }
}
