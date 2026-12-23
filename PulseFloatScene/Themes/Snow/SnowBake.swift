import Metal
import PulseFloatCore
import simd

/// 與 MSL 的 `SnowView` 逐位元相同；欄位說明見 `SnowShaders.shared`。
struct SnowView: BitwiseCopyable {
    var frame, hero, star, cabin, air, mood, drop, meteor, sky, gold: SIMD4<Float>
    var tone0, tone1, tone2: SIMD4<Float>
}

/// 雪夜不動的部分，全部在 GPU 上畫一次：冷杉的圖集只畫一次，整個場景在尺寸或配色改變時重畫。
@MainActor
final class SnowBake {
    private let context: GPUContext
    private var atlas: (any MTLTexture)?, tree: (any MTLTexture)?
    /// 場景的顏色（premultiplied）與材質（r 受光、g 深度、b 自發光的窗）。
    private(set) var scene: (any MTLTexture)?
    private(set) var matter: (any MTLTexture)?
    private var sky = SIMD4<Float>(repeating: -1)

    /// 冷杉半寬與高的比例（圖集與聖誕樹各一）。
    private static let slim: Float = 0.29, full: Float = 0.33

    init(context: GPUContext) { self.context = context }

    /// 需要時才重畫；成功時 `scene`、`matter` 都有內容。
    func prepare(_ pass: GPUPass, layout: SnowLayout, view: SnowView) {
        plant(pass)
        if scene?.width == pass.width, scene?.height == pass.height, sky == view.sky { return }
        if scene?.width != pass.width || scene?.height != pass.height {
            scene = context.texture(width: pass.width, height: pass.height, format: .rgba16Float, label: "snow scene")
            matter = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "snow matter")
        }
        guard let scene, let matter, let atlas, let tree,
              let land = context.renderPipeline(SnowShaders.source, fragment: "snow_scene_fragment", format: .rgba16Float, extraFormats: [.rgba8Unorm], blend: .premultiplied),
              let fir = context.renderPipeline(SnowShaders.source, vertex: "snow_fir_vertex", fragment: "snow_fir_fragment", format: .rgba16Float,
                                               extraFormats: [.rgba8Unorm], blend: .premultiplied),
              let firs = context.device.makeBuffer(bytes: layout.firs, length: layout.firs.count * MemoryLayout<SnowLayout.Fir>.stride, options: .storageModeShared)
        else { return }
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [scene, matter].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = .store
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "snow scene"
        encoder.setUniforms(view, index: 0, vertex: false)
        encoder.setUniforms(view, index: 1, fragment: false)

        func draw(_ layer: Int32) {
            encoder.setRenderPipelineState(land)
            encoder.setUniforms(layer, index: 1, vertex: false)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        func forest(_ layer: Int) {
            encoder.setRenderPipelineState(fir)
            encoder.setVertexBuffer(firs, offset: 0, index: 0)
            encoder.setUniforms(SIMD4<Float>(Float(SnowLayout.variants), Self.slim, 0, 0), index: 2, fragment: false)
            encoder.setFragmentTexture(atlas, index: 0)
            let first = layout.firStarts[layer], count = layout.firStarts[layer + 1] - first
            if count > 0 { encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count, baseInstance: first) }
        }
        draw(-1)
        draw(0)
        forest(0)
        draw(1)
        forest(1)
        draw(2)
        draw(9)
        forest(2)
        encoder.setRenderPipelineState(fir)
        encoder.setUniforms(SnowLayout.Fir(place: SIMD4(layout.hero.x, layout.hero.y, layout.hero.z, 4), look: SIMD4(0, 1, 1, 0.5)), index: 0, fragment: false)
        encoder.setUniforms(SIMD4<Float>(1, Self.full, 0, 0), index: 2, fragment: false)
        encoder.setFragmentTexture(tree, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        draw(3)
        forest(3)
        encoder.endEncoding()
        sky = view.sky
    }

    /// 冷杉圖集與聖誕樹：不隨尺寸改變，附 mipmap，縮圖也不會閃爍。
    private func plant(_ pass: GPUPass) {
        guard atlas == nil || tree == nil else { return }
        guard let pipeline = context.renderPipeline(SnowShaders.source, vertex: "snow_branch_vertex", fragment: "snow_branch_fragment",
                                                    format: .rgba8Unorm, blend: .premultiplied),
              let firs = context.texture(width: 256 * SnowLayout.variants, height: 512, format: .rgba8Unorm, mipmapped: true, label: "snow firs"),
              let hero = context.texture(width: 768, height: 1024, format: .rgba8Unorm, mipmapped: true, label: "snow tree") else { return }
        if let encoder = pass.encoder(to: firs, label: "snow firs") {
            encoder.setRenderPipelineState(pipeline)
            var i = 0
            while i < SnowLayout.variants {
                let left = Float(i) / Float(SnowLayout.variants) * 2 - 1, seed = SnowLayout.hash(i, 77)
                // 有的茂密、有的稀疏。
                draw(encoder, tile: SIMD4(left, -1, 2 / Float(SnowLayout.variants), 2), rows: 17 + i % 4 * 2, around: 11 + i % 3 * 2, slim: Self.slim, seed: seed)
                i += 1
            }
            encoder.endEncoding()
        }
        if let encoder = pass.encoder(to: hero, label: "snow tree") {
            encoder.setRenderPipelineState(pipeline)
            draw(encoder, tile: SIMD4(-1, -1, 2, 2), rows: 34, around: 19, slim: Self.full, seed: 0.37)
            encoder.endEncoding()
        }
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: firs)
            blit.generateMipmaps(for: hero)
            blit.endEncoding()
        }
        atlas = firs
        tree = hero
    }

    private func draw(_ encoder: any MTLRenderCommandEncoder, tile: SIMD4<Float>, rows: Int, around: Int, slim: Float, seed: Float) {
        encoder.setUniforms(tile, index: 0, fragment: false)
        encoder.setUniforms(SIMD4<Float>(Float(rows), Float(around), slim, seed), index: 1, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 2 * rows * around + 1)
    }
}
