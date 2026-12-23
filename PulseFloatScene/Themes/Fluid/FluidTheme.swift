import Foundation
import Metal
import PulseFloatCore
import simd

/// 流體極光：真正的 2D 流體模擬。頻譜沿著一條起伏的弧線送出染料與上升流，低頻推動大渦流，
/// 每個鼓點滴下一滴墨、炸開後捲成蘑菇；左右平衡把水推向一側。靜音後沉澱成一條靜止的極光。
@MainActor
final class FluidTheme: GPUTheme {
    /// 一滴墨：起音時決定位置，之後只有年齡在變。
    private struct Drop {
        var position: SIMD2<Float>
        var radius: Float
        var strength: Float
        var tone: Float
        var lowness: Float
        var seed: Float
        var age: Float = 0
        var duration: Float
    }

    /// 頻譜重新取樣成固定欄數，與 shader 的 EMITTER_COLUMNS 相同。
    private static let columns = 96
    /// 緩衝區：頻譜一塊，之後每一步一塊墨滴。每塊 128 個 Float（位移要是 256 bytes 的倍數）。
    private static let block = 128
    private static let maxDrops = 16
    /// 一次 encode 最多補的步數。
    private static let maxSteps = 4
    private static let rippleLife: Float = 1.1
    private static let step: Float = 1.0 / 60
    /// 沉澱成靜態極光所需的秒數；活動量約 0.15 秒就會降到門檻以下，總共約 2.2 秒。
    private static let settleTime: Float = 2.0

    private let context: GPUContext
    private let simulation: FluidSimulation
    private let glow: GlowPass
    private let ring: GPURing
    private var emission: (any MTLTexture)?
    private var emitPipeline: (any MTLRenderPipelineState)?
    private var shadePipeline: (any MTLRenderPipelineState)?
    private var shadeFormat: MTLPixelFormat = .invalid
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var levels = [Float](repeating: 0, count: columns)
    private var forcing = [Float](repeating: 0, count: block * (1 + maxSteps))
    private var drops: [Drop] = []
    /// 沿光簾傳開的波：x 位置 0...1、y 經過秒數、z 強度。
    private var ripples = [SIMD3<Float>](repeating: .zero, count: 4)
    private var nextRipple = 0
    private var balance: Float = 0
    private var width: Float = 0
    /// 高頻／低頻欄位的慢速平均：瞬間高出很多就是 hi-hat／大鼓。
    private var airAverage: Float = 0
    private var lowAverage: Float = 0
    private var sprinkleCooldown: Float = 0
    private var sprinkles = 0
    /// 1 顯示模擬、0 顯示靜態極光。
    private var live: Float = 0
    /// 還沒模擬的秒數。
    private var pending: Float = 0
    /// 模擬貼圖裡有正在流動的內容；靜止時丟棄，下次從靜態極光重新開始。
    private var isSeeded = false

    init(context: GPUContext) {
        self.context = context
        simulation = FluidSimulation(context: context)
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "fluid forcing")
        drops.reserveCapacity(Self.maxDrops)
    }

    var isAtRest: Bool { beat.isAtRest && live == 0 && drops.isEmpty }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let dt = beat.dt
        updateLevels(frame.values, dt: dt)
        balance = approach(balance, beat.balance * beat.activity, dt: dt, attack: 0.25, release: 0.35)
        width = approach(width, beat.stereoWidth * beat.activity, dt: dt, attack: 0.4, release: 0.5)

        let awake = min(1, max(0, (beat.activity - 0.02) / 0.6))
        live = awake > live ? min(awake, live + dt / 0.25) : max(awake, live - dt / Self.settleTime)
        if live == 0 {
            isSeeded = false
            pending = 0
        } else {
            // 測試與縮圖會連續 update 而不 encode，所以要有上限。
            pending = min(pending + dt, Float(Self.maxSteps) * Self.step)
        }

        var index = 0
        while index < ripples.count {
            ripples[index].y += dt
            if ripples[index].y > Self.rippleLife { ripples[index] = .zero }
            index += 1
        }
        index = 0
        while index < drops.count {
            drops[index].age += dt
            if drops[index].age >= drops[index].duration {
                drops.swapAt(index, drops.count - 1)
                drops.removeLast()
            } else {
                index += 1
            }
        }
        let low = mean(frame.values, 0, 0.25), air = mean(frame.values, 0.62, 1)
        if let strike = beat.strike { splash(strike, punch: min(1, max(0, (low - lowAverage) * 6))) }
        // hi-hat 常常蓋在持續的低頻底下，不會自己成為起音，所以另外看高頻的瞬間上升。
        sprinkleCooldown = max(0, sprinkleCooldown - dt)
        if air - airAverage > 0.10, sprinkleCooldown == 0, beat.activity > 0.5 {
            sprinkle(strength: min(1, (air - airAverage) * 2.5))
            sprinkleCooldown = 0.11
        }
        lowAverage = approach(lowAverage, low, dt: dt, attack: 0.30, release: 0.20)
        airAverage = approach(airAverage, air, dt: dt, attack: 0.10, release: 0.12)
    }

    /// 頻率位置 from...to 之間的平均高度。
    private func mean(_ values: [Float], _ from: Float, _ to: Float) -> Float {
        let start = Int(Float(values.count) * from), end = min(values.count, Int(Float(values.count) * to))
        guard end > start else { return 0 }
        var sum: Float = 0, index = start
        while index < end { sum += BeatField.sample(values, index); index += 1 }
        return sum / Float(end - start)
    }

    private func updateLevels(_ values: [Float], dt: Float) {
        let rise = 1 - exp(-dt / 0.018), fall = 1 - exp(-dt / 0.16)
        var index = 0
        while index < Self.columns {
            let x = Float(index) / Float(Self.columns - 1)
            // 高頻的能量天生較小，補償後右半邊也有份量。
            // 沒有能量的頻段也留一點底光，極光才會橫跨整個畫面。
            let target = min(1, 0.20 + BeatField.sample(values, at: x) * (0.75 + 0.45 * x)) * beat.activity
            let value = levels[index]
            let next = value + (target - value) * (target > value ? rise : fall)
            levels[index] = next < 1e-4 ? 0 : next
            index += 1
        }
    }

    private static func fraction(_ value: Float) -> Float { value - value.rounded(.down) }

    /// 起音 → 一滴墨。punch 是低頻的瞬間上升 0...1：真正的大鼓開得最大，其他起音小一號。
    private func splash(_ pulse: BeatPulse, punch: Float) {
        // seed 本身是黃金比例序列，位置自然錯開，不會連續打在同一處。
        let x = 0.5 + (pulse.seed - 0.5) * 2 * (0.27 + 0.10 * width) + balance * 0.10
        let weight = (0.45 + 0.55 * punch) * (0.55 + 0.45 * pulse.strength) * (0.4 + 0.6 * pulse.lowness)
        add(Drop(position: SIMD2(x, 0.44 + 0.16 * (Self.fraction(pulse.seed * 5.3) - 0.5)), radius: (0.055 + 0.070 * weight) * (0.80 + 0.20 * settings.effects.amount),
                 strength: 0.45 + 0.55 * weight, tone: min(1, max(0, x + 0.10)), lowness: 0.3 + 0.7 * weight, seed: pulse.seed, duration: 0.12))
        ripples[nextRipple] = SIMD3(x, 0, weight * settings.effects.amount)
        nextRipple = (nextRipple + 1) % ripples.count
    }

    /// 高頻的瞬間 → 灑幾顆小而亮的水珠。
    private func sprinkle(strength: Float) {
        sprinkles &+= 1
        let seed = Self.fraction(Float(sprinkles % 4096) * 0.754_878)
        var index = 0
        while index < 5 {
            let a = Self.fraction(seed + Float(index) * 0.618_034), b = Self.fraction(seed * 3.7 + Float(index) * 0.414_214)
            let x = 0.5 + (a - 0.5) * 2 * (0.32 + 0.08 * width) + balance * 0.08
            add(Drop(position: SIMD2(x, 0.20 + 0.34 * b), radius: 0.011 + 0.013 * Self.fraction(a * 7 + b), strength: 0.45 + 0.55 * strength,
                     tone: min(1, x * 0.6 + 0.4), lowness: 0, seed: Self.fraction(a + b), duration: 0.07))
            index += 1
        }
    }

    private func add(_ drop: Drop) {
        guard drops.count < Self.maxDrops else { return }
        drops.append(drop)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let grid = FluidGrid(width: pass.width, height: pass.height, quality: settings.quality)
        let steps = min(Self.maxSteps, Int(pending / Self.step))
        pending -= Float(steps) * Self.step
        var uniforms = makeUniforms(pass, grid: grid)
        guard let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return clear(pass) }
        encoder.label = "fluid"
        let ready = simulation.prepare(grid, encoder: encoder, keepsContent: isSeeded && live > 0)
        var dye: (any MTLTexture)?
        if ready {
            if live > 0 {
                if !isSeeded {
                    simulation.seed(encoder, uniforms: uniforms)
                    isSeeded = true
                }
                uniforms.emitter.w = Float(writeForcing(aspect: grid.aspect, steps: steps))
                if steps > 0, let buffer = ring.upload(forcing) {
                    var index = 0
                    while index < steps {
                        simulation.step(encoder, uniforms: uniforms, forcing: buffer,
                                        dropOffset: (1 + index) * Self.block * MemoryLayout<Float>.stride)
                        index += 1
                    }
                }
            }
            dye = simulation.visibleDye(encoder, uniforms: uniforms)
            if let dye { simulation.rays(encoder, from: dye, uniforms: uniforms) }
        }
        encoder.endEncoding()
        guard let dye, let rays = simulation.rays, let velocity = simulation.velocityTexture else { return clear(pass) }
        shade(pass, dye: dye, rays: rays, velocity: velocity, uniforms: uniforms)
    }

    private func shade(_ pass: GPUPass, dye: any MTLTexture, rays: any MTLTexture, velocity: any MTLTexture, uniforms: FluidUniforms) {
        // 光暈來源用染料的一半解析度就夠。
        let glowWidth = max(4, dye.width / 2), glowHeight = max(4, dye.height / 2)
        if emission?.width != glowWidth || emission?.height != glowHeight {
            emission = context.texture(width: glowWidth, height: glowHeight, format: .rgba16Float, label: "fluid emission")
        }
        guard let emission else { return clear(pass) }
        if emitPipeline == nil { emitPipeline = context.renderPipeline(FluidShaders.source, fragment: "fluid_emit", format: .rgba16Float) }
        if shadePipeline == nil || shadeFormat != pass.target.pixelFormat {
            shadeFormat = pass.target.pixelFormat
            shadePipeline = context.renderPipeline(FluidShaders.source, fragment: "fluid_shade", format: shadeFormat)
        }
        pass.fullscreen(emitPipeline, to: emission, label: "fluid emission") {
            $0.setFragmentTexture(dye, index: 0)
            $0.setFragmentTexture(velocity, index: 2)
            $0.setUniforms(uniforms, index: 0, vertex: false)
            self.bindLevels($0)
        }
        let bloom = glow.blur(emission, commandBuffer: pass.commandBuffer, levels: settings.quality == .low ? 4 : 5, spread: 0.55) ?? emission
        pass.fullscreen(shadePipeline, label: "fluid shade") {
            $0.setFragmentTexture(dye, index: 0)
            $0.setFragmentTexture(rays, index: 1)
            $0.setFragmentTexture(velocity, index: 2)
            $0.setFragmentTexture(bloom, index: 3)
            $0.setUniforms(uniforms, index: 0, vertex: false)
            self.bindLevels($0)
        }
    }

    private func bindLevels(_ encoder: any MTLRenderCommandEncoder) {
        levels.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
        }
    }

    private func clear(_ pass: GPUPass) { pass.encoder(label: "fluid clear")?.endEncoding() }

    /// 靜止時所有隨時間變的欄位都是 0，畫面只由設定與尺寸決定。
    private func makeUniforms(_ pass: GPUPass, grid: FluidGrid) -> FluidUniforms {
        let colors = Palette(settings.palette).simd, moving: Float = live > 0 ? 1 : 0, aspect = grid.aspect
        let detail: Float = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        func ripple(_ index: Int) -> SIMD4<Float> {
            let wave = ripples[index], fade = 1 - wave.y / Self.rippleLife
            return SIMD4(wave.x * aspect, 0.05 + wave.y * 1.7, wave.z * fade * fade * moving, 0)
        }
        return FluidUniforms(
            grid: SIMD4(Float(grid.velocityWidth), Float(grid.velocityHeight), Float(grid.dyeWidth), Float(grid.dyeHeight)),
            space: SIMD4(aspect, Self.step, Float(beat.time) * moving, live),
            bands: SIMD4(beat.bass, beat.mid, beat.treble, beat.energy) * moving,
            flow: SIMD4(balance * moving, width * moving, settings.effects.amount, 0),
            emitter: SIMD4(aspect * (0.5 + 0.06 * balance * moving), aspect * (0.43 + 0.06 * width * moving), 0.735, 0),
            light: SIMD4(pending * live, detail, 0, 0),
            tint: SIMD4(Self.tint(colors), 1),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1),
            ripple0: ripple(0), ripple1: ripple(1), ripple2: ripple(2), ripple3: ripple(3))
    }

    /// 配色裡彩度最高的顏色，亮度拉滿；全灰的配色得到冷灰色。
    private static func tint(_ colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) -> SIMD3<Float> {
        func chroma(_ c: SIMD3<Float>) -> Float { c.max() - c.min() }
        var best = colors.2
        if chroma(colors.1) > chroma(best) { best = colors.1 }
        if chroma(colors.0) > chroma(best) { best = colors.0 }
        return best / max(0.05, best.max())
    }

    /// 頻譜欄位與每一步的墨滴寫進同一塊緩衝區；回傳墨滴數。墨滴的年齡逐步推進，
    /// 30 fps（一幀兩步）與 60 fps 滴下的墨才會一樣多。
    private func writeForcing(aspect: Float, steps: Int) -> Int {
        var index = 0
        while index < Self.columns {
            forcing[index] = levels[index]
            index += 1
        }
        var step = 0
        while step < steps {
            index = 0
            while index < drops.count {
                let drop = drops[index], at = (1 + step) * Self.block + index * 8
                let progress = min(1, (drop.age + Float(step) * Self.step) / drop.duration)
                forcing[at] = drop.position.x * aspect
                forcing[at + 1] = drop.position.y
                forcing[at + 2] = drop.radius
                // 第一步最強，之後很快鬆開：一下就到位，不拖。
                forcing[at + 3] = drop.strength * (1 - progress) * (1 - progress)
                forcing[at + 4] = drop.tone
                forcing[at + 5] = drop.lowness
                forcing[at + 6] = drop.seed
                forcing[at + 7] = progress
                index += 1
            }
            step += 1
        }
        return drops.count
    }
}
