import Metal

/// 錶芯的 pipeline、深度狀態與零件網格；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class WatchPipelines {
    static let depthFormat = MTLPixelFormat.depth32Float
    static let glowFormat = MTLPixelFormat.rg11b10Float
    static let heightFormat = MTLPixelFormat.rg16Float
    static let samples = 4

    let parts, ground, streaks, shadow, height, gather, merge: any MTLRenderPipelineState
    let nearest, readOnly, ignore: any MTLDepthStencilState
    let vertices, indices: any MTLBuffer
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext

    private static var cache: [ObjectIdentifier: WatchPipelines] = [:]

    static func shared(_ context: GPUContext) -> WatchPipelines? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = WatchPipelines(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let device = context.device, mesh = WatchParts.shared.mesh
        func scene(_ vertex: String, _ fragment: String, blend: GPUContext.Blend = .none) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(WatchShaders.source, vertex: vertex, fragment: fragment, extraFormats: [Self.glowFormat], blend: blend,
                                   samples: Self.samples, depth: Self.depthFormat)
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        guard let parts = scene("watch_vertex", "watch_fragment"),
              let ground = scene("fullscreen_vertex", "watch_ground_fragment"),
              let streaks = scene("watch_streak_vertex", "watch_streak_fragment", blend: .premultiplied),
              let shadow = context.renderPipeline(WatchShaders.source, vertex: "watch_shadow_vertex", fragment: nil, depth: Self.depthFormat),
              let height = context.renderPipeline(WatchShaders.source, vertex: "watch_height_vertex", fragment: "watch_height_fragment",
                                                  format: Self.heightFormat, depth: Self.depthFormat),
              let gather = context.renderPipeline(WatchShaders.source, fragment: "watch_gather_fragment", format: .rgba16Float, extraFormats: [.rgba16Float]),
              let merge = context.renderPipeline(WatchShaders.source, fragment: "watch_merge_fragment"),
              let nearest = state(.less, write: true), let readOnly = state(.less, write: false), let ignore = state(.always, write: false),
              let vertices = mesh.vertices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }),
              let indices = mesh.indices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } })
        else { return nil }
        self.context = context
        self.parts = parts
        self.ground = ground
        self.streaks = streaks
        self.shadow = shadow
        self.height = height
        self.gather = gather
        self.merge = merge
        self.nearest = nearest
        self.readOnly = readOnly
        self.ignore = ignore
        self.vertices = vertices
        self.indices = indices
    }
}
