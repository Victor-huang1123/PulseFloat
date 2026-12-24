import Metal

/// 銀河列車的 pipeline、網格與烘焙的貼圖；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class TrainPipelines {
    static let hdr = MTLPixelFormat.rgba16Float, depthFormat = MTLPixelFormat.depth32Float
    static let samples = 4
    static let heavenSize = SIMD2(1536, 768)

    /// 疊在場景上的發光物與蒸汽，畫的順序由主題決定。
    enum Layer: Int, CaseIterable {
        case streak, mist, puff, beam, spark, glint, rail, sleeper, ribbon, ring, halo

        var names: (vertex: String, fragment: String) {
            switch self {
            case .streak: ("train_streak_vertex", "train_streak_fragment")
            case .mist: ("train_mist_vertex", "train_mist_fragment")
            case .puff: ("train_puff_vertex", "train_puff_fragment")
            case .beam: ("train_beam_vertex", "train_beam_fragment")
            case .spark: ("train_spark_vertex", "train_dot_fragment")
            case .glint: ("train_glint_vertex", "train_glint_fragment")
            case .rail: ("train_rail_vertex", "train_rail_fragment")
            case .sleeper: ("train_sleeper_vertex", "train_sleeper_fragment")
            case .ribbon: ("train_ribbon_vertex", "train_ribbon_fragment")
            case .ring: ("train_ring_vertex", "train_dot_fragment")
            case .halo: ("train_halo_vertex", "train_halo_fragment")
            }
        }
    }

    let world, body, mirrorBody, mirrorRail, composite, heavenBake: any MTLRenderPipelineState
    let noiseBake: any MTLComputePipelineState
    private let layers: [any MTLRenderPipelineState]
    let solid, readOnly, ignore: any MTLDepthStencilState
    let vertices, indices, path: any MTLBuffer
    let heaven, noise: any MTLTexture
    private var baked = false
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext
    private static var cache: [ObjectIdentifier: TrainPipelines] = [:]

    static func shared(_ context: GPUContext) -> TrainPipelines? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = TrainPipelines(context)
        cache[key] = made
        return made
    }

    subscript(_ layer: Layer) -> any MTLRenderPipelineState { layers[layer.rawValue] }

    private init?(_ context: GPUContext) {
        let device = context.device, mesh = TrainRig.shared.mesh, source = TrainShaders.source
        func scene(_ vertex: String, _ fragment: String, blend: GPUContext.Blend = .none, samples: Int = TrainPipelines.samples) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(source, vertex: vertex, fragment: fragment, format: Self.hdr, blend: blend, samples: samples, depth: Self.depthFormat)
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        func buffer<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }
        }
        let volume = MTLTextureDescriptor()
        volume.textureType = .type3D
        volume.pixelFormat = .rg8Unorm
        (volume.width, volume.height, volume.depth) = (64, 64, 64)
        volume.usage = [.shaderRead, .shaderWrite]
        volume.storageMode = .private
        let layers = Layer.allCases.compactMap { scene($0.names.vertex, $0.names.fragment, blend: .premultiplied) }
        guard layers.count == Layer.allCases.count,
              let world = scene("fullscreen_vertex", "train_world_fragment"), let body = scene("train_body_vertex", "train_body_fragment"),
              let mirrorBody = scene("train_body_vertex", "train_body_fragment", samples: 1),
              let mirrorRail = scene("train_mirror_rail_vertex", "train_rail_fragment", blend: .premultiplied, samples: 1),
              let composite = context.renderPipeline(source, fragment: "train_composite_fragment"),
              let heavenBake = context.renderPipeline(source, fragment: "train_heaven_fragment", format: .rgba8Unorm),
              let noiseBake = context.computePipeline(source, "train_noise_kernel"),
              let solid = state(.less, write: true), let readOnly = state(.less, write: false), let ignore = state(.always, write: false),
              let vertices = buffer(mesh.vertices), let indices = buffer(mesh.indices), let path = buffer(TrainPath.shared.samples),
              let heaven = context.texture(width: Self.heavenSize.x, height: Self.heavenSize.y, format: .rgba8Unorm, label: "train heaven"),
              let noise = device.makeTexture(descriptor: volume)
        else { return nil }
        noise.label = "train noise"
        self.context = context
        self.layers = layers
        (self.world, self.body, self.mirrorBody, self.mirrorRail) = (world, body, mirrorBody, mirrorRail)
        (self.composite, self.heavenBake, self.noiseBake) = (composite, heavenBake, noiseBake)
        (self.solid, self.readOnly, self.ignore) = (solid, readOnly, ignore)
        (self.vertices, self.indices, self.path) = (vertices, indices, path)
        (self.heaven, self.noise) = (heaven, noise)
    }

    /// 銀河與噪聲只烘焙一次，都在 GPU 上。
    func bake(_ pass: GPUPass) {
        guard !baked else { return }
        baked = true
        pass.fullscreen(heavenBake, to: heaven, label: "train heaven") { _ in }
        guard let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "train noise"
        encoder.setComputePipelineState(noiseBake)
        encoder.setTexture(noise, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 16, height: 16, depth: 16), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        encoder.endEncoding()
    }
}
