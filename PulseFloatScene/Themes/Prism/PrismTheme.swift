import Foundation
import Metal
import PulseFloatCore
import simd

/// 稜鏡：一束白光穿過玻璃晶體，散成由頻段組成的光譜。
///
/// 光路由 `PrismOptics` 在 CPU 以 Snell 定律算出，扇形的每一道光是 `PrismSpectrum` 的一格；
/// GPU 先畫光（`prism_light`），再逐像素追蹤玻璃並合成（`prism_compose`）。
/// 大鼓：光脈衝抵達，玻璃內部閃亮，波前約 0.35 秒衝到扇形邊緣。小鼓：扇形張開幾度再彈回、稜線閃光。hi-hat：塵埃閃爍。
@MainActor
final class PrismTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        var view, beam, fan, inner, drive, detail, white, body, glint: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var optics = PrismOptics()
    private var spectrum = PrismSpectrum()
    private var colors = Palette(.aurora).simd
    private var white = SIMD3<Float>(repeating: 1)
    private var glass = SIMD3<Float>(repeating: 1)
    private var ink: Float = 1
    /// 扇形額外張開的比例與速度（彈簧）、音樂的存在感、平滑後的能量。
    private var opening: Float = 0
    private var openingSpeed: Float = 0
    private var presence: Float = 0
    private var energy: Float = 0
    /// 最近一下小鼓的星芒落在哪個稜角。
    private var glintCorner = 0
    private var light: (any MTLTexture)?
    private var haze: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
    }

    var isAtRest: Bool {
        beat.isAtRest && spectrum.isSettled && opening == 0 && openingSpeed == 0 && presence == 0 && energy == 0
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        let look = PrismPalette(settings.palette)
        colors = look.stops
        white = look.white
        glass = look.glass
        ink = look.ink
        spectrum.setColors(look.linear(at:))
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let amount = settings.effects.amount, active = beat.activity > 0
        spectrum.update(values: frame.values, active: active, amount: amount, dt: beat.dt)
        // 跟著最響的一道光：聲音一淡掉，靜止的完整光譜就開始展開，不會先縮成一小截。
        presence = approach(presence, active ? min(1, spectrum.loudest * 5) : 0, dt: beat.dt, attack: 0.20, release: 0.30)
        energy = approach(energy, active ? beat.energy : 0, dt: beat.dt, attack: 0.05, release: 0.20)
        // 小鼓在這一幀直接推開扇形，再由稍微欠阻尼的彈簧拉回。
        let hit = beat.snapNow
        if hit > 0 { opening = max(opening, 0.34 * pow(hit, 1.5) * amount) }
        if let snap = beat.snapHit, snap.strength > 0.3 { glintCorner = min(4, Int(snap.seed * 5)) }
        openingSpeed += (-opening * 620 - openingSpeed * 26) * beat.dt
        opening += openingSpeed * beat.dt
        if abs(opening) < 5e-4, abs(openingSpeed) < 0.02 { opening = 0; openingSpeed = 0 }
    }

    func encode(_ pass: GPUPass) {
        prepareTargets(pass)
        guard let light, let haze,
              let lightPipeline = context.renderPipeline(PrismShaders.source, fragment: "prism_light", format: .rgba16Float),
              let glowPipeline = context.renderPipeline(PrismShaders.source, fragment: "prism_glow", format: .rgba16Float),
              let compose = context.renderPipeline(PrismShaders.source, fragment: "prism_compose") else {
            pass.encoder()?.endEncoding()
            return
        }
        optics.update(yaw: -0.36 + 0.09 * wave(0.21) + 0.03 * wave(0.47, 1.1), spread: 1.36 + opening)
        let audio = beat.uniforms(pass, colors: colors, effects: settings.effects)
        let uniforms = makeUniforms(pass)
        func bind(_ encoder: any MTLRenderCommandEncoder) {
            encoder.setUniforms(audio, index: 0, vertex: false)
            encoder.setUniforms(uniforms, index: 1, vertex: false)
            Self.setArray(spectrum.rays, encoder, index: 2)
            Self.setArray(optics.planes, encoder, index: 3)
        }
        pass.fullscreen(lightPipeline, to: light, label: "prism light", configure: bind)
        pass.fullscreen(glowPipeline, to: haze, label: "prism glow") {
            bind($0)
            $0.setFragmentTexture(light, index: 0)
        }
        let bloom = glow.blur(haze, commandBuffer: pass.commandBuffer, levels: settings.quality == .low ? 4 : 5, spread: 0.6)
        pass.fullscreen(compose, label: "prism compose") {
            bind($0)
            $0.setFragmentTexture(light, index: 0)
            $0.setFragmentTexture(bloom ?? haze, index: 1)
        }
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        // 高度決定大小；太窄的視窗整體縮小，寬視窗把稜鏡留在左邊約三分之一處。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(1, min(height, width / 2.2))
        let center = SIMD2(min(width * 0.32, unit * 1.1), height * 0.5 + unit * 0.055)
        let corner = optics.corners[glintCorner], kick = pow(beat.kick, 1.6) * settings.effects.amount
        let detail: SIMD4<Float> = switch settings.quality {
        case .low: SIMD4(1, 1, 1, 0)
        case .medium: SIMD4(2, 3, 2, 1)
        case .high: SIMD4(pass.width * pass.height < 1_000_000 ? 5 : 3, 3, 3, 2)
        }
        return Uniforms(
            view: SIMD4(center.x, center.y, unit, PrismOptics.eye),
            beam: SIMD4(optics.entry.x, optics.entry.y, optics.beam.x, optics.beam.y),
            fan: SIMD4(optics.focus.x, optics.focus.y, optics.angles.x, optics.angles.y),
            inner: SIMD4(optics.inside.x, optics.inside.y, max(0.5, (width - center.x) / unit - 0.15), optics.floor),
            drive: SIMD4(kick, beat.snap * beat.snap * settings.effects.amount, energy, Float(beat.time)),
            detail: detail,
            white: SIMD4(white, presence),
            body: SIMD4(glass, ink),
            glint: SIMD4(corner.x, corner.y, min(1.1, pow(beat.snap, 1.5) * settings.effects.amount),
                         max(0.2, (center.x / unit + optics.entry.x) / optics.beam.x)))
    }

    private func prepareTargets(_ pass: GPUPass) {
        let divisor = settings.quality == .low ? 2 : 1
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if light?.width != width || light?.height != height {
            light = context.texture(width: width, height: height, label: "prism light")
        }
        let half = SIMD2(max(1, pass.width / 4), max(1, pass.height / 4))
        if haze?.width != half.x || haze?.height != half.y {
            haze = context.texture(width: half.x, height: half.y, label: "prism haze")
        }
    }

    /// 音訊時鐘的正弦波；頻率取成 6 小時內整數圈，`BeatField.time` 回捲時不會跳。
    private func wave(_ omega: Double, _ phase: Double = 0) -> Float {
        let turn = 2 * Double.pi / 21_600
        return Float(sin(beat.time * (omega / turn).rounded() * turn + phase))
    }

    /// 小陣列（< 4 KB）直接寫進指令，不必管理 buffer。
    private static func setArray<T: BitwiseCopyable>(_ values: [T], _ encoder: any MTLRenderCommandEncoder, index: Int) {
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: index) }
        }
    }
}
