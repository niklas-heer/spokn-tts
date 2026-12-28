import Accelerate
import Metal

/// A safetensors file in memory.
final class RawWeights {
    struct Tensor {
        let offset: Int, count: Int, type: String, shape: [Int]
    }

    let start: UnsafeMutableRawPointer, length: Int, tensors: [String: Tensor]

    init(_ url: URL) throws {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        defer { close(file) }
        var status = stat()
        guard fstat(file, &status) == 0, status.st_size > 8 else { throw ZonosFiles.Damage(file: url) }
        let size = Int(status.st_size), page = Int(getpagesize()), length = (size + page - 1) / page * page
        guard let start = mmap(nil, length, PROT_READ, MAP_SHARED, file, 0), start != MAP_FAILED else { throw ZonosModel.Failure.memory }
        self.start = start
        self.length = length
        var tensors: [String: Tensor] = [:]
        let header = Int(clamping: start.loadUnaligned(as: UInt64.self))
        if header > 0, header <= size - 8, let json = try? JSONSerialization.jsonObject(with: Data(bytes: start + 8, count: header)) as? [String: Any] {
            for (name, value) in json {
                guard let entry = value as? [String: Any], let range = entry["data_offsets"] as? [Int], range.count == 2,
                      let type = entry["dtype"] as? String, let shape = entry["shape"] as? [Int], let width = ["F32": 4, "U32": 4, "F16": 2][type],
                      range[0] >= 0, range[1] >= range[0], range[1] <= size - 8 - header, let count = Self.product(shape), range[1] - range[0] == count * width else { continue }
                tensors[name] = Tensor(offset: 8 + header + range[0], count: count, type: type, shape: shape)
            }
        }
        self.tensors = tensors
        guard !tensors.isEmpty else { throw ZonosFiles.Damage(file: url) }
    }
    /// A damaged file may name sizes that no Mac can count.
    private static func product(_ shape: [Int]) -> Int? {
        shape.reduce(1) { all, size in all.flatMap { let (count, isTooMuch) = $0.multipliedReportingOverflow(by: size); return size < 1 || isTooMuch || count > 1 << 40 ? nil : count } }
    }

    deinit { munmap(start, length) }
}

/// A packed file as a GPU buffer. Nothing is copied: the GPU reads the pages of the file itself, and the system can
/// drop them when memory is short.
final class WeightFile {
    let buffer: MTLBuffer
    private let raw: RawWeights, url: URL

    init(_ url: URL, device: MTLDevice) throws {
        self.url = url
        raw = try RawWeights(url)
        guard let buffer = device.makeBuffer(bytesNoCopy: raw.start, length: raw.length, options: .storageModeShared) else { throw ZonosModel.Failure.memory }
        self.buffer = buffer
    }

    /// Where a tensor starts. Its type and shape have to be the ones that the GPU code expects.
    func tensor(_ name: String, _ type: String, _ shape: [Int]) throws -> UInt64 {
        guard let tensor = raw.tensors[name], tensor.type == type, tensor.shape == shape, tensor.offset % 16 == 0 else { throw ZonosFiles.Damage(file: url) }
        return UInt64(tensor.offset)
    }
    func table(_ name: String, _ shape: [Int], half: Bool = false) throws -> UInt64 { try tensor(prefix + "tables." + Self.escaped(name), half ? "F16" : "F32", shape) }
    func matrix(_ name: String, _ shape: [Int]) throws -> UInt64 { try tensor(prefix + "matrices." + Self.escaped(name) + ".weight", "F16", shape) }
    func quantized(_ name: String, _ shape: [Int], bits: Int) throws -> (UInt64, UInt64, UInt64) {
        let base = prefix + "matrices." + Self.escaped(name), outer = Array(shape.dropLast()), last = shape.last!
        return (try tensor(base + ".weight", "U32", outer + [last * bits / 32]), try tensor(base + ".scales", "F16", outer + [last / 32]), try tensor(base + ".biases", "F16", outer + [last / 32]))
    }
    func floats(at offset: UInt64, _ count: Int) -> [Float] { Array(UnsafeBufferPointer(start: (raw.start + Int(offset)).assumingMemoryBound(to: Float.self), count: count)) }

    func halves(at offset: UInt64, _ count: Int) -> [Float] {
        [Float](unsafeUninitializedCapacity: count) { floats, length in
            var a = vImage_Buffer(data: raw.start + Int(offset), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
            var b = vImage_Buffer(data: floats.baseAddress!, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
            vImageConvert_Planar16FtoPlanarF(&a, &b, 0)
            length = count
        }
    }

    private var prefix: String { raw.tensors.keys.contains { $0.hasPrefix("backbone.params.") } ? "backbone.params." : "" }
    private static func escaped(_ name: String) -> String { name.replacingOccurrences(of: ".", with: "__") }
}
