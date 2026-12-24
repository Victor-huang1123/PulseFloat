import Metal
import simd

/// 祥龍的 pipeline、零件資料、在 GPU 上雕好的頭與雲的圖集；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class DragonPipelines {
    static let depthFormat = MTLPixelFormat.depth32Float
    static let glowFormat = MTLPixelFormat.rg11b10Float
    static let samples = 4

    /// 一種網格：rows × columns 的格子，instances 份。
    struct Grid {
        let indices: any MTLBuffer
        let count: Int
    }

    let head, body, spines, tubes, locks, far, near, mist, pearl, gaze, ring, leaves, mask: any MTLRenderPipelineState
    /// 影子貼圖用的同一組頂點：身體、頭、背鰭、錐管、毛束。
    let shadowBody, shadowHead, shadowSpines, shadowTubes, shadowLocks: any MTLRenderPipelineState
    let nearest, readOnly, ignore: any MTLDepthStencilState
    let bodyGrid, spineGrid, tubeGrid, lockGrid: Grid
    let tubeData, lockData: any MTLBuffer
    let tubeCount, lockCount: Int
    let headVertices, headIndices, headDraw: any MTLBuffer
    let atlas: any MTLTexture
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext

    private static var cache: [ObjectIdentifier: DragonPipelines] = [:]

    static func shared(_ context: GPUContext) -> DragonPipelines? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = DragonPipelines(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let device = context.device, source = DragonShaders.source, parts = DragonParts()
        func solid(_ name: String, blend: GPUContext.Blend = .none) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(source, vertex: "dragon_\(name)_vertex", fragment: "dragon_\(name)_fragment", extraFormats: [Self.glowFormat], blend: blend,
                                   samples: Self.samples, depth: Self.depthFormat)
        }
        func shade(_ name: String) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(source, vertex: "dragon_\(name)_vertex", fragment: nil, depth: Self.depthFormat)
        }
        func light(_ name: String) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(source, vertex: "dragon_\(name)_vertex", fragment: "dragon_\(name)_fragment", extraFormats: [Self.glowFormat], blend: .premultiplied)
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
        func grid(rows: Int, columns: Int) -> Grid? {
            var list: [UInt16] = []
            for row in 0..<(rows - 1) {
                for column in 0..<(columns - 1) {
                    let a = UInt16(row * columns + column), b = a + 1, c = a + UInt16(columns), d = c + 1
                    list.append(contentsOf: [a, b, d, a, d, c])
                }
            }
            return buffer(list).map { Grid(indices: $0, count: list.count) }
        }
        guard let head = solid("head"), let body = solid("body"), let spines = solid("spine"), let tubes = solid("tube"), let locks = solid("lock"),
              let far = context.renderPipeline(source, vertex: "dragon_cloud_vertex", fragment: "dragon_cloud_far_fragment", extraFormats: [Self.glowFormat],
                                               blend: .premultiplied, samples: Self.samples, depth: Self.depthFormat),
              let near = context.renderPipeline(source, vertex: "dragon_cloud_vertex", fragment: "dragon_cloud_near_fragment", extraFormats: [Self.glowFormat],
                                                blend: .premultiplied),
              let mist = light("mist"), let pearl = light("pearl"), let gaze = light("gaze"), let ring = light("ring"), let leaves = light("leaf"),
              let shadowBody = shade("body"), let shadowHead = shade("head"), let shadowSpines = shade("spine"), let shadowTubes = shade("tube"),
              let shadowLocks = shade("lock"),
              let mask = context.renderPipeline(source, fragment: "dragon_mask_fragment", blend: .mask),
              let nearest = state(.less, write: true), let readOnly = state(.less, write: false), let ignore = state(.always, write: false),
              let bodyGrid = grid(rows: 225, columns: 21), let spineGrid = grid(rows: 9, columns: 3), let tubeGrid = grid(rows: 21, columns: 9),
              let lockGrid = grid(rows: 18, columns: 3), let tubeData = buffer(parts.tubes), let lockData = buffer(parts.locks),
              let baked = Self.bake(context) else { return nil }
        self.context = context
        (self.head, self.body, self.spines, self.tubes, self.locks) = (head, body, spines, tubes, locks)
        (self.far, self.near, self.mist, self.pearl, self.gaze, self.ring, self.leaves, self.mask) = (far, near, mist, pearl, gaze, ring, leaves, mask)
        (self.shadowBody, self.shadowHead, self.shadowSpines, self.shadowTubes, self.shadowLocks) = (shadowBody, shadowHead, shadowSpines, shadowTubes, shadowLocks)
        (self.nearest, self.readOnly, self.ignore) = (nearest, readOnly, ignore)
        (self.bodyGrid, self.spineGrid, self.tubeGrid, self.lockGrid) = (bodyGrid, spineGrid, tubeGrid, lockGrid)
        (self.tubeData, self.lockData) = (tubeData, lockData)
        (tubeCount, lockCount) = (parts.tubes.count, parts.locks.count)
        (headVertices, headIndices, headDraw, atlas) = (baked.vertices, baked.indices, baked.draw, baked.atlas)
    }

    private struct GridInfo: BitwiseCopyable {
        var origin: SIMD4<Float>
        var count: SIMD4<Int32>
    }

    /// 雕頭（上顎與下顎各一次）與畫雲的圖集。自己送出一個 command buffer：同一條佇列照順序執行，之後的畫面一定讀得到。
    private static func bake(_ context: GPUContext) -> (vertices: any MTLBuffer, indices: any MTLBuffer, draw: any MTLBuffer, atlas: any MTLTexture)? {
        let device = context.device, source = DragonShaders.source, cell: Float = 0.0125
        let low = SIMD3<Float>(-0.82, -0.40, -0.46), high = SIMD3<Float>(1.04, 0.56, 0.46)
        let n = SIMD3<Int>(Int((high.x - low.x) / cell) + 1, Int((high.y - low.y) / cell) + 1, Int((high.z - low.z) / cell) + 1), cells = n.x * n.y * n.z
        let empty: [UInt32] = [0, 1, 0, 0, 0, 0]
        guard let fieldPipeline = context.computePipeline(source, "dragon_field"), let vertexPipeline = context.computePipeline(source, "dragon_vertices"),
              let facePipeline = context.computePipeline(source, "dragon_faces"),
              let atlasPipeline = context.renderPipeline(source, fragment: "dragon_atlas_fragment", format: .rgba8Unorm),
              let field = device.makeBuffer(length: cells * 4, options: .storageModePrivate), let ids = device.makeBuffer(length: cells * 4, options: .storageModePrivate),
              let vertices = device.makeBuffer(length: 60_000 * 48, options: .storageModePrivate),
              let indices = device.makeBuffer(length: 360_000 * 4, options: .storageModePrivate),
              let draw = empty.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }),
              let atlas = context.texture(width: 1536, height: 960, format: .rgba8Unorm, mipmapped: true, label: "dragon clouds"),
              let commands = context.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        commands.label = "dragon bake"
        for part in 0..<2 {
            let info = GridInfo(origin: SIMD4(low, cell), count: SIMD4(Int32(n.x), Int32(n.y), Int32(n.z), Int32(part)))
            for (pipeline, buffers) in [(fieldPipeline, [field]), (vertexPipeline, [field, ids, vertices]), (facePipeline, [field, ids, indices])] {
                encoder.setComputePipelineState(pipeline)
                for (index, buffer) in buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: index) }
                encoder.setUniforms(info, index: 3)
                encoder.setBuffer(draw, offset: 0, index: 4)
                let width = pipeline.threadExecutionWidth
                encoder.dispatchThreads(MTLSize(width: n.x, height: n.y, depth: n.z),
                                        threadsPerThreadgroup: MTLSize(width: width, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / width / 2), depth: 1))
            }
        }
        encoder.endEncoding()
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = atlas
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let paint = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        paint.setRenderPipelineState(atlasPipeline)
        paint.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        paint.endEncoding()
        if let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: atlas)
            blit.endEncoding()
        }
        commands.commit()
        return (vertices, indices, draw, atlas)
    }
}
