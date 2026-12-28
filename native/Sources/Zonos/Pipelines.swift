import Metal

enum Pipelines {
    static func make(_ source: String, device: MTLDevice) throws -> [String: MTLComputePipelineState] {
        let library = try device.makeLibrary(source: source, options: nil)
        var pipelines: [String: MTLComputePipelineState] = [:]
        for name in library.functionNames { pipelines[name] = try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        return pipelines
    }
}

// Metal answers with nil when memory is short. That is a reason to say so, not to end the app.
extension MTLDevice {
    func buffer(_ floats: Int, _ options: MTLResourceOptions = .storageModeShared) throws -> MTLBuffer {
        guard let buffer = makeBuffer(length: floats * 4, options: options) else { throw ZonosModel.Failure.memory }
        return buffer
    }
}
extension MTLCommandQueue {
    func begin() throws -> (MTLCommandBuffer, MTLComputeCommandEncoder) {
        guard let commands = makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw ZonosModel.Failure.memory }
        return (commands, encoder)
    }
}
