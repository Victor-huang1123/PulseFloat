import Metal
import PulseFloatCore
import simd

/// 磁流體：一池黑亮的磁性液體，沿寬度方向是頻率；頻段的音量把液面拉成尖刺，大鼓讓整片尖刺從中央往外竄起。
///
/// `FerroField` 在 CPU 上推動每一根尖刺的黏滯彈簧；`FerroShaders` 把它們畫成高度場，再以 ray marching 打光。
@MainActor
final class FerroTheme: GPUTheme {
    /// 與 MSL 的 `FerroUniforms` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var frame, lattice, pool, grid, lights: SIMD4<Float>
        var low, mid, high, key: SIMD4<Float>
        var scene, drape: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let ring: GPURing
    private var settings = SceneSettings()
    private var look = FerroLook(.aurora)
    private var beat = BeatField()
    private var field = FerroField()
    private var drop = FerroDrop()
    private var heights: (any MTLTexture)?
    private var bound: (any MTLTexture)?
    private var scene: (any MTLTexture)?
    /// 王冠期間較大的視窗改用較小的超取樣貼圖；演完就放掉。
    private var crownScene: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "ferro sites")
    }

    var isAtRest: Bool { beat.isAtRest && field.isSettled && drop.isSettled }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        look = FerroLook(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat: beat, amount: settings.effects.amount)
        field.update(beat: beat, values: frame.values, amount: settings.effects.amount, drop: drop)
    }

    func encode(_ pass: GPUPass) {
        let fine = settings.quality == .high && !pass.isThumbnail
        prepareTargets(pass)
        guard let heights, let bound, let scene = crownScene ?? scene, let sites = ring.upload(field.sites),
              let raise = context.renderPipeline(FerroShaders.source, fragment: "ferro_field", format: .rgba16Float),
              let limit = context.renderPipeline(FerroShaders.source, fragment: "ferro_bound", format: .rg16Float),
              let march = context.renderPipeline(FerroShaders.source, fragment: fine ? "ferro_scene_high" : "ferro_scene_low"),
              // 王冠的 pipeline 每次都要求（有快取）：爆點那一幀才編譯會停頓。
              let crown = context.renderPipeline(FerroShaders.source, fragment: fine ? "ferro_crown_high" : "ferro_crown_low"),
              let resolve = context.renderPipeline(FerroShaders.source, fragment: "ferro_resolve") else {
            pass.encoder(label: "ferro")?.endEncoding()
            return
        }
        let audio = beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects)
        let uniforms = uniforms(pass)

        pass.fullscreen(raise, to: heights, label: "ferro field") {
            $0.setUniforms(audio, index: 0, vertex: false)
            $0.setUniforms(uniforms, index: 1, vertex: false)
            $0.setFragmentBuffer(sites, offset: 0, index: 2)
        }
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: heights)
            blit.endEncoding()
        }
        pass.fullscreen(limit, to: bound, label: "ferro bound") {
            $0.setUniforms(uniforms, index: 1, vertex: false)
            $0.setFragmentBuffer(sites, offset: 0, index: 2)
            $0.setFragmentTexture(heights, index: 0)
        }
        let horns = drop.horns
        pass.fullscreen(horns.isEmpty ? march : crown, to: scene, label: "ferro scene") {
            $0.setUniforms(audio, index: 0, vertex: false)
            $0.setUniforms(uniforms, index: 1, vertex: false)
            $0.setFragmentTexture(heights, index: 0)
            $0.setFragmentTexture(bound, index: 1)
            horns.withUnsafeBytes { [encoder = $0] raw in
                if let base = raw.baseAddress, raw.count > 0 { encoder.setFragmentBytes(base, length: raw.count, index: 2) }
            }
        }
        let light = glow.blur(scene, commandBuffer: pass.commandBuffer, levels: settings.quality == .low ? 4 : 6, spread: 0.45, threshold: 0.72)
        pass.fullscreen(resolve, label: "ferro resolve") {
            $0.setUniforms(audio, index: 0, vertex: false)
            $0.setUniforms(uniforms, index: 1, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(light, index: 1)
        }
    }

    private func uniforms(_ pass: GPUPass) -> Uniforms {
        // 構圖固定 2.6 : 1，其他比例整體縮小置中。
        let unit = max(1, min(Float(pass.height), Float(pass.width) / 2.6))
        let amount = settings.effects.amount, surge = beat.kick * min(1.3, amount)
        let thickness: Float = 0.062
        // 鄰近的尖刺會疊加，上界留一點餘裕。
        let top = thickness + field.tallest * 1.25 + 0.03 + drop.bulge
        return Uniforms(
            frame: SIMD4(unit, (1 + 0.06 * field.density) / drop.spread, top, surge),
            lattice: SIMD4(FerroField.spacing, FerroField.origin.x, FerroField.origin.y, FerroField.spacing * 1.15),
            pool: SIMD4(FerroField.radii.x * drop.spread, FerroField.radii.y * drop.spread, thickness, 0.11),
            grid: SIMD4(Float(FerroField.columns), Float(FerroField.rows), look.exposure, look.film),
            lights: SIMD4(0.16 * beat.wave(0.21), 0.10 * beat.wave(0.16, 1.2), (1 + 0.45 * surge) * drop.light,
                          look.halo * (0.62 + 0.18 * beat.energy + 0.30 * surge) * drop.light),
            low: SIMD4(look.low, 1), mid: SIMD4(look.mid, 1), high: SIMD4(look.high, 1), key: SIMD4(look.key, 1),
            scene: SIMD4(drop.bulge, 0.004 * drop.tremble * (0.4 + beat.level), drop.tallest, Float(drop.horns.count)), drape: SIMD4(drop.glow, 0, 0, 0))
    }

    private func prepareTargets(_ pass: GPUPass) {
        // 高畫質超取樣讓針尖不閃；低畫質垂直解析度減半。
        let area = Float(pass.width * pass.height)
        let detail: SIMD2<Float> = switch settings.quality {
        case .low: SIMD2(1, 0.5)
        case .medium: SIMD2(1, area < 700_000 ? 1.5 : 1)
        case .high: SIMD2(repeating: min(2, max(1.2, (1_700_000 / max(1, area)).squareRoot())))
        }
        let width = max(1, Int(Float(pass.width) * detail.x)), height = max(1, Int(Float(pass.height) * detail.y))
        if scene?.width != width || scene?.height != height {
            scene = context.texture(width: width, height: height, format: .bgra8Unorm, label: "ferro scene")
        }
        let slim = min(detail.x, max(1.2, (1_100_000 / max(1, area)).squareRoot()))
        if drop.isActive, settings.quality == .high, slim < detail.x {
            let across = Int(Float(pass.width) * slim), down = Int(Float(pass.height) * slim)
            if crownScene?.width != across || crownScene?.height != down {
                crownScene = context.texture(width: across, height: down, format: .bgra8Unorm, label: "ferro crown")
            }
        } else if crownScene != nil { crownScene = nil }
        let wanted = settings.quality == .low ? 512 : 1024
        let across = min(settings.quality == .high ? 1536 : wanted, max(256, min(wanted, pass.width * 5 / 4), settings.quality == .high ? pass.width : 0))
        if heights?.width != across {
            heights = context.texture(width: across, height: across * 70 / 134, format: .rgba16Float, mipmapped: true, label: "ferro field")
        }
        if bound == nil { bound = context.texture(width: 168, height: 88, format: .rg16Float, label: "ferro bound") }
    }
}
