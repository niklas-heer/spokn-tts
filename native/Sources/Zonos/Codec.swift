import Foundation
import Metal

/// Turns rows of sound codes into speech, piece by piece. Each piece continues where the last one ended.
final class Codec {
    static let most = 32, books = 10

    private struct Codes { var table: UInt64, bias: UInt64, n: UInt32 = 1 }
    private struct Details { var tables: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64), bias: UInt64, n: UInt32 = 1 }
    private struct Product { var weight: UInt64, bias: UInt64 = 0, scale: UInt64 = 0, rows: UInt32, width: UInt32, n: UInt32 = 1, stride: UInt32, outStride: UInt32, hasBias: UInt32 = 0, gelu: UInt32 = 0, adds: UInt32 = 0 }
    private struct Norm { var weight: UInt64, bias: UInt64, taps: UInt64 = 0, shift: UInt64 = 0, width: UInt32, n: UInt32 = 1, eps: Float }
    private struct Look { var heads: UInt32, context: UInt32, size: UInt32, position: UInt32 = 0, n: UInt32 = 1 }

    private struct Block { var glance: Norm, up: Product, down: Product, past: MTLBuffer }
    private struct Layer { var norm: Norm, inputs: Product, look: Look, output: Product, secondNorm: Norm, up: Product, down: Product, keys: MTLBuffer, values: MTLBuffer }
    private struct Stage { var enter: Product, layers: [Layer], leave: Product?, width: Int }

    private let device: MTLDevice, queue: MTLCommandQueue, file: WeightFile, pipelines: [String: MTLComputePipelineState]
    private let sounds: Codes, details: Details, start: [Block], bridge: Product, stages: [Stage], finish: [Block], lastNorm: Norm, spectra: [Product]
    private let codes, x, y, wide: MTLBuffer, results: [MTLBuffer]
    private let synthesis: Synthesis
    private var frames = 0

    init(weights url: URL, device: MTLDevice, queue: MTLCommandQueue) throws {
        self.device = device
        self.queue = queue
        pipelines = try Pipelines.make(CodecKernels.source, device: device)
        let file = try WeightFile(url, device: device)
        self.file = file
        func buffer(_ floats: Int, _ options: MTLResourceOptions = .storageModeShared) -> MTLBuffer { device.makeBuffer(length: floats * 4, options: options)! }
        func product(_ name: String, _ rows: Int, _ width: Int, bias: String? = nil, scale: String? = nil, gelu: Bool = false, adds: Bool = false) throws -> Product {
            Product(weight: try file.matrix(name, [rows, width]), bias: try bias.map { try file.table($0, [rows]) } ?? 0, scale: try scale.map { try file.table($0, [rows]) } ?? 0,
                    rows: UInt32(rows), width: UInt32(width), stride: UInt32(width), outStride: UInt32((rows + 15) / 16 * 16), hasBias: bias == nil ? 0 : 1, gelu: gelu ? 1 : 0, adds: adds ? 1 : 0)
        }
        func norm(_ name: String, _ width: Int, _ eps: Float) throws -> Norm {
            Norm(weight: try file.table(name + ".weight", [width]), bias: try file.table(name + ".bias", [width]), width: UInt32(width), eps: eps)
        }
        func block(_ p: String) throws -> Block {
            var glance = try norm(p + ".norm", 768, 1e-6)
            glance.taps = try file.table(p + ".dw.weight", [768, 7]); glance.shift = try file.table(p + ".dw.bias", [768])
            return Block(glance: glance, up: try product(p + ".pw1.weight", 2048, 768, bias: p + ".pw1.bias", gelu: true), down: try product(p + ".pw2.weight", 768, 2048, bias: p + ".pw2.bias", adds: true), past: buffer(6 * 768))
        }
        sounds = Codes(table: try file.table("sem.table", [4096, 768], half: true), bias: try file.table("sem.bias", [768]))
        let t = try (0..<9).map { try file.table("res.\($0).table", [4096, 1024], half: true) }
        details = Details(tables: (t[0], t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8]), bias: try file.table("res.bias", [1024]))
        start = try (0..<4).map { try block("sem_head.\($0)") }
        bridge = try product("sem_head.out.weight", 1024, 768, bias: "sem_head.out.bias")
        stages = try [(1024, 1280, 1280, 150, 256), (640, 768, 768, 300, 512), (384, 768, 768, 480, 1024), (384, 768, 768, 480, 1024), (384, 768, 0, 480, 1024)].enumerated().map { s, shape in
            let (from, width, to, context, size) = shape, heads = width / 64
            return Stage(enter: try product("stage.\(s).in.weight", width, from), layers: try (0..<2).map { l in
                let p = "stage.\(s).l\(l)."
                return Layer(norm: try norm(p + "norm1", width, 1e-5), inputs: try product(p + "qkv.weight", 3 * width, width), look: Look(heads: UInt32(heads), context: UInt32(context), size: UInt32(size)),
                             output: try product(p + "wo.weight", width, width, scale: p + "attn_scale", adds: true), secondNorm: try norm(p + "norm2", width, 1e-5),
                             up: try product(p + "ffn1.weight", 4 * width, width, gelu: true), down: try product(p + "ffn2.weight", width, 4 * width, scale: p + "ffn_scale", adds: true),
                             keys: buffer(size * width / 2, .storageModePrivate), values: buffer(size * width / 2, .storageModePrivate))
            }, leave: to == 0 ? nil : try product("stage.\(s).out.weight", to, width), width: width)
        }
        finish = try (0..<8).map { try block("head.\($0)") }
        lastNorm = try norm("head.norm", 768, 1e-6)
        spectra = [try product("head.out.0.weight", 738, 768, bias: "head.out.0.bias"), try product("head.out.1.weight", 2210, 768, bias: "head.out.1.bias")]
        let rows = Self.most * 16
        codes = buffer(Self.most * 10)
        x = buffer(rows * 768); y = buffer(rows * 768); wide = buffer(rows * 3072)
        results = [buffer(rows * 752), buffer(rows * 2224)]
        synthesis = Synthesis(windows: [file.floats(at: try file.table("head.window.0", [736]), 736), file.floats(at: try file.table("head.window.1", [2208]), 2208)],
                              mixer: file.floats(at: try file.table("head.mixer.weight", [2, 127]), 254), kernel: file.floats(at: try file.table("resample.kernel", [735, 770]), 735 * 770))
    }

    func reset() {
        frames = 0
        for block in start + finish { memset(block.past.contents(), 0, block.past.length) }
        synthesis.reset()
    }

    /// Work that the GPU has started. The results stay valid until the next piece begins.
    struct Piece {
        fileprivate let commands: MTLCommandBuffer?, count: Int, rest: ArraySlice<[Int32]>, isLast: Bool
        func wait() { commands?.waitUntilCompleted() }
    }

    func begin(_ rows: [[Int32]], isLast: Bool) -> Piece { begin(rows[...], isLast: isLast) }
    private func begin(_ rows: ArraySlice<[Int32]>, isLast: Bool) -> Piece {
        let now = rows.prefix(Self.most)
        guard !now.isEmpty else { return Piece(commands: nil, count: 0, rest: [], isLast: isLast) }
        for (i, row) in now.enumerated() { for (c, code) in row.enumerated() { codes.contents().assumingMemoryBound(to: Int32.self)[i * 10 + c] = min(max(code, 0), 4095) } }
        let commands = encode(now.count)
        commands.commit()
        return Piece(commands: commands, count: now.count, rest: rows.dropFirst(now.count), isLast: isLast)
    }

    /// The speech that is certain after a piece. A little less than all of it, as later rows still change its end.
    func finish(_ piece: Piece) throws -> [Float] {
        var output: [Float] = []
        if let commands = piece.commands {
            commands.waitUntilCompleted()
            guard commands.status == .completed else { throw ZonosModel.Failure() }
            output = synthesis.push(results.map { UnsafePointer($0.contents().assumingMemoryBound(to: Float.self)) }, strides: [752, 2224], count: piece.count * 16)
        }
        if !piece.rest.isEmpty { return try output + finish(begin(piece.rest, isLast: piece.isLast)) }
        return piece.isLast ? output + synthesis.end() : output
    }


    private func encode(_ frames: Int) -> MTLCommandBuffer {
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        func set<T>(_ name: String, _ parameters: T, _ buffers: [MTLBuffer]) {
            encoder.setComputePipelineState(pipelines[name]!)
            encoder.setBuffer(file.buffer, offset: 0, index: 0)
            withUnsafeBytes(of: parameters) { encoder.setBytes($0.baseAddress!, length: MemoryLayout<T>.stride, index: 1) }
            for (i, buffer) in buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: i + 2) }
        }
        func threads(_ width: Int, _ height: Int) { encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: min(width, 64), height: min(height, 4), depth: 1)) }
        func groups(_ count: Int, of size: Int) { encoder.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: size, height: 1, depth: 1)) }
        func product(_ p: Product, _ n: Int, _ from: MTLBuffer, _ to: MTLBuffer) {
            var p = p
            p.n = UInt32(n)
            let many = n > 16
            set(many ? "products" : "product", p, [from, to])
            encoder.setThreadgroupMemoryLength(4 * 1024, index: 0)
            if many { for i in 1...2 { encoder.setThreadgroupMemoryLength(2048, index: i) } }
            groups(many ? (Int(p.rows) + 31) / 32 * ((n + 31) / 32) : (Int(p.rows) + 63) / 64, of: 128)
        }
        func norm(_ p: Norm, _ n: Int, _ from: MTLBuffer, _ to: MTLBuffer) {
            var p = p
            p.n = UInt32(n)
            set("norm", p, [from, to])
            groups((n + 3) / 4, of: 128)
        }
        func block(_ b: Block, _ n: Int, _ x: MTLBuffer, _ spare: MTLBuffer) {
            var glance = b.glance
            glance.n = UInt32(n)
            set("glance", glance, [x, spare, b.past])
            groups((n + 3) / 4, of: 128)
            set("keep", UInt32(n), [x, b.past])
            threads(192, 1)
            product(b.up, n, spare, wide)
            product(b.down, n, wide, x)
        }

        var x = x, y = y, n = frames
        set("sounds", sounds, [codes, x])
        threads(192, n)
        for b in start { block(b, n, x, y) }
        product(bridge, n, x, y); swap(&x, &y)
        set("details", details, [codes, x])
        threads(256, n)
        for (s, stage) in stages.enumerated() {
            product(stage.enter, n, x, y); swap(&x, &y)
            for layer in stage.layers {
                norm(layer.norm, n, x, y)
                product(layer.inputs, n, y, wide)
                var look = layer.look
                look.position = UInt32(self.frames * (1 << s)); look.n = UInt32(n)
                set("turn", look, [wide, layer.keys, layer.values])
                threads(stage.width / 2, n)
                set("look", look, [wide, layer.keys, layer.values, y])
                encoder.setThreadgroupMemoryLength(8 * 512 * 4, index: 0); encoder.setThreadgroupMemoryLength(4 * 512 * 4, index: 1)
                groups(stage.width / 64 * ((n + 7) / 8), of: 128)
                product(layer.output, n, y, x)
                norm(layer.secondNorm, n, x, y)
                product(layer.up, n, y, wide)
                product(layer.down, n, wide, x)
            }
            if let leave = stage.leave {
                product(leave, n, x, y)
                let half = Int(leave.rows) / 2
                set("unfold", UInt32(half), [y, x])
                threads(half, n)
                n *= 2
            }
        }
        for b in finish { block(b, n, x, y) }
        norm(lastNorm, n, x, y)
        for i in 0..<2 { product(spectra[i], n, y, results[i]) }
        encoder.endEncoding()
        self.frames += frames
        return commands
    }
}
