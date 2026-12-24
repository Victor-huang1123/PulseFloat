import Foundation
import Metal
import PulseFloatCore
import simd

/// 與 MSL 的 `HudU` 逐位元相同；欄位說明見 `HUDShaders`。
private struct HUDUniforms: BitwiseCopyable {
    var view, eye, plot, depth, world, form, squash, front, touch: SIMD4<Float>
    var color0, color1, color2, deep, pane: SIMD4<Float>
}

/// 「儀表」：投影在曲面玻璃上的頻譜分析儀。最前面是現在的頻譜，後面是最近幾秒退向遠方的瀑布；
/// 上面的每個數字與刻度都量自聲音。爆點時鏡頭飛進瀑布裡，見 `HUDMotion`。
@MainActor
final class HUDTheme: GPUTheme {
    private struct Rail: BitwiseCopyable { var x, strength: Float }

    private let context: GPUContext
    /// 第一次繪製時建立；失敗時不畫（錯誤已由 `GPUContext` 記下）。
    private lazy var targets = HUDTargets(context: context)
    private let glow: GlowPass
    private let ink: HUDInk
    private let dataRing, itemRing, railRing: GPURing
    private var settings = SceneSettings()
    private var palette = Palette(.aurora)
    private var tones = HUDTones()
    private var beat = BeatField()
    private var spectrum = HUDSpectrum()
    private var meters = HUDMeters()
    private var motion = HUDMotion()
    private var touch = HUDTouch()
    private var layout = HUDLayout()
    private var sparks: [HUDSpark] = []
    /// 前景玻璃上刻幾道溝：聲音分成幾個頻段就是幾道。
    private var bands = 64
    private var random = SplitMix(seed: 0x4855_4431)

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ink = HUDInk(context: context)
        dataRing = GPURing(device: context.device, label: "hud spectrum")
        itemRing = GPURing(device: context.device, label: "hud items")
        railRing = GPURing(device: context.device, label: "hud rails")
    }

    var isAtRest: Bool { beat.isAtRest && spectrum.isSettled && meters.isSettled && !motion.isActive && sparks.isEmpty && touch.isStill }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = Palette(settings.palette)
        tones = HUDTones(settings.palette)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }
    private var pointer = PointerField()

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat)
        if !frame.values.isEmpty { bands = min(128, frame.values.count) }
        spectrum.update(frame: frame, dt: beat.dt, flow: motion.flow)
        meters.update(frame: frame, beat: beat, amount: settings.effects.amount)
        advanceSparks()
        if !pointer.isIdle || !touch.isStill {
            touch.update(pointer, layout: HUDLayout(window: pointer.size), eye: eye(layout), spectrum: spectrum, frame: frame, dt: beat.dt)
        }
    }

    private func advanceSparks() {
        var i = 0
        while i < sparks.count {
            sparks[i].age += beat.dt
            sparks[i].speed -= 210 * beat.dt
            sparks[i].height = max(0, sparks[i].height + sparks[i].speed * beat.dt)
            if sparks[i].age >= sparks[i].life { sparks.swapAt(i, sparks.count - 1); sparks.removeLast() } else { i += 1 }
        }
        guard let hit = beat.snapHit, !motion.isActive else { return }
        var count = Int((1.5 + 5 * hit.strength * settings.effects.amount).rounded())
        while count > 0, sparks.count < 28 {
            // 高頻的打擊落在刻度的高頻那一段。
            let x = 0.55 + 0.44 * random.next().squareRoot()
            sparks.append(HUDSpark(x: x, speed: 80 + 90 * random.next(), drift: (random.next() - 0.5) * 36, life: 0.22 + 0.2 * random.next()))
            count -= 1
        }
    }

    /// 眼睛的位置：有音樂時慢慢地左右看，後面的瀑布因此有視差；靜音時回到正中央。
    private func eye(_ layout: HUDLayout) -> SIMD2<Float> {
        let unit = layout.depth, look = beat.activity * beat.activity
        return SIMD2(layout.center.x + (beat.wave(0.23) * 26 * look + touch.sway.x * 60) * unit,
                     layout.size.y * -0.10 + (beat.wave(0.17, 1) * 5 * look + touch.sway.y * 24) * unit)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        layout = HUDLayout(window: pass.size)
        guard let targets, targets.prepare(pass, quality: settings.quality), let data = dataRing.upload(spectrum.data) else { return }
        let uniforms = makeUniforms(pass), audio = beat.uniforms(pass, colors: (tones.low, tones.mid, tones.high), effects: settings.effects)
        ink.begin(scale: pass.scale * layout.unit)
        HUDPanel(ink: ink, layout: layout, palette: palette, tones: tones, beat: beat, meters: meters, spectrum: spectrum, motion: motion,
                 touch: touch, sparks: sparks, eye: eye(layout), amount: settings.effects.amount).draw()
        encodeWaterfall(pass, targets, uniforms, audio, data)
        encodeFront(pass, targets, uniforms, audio, data)
        finish(pass, targets, uniforms)
    }

    private func makeUniforms(_ pass: GPUPass) -> HUDUniforms {
        let unit = layout.depth, home = eye(layout), dive = motion.dive, scan = Float(beat.angle(0.9) / (2 * .pi))
        // 俯衝：眼睛降到谷底上方，沿著中央的路往前看。
        let eye = simd_mix(home, layout.center, SIMD2(repeating: dive)), low = (layout.size.y / 2 + 34 * unit - layout.base) * dive
        let drift = sin(motion.travel * 0.0062) * 26 * unit * dive
        let thin: Float = layout.isCompact ? 0.8 : min(1.25, 0.6 + 0.4 * unit)
        return HUDUniforms(
            view: SIMD4(layout.size.x, layout.size.y, pass.scale * layout.unit, scan), eye: SIMD4(eye.x, eye.y, layout.distance, motion.roll),
            plot: SIMD4(layout.left, layout.right, layout.base, layout.rise),
            depth: SIMD4(layout.gap, spectrum.phase, Float(HUDSpectrum.rows), Float(spectrum.head)),
            world: SIMD4(drift, low, motion.travel * unit, HUDMotion.loop * unit),
            form: SIMD4(motion.canyon, motion.length, layout.bend, beat.activity * 0.9 * (1 - 0.6 * dive)),
            squash: SIMD4(motion.squash, motion.lineHeight(layout), motion.flash, dive),
            front: SIMD4(motion.presence, motion.isBeyond ? 1 : 0, settings.effects.amount, thin),
            touch: SIMD4(motion.ceiling, 0, Float(bands), 1 - beat.activity),
            color0: SIMD4(tones.low, 1), color1: SIMD4(tones.mid, 1), color2: SIMD4(tones.high, 1), deep: SIMD4(tones.deep, 1),
            pane: SIMD4(1, min(1, 0.55 * meters.flare), layout.isCompact ? 0 : 4 * unit, min(1, dive * 3)))
    }

    private func layers() -> [HUDInk.Layer] {
        let center = layout.center, unit = layout.depth, flex = -4.5 * meters.flex.value
        let low = (layout.size.y / 2 + 34 * unit - layout.base) * motion.dive, drift = sin(motion.travel * 0.0062) * 26 * unit * motion.dive
        return HUDMotion.Part.allCases.map { part in
            var pose = motion.pose(part)
            if part != .overlay, part != .lock, part != .scale, part != .loudness, part != .pitch { pose.push.z += flex }
            let pivot = pivot(of: part), yaw = pose.spin, tilt = pose.tilt
            var x = SIMD3(cos(yaw), 0, -sin(yaw)), y = SIMD3(sin(yaw) * sin(tilt), cos(tilt), cos(yaw) * sin(tilt))
            var at = SIMD3(pivot, 0) - x * pivot.x - y * pivot.y + SIMD3(pose.push.x, pose.push.y, pose.push.z * unit)
            if pose.rides {
                let c = cos(motion.roll), s = sin(motion.roll), middle = SIMD3(center, 0)
                func turned(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(c * p.x - s * p.y, s * p.x + c * p.y, p.z) }
                at = turned(at + SIMD3(drift, low, 0) - middle) + middle
                at.z += (motion.travel - (motion.isBeyond ? HUDMotion.loop : 0)) * unit
                (x, y) = (turned(x), turned(y))
            }
            return HUDInk.Layer(x: SIMD4(x, 0), y: SIMD4(y, 0), at: SIMD4(at, pose.alpha), light: SIMD4(pose.light, 0, 0, 0))
        }
    }

    /// 零件繞著自己的哪一點翻轉。
    private func pivot(of part: HUDMotion.Part) -> SIMD2<Float> {
        switch part {
        case .pane, .overlay, .lock, .scale: layout.center
        case .topLeft: .zero
        case .topRight: SIMD2(layout.size.x, 0)
        case .bottomRight: layout.size
        case .bottomLeft: SIMD2(0, layout.size.y)
        case .loudness: SIMD2(52, 27)
        case .pitch: SIMD2(layout.ring.center.x - 60, 27)
        case .ring: layout.ring.center
        case .left: SIMD2(17, layout.center.y)
        case .right: SIMD2(layout.size.x - 17, layout.center.y)
        }
    }

    private func encodeWaterfall(_ pass: GPUPass, _ targets: HUDTargets, _ uniforms: HUDUniforms, _ audio: GPUAudio, _ data: any MTLBuffer) {
        guard let encoder = targets.waterfall(pass) else { return }
        defer { encoder.endEncoding() }
        // 飛行時第二台儀表的瀑布已經在前方。
        let near = motion.isFilming ? HUDMotion.canyonRows : HUDSpectrum.rows, both = motion.ceiling > 0 ? 2 : 1, total = near * both + (motion.isFilming ? HUDSpectrum.rows : 0)
        var count = SIMD3(Float(total), Float(near), Float(both))
        encoder.setUniforms(uniforms, index: 0)
        encoder.setUniforms(audio, index: 1)
        encoder.setVertexBuffer(data, offset: 0, index: 2)
        let strip = HUDSpectrum.columns * 2
        encoder.setDepthStencilState(targets.nearest)
        encoder.setRenderPipelineState(targets.curtain)
        encoder.setVertexBytes(&count, length: MemoryLayout<SIMD3<Float>>.size, index: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: strip, instanceCount: total)
        encoder.setDepthStencilState(targets.behind)
        encoder.setRenderPipelineState(targets.ridge)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: strip, instanceCount: total)
        guard !layout.isCompact else { return }
        var rails = HUDLayout.marks.filter { !$0.isMinor || layout.showsMinorMarks }.map { Rail(x: HUDLayout.position($0.hertz), strength: $0.isMinor ? 0.12 : 0.22) }
        if touch.presence > 0 { rails.append(Rail(x: touch.x, strength: 0.95 * touch.presence)) }
        if let lock = touch.lock { rails.append(Rail(x: lock.x, strength: 0.7 * lock.shown)) }
        guard let buffer = railRing.upload(rails) else { return }
        encoder.setRenderPipelineState(targets.rail)
        encoder.setVertexBuffer(buffer, offset: 0, index: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: (HUDSpectrum.rows + 1) * 2, instanceCount: rails.count)
    }

    private func encodeFront(_ pass: GPUPass, _ targets: HUDTargets, _ uniforms: HUDUniforms, _ audio: GPUAudio, _ data: any MTLBuffer) {
        guard let encoder = targets.front(pass) else { return }
        defer { encoder.endEncoding() }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setUniforms(audio, index: 1)
        let planes = layers()
        func bindPlanes(fragment: Bool) {
            planes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                encoder.setVertexBytes(base, length: raw.count, index: 2)
                if fragment { encoder.setFragmentBytes(base, length: raw.count, index: 2) }
            }
        }
        bindPlanes(fragment: true)
        encoder.setDepthStencilState(targets.always)
        encoder.setRenderPipelineState(targets.pane)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setFragmentTexture(targets.back, index: 0)
        let strip = HUDSpectrum.columns * 2
        encoder.setVertexBuffer(data, offset: 0, index: 2)
        if motion.presence > 0 {
            encoder.setDepthStencilState(targets.nearest)
            encoder.setRenderPipelineState(targets.glass)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: strip)
        }
        encoder.setDepthStencilState(targets.behind)
        encoder.setRenderPipelineState(targets.overlay)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setDepthStencilState(targets.always)
        if motion.presence > 0 {
            encoder.setRenderPipelineState(targets.live)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: strip, instanceCount: 2)
        }
        guard let items = itemRing.upload(ink.items) else { return }
        encoder.setRenderPipelineState(targets.item)
        bindPlanes(fragment: false)
        encoder.setVertexBuffer(items, offset: 0, index: 1)
        encoder.setFragmentTexture(ink.texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: ink.items.count)
    }

    private func finish(_ pass: GPUPass, _ targets: HUDTargets, _ uniforms: HUDUniforms) {
        guard let scene = targets.scene, let bright = targets.bright else { return }
        pass.fullscreen(targets.brighten, to: bright, label: "hud bright") { $0.setFragmentTexture(scene, index: 0) }
        let light = glow.blur(bright, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : settings.quality == .low ? 3 : 5, spread: 0.5)
        pass.fullscreen(targets.finish, label: "hud finish") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(light, index: 1)
        }
    }
}

/// 決定性的亂數（0..<1）。
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
}
