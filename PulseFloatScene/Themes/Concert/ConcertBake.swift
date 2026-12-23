import Metal
import PulseFloatCore

/// 演唱會的貼圖：只畫一次的噪聲、剪影與布景，以及每幀用的光貼圖。
@MainActor
final class ConcertBake {
    private let context: GPUContext
    private(set) var noise: (any MTLTexture)?
    private(set) var people: (any MTLTexture)?
    private(set) var set: (any MTLTexture)?
    /// HDR 光，以及給光暈用的四分之一解析度版本。
    private(set) var light: (any MTLTexture)?
    private(set) var halo: (any MTLTexture)?

    init(context: GPUContext) { self.context = context }

    func prepare(_ pass: GPUPass, view: ConcertView, detail: Float) {
        if noise == nil, let texture = context.texture(width: 256, height: 256, format: .rgba8Unorm, label: "concert noise") {
            pass.fullscreen(pipeline("concert_noise_fragment", .rgba8Unorm), to: texture, label: "concert noise") { _ in }
            noise = texture
        }
        if people == nil, let texture = context.texture(width: 832, height: 160, format: .r8Unorm, label: "concert people") {
            pass.fullscreen(pipeline("concert_people_fragment", .r8Unorm), to: texture, label: "concert people") { _ in }
            people = texture
        }
        if set?.width != pass.width || set?.height != pass.height,
           let texture = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "concert set") {
            pass.fullscreen(pipeline("concert_set_fragment", .rgba8Unorm), to: texture, label: "concert set") { $0.setUniforms(view, index: 0) }
            set = texture
        }
        let width = max(1, Int(Float(pass.width) * detail)), height = max(1, Int(Float(pass.height) * detail))
        if light?.width != width || light?.height != height {
            light = context.texture(width: width, height: height, label: "concert light")
            halo = context.texture(width: max(1, pass.width / 4), height: max(1, pass.height / 4), label: "concert glow source")
        }
    }

    private func pipeline(_ fragment: String, _ format: MTLPixelFormat) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(ConcertShaders.source, fragment: fragment, format: format)
    }
}

/// 與 MSL 的 `ConcertView` 相同。
struct ConcertView: BitwiseCopyable {
    var frame, cam, mood, air, wall, drop, crowd, cell: SIMD4<Float>
    var tone0, tone1, tone2, tone3, dark, laser: SIMD4<Float>
}
