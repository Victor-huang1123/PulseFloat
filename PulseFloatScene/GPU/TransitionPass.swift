import Metal
import PulseFloatCore
import simd

/// 切換主題時的轉場。每一組主題有自己的進場方式；換配色、材質等小改動只做短交叉淡化。只在主執行緒使用。
@MainActor
final class TransitionPass {
    enum Style {
        /// 舊畫面沿著噪聲前緣碎成粒子、被流場吹散（物件與立體主題）。
        case particles
        /// 漣漪由一點擴散，波前折射、後面是新畫面（流動的主題）。
        case ripple
        /// 小方塊依序翻面（頻譜主題）。
        case tiles
        /// 舊畫面迎面飛過，新畫面由遠而近（光與太空的主題）。
        case warp
        /// 舊畫面像一頁薄紙捲起來翻過去，底下是新畫面（故事主題）。
        case page
        /// 交叉淡化（換配色或材質、「減少動態效果」）。
        case fade
        /// 力度調低時爆點的開頭：同一個主題由前一刻的畫面融進來，起步快、收尾慢，仍然落在拍點上。
        case soften

        var duration: Double {
            switch self {
            case .particles: 1.15
            case .ripple: 1.1
            case .page: 1.0
            case .tiles, .warp: 0.95
            case .fade: 0.32
            case .soften: 0.30
            }
        }

        /// 換到某個主題時的進場方式。
        static func entering(_ theme: ThemeID) -> Style {
            switch theme {
            case .bars, .radial, .neon, .led, .hud, .scope, .piano, .roll, .analysis: .tiles
            case .rocket, .outrun, .concert, .city, .prism, .tunnel, .orbit, .constellation, .blackHole, .storm, .snow, .lantern: .warp
            case .fluid, .liquid, .ferro, .ink, .ukiyo, .fountain, .cymatics, .rain, .koi, .jellyfish: .ripple
            case .train, .dragon, .phoenix, .whale, .popup, .pixel, .coaster: .page
            case .blossom, .watch, .vinyl, .rose, .cover, .chip, .board, .mobius, .particleSphere, .terrain: .particles
            }
        }

        fileprivate var fragment: String {
            switch self {
            case .particles: "transition_reveal"
            case .ripple: "transition_ripple"
            case .tiles: "transition_tiles"
            case .warp: "transition_warp"
            case .page: "transition_page"
            case .fade, .soften: "transition_fade"
            }
        }
    }

    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、進度 0...1
        var view: SIMD4<Float>
        /// 欄數、列數、種子、一格（粒子或方塊）的動作佔全程的比例
        var grid: SIMD4<Float>
        /// 鼓點、強度、行進方向 x、y
        var motion: SIMD4<Float>
        /// 波前與光束的顏色
        var accent: SIMD4<Float>
    }

    /// 粒子格數上限（極大的視窗會把格子放大）。
    private static let maxCells: Float = 46_000
    /// 翻牌的方塊邊長（pt）。
    private static let tileSize: Float = 19.5
    private let context: GPUContext
    private let glow: GlowPass
    private var glowSource: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
    }

    /// 轉場結束後放掉粒子光暈的貼圖；命令緩衝區自己會留住還在用的那些。
    func releaseTextures() {
        glowSource = nil
        glow.releaseTextures()
    }

    /// 把 from → to 的過渡畫進 target。progress 0...1；seed 0...1 決定方向與噪聲；accent 是新主題的主色（sRGB）。
    func encode(_ commandBuffer: any MTLCommandBuffer, from: any MTLTexture, to: any MTLTexture, target: any MTLTexture,
                style: Style, progress: Float, scale: Float, seed: Float, kick: Float, amount: Float, accent: SIMD3<Float>) {
        let p = min(1, max(0, progress)), eased = style == .fade ? p * p * (3 - 2 * p) : (style == .soften ? p * (2 - p) : p)
        let width = Float(target.width), height = Float(target.height)
        // 2.25 pt 一格；太大的畫面放大格子以維持粒子數上限。
        var cell = 2.25 * scale
        cell = max(cell, (width * height / Self.maxCells).squareRoot())
        if style == .tiles { cell = Self.tileSize * scale }
        let columns = max(1, (width / cell).rounded(.up)), rows = max(1, (height / cell).rounded(.up))
        // 沿對角線方向掃過，每次的方向由 seed 決定（以水平為主，配合長條視窗）。
        // 書頁一律由右往左翻，只有傾斜不同。
        let angle = style == .page ? (seed < 0.5 ? -0.16 : 0.16) - (seed - 0.5) * 0.2 : (seed - 0.5) * 1.2 + (seed * 7).truncatingRemainder(dividingBy: 1).rounded() * .pi
        var uniforms = Uniforms(view: SIMD4(width, height, scale, eased),
                                grid: SIMD4(columns, rows, seed, style == .tiles ? 0.36 : 0.62),
                                motion: SIMD4(kick, amount, cos(angle), sin(angle)),
                                accent: SIMD4(accent, 0))
        let pass = GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: scale)
        pass.fullscreen(context.renderPipeline(TransitionShaders.source, fragment: style.fragment, format: target.pixelFormat), label: "transition") { encoder in
            encoder.setFragmentTexture(from, index: 0)
            encoder.setFragmentTexture(to, index: 1)
            encoder.setUniforms(uniforms, index: 0, vertex: false)
        }
        guard p > 0, p < 1 else { return }
        if style == .tiles { drawTiles(pass, from: from, to: to, uniforms: uniforms, count: Int(columns * rows)) }
        guard style == .particles else { return }
        drawParticles(pass, from: from, target: target, uniforms: uniforms, count: Int(columns * rows), clear: false)
        let glowWidth = max(1, target.width / 2), glowHeight = max(1, target.height / 2)
        if glowSource?.width != glowWidth || glowSource?.height != glowHeight {
            glowSource = context.texture(width: glowWidth, height: glowHeight, format: .rgba16Float, label: "transition glow")
        }
        guard let glowSource else { return }
        uniforms.view.w = p
        drawParticles(pass, from: from, target: glowSource, uniforms: uniforms, count: Int(columns * rows), clear: true)
        if let blurred = glow.blur(glowSource, commandBuffer: commandBuffer, levels: 4, spread: 0.55) {
            // haze 接近 1：光暈是「蓋上去」而不是「加上去」，密集明亮的畫面（點陣、直條）不會疊成一片白，淺色桌布上也看得見。
            glow.composite(blurred, over: target, commandBuffer: commandBuffer, intensity: 0.5 * sin(.pi * p) * (0.6 + 0.4 * amount), haze: 0.9)
        }
    }

    private func drawParticles(_ pass: GPUPass, from: any MTLTexture, target: any MTLTexture, uniforms: Uniforms, count: Int, clear: Bool) {
        guard let pipeline = context.renderPipeline(TransitionShaders.source, vertex: "transition_particle_vertex", fragment: "transition_particle_fragment",
                                                    format: target.pixelFormat, blend: .premultiplied),
              let encoder = pass.encoder(to: target, clear: clear, label: "transition particles") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexTexture(from, index: 0)
        encoder.setUniforms(uniforms, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
    }

    /// 正在翻面的方塊；還沒翻與已經翻完的由全畫面那一層直接畫。
    private func drawTiles(_ pass: GPUPass, from: any MTLTexture, to: any MTLTexture, uniforms: Uniforms, count: Int) {
        guard let pipeline = context.renderPipeline(TransitionShaders.source, vertex: "transition_tile_vertex", fragment: "transition_tile_fragment",
                                                    format: pass.target.pixelFormat, blend: .premultiplied),
              let encoder = pass.encoder(to: pass.target, clear: false, label: "transition tiles") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(uniforms, index: 0)
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
    }
}
