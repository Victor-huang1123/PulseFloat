import Foundation
import Metal
import PulseFloatCore
import simd

/// 示波器：電子束在磷光幕上畫出真正的聲音波形與立體聲的 XY 圖形，爆點時捲成旋轉的線框環（Metal）。
@MainActor
final class ScopeTheme: GPUTheme {
    /// 與 MSL 的 `ScopeUniforms` 逐位元相同；欄位說明在 `ScopeShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, trace, sweep, knot, embed, coil, turn, ring, bundle: SIMD4<Float>
        var ripple0, ripple1, count, decay: SIMD4<Float>
        var fastA, slowA, fastB, slowB: SIMD4<Float>
        var harmonic0, harmonic1, harmonic2, harmonic3, harmonic4, glass: SIMD4<Float>
    }

    private static let bandCount = 48

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var signal = ScopeSignal()
    private var motion = ScopeMotion()
    private var tones = ScopeTones(.glacier)
    private var bands = [SIMD4<Float>](repeating: .zero, count: bandCount / 4)
    /// 聲音停下後磷光還剩多少；0 時餘暉已經看不見，畫面改由目前的狀態直接算出。
    private var ember: Float = 0
    /// 上一次繪製之後經過的秒數（連續多次 `update` 只累積時間，不補跑模擬）。
    private var elapsed: Float = 0
    private var phase: Float = 0
    private var bundlePhase: Float = 0

    private let glow: GlowPass
    private let waveRing: GPURing
    private let bandRing: GPURing
    private var points: (any MTLBuffer)?
    private var beamTexture: (any MTLTexture)?
    private var phosphor: [any MTLTexture] = []
    private var current = 0

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        waveRing = GPURing(device: context.device, label: "scope wave")
        bandRing = GPURing(device: context.device, label: "scope bands")
    }

    var isAtRest: Bool { beat.isAtRest && ember == 0 }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = ScopeTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        signal.update(wave: frame.wave, dt: beat.dt)
        motion.update(beat: beat, isSilent: frame.wave.isEmpty && beat.activity < 0.05)
        if let hit = beat.snapHit { bundlePhase = hit.seed }
        // 顫抖的相位只在有聲音時前進。
        phase = Float(beat.angle(26))
        var index = 0, mean: Float = 0, quiet = true
        while index < Self.bandCount {
            mean += BeatField.resample(frame.values, index, of: Self.bandCount) / Float(Self.bandCount)
            index += 1
        }
        index = 0
        while index < Self.bandCount {
            // 拉開頻段之間的差距，很滿的音樂也看得出頻譜的形狀。
            let value = BeatField.resample(frame.values, index, of: Self.bandCount)
            let target = BeatField.unit(value * 0.7 + (value - mean) * 1.4) * beat.activity
            let next = approach(bands[index / 4][index % 4], target, dt: beat.dt, attack: 0.015, release: 0.12, snap: 0.002)
            bands[index / 4][index % 4] = next
            if next != 0 { quiet = false }
            index += 1
        }
        // 餘暉（時間常數 0.24 秒）看不見之後才算靜止；節拍狀態另外由 `isAtRest` 檢查。
        let settled = quiet && signal.isSettled && motion.isSettled
        ember = settled ? approach(ember, 0, dt: beat.dt, attack: 0, release: 0.20, snap: 0.02) : 1
        elapsed = min(1, elapsed + beat.dt)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let detail = pass.isThumbnail ? 0 : (settings.quality == .low ? 1 : (settings.quality == .medium ? 2 : 3))
        guard prepare(pass, detail: detail) else { return }
        let sizes = pointCounts(detail)
        let uniforms = makeUniforms(pass, detail: detail, sizes: sizes)
        let audio = beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects)
        elapsed = 0
        guard let points = pointBuffer(sizes.trace + sizes.knot), let beamTexture,
              let wave = waveRing.upload(signal.samples), let levels = bandRing.upload(bands),
              let kernel = context.computePipeline(ScopeShaders.source, "scope_points"),
              let compute = pass.commandBuffer.makeComputeCommandEncoder() else { return }
        compute.label = "scope points"
        compute.setComputePipelineState(kernel)
        compute.setUniforms(uniforms, index: 0)
        compute.setUniforms(audio, index: 1)
        compute.setBuffer(wave, offset: 0, index: 2)
        compute.setBuffer(levels, offset: 0, index: 3)
        compute.setBuffer(points, offset: 0, index: 4)
        compute.dispatchThreads(MTLSize(width: sizes.trace + sizes.knot, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(64, kernel.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        compute.endEncoding()

        if let pipeline = context.renderPipeline(ScopeShaders.source, vertex: "scope_beam_vertex", fragment: "scope_beam",
                                                 format: beamTexture.pixelFormat, blend: .additive),
           let encoder = pass.encoder(to: beamTexture, label: "scope beam") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(uniforms, index: 0, fragment: false)
            encoder.setVertexBuffer(points, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: (sizes.trace + sizes.knot - 1) * max(1, Int(uniforms.bundle.x)))
            encoder.endEncoding()
        }

        let old = phosphor[current], new = phosphor[1 - current]
        pass.fullscreen(context.renderPipeline(ScopeShaders.source, fragment: "scope_phosphor", format: new.pixelFormat), to: new,
                        label: "scope phosphor") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(beamTexture, index: 0)
            encoder.setFragmentTexture(old, index: 1)
        }
        current = 1 - current

        guard let halo = glow.blur(new, commandBuffer: pass.commandBuffer, levels: detail < 2 ? 4 : 6, spread: 0.62) else { return }
        pass.fullscreen(context.renderPipeline(ScopeShaders.source, fragment: "scope_screen", format: pass.target.pixelFormat), label: "scope screen") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentBuffer(levels, offset: 0, index: 2)
            encoder.setFragmentTexture(new, index: 0)
            encoder.setFragmentTexture(halo, index: 1)
        }
    }

    private func pointCounts(_ detail: Int) -> (trace: Int, knot: Int) {
        let isCoiled = motion.dropAge != nil
        switch detail {
        case 0: return (isCoiled ? 700 : 220, 120)
        case 1: return (isCoiled ? 1800 : 700, 320)
        case 2: return (isCoiled ? 3000 : 1100, 480)
        default: return (isCoiled ? 4400 : 1500, 640)
        }
    }

    private func pointBuffer(_ count: Int) -> (any MTLBuffer)? {
        let length = count * MemoryLayout<SIMD4<Float>>.stride
        if (points?.length ?? 0) < length {
            points = context.device.makeBuffer(length: max(length, 5200 * MemoryLayout<SIMD4<Float>>.stride), options: .storageModePrivate)
            points?.label = "scope points"
        }
        return points
    }

    /// 磷光貼圖：低畫質用約 0.62 倍的解析度。尺寸改變時餘暉從頭累積。
    private func prepare(_ pass: GPUPass, detail: Int) -> Bool {
        let factor: Float = detail == 1 ? 0.62 : 1
        let width = max(1, Int(Float(pass.width) * factor)), height = max(1, Int(Float(pass.height) * factor))
        if let beamTexture, beamTexture.width == width, beamTexture.height == height, phosphor.count == 2 { return true }
        beamTexture = context.texture(width: width, height: height, format: .rg16Float, label: "scope beam")
        phosphor.removeAll()
        while phosphor.count < 2 {
            guard let texture = context.texture(width: width, height: height, label: "scope phosphor \(phosphor.count)") else { return false }
            pass.encoder(to: texture, label: "scope clear")?.endEncoding()
            phosphor.append(texture)
        }
        current = 0
        return beamTexture != nil
    }

    private func makeUniforms(_ pass: GPUPass, detail: Int, sizes: (trace: Int, knot: Int)) -> Uniforms {
        // 電子束在磷光貼圖的像素裡畫；玻璃與刻度的比例都相對於視窗，兩者共用同一組座標。
        let width = Float(pass.width), height = Float(pass.height), scale = pass.scale
        let unit = height * 0.5, amount = settings.effects.amount
        let tension = motion.tension, coil = motion.coil
        let swell = 1 + 0.42 * amount * beat.kick * beat.kick
        let drive = 1 + 0.85 * amount * beat.kick * (1 - 0.7 * tension)
        let halfWidth = max(1, width * 0.5 - min(9 * scale, width * 0.05))
        let spot = max(0.62, scale * 0.52 * min(1.8, max(0.75, height / scale / 155)))
        let reach = min(halfWidth / unit * 0.71, 2.1), centre = SIMD2(width * (0.775 + (0.5 - 0.775) * tension), unit)
        let split = beat.snap * beat.snap * min(1.3, amount)
        let strands = split > 0.03 && detail > 0 ? (detail == 1 ? 3 : (detail == 2 ? 5 : 7)) : 1
        let ripples = ScopeMotion.ripples(beat.kicks)
        let force = unit * 0.085 * amount * (1 + 0.8 * coil.flare)
        func ripple(_ r: SIMD4<Float>) -> SIMD4<Float> { SIMD4(r.x * width, r.y, r.z * force, r.w) }
        let isStill = isAtRest
        return Uniforms(
            view: SIMD4(width, height, scale, unit),
            trace: SIMD4(halfWidth, signal.gain * signal.level * unit * 0.66 * swell, 1.45 * (drive + (1.1 - drive) * coil.presence), spot),
            sweep: SIMD4(signal.offset, Float(ScopeSignal.window), phase, tension),
            knot: SIMD4(centre.x, centre.y, 0.76 * (0.70 + 0.30 * signal.loudness) * (1 - 0.92 * tension) * (1 + 0.16 * amount * beat.kick),
                        1.25 * (1 - coil.presence) * (1 - tension * tension) * (0.45 + 0.55 * signal.level) * (1 + 0.5 * amount * beat.kick)),
            embed: SIMD4(signal.level, 0.8 * beat.wave(0.45), 0, 0),
            coil: SIMD4(coil.bend, coil.girth, coil.reach, coil.presence),
            turn: SIMD4(coil.spin, coil.tilt, coil.roll, coil.flare * min(1, amount)),
            ring: SIMD4(reach, 0.34 * (0.85 + 0.15 * amount), detail == 0 ? 31 : (detail == 1 ? 45 : 61), 2),
            bundle: SIMD4(Float(strands), split * unit * 0.20, bundlePhase, unit * 0.80),
            ripple0: ripple(ripples.0), ripple1: ripple(ripples.1),
            count: SIMD4(Float(sizes.trace), Float(sizes.knot), detail == 0 ? 24 : Float(Self.bandCount), Float(detail)),
            decay: SIMD4(exp(-elapsed / 0.016), exp(-elapsed / 0.24), 1.1, isStill ? 1 : 0),
            fastA: SIMD4(tones.trace, 1), slowA: SIMD4(tones.afterglow, 1), fastB: SIMD4(tones.figure, 1), slowB: SIMD4(tones.figureGlow, 1),
            harmonic0: signal.harmonics[0], harmonic1: signal.harmonics[1], harmonic2: signal.harmonics[2],
            harmonic3: signal.harmonics[3], harmonic4: signal.harmonics[4],
            glass: SIMD4(tones.glass, 0.92))
    }
}
