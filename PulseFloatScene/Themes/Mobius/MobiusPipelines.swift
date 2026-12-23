import Foundation
import Metal

/// 無限雕塑的 pipeline（都帶深度緩衝）、深度狀態與固定的網格。
/// 每個 `GPUContext` 只建立一次；縮圖與主視窗共用。
@MainActor
final class MobiusPipelines {
    static let depthFormat = MTLPixelFormat.depth32Float
    static let samples = 4

    let fins, rail, ground, finGlow, railGlow, shadow: any MTLRenderPipelineState
    let nearest, ignore: any MTLDepthStencilState
    let vertices, indices, frames: any MTLBuffer
    let indexCount: Int
    let geometry: [MobiusGeometry.Frame]
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext

    private static var cache: [ObjectIdentifier: MobiusPipelines] = [:]

    static func shared(_ context: GPUContext) -> MobiusPipelines? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = MobiusPipelines(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let device = context.device
        func make(_ vertex: String, _ fragment: String?, format: MTLPixelFormat = .bgra8Unorm, samples: Int = 1,
                  blend: GPUContext.Blend = .none) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(MobiusShaders.source, vertex: vertex, fragment: fragment, format: format, blend: blend, samples: samples, depth: Self.depthFormat)
        }
        func depthState(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        let mesh = MobiusGeometry.finMesh(), made = MobiusGeometry.frames()
        guard let fins = make("fin_vertex", "fin_fragment", samples: Self.samples),
              let rail = make("rail_vertex", "rail_fragment", samples: Self.samples),
              let ground = make("ground_vertex", "ground_fragment", samples: Self.samples, blend: .premultiplied),
              let finGlow = make("fin_vertex", "fin_glow_fragment", format: .rgba16Float),
              let railGlow = make("rail_vertex", "rail_glow_fragment", format: .rgba16Float),
              let shadow = make("fin_depth_vertex", nil),
              let nearest = depthState(.less, write: true), let ignore = depthState(.always, write: false),
              let vertices = mesh.vertices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }),
              let indices = mesh.indices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }),
              let frames = made.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } })
        else { return nil }
        self.context = context
        self.fins = fins
        self.rail = rail
        self.ground = ground
        self.finGlow = finGlow
        self.railGlow = railGlow
        self.shadow = shadow
        self.nearest = nearest
        self.ignore = ignore
        self.vertices = vertices
        self.indices = indices
        self.frames = frames
        indexCount = mesh.indices.count
        geometry = made
    }
}
