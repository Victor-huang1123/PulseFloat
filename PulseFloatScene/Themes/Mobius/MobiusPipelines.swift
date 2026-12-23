import Foundation
import Metal

/// 無限雕塑需要深度緩衝的 pipeline（`GPUContext.renderPipeline` 沒有深度格式，所以自己建）。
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
        guard let library = context.library(MobiusShaders.source) else { return nil }
        let device = context.device
        func make(_ vertex: String, _ fragment: String?, format: MTLPixelFormat, samples: Int, blended: Bool = false) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = vertex
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
            descriptor.rasterSampleCount = samples
            descriptor.depthAttachmentPixelFormat = Self.depthFormat
            if fragment != nil, let color = descriptor.colorAttachments[0] {
                color.pixelFormat = format
                if blended {
                    color.isBlendingEnabled = true
                    color.sourceRGBBlendFactor = .one
                    color.sourceAlphaBlendFactor = .one
                    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
            }
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                FileHandle.standardError.write(Data("PulseFloat GPU: pipeline 建立失敗（\(vertex)）：\(error.localizedDescription)\n".utf8))
                return nil
            }
        }
        func depthState(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        let mesh = MobiusGeometry.finMesh(), made = MobiusGeometry.frames()
        guard let fins = make("fin_vertex", "fin_fragment", format: .bgra8Unorm, samples: Self.samples),
              let rail = make("rail_vertex", "rail_fragment", format: .bgra8Unorm, samples: Self.samples),
              let ground = make("ground_vertex", "ground_fragment", format: .bgra8Unorm, samples: Self.samples, blended: true),
              let finGlow = make("fin_vertex", "fin_glow_fragment", format: .rgba16Float, samples: 1),
              let railGlow = make("rail_vertex", "rail_glow_fragment", format: .rgba16Float, samples: 1),
              let shadow = make("fin_depth_vertex", nil, format: .invalid, samples: 1),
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
