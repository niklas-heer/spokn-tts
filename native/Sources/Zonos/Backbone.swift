import Accelerate
import Metal

/// The language model: it turns text and a voice into 15 rows of sound codes per second.
final class Backbone {
    static let width = 1024, layers = 11, books = 10, vocabulary = 4098, sources = 23
    static let noAudio: Int32 = 4097, end: Int32 = 4096, noText: Int32 = 8196
    /// From this many rows on, sharing what is read pays off.
    private static let many = 8
    static let chunk = 128, capacity = 3072

    struct Sampling {
        var temperature: Float = 0.75, topP: Float = 0.69, topK = 80, penalty: Float = 2.4, window = 96, penalized = 6, minimum = 0
        var seed: UInt32 = 100
    }

    // The layouts of the structs in the Metal source.
    private struct Segment { var weight: UInt64 = 0, scales: UInt64 = 0, biases: UInt64 = 0, rows: UInt32 = 0, groups: UInt32 = 0 }
    private struct Matrix { var segments = (Segment(), Segment(), Segment(), Segment()); var count: UInt32 = 1, rows: UInt32 = 0, n: UInt32 = 1, stride: UInt32 = 0, outStride: UInt32 = 0 }
    private struct Half { var weight: UInt64, rows: UInt32, width: UInt32, n: UInt32 = 1, stride: UInt32, outStride: UInt32 }
    private struct Embed { var audio: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64), text: UInt64, n: UInt32 = 1, first: UInt32 = 0, eps: Float = 1e-5 }
    private struct Mix { var queries: UInt64, norm: UInt64, router: UInt64 = 0, sources: UInt32, query: UInt32, n: UInt32 = 1, eps: Float, hasRouter: UInt32 = 0 }
    private struct Delta { var taps: UInt64, decay: UInt64, shift: UInt64, norm: UInt64, n: UInt32 = 1 }
    private struct Attention { var temperature: UInt64, n: UInt32 = 1, position: UInt32 = 0, textStart: UInt32 = 0, textEnd: UInt32 = 0, alignment: UInt32 = 0 }
    private struct Dense { var up: UInt64, gate: UInt64, n: UInt32 = 1 }
    private struct Expert { var router: UInt64, down: UInt64, bias: UInt64, gate: (UInt64, UInt64, UInt64), up: (UInt64, UInt64, UInt64), out: (UInt64, UInt64, UInt64), n: UInt32 = 1 }
    private struct Sample { var row: UInt32, window: UInt32, penalized: UInt32, topK: UInt32, seed: UInt32, minimum: UInt32, step: UInt32, temperature: Float, topP: Float, penalty: Float, softcap: Float = 15 }

    private enum Mixer { case delta(input: Matrix, delta: Delta, output: Matrix), attention(input: Matrix, attention: Attention, output: Matrix) }
    private enum Feed { case dense(Dense, down: Half), experts(Expert, up: Half) }
    private struct Layer { var mix: Mix, mixer: Mixer, feedMix: Mix, feed: Feed }

    let device: MTLDevice, queue: MTLCommandQueue
    private let file: WeightFile, pipelines: [String: MTLComputePipelineState]
    private var layers: [Layer] = [], embedding: Embed, finalMix: Mix, head: Matrix
    private let speakerMatrix: [Float], speakerBias: [Float], conditions: [[[Float]]]
    private let bank, mixed, routed, projection, hidden, wide, latent: MTLBuffer
    private let past: [MTLBuffer], memory: [MTLBuffer], keys: [MTLBuffer], values: [MTLBuffer]
    private let logits: MTLBuffer
    let ids, alignment: MTLBuffer
    private(set) var position = 0
    private var latest: MTLCommandBuffer?
    /// The rows of the text, which the attention of the seventh layer follows while it speaks.
    var text = 0..<0

    init(weights url: URL, pipelines: [String: MTLComputePipelineState], device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw ZonosModel.Failure.memory }
        self.queue = queue
        self.pipelines = pipelines
        let file = try WeightFile(url, device: device)
        self.file = file
        func table(_ name: String, _ shape: [Int]) throws -> UInt64 { try file.table(name, shape) }
        func half(_ name: String, _ shape: [Int]) throws -> UInt64 { try file.matrix(name, shape) }
        func quantized(_ name: String, _ shape: [Int], bits: Int) throws -> (UInt64, UInt64, UInt64) { try file.quantized(name, shape, bits: bits) }
        func matrix(_ parts: [(String, Int)], width: Int) throws -> Matrix {
            var segments = try parts.map { name, rows in
                let m = try quantized(name, [rows, width], bits: 8)
                return Segment(weight: m.0, scales: m.1, biases: m.2, rows: UInt32(rows), groups: UInt32(width / 32))
            }
            let rows = parts.reduce(0) { $0 + $1.1 }
            while segments.count < 4 { segments.append(Segment()) }
            return Matrix(segments: (segments[0], segments[1], segments[2], segments[3]), count: UInt32(parts.count), rows: UInt32(rows), stride: UInt32(width), outStride: UInt32(rows))
        }
        let d = Self.width, eps: Float = 1e-5
        let queries = try table("attnres_q.weight", [Self.sources, d])
        func mix(_ query: Int, norm: String, router: String? = nil) throws -> Mix {
            Mix(queries: queries, norm: try table(norm, [d]), router: try router.map { try table($0, [d]) } ?? 0, sources: UInt32(query + 1), query: UInt32(query), eps: eps, hasRouter: router == nil ? 0 : 1)
        }
        for i in 0..<Self.layers {
            let p = "blk.\(i)."
            let mixer: Mixer = (i + 1) % 4 == 0
                ? .attention(input: try matrix([(p + "attn_q.weight", 512), (p + "attn_k.weight", 128), (p + "attn_v.weight", 128), (p + "attn_gate.weight", 16)], width: d),
                             attention: Attention(temperature: try table(p + "attn_temp", [16]), alignment: i == 7 ? 1 : 0), output: try matrix([(p + "attn_output.weight", d)], width: 512))
                : .delta(input: try matrix([(p + "gdn_in.weight", 2056)], width: d),
                         delta: Delta(taps: try table(p + "gdn_conv.weight", [1536, 4]), decay: try table(p + "gdn_A_log", [4]), shift: try table(p + "gdn_dt_bias", [4]), norm: try table(p + "gdn_norm.weight", [128])),
                         output: try matrix([(p + "attn_output.weight", d)], width: 512))
            let feed: Feed = i == 0
                ? .dense(Dense(up: try half(p + "ffn_up.weight", [2048, d]), gate: try half(p + "ffn_gate.weight", [2048, d])), down: Half(weight: try half(p + "ffn_down.weight", [d, 2048]), rows: UInt32(d), width: 2048, stride: 2048, outStride: UInt32(d)))
                : .experts(Expert(router: try half(p + "router.weight", [64, d]), down: try half(p + "ffn_latent_down.weight", [256, d]), bias: try table(p + "router_bias", [64]),
                                  gate: try quantized(p + "ffn_gate_exps.weight", [64, 1536, 256], bits: 4), up: try quantized(p + "ffn_up_exps.weight", [64, 1536, 256], bits: 4), out: try quantized(p + "ffn_down_exps.weight", [64, 256, 1536], bits: 4)),
                           up: Half(weight: try half(p + "ffn_latent_up.weight", [d, 256]), rows: UInt32(d), width: 256, stride: 256, outStride: UInt32(d)))
            layers.append(Layer(mix: try mix(2 * i, norm: p + "attn_norm.weight"), mixer: mixer, feedMix: try mix(2 * i + 1, norm: p + "ffn_norm.weight", router: i == 0 ? nil : p + "router_norm.weight"), feed: feed))
        }
        finalMix = try mix(2 * Self.layers, norm: "output_norm.weight")
        let audio = try (0..<10).map { try file.table("audio_embd.\($0).weight", [Self.vocabulary, d], half: true) }
        embedding = Embed(audio: (audio[0], audio[1], audio[2], audio[3], audio[4], audio[5], audio[6], audio[7], audio[8], audio[9]), text: try file.table("text_embd.weight", [8197, d], half: true))
        speakerMatrix = file.halves(at: try half("speaker_proj.weight", [d, 192]), d * 192)
        speakerBias = file.floats(at: try table("speaker_proj.bias", [d]), d)
        conditions = try [(0, 10), (1, 10), (2, 30)].map { name, unknown in
            let start = try table("cond_embd.\(name).weight", [unknown + 1, d])
            return (0...unknown).map { file.floats(at: start + UInt64($0 * d * 4), d) }
        }

        func floats(_ count: Int, _ options: MTLResourceOptions = .storageModePrivate) throws -> MTLBuffer { try device.buffer(count, options) }
        let n = Self.chunk, shared = MTLResourceOptions.storageModeShared
        bank = try floats(Self.sources * n * d, shared); mixed = try floats(n * d, shared); routed = try floats(n * d, shared)
        projection = try floats(n * 2056, shared); hidden = try floats(n * 512, shared); wide = try floats(n * 3072, shared); latent = try floats(n * 320, shared)
        logits = try floats(Self.books * Self.vocabulary)
        ids = try floats(Self.capacity * 11, shared); alignment = try floats(Self.capacity * 32, shared)
        past = try (0..<Self.layers).map { _ in try floats(3 * 1536, shared) }
        memory = try (0..<Self.layers).map { _ in try floats(4 * 128 * 128, shared) }
        keys = try (0..<2).map { _ in try floats(Self.capacity * 128) }
        values = try (0..<2).map { _ in try floats(Self.capacity * 128) }

        head = try matrix([("output.weight", Self.books * Self.vocabulary)], width: d)
    }

    // MARK: Running

    func reset() {
        position = 0
        for buffer in past + memory { memset(buffer.contents(), 0, buffer.length) }
        let ids = ids.contents().assumingMemoryBound(to: Int32.self)
        for row in 0..<Self.capacity { ids[row * 11 + 10] = Self.noText }
    }

    /// Reads the text. Rows 0 to 3 stand for the voice and three settings, whose vectors replace the usual ones:
    /// loudness and highest frequency from 0 to 10, speaking rate from 0 to 30. The last step means unknown.
    /// Steps can be added at once. Whoever waits for them waits for this too.
    func read(_ rows: [[Int32]], speaker: [Float], settings: [Int]) throws -> [MTLCommandBuffer] {
        for (i, row) in rows.enumerated() { for (c, id) in row.enumerated() { ids.contents().assumingMemoryBound(to: Int32.self)[i * 11 + c] = id } }
        let width = vDSP_Length(Self.width)
        var voice = speakerBias, square: Float = 0
        vDSP_mmul(speakerMatrix, 1, speaker, 1, &voice, 1, width, 1, vDSP_Length(speaker.count))
        vDSP_vadd(voice, 1, speakerBias, 1, &voice, 1, width)
        for (i, row) in ([voice] + zip(conditions, settings).map { $0[$1] }).enumerated() {
            vDSP_measqv(row, 1, &square, width)
            var scale = 1 / (square + 1e-5).squareRoot()
            vDSP_vsmul(row, 1, &scale, bank.contents().assumingMemoryBound(to: Float.self) + i * Self.width, 1, width)
        }
        var parts: [MTLCommandBuffer] = []
        while position < rows.count {
            let n = min(Self.chunk, rows.count - position), run = try Run(self)
            forward(run, n: n, skip: position == 0 ? 4 : 0, last: position + n == rows.count)
            parts.append(finish(run))
        }
        return parts
    }

    /// Adds steps to a command buffer. Each picks a row of codes from the scores of the row before it and reads it.
    func steps(_ range: Range<Int>, sampling: Sampling) throws -> MTLCommandBuffer {
        let run = try Run(self)
        for step in range {
            pick(run, step: step, sampling: sampling)
            forward(run, n: 1, skip: 0, last: true)
        }
        return finish(run)
    }

    private func finish(_ run: Run) -> MTLCommandBuffer {
        run.encoder.endEncoding(); run.commands.commit()
        latest = run.commands
        return run.commands
    }
    /// Waits until the GPU is done with the buffers. They are used again for the next text.
    func drain() { latest?.waitUntilCompleted(); latest = nil }

    private final class Run {
        let model: Backbone
        let commands: MTLCommandBuffer, encoder: MTLComputeCommandEncoder
        init(_ model: Backbone) throws { self.model = model; (commands, encoder) = try model.queue.begin() }
        func start<T>(_ name: String, _ parameters: T, _ buffers: [(MTLBuffer, Int)]) {
            encoder.setComputePipelineState(model.pipelines[name]!)
            encoder.setBuffer(model.file.buffer, offset: 0, index: 0)
            withUnsafeBytes(of: parameters) { encoder.setBytes($0.baseAddress!, length: MemoryLayout<T>.stride, index: 1) }
            for (i, buffer) in buffers.enumerated() { encoder.setBuffer(buffer.0, offset: buffer.1, index: i + 2) }
        }
        func groups(_ count: Int, of threads: Int) {
            encoder.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
        }
        /// One simdgroup per row of a matrix.
        func rows(_ count: Int) { groups((count + 7) / 8, of: 256) }
    }

    private func matrix(_ run: Run, _ matrix: Matrix, n: Int, _ x: MTLBuffer, _ y: MTLBuffer, _ offset: Int = 0) {
        var matrix = matrix
        matrix.n = UInt32(n)
        if n < Self.many {
            run.start("quantized8", matrix, [(x, 0), (y, offset)])
            run.rows(Int(matrix.rows) * n)
        } else {
            run.start("quantized8s", matrix, [(x, 0), (y, offset)])
            for (i, length) in [2048, 2048, 4096].enumerated() { run.encoder.setThreadgroupMemoryLength(length, index: i) }
            run.groups((Int(matrix.rows) + 31) / 32 * ((n + 31) / 32), of: 128)
        }
    }
    private func half(_ run: Run, _ matrix: Half, n: Int, _ x: MTLBuffer, _ from: Int = 0, _ y: MTLBuffer, _ offset: Int) {
        var matrix = matrix
        matrix.n = UInt32(n)
        run.start("plain16", matrix, [(x, from), (y, offset)])
        run.rows(Int(matrix.rows) * n)
    }
    private func mix(_ run: Run, _ mix: Mix, n: Int) {
        var mix = mix
        mix.n = UInt32(n)
        run.start("mixture", mix, [(bank, 0), (mixed, 0), (routed, 0)])
        run.encoder.setThreadgroupMemoryLength(Self.sources * 8 * 8, index: 0)
        run.encoder.setThreadgroupMemoryLength(96, index: 1)
        run.groups(n, of: 256)
    }

    private func forward(_ run: Run, n: Int, skip: Int, last: Bool) {
        let d = Self.width
        func source(_ index: Int) -> Int { index * n * d * 4 }
        embedding.first = UInt32(skip)
        run.start("embed", embedding, [(ids, position * 44), (bank, 0)])
        run.encoder.setThreadgroupMemoryLength(32, index: 0)
        run.groups(n - skip, of: 256)
        for (i, layer) in layers.enumerated() {
            mix(run, layer.mix, n: n)
            switch layer.mixer {
            case .delta(let input, var delta, let output):
                matrix(run, input, n: n, mixed, projection)
                delta.n = UInt32(n)
                run.start("deltaIn", delta, [(projection, 0), (past[i], 0), (wide, 0)])
                run.rows(12 * n)
                run.start("deltaMemory", delta, [(projection, 0), (memory[i], 0), (wide, 0), (hidden, 0)])
                run.rows(64)
                run.start("deltaOut", delta, [(projection, 0), (past[i], 0), (hidden, 0)])
                run.rows(4 * n + 12)
                matrix(run, output, n: n, hidden, bank, source(2 * i + 1))
            case .attention(let input, var attention, let output):
                matrix(run, input, n: n, mixed, projection)
                attention.n = UInt32(n); attention.position = UInt32(position); attention.textStart = UInt32(text.lowerBound); attention.textEnd = UInt32(text.upperBound)
                run.start("remember", attention, [(projection, 0), (keys[i / 4], 0), (values[i / 4], 0)])
                run.encoder.dispatchThreads(MTLSize(width: n * 4, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
                run.start("attend", attention, [(projection, 0), (keys[i / 4], 0), (values[i / 4], 0), (hidden, 0), (alignment, 0)])
                run.encoder.setThreadgroupMemoryLength(16 * 8, index: 0)
                run.encoder.setThreadgroupMemoryLength(16 * 64, index: 1)
                run.groups(16 * n, of: 128)
                matrix(run, output, n: n, hidden, bank, source(2 * i + 1))
            }
            mix(run, layer.feedMix, n: n)
            switch layer.feed {
            case .dense(var dense, let down):
                dense.n = UInt32(n)
                run.start("dense", dense, [(mixed, 0), (wide, 0)])
                run.rows(2048 * n)
                half(run, down, n: n, wide, 0, bank, source(2))
            case .experts(var expert, let up):
                expert.n = UInt32(n)
                run.start("route", expert, [(mixed, 0), (routed, 0), (latent, 0)])
                run.rows(320 * n)
                run.start("widen", expert, [(latent, 0), (wide, 0)])
                run.rows(384 * n)
                run.start("narrow", expert, [(latent, 0), (wide, 0), (hidden, 0)])
                run.rows(128 * n)
                half(run, up, n: n, hidden, 0, bank, source(2 * i + 2))
            }
        }
        if last {
            mix(run, finalMix, n: n)
            let row = (n - 1) * d * 4
            run.start("quantized8", head, [(mixed, row), (logits, 0)])
            run.rows(Int(head.rows))
        }
        position += n
    }

    private func pick(_ run: Run, step: Int, sampling s: Sampling) {
        let sample = Sample(row: UInt32(position), window: UInt32(s.window), penalized: UInt32(s.penalized), topK: UInt32(s.topK), seed: s.seed, minimum: UInt32(s.minimum), step: UInt32(step), temperature: s.temperature, topP: s.topP, penalty: s.penalty)
        run.start("pick", sample, [(logits, 0), (ids, 0)])
        for (i, length) in [512 * 4, 130 * 4 + 8, 192 * 4, 192 * 4, 192 * 4, 192 * 4, 32].enumerated() { run.encoder.setThreadgroupMemoryLength(length, index: i) }
        run.groups(Self.books, of: 256)
    }
}
