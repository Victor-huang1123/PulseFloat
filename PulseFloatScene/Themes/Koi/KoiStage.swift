import Metal
import PulseFloatCore
import simd

/// 池子不動的部分：池底、岸石、睡蓮與焦散網紋。全部在 GPU 上烘焙，只在尺寸或配色改變時重做。
@MainActor
final class KoiStage {
    private let context: GPUContext
    private(set) var tile: (any MTLTexture)?
    private(set) var bottom: (any MTLTexture)?
    private(set) var flora: (any MTLTexture)?
    private(set) var shore: (any MTLTexture)?
    private(set) var mask: (any MTLTexture)?
    /// 水面以下（池底、影子、魚）與水面以上（龍、水滴）的畫面，每幀重畫。
    private(set) var under: (any MTLTexture)?
    private(set) var front: (any MTLTexture)?
    private(set) var halo: (any MTLTexture)?
    private var key: (Int, Int, PaletteID, Bool)?

    init(context: GPUContext) { self.context = context }

    /// 兩個對角的岸石：x、y、半徑、種子；x 為負時由右緣算起。
    private static let stones: [SIMD4<Float>] = [
        SIMD4(80, 141, 7.5, 0.31), SIMD4(41, 116, 7, 0.77), SIMD4(13, 103, 9.5, 0.12), SIMD4(56, 136, 13, 0.55), SIMD4(27, 126, 20, 0.23),
        SIMD4(-84, 13, 7, 0.68), SIMD4(-46, 44, 7.5, 0.41), SIMD4(-14, 57, 11, 0.91), SIMD4(-62, 16, 12.5, 0.07), SIMD4(-31, 27, 20.5, 0.62)
    ]
    /// 浮葉：x（寬的比例）、y、半徑、缺口方向；先畫的在下面。
    nonisolated static let pads: [SIMD4<Float>] = [
        SIMD4(0.105, 38, 11.5, 0.9), SIMD4(0.150, 55, 6.5, 2.6), SIMD4(0.700, 74, 14, 1.9), SIMD4(0.560, 38, 12, 3.4),
        SIMD4(0.665, 33, 9, -0.6), SIMD4(0.617, 60, 20, 0.35), SIMD4(0.905, 122, 12.5, -2.2), SIMD4(0.862, 134, 7, 0.2)
    ]
    private static let bloom = SIMD4<Float>(0.612, 56, 17, 0.25)

    /// 讓貼圖符合這次的尺寸與配色；細節低時水下的畫面用較低的解析度。
    func prepare(_ pass: GPUPass, frame: any MTLBuffer, world: SIMD2<Float>, palette: PaletteID, fine: Bool) {
        if tile == nil {
            tile = context.texture(width: 256, height: 256, format: .r8Unorm, label: "koi tile")
            pass.fullscreen(context.renderPipeline(KoiShaders.source, fragment: "koi_bake_tile", format: .r8Unorm), to: tile, label: "koi tile") { _ in }
        }
        if let key, key == (pass.width, pass.height, palette, fine) { return }
        let resized = key?.0 != pass.width || key?.1 != pass.height || key?.3 != fine
        key = (pass.width, pass.height, palette, fine)
        if resized {
            let w = pass.width, h = pass.height, share: Float = fine ? 1 : 0.7
            bottom = context.texture(width: w, height: h, format: .rgba8Unorm, label: "koi bottom")
            flora = context.texture(width: w, height: h, format: .rgba8Unorm, label: "koi flora")
            shore = context.texture(width: w, height: h, format: .rgba8Unorm, label: "koi shore")
            mask = context.texture(width: w, height: h, format: .rgba8Unorm, label: "koi mask")
            under = context.texture(width: Int(Float(w) * share), height: Int(Float(h) * share), label: "koi under")
            front = nil
            halo = nil
        }
        bake(pass, frame: frame, world: world)
    }

    /// 前景層只有爆點與水滴需要，第一次用到才配置。
    func prepareFront(_ pass: GPUPass) {
        guard front == nil else { return }
        front = context.texture(width: pass.width, height: pass.height, label: "koi front")
        halo = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "koi halo")
    }

    private func bake(_ pass: GPUPass, frame: any MTLBuffer, world: SIMD2<Float>) {
        // 很窄的池子放不下原來大小的石頭。
        let fit = min(1, world.x / 260)
        let stones = Self.stones.map { SIMD4($0.x < 0 ? world.x + $0.x * fit : $0.x * fit, $0.y, $0.z * fit, $0.w) }
        let pads = Self.pads.map { SIMD4($0.x * world.x, $0.y, $0.z * fit, $0.w) }
        var bloom = Self.bloom
        bloom.x *= world.x
        bloom.z *= fit
        let counts = SIMD2<Int32>(Int32(stones.count), Int32(pads.count))
        func bind(_ encoder: any MTLRenderCommandEncoder) {
            encoder.setFragmentBuffer(frame, offset: 0, index: 0)
            stones.withUnsafeBytes { raw in if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) } }
            pads.withUnsafeBytes { raw in if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 2) } }
            encoder.setUniforms(counts, index: 3, vertex: false)
            encoder.setUniforms(bloom, index: 4, vertex: false)
        }
        pass.fullscreen(context.renderPipeline(KoiShaders.source, fragment: "koi_bake_bottom", format: .rgba8Unorm), to: bottom, label: "koi bottom", configure: bind)
        pass.fullscreen(context.renderPipeline(KoiShaders.source, fragment: "koi_bake_flora", format: .rgba8Unorm), to: flora, label: "koi flora", configure: bind)
        guard let shore, let mask, let pipeline = context.renderPipeline(KoiShaders.source, fragment: "koi_bake_shore", format: .rgba8Unorm, extraFormats: [.rgba8Unorm]) else { return }
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [shore, mask].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "koi shore"
        encoder.setRenderPipelineState(pipeline)
        bind(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
