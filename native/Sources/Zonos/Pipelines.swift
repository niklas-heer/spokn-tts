import Metal

enum Pipelines {
    static func make(_ source: String, device: MTLDevice) throws -> [String: MTLComputePipelineState] {
        let library = try device.makeLibrary(source: source, options: nil)
        var pipelines: [String: MTLComputePipelineState] = [:]
        for name in library.functionNames { pipelines[name] = try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        return pipelines
    }
}
