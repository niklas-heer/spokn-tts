import Accelerate
import Foundation

/// Rewrites a downloaded weight file once, so that the GPU can read it where it lies: every tensor starts at a round
/// address, tables take 16 bits per number, and the biggest matrix 8 bits. Zyphra's own server uses 8 bits there too.
enum Packing {
    static let alignment = 256

    static func pack(_ source: URL, to target: URL, halves: (String) -> Bool, bytes: (String) -> Bool = { _ in false }) throws {
        let file = try RawWeights(source)
        var entries: [String: Any] = [:], jobs: [(String, RawWeights.Tensor, Bool, Bool)] = [], size = 0
        func place(_ name: String, _ type: String, _ shape: [Int], _ width: Int) {
            let length = shape.reduce(1, *) * width
            entries[name] = ["dtype": type, "shape": shape, "data_offsets": [size, size + length]]
            size += (length + alignment - 1) / alignment * alignment
        }
        for (name, tensor) in file.tensors.sorted(by: { $0.key < $1.key }) {
            let half = tensor.type == "F32" && halves(name), byte = tensor.type == "F16" && bytes(name)
            jobs.append((name, tensor, half, byte))
            if byte {
                let base = String(name.dropLast(".weight".count)), outer = Array(tensor.shape.dropLast()), last = tensor.shape.last!
                place(name, "U32", outer + [last / 4], 4)
                place(base + ".scales", "F32", outer + [last / 32], 4)
                place(base + ".biases", "F32", outer + [last / 32], 4)
            } else { place(name, half ? "F16" : tensor.type, tensor.shape, half || tensor.type == "F16" ? 2 : 4) }
        }
        var header = try JSONSerialization.data(withJSONObject: entries, options: .sortedKeys)
        header.append(Data(repeating: 0x20, count: alignment - (header.count + 8) % alignment))
        let start = header.count + 8

        try Data().write(to: target)
        let output = open(target.path, O_RDWR)
        guard output >= 0, ftruncate(output, off_t(start + size)) == 0,
              let map = mmap(nil, start + size, PROT_READ | PROT_WRITE, MAP_SHARED, output, 0), map != MAP_FAILED
        else { throw CocoaError(.fileWriteUnknown) }
        defer { munmap(map, start + size); close(output) }
        map.storeBytes(of: UInt64(header.count), as: UInt64.self)
        _ = header.withUnsafeBytes { memcpy(map + 8, $0.baseAddress!, header.count) }
        func place(of name: String) -> UnsafeMutableRawPointer { map + start + ((entries[name] as! [String: Any])["data_offsets"] as! [Int])[0] }
        for (name, tensor, half, byte) in jobs {
            let from = file.start + tensor.offset, to = place(of: name)
            if half {
                var floats = [Float](repeating: 0, count: tensor.count)
                memcpy(&floats, from, tensor.count * 4)
                floats.withUnsafeMutableBytes { bytes in
                    var a = vImage_Buffer(data: bytes.baseAddress!, height: 1, width: vImagePixelCount(tensor.count), rowBytes: tensor.count * 4)
                    var b = vImage_Buffer(data: to, height: 1, width: vImagePixelCount(tensor.count), rowBytes: tensor.count * 2)
                    vImageConvert_PlanarFtoPlanar16F(&a, &b, 0)
                }
            } else if byte {
                let base = String(name.dropLast(".weight".count)), groups = tensor.count / 32
                shrink(from, count: groups, weights: to.assumingMemoryBound(to: UInt8.self), scales: place(of: base + ".scales").assumingMemoryBound(to: Float.self), biases: place(of: base + ".biases").assumingMemoryBound(to: Float.self))
            } else { memcpy(to, from, tensor.count * (tensor.type == "F16" ? 2 : 4)) }
        }
        guard msync(map, start + size, MS_SYNC) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// 32 numbers share a scale and an offset, as in MLX.
    private static func shrink(_ halves: UnsafeRawPointer, count: Int, weights: UnsafeMutablePointer<UInt8>, scales: UnsafeMutablePointer<Float>, biases: UnsafeMutablePointer<Float>) {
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
                let bias = zero == 0 ? 0 : edge
                for k in 0..<32 { weights[group * 32 + k] = UInt8(min(max(((x[i * 32 + k] - bias) / scale).rounded(.toNearestOrEven), 0), 255)) }
                scales[group] = scale; biases[group] = bias
            }
        }
    }
}
