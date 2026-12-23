import Foundation
import Metal
import PulseFloatCore
import simd

/// 流體極光：真正的 2D 流體模擬。頻譜沿著一道起伏的光帶送出染料與上升流，低頻推動大渦流；
/// 重的鼓點從光帶推出一股墨，前端自己捲成蘑菇，輕的只讓光帶隆起一下。左右平衡把水推向一側。靜音後沉澱成一條靜止的極光。
@MainActor
final class FluidTheme: GPUTheme {
    /// 從光帶推出來的一股墨：打下時決定位置與力道，之後十分之一秒左右持續餵出。
    private struct Plume {
        var x: Float
        var halfWidth: Float
        /// 力道 0...1（只有夠重的鼓點才大於 0）。
        var drive: Float
        /// 傾斜（弧度，正往右）與偏旋（正往右彎）。
        var lean: Float
        var spin: Float
        var tone: Float
        var seed: Float
        /// 負的時候還沒開始餵。
        var age: Float = 0
        var duration: Float
    }

    /// 頻譜重新取樣成固定欄數。
    private static let columns = 96
    /// 光帶的取樣點，與 shader 的 RIBBON_POINTS 相同。
    private static let points = 128
    /// 每一步的墨柱佔一塊（位移要是 256 bytes 的倍數）；每股墨柱三個向量，與 shader 的 FluidPlume 相同。
    private static let block = 32, plumeStride = 3, maxPlumes = 8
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
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var drop = FluidDrop()
    private var levels: [Float]
    private var levelsAreCalm = true
    /// 目前與靜止時的光帶：x 亮度、y 高度、z 閃光、w 配色位置，從視窗左緣到右緣。
    private var ribbon = [SIMD4<Float>](repeating: .zero, count: points)
    private var calm = [SIMD4<Float>](repeating: .zero, count: points)
    private var calmAspect: Float = 0
    /// 上傳用：光帶之後接著每一步的墨柱。
    private var forcing = [SIMD4<Float>](repeating: .zero, count: points + block * maxSteps)
    private var plumes: [Plume] = []
    /// 沿光帶傳開的波：x 位置 0...1、y 經過秒數、z 強度。
    private var ripples = [SIMD3<Float>](repeating: .zero, count: 4)
    private var nextRipple = 0
    /// 高頻打擊點亮的光帶：x 位置 0...1、y 半寬、z 強度。
    private var glints = [SIMD3<Float>](repeating: .zero, count: 4)
    private var nextGlint = 0
    private var glintCount = 0
    /// 上一股墨柱的位置與經過的秒數。
    private var site: Float = 0.5
    private var sinceStrike: Float = 1
    /// 剛推出一股墨時是 1：舊的墨讓位。
    private var wash: Float = 0
    private var balance: Float = 0
    private var width: Float = 0
    /// 1 顯示模擬、0 顯示靜態極光。
    private var live: Float = 0
    /// 1 光帶隨音樂起伏、0 停在靜止的曲線；永遠不大於 live。
    private var sway: Float = 0
    /// 還沒模擬的秒數。
    private var pending: Float = 0
    /// 模擬貼圖裡有正在流動的內容；靜止時丟棄，下次從靜態極光重新開始。
    private var isSeeded = false

    init(context: GPUContext) {
        self.context = context
        simulation = FluidSimulation(context: context)
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "fluid forcing")
        levels = (0..<Self.columns).map(Self.calmLevel)
        plumes.reserveCapacity(Self.maxPlumes)
    }

    var isAtRest: Bool { beat.isAtRest && live == 0 && plumes.isEmpty && levelsAreCalm && balance == 0 && width == 0 && drop.isSettled }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat: beat)
        let dt = beat.dt
        updateLevels(frame.values, dt: dt)
        balance = approach(balance, beat.balance * beat.activity, dt: dt, attack: 0.25, release: 0.3)
        width = approach(width, beat.stereoWidth * beat.activity, dt: dt, attack: 0.4, release: 0.3)

        let awake = min(1, max(0, (beat.activity - 0.02) / 0.6))
        live = awake > live ? min(awake, live + dt / 0.25) : max(awake, live - dt / Self.settleTime)
        sway = min(live, awake > 0.5 ? min(1, sway + dt / 1.5) : max(0, sway - dt / 1.7))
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
            glints[index].z = approach(glints[index].z, 0, dt: dt, attack: 0, release: 0.09)
            index += 1
        }
        index = 0
        while index < plumes.count {
            plumes[index].age += dt
            if plumes[index].age >= plumes[index].duration {
                plumes.swapAt(index, plumes.count - 1)
                plumes.removeLast()
            } else {
                index += 1
            }
        }
        sinceStrike = min(1, sinceStrike + dt)
        wash = approach(wash, 0, dt: dt, attack: 0, release: 0.30)
        if let hit = beat.dropHit {
            // 爆點自己推墨，那一下大鼓不再另外冒一股；光帶從中央被撞開，波往兩端跑。
            wash = 1
            ripples[nextRipple] = SIMD3(0.5, 0, (0.9 + 0.7 * hit.strength) * settings.effects.amount)
            nextRipple = (nextRipple + 1) % ripples.count
        } else if let hit = beat.kickHit { strike(hit) }
        if let hit = beat.snapHit { glint(hit) }
    }

    /// 靜止時光帶的亮度：中央稍亮。
    private static func calmLevel(at span: Float) -> Float { 0.34 + 0.12 * sin(min(1, max(0, span)) * .pi) }
    private static func calmLevel(_ index: Int) -> Float { calmLevel(at: Float(index) / Float(columns - 1)) }

    private func updateLevels(_ values: [Float], dt: Float) {
        let rise = 1 - exp(-dt / 0.018), fall = 1 - exp(-dt / 0.16)
        var index = 0, calm = beat.activity == 0
        while index < Self.columns {
            let x = Float(index) / Float(Self.columns - 1), rest = Self.calmLevel(index)
            // 高頻的能量天生較小，補償後右半邊也有份量。
            // 沒有能量的頻段也留一點底光，極光才會橫跨整個畫面。
            let playing = min(1, 0.20 + BeatField.sample(values, at: x) * (0.75 + 0.45 * x))
            let target = rest + (playing - rest) * beat.activity
            let next = levels[index] + (target - levels[index]) * (target > levels[index] ? rise : fall)
            levels[index] = abs(next - target) < 1e-3 ? target : next
            if levels[index] != rest { calm = false }
            index += 1
        }
        levelsAreCalm = calm
    }

    private static func fraction(_ value: Float) -> Float { value - value.rounded(.down) }

    /// 大鼓：光帶在落點隆起，波往兩側傳開；夠重的再推出一股墨，越重越高、越亮。
    private func strike(_ hit: BeatPulse) {
        let drive = smoothstep(0.42, 0.95, hit.strength)
        // 上一股還在往上冒：接著餵同一股。密集的鼓點疊成一道更高的墨柱，不會到處開花。
        if sinceStrike > 0.30 || drive == 0 {
            // seed 是黃金比例序列，相鄰兩下自然錯開。
            site = 0.5 + (hit.seed - 0.5) * 2 * (0.25 + 0.05 * width) * (1 - 0.35 * abs(balance)) + balance * 0.13
        }
        ripples[nextRipple] = SIMD3(site, 0, (0.20 + 0.80 * hit.strength) * settings.effects.amount)
        nextRipple = (nextRipple + 1) % ripples.count
        guard drive > 0 else { return }
        let push = drop.plumes
        let a = Self.fraction(hit.seed * 7.3), b = Self.fraction(hit.seed * 9.7)
        // 往畫面中央彎，墨才會掃過空的水面，而不是撞上視窗邊緣。
        let turn: Float = site < 0.5 ? 1 : -1, size = 0.054 + 0.022 * drive + 0.012 * a
        let tone = min(1, max(0, site + 0.08))
        feed(Plume(x: site, halfWidth: size, drive: drive * push, lean: turn * (0.20 + 0.22 * b) + balance * 0.25, spin: turn * (0.36 + 0.26 * a),
                   tone: tone, seed: hit.seed, duration: 0.09 + 0.06 * drive))
        // 旁邊慢半拍的一小股：大小不同的兩個頭，才像真的墨。
        feed(Plume(x: site - turn * size * (1.5 + 0.8 * b) / 2.6, halfWidth: size * (0.50 + 0.15 * b), drive: drive * 0.45 * push, lean: -turn * (0.20 + 0.25 * a),
                   spin: -turn * 0.25, tone: max(0, tone - 0.10), seed: a, age: -0.035 - 0.03 * b, duration: 0.10))
        sinceStrike = 0
        wash = max(wash, drop.isSettled ? drive : drive * push * 0.5)
    }

    private func feed(_ plume: Plume) {
        if plumes.count < Self.maxPlumes { plumes.append(plume) }
    }

    /// 小鼓、hi-hat：點亮一小段光帶，那裡的光簾跟著往上閃一下。
    private func glint(_ hit: BeatPulse) {
        glintCount &+= 1
        let seed = Self.fraction(Float(glintCount % 4096) * 0.754_878)
        glints[nextGlint] = SIMD3(0.5 + (seed - 0.42) * 0.86 + balance * 0.08, 0.035 + 0.05 * Self.fraction(seed * 5.7),
                                  hit.strength * settings.effects.amount)
        nextGlint = (nextGlint + 1) % glints.count
    }

    private func smoothstep(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let grid = FluidGrid(width: pass.width, height: pass.height, quality: settings.quality)
        let steps = min(Self.maxSteps, Int(pending / Self.step))
        pending -= Float(steps) * Self.step
        if calmAspect != grid.aspect {
            calmAspect = grid.aspect
            lay(&calm, aspect: grid.aspect, resting: true)
        }
        lay(&ribbon, aspect: grid.aspect, resting: false)
        let uniforms = makeUniforms(pass, grid: grid)
        guard let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return clear(pass) }
        encoder.label = "fluid"
        let ready = simulation.prepare(grid, encoder: encoder, keepsContent: isSeeded && live > 0)
        var dye: (any MTLTexture)?
        if ready {
            if live > 0 {
                if !isSeeded {
                    simulation.seed(encoder, uniforms: uniforms, calm: calm)
                    isSeeded = true
                }
                writeForcing(aspect: grid.aspect, steps: steps)
                if steps > 0, let buffer = ring.upload(forcing) {
                    var index = 0
                    while index < steps {
                        simulation.step(encoder, uniforms: uniforms, forcing: buffer,
                                        plumeOffset: (Self.points + index * Self.block) * MemoryLayout<SIMD4<Float>>.stride)
                        index += 1
                    }
                }
            }
            dye = simulation.visibleDye(encoder, uniforms: uniforms, calm: calm)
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
        pass.fullscreen(context.renderPipeline(FluidShaders.source, fragment: "fluid_emit", format: .rgba16Float), to: emission, label: "fluid emission") {
            $0.setFragmentTexture(dye, index: 0)
            $0.setFragmentTexture(velocity, index: 2)
            $0.setUniforms(uniforms, index: 0, vertex: false)
            self.bindRibbon($0)
        }
        let bloom = glow.blur(emission, commandBuffer: pass.commandBuffer, levels: settings.quality == .low ? 4 : 5, spread: 0.55) ?? emission
        pass.fullscreen(context.renderPipeline(FluidShaders.source, fragment: "fluid_shade", format: pass.target.pixelFormat), label: "fluid shade") {
            $0.setFragmentTexture(dye, index: 0)
            $0.setFragmentTexture(rays, index: 1)
            $0.setFragmentTexture(velocity, index: 2)
            $0.setFragmentTexture(bloom, index: 3)
            $0.setUniforms(uniforms, index: 0, vertex: false)
            self.bindRibbon($0)
        }
    }

    private func bindRibbon(_ encoder: any MTLRenderCommandEncoder) {
        ribbon.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
        }
    }

    private func clear(_ pass: GPUPass) { pass.encoder(label: "fluid clear")?.endEncoding() }

    /// 靜止時所有隨時間變的欄位都是 0，畫面只由設定與尺寸決定。
    private func makeUniforms(_ pass: GPUPass, grid: FluidGrid) -> FluidUniforms {
        let moving: Float = live > 0 ? 1 : 0
        let colors = luminous(settings.palette, saturation: 0.55, boost: 0.1, light: 0.66)
        let neutral: Float = settings.palette == .mono || settings.palette == .graphite || settings.palette == .lab ? 1 : 0
        let detail: Float = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        var uniforms = FluidUniforms(
            grid: SIMD4(Float(grid.velocityWidth), Float(grid.velocityHeight), Float(grid.dyeWidth), Float(grid.dyeHeight)),
            space: SIMD4(grid.aspect, Self.step, Float(beat.time) * moving, live),
            bands: SIMD4(beat.bass, beat.mid, beat.treble, beat.energy) * moving,
            flow: SIMD4(balance, width, settings.effects.amount, eased(sway)),
            light: SIMD4(pending * live, detail, 1 / Float(max(1, pass.height)), neutral),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1),
            count: SIMD4(Float(plumes.count), wash * moving, 0, 0))
        if live > 0 { drop.write(&uniforms, beat: beat, aspect: grid.aspect, amount: settings.effects.amount) }
        return uniforms
    }

    private func eased(_ value: Float) -> Float { value * value * (3 - 2 * value) }

    /// 算好光帶的每個取樣點。靜止時是橫跨視窗的一道長波，播放時在它附近慢慢起伏；
    /// 鼓點的波沿著它跑，聲音偏向一側時那一側揚起來。
    private func lay(_ ribbon: inout [SIMD4<Float>], aspect: Float, resting: Bool) {
        // 很窄的視窗把波壓短，仍看得到完整的弧線。
        let stretch = max(1, 2.6 / aspect), time = Float(beat.time), drift = resting ? 0 : eased(sway)
        let lean = resting ? 0 : balance, center = 0.5 + 0.06 * lean, half = 0.43 + (resting ? 0 : 0.06 * width)
        // 張力：光帶往中央縮短、變暗；爆點：沉到下面，把畫面讓給渦偶極。
        let gather = resting ? 0 : drop.gather, sink = resting ? 0 : drop.sink
        var index = 0
        while index < Self.points {
            let across = Float(index) / Float(Self.points - 1), x = across * aspect, a = x * stretch
            var height = 0.675 + 0.095 * sin(a * 3.0 - 0.77) + 0.015 * sin(a * 5.7 + 0.5)
            if drift > 0 {
                let moving = 0.715 + 0.080 * sin(a * 2.1 + time * 0.31) + 0.040 * sin(a * 4.4 - time * 0.47 + 1.7) + 0.012 * sin(a * 9.3 + time * 0.9 + 4)
                height += (moving - height) * drift
            }
            if sink > 0 { height += (0.86 - height) * 0.62 * sink }
            let span = (across - center) / (2 * half * (1 - 0.42 * gather)) + 0.5
            var level = resting ? Self.calmLevel(at: span) : BeatField.sample(levels, at: span)
            level *= smoothstep(-0.02, 0.22, span) * (1 - smoothstep(0.74, 1.02, span))
            if gather > 0 || sink > 0 { level *= 1 - max(0.45 * gather, 0.30 * sink) }
            var crest: Float = 0, spark: Float = 0
            if !resting {
                var slot = 0
                while slot < ripples.count {
                    let wave = ripples[slot], light = glints[slot]
                    if wave.z > 0 {
                        // 左右兩個波峰相加再正規化：剛落下時重疊成一個，中央不會有尖角。
                        // 三幀左右隆到最高，光帶才是被推起來的，不會跳一下。
                        let fade = 1 - wave.y / Self.rippleLife, swell = min(1, wave.y / 0.05 + 0.3)
                        let d = (x - wave.x * aspect) / 0.13, r = (0.05 + wave.y * 1.7) / 0.13
                        crest += wave.z * swell * fade * fade * (exp(-(d - r) * (d - r)) + exp(-(d + r) * (d + r))) / (1 + exp(-4 * r * r))
                    }
                    if light.z > 0 {
                        let d = (x - light.x * aspect) / light.y
                        spark += light.z * exp(-d * d)
                    }
                    slot += 1
                }
            }
            ribbon[index] = SIMD4(level * (1 + 0.9 * crest), height - 0.055 * crest - 0.075 * lean * (across * 2 - 1), spark, min(1, max(0, span)))
            index += 1
        }
    }

    /// 光帶與每一步的墨柱寫進同一塊緩衝區。墨柱的年齡逐步推進，30 fps（一幀兩步）與 60 fps 推出的墨才會一樣多。
    private func writeForcing(aspect: Float, steps: Int) {
        var index = 0
        while index < Self.points {
            forcing[index] = ribbon[index]
            index += 1
        }
        let amount = settings.effects.amount
        var step = 0
        while step < steps {
            index = 0
            while index < plumes.count {
                let plume = plumes[index], at = Self.points + step * Self.block + index * Self.plumeStride
                let progress = (plume.age + Float(step) * Self.step) / plume.duration, ease = progress < 0 ? 0 : max(0, 1 - progress)
                let height = ribbon[min(Self.points - 1, max(0, Int(plume.x * Float(Self.points - 1) + 0.5)))].y
                forcing[at] = SIMD4(plume.x * aspect, height, plume.halfWidth, plume.lean)
                // 推力在整段時間裡的總和固定，與步數、長短無關。
                forcing[at + 1] = SIMD4((1.8 + 1.8 * plume.drive) * amount.squareRoot() * ease * 2 * Self.step / plume.duration,
                                        (0.35 + 0.65 * plume.drive) * ease.squareRoot() * (0.55 + 0.45 * amount),
                                        (0.25 + 0.55 * plume.drive) * ease * (0.6 + 0.4 * amount), plume.tone)
                forcing[at + 2] = SIMD4(plume.seed, plume.spin, smoothstep(0, 0.45, progress), 0)
                index += 1
            }
            step += 1
        }
    }
}
