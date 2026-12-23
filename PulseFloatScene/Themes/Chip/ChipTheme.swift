import Metal
import PulseFloatCore
import simd

/// 晶片：斜俯視的矽晶粒與立體的金屬繞線（Metal）。
/// 頻譜是由前往後延伸的功率熱圖；大鼓是沿 H-tree 擴散、同時抵達所有葉節點的時脈脈衝；小鼓拆線重繞；hi-hat 點亮 IO pad。
@MainActor
final class ChipTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion: ChipMotion
    private let geometry: ChipGeometry?
    private let bandRing: GPURing
    private let stateRing: GPURing
    private let waveRing: GPURing
    private let bloom: GlowPass
    private var colors = ChipColors(.glacier)
    private var states: [SIMD4<Float>] = []
    private var waves: [Wave] = []
    private var msaa: (any MTLTexture)?
    private var glowSource: (any MTLTexture)?
    private var fadePipeline: [Int: any MTLRenderPipelineState] = [:]

    /// 與 MSL 的 Wave 相同。
    private struct Wave: BitwiseCopyable { var rect, info: SIMD4<Float> }

    /// 與 MSL 的 Chip 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var right, up, forward, target: SIMD4<Float>
        var z0, z1, look, pulse, fade: SIMD4<Float>
        var deep, tint, clock, accent: SIMD4<Float>
        var metal0, metal1, metal2, metal3: SIMD4<Float>
    }

    init(context: GPUContext) {
        self.context = context
        geometry = ChipGeometry.shared(context)
        motion = ChipMotion(netCount: geometry?.layout.reroutes.count ?? 0)
        bandRing = GPURing(device: context.device, label: "chip bands")
        stateRing = GPURing(device: context.device, label: "chip states")
        waveRing = GPURing(device: context.device, label: "chip waves")
        bloom = GlowPass(context: context)
        states = [SIMD4<Float>](repeating: .zero, count: 1 + (geometry?.fields.count ?? 0))
        waves.reserveCapacity(6)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = ChipColors(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        let samples = settings.quality == .low ? 1 : settings.quality == .medium ? 2 : 4
        guard let geometry, prepareTargets(pass, samples: samples), let scene = Resources(self, geometry, pass) else {
            pass.encoder(label: "chip clear")?.endEncoding()
            return
        }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = samples > 1 ? msaa : pass.target
        descriptor.colorAttachments[0].resolveTexture = samples > 1 ? pass.target : nil
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = samples > 1 ? .multisampleResolve : .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "chip"
        draw(encoder, scene, suffix: "fragment", format: .bgra8Unorm, samples: samples, shadows: settings.quality != .low && !pass.isThumbnail)
        if let fade = fade(samples) {
            encoder.setRenderPipelineState(fade)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        guard let glowSource, !isAtRest, let glow = pass.encoder(to: glowSource, label: "chip glow source") else { return }
        draw(glow, scene, suffix: "glow", format: .rgba16Float, samples: 1, shadows: false)
        glow.endEncoding()
        let levels = pass.isThumbnail ? 3 : settings.quality == .low ? 4 : settings.quality == .medium ? 5 : 6
        guard let light = bloom.blur(glowSource, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.6) else { return }
        bloom.composite(light, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.42 + 0.20 * settings.effects.amount, haze: 0.8,
                        edge: 20, scale: pass.scale)
    }

    // MARK: 繪製

    /// 一次繪製共用的 buffer。
    private struct Resources {
        let geometry: ChipGeometry
        let uniforms: Uniforms
        let audio: GPUAudio
        let bands, states: any MTLBuffer
        let waves: (any MTLBuffer)?
        let waveCount: Int

        @MainActor init?(_ theme: ChipTheme, _ geometry: ChipGeometry, _ pass: GPUPass) {
            theme.fillStates(geometry)
            guard let bands = theme.bandRing.upload(theme.motion.bands), let states = theme.stateRing.upload(theme.states) else { return nil }
            self.geometry = geometry
            self.bands = bands
            self.states = states
            waves = theme.waveRing.upload(theme.waves)
            waveCount = theme.waves.count
            uniforms = theme.makeUniforms(pass)
            audio = theme.beat.uniforms(pass, colors: theme.colors.heat, effects: theme.settings.effects)
        }
    }

    /// 由下往上一層一層畫（不需要深度緩衝）：矽面與巨集，然後每層依序是陰影、via、金屬線。
    private func draw(_ encoder: any MTLRenderCommandEncoder, _ scene: Resources, suffix: String, format: MTLPixelFormat, samples: Int, shadows: Bool) {
        func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(ChipShaders.source, vertex: vertex, fragment: fragment, format: format, blend: .premultiplied, samples: samples)
        }
        guard let block = pipeline("chip_block_vertex", "chip_block_" + suffix), let wire = pipeline("chip_wire_vertex", "chip_wire_" + suffix),
              let via = pipeline("chip_via_vertex", "chip_via_" + suffix), let wave = pipeline("chip_wave_vertex", "chip_wave_" + suffix),
              let shadow = pipeline("chip_shadow_vertex", "chip_shadow_fragment") else { return }
        let geometry = scene.geometry
        encoder.setUniforms(scene.uniforms, index: 1)
        encoder.setUniforms(scene.audio, index: 2)
        encoder.setFragmentBuffer(scene.bands, offset: 0, index: 3)
        encoder.setFragmentBuffer(geometry.steps, offset: 0, index: 4)
        encoder.setVertexBuffer(scene.states, offset: 0, index: 5)
        encoder.setFragmentTexture(geometry.die, index: 0)
        encoder.setRenderPipelineState(block)
        encoder.setVertexBuffer(geometry.blocks, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 18, instanceCount: geometry.blockCount)
        func strip(_ state: any MTLRenderPipelineState, _ buffer: any MTLBuffer, _ range: Range<Int>) {
            guard !range.isEmpty else { return }
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count, baseInstance: range.lowerBound)
        }
        var layer = 0
        while layer < ChipGeometry.layerCount {
            if shadows { strip(shadow, geometry.wires, geometry.wireRanges[layer]) }
            strip(via, geometry.vias, geometry.viaRanges[layer])
            strip(wire, geometry.wires, geometry.wireRanges[layer])
            if layer == 3, let waves = scene.waves { strip(wave, waves, 0..<scene.waveCount) }
            layer += 1
        }
    }

    // MARK: 每幀資料

    /// 每條可重繞的線的顯示狀態與正在擴張的波前。
    private func fillStates(_ geometry: ChipGeometry) {
        waves.removeAll(keepingCapacity: true)
        var net = 0
        while net < motion.current.count {
            var j = 0
            while j < ChipMotion.candidates {
                states[1 + net * ChipMotion.candidates + j] = SIMD4(0, j == motion.current[net] ? 0 : 1, 0, 0)
                j += 1
            }
            net += 1
        }
        let amount = min(1.3, 0.35 + 0.65 * settings.effects.amount)
        var i = 0
        while i < motion.active.count {
            let item = motion.active[i], t = item.age, base = 1 + item.net * ChipMotion.candidates
            let field = geometry.fields[item.net * ChipMotion.candidates + item.to]
            let power = (0.45 + 0.55 * item.strength) * amount
            // 拆線：先整條閃一下，再一小段一小段消失。
            let gone = min(1, max(0, (t - 0.02) / 0.16))
            states[base + item.from] = SIMD4(0, gone, power * exp(-t / 0.10), 0)
            // 搜尋期間新路徑還不存在；找到終點後由終點往起點接回來。
            let traced = min(1, max(0, (t - ChipMotion.searchTime) / ChipMotion.traceTime))
            let settled = max(0, t - ChipMotion.searchTime - ChipMotion.traceTime)
            states[base + item.to] = SIMD4(field.length * (1 - traced), traced > 0 ? 0 : 1, power * 1.1 * exp(-settled / 0.26), 0)
            let front = field.reach * min(1, (t + 0.03) / ChipMotion.searchTime)
            let fade = max(0, 1 - max(0, t - ChipMotion.searchTime) / 0.30)
            if fade > 0 {
                waves.append(Wave(rect: field.rect, info: SIMD4(Float(field.offset), front, fade * fade * min(1, power), field.reach)))
            }
            i += 1
        }
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let size = pass.size, amount = settings.effects.amount, clock = Float(beat.time)
        let yaw = -0.105 + motion.sway * 0.075 * sin(clock * 0.23), pitch = 0.72 + motion.sway * 0.030 * sin(clock * 0.31 + 1)
        let forward = SIMD3(sin(yaw) * cos(pitch), cos(yaw) * cos(pitch), sin(pitch))
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), forward)) * -1, up = simd_cross(forward, right) * -1
        // 高度固定容納整個晶粒的前後緣；左右超出視窗。窄視窗改為以寬度為準。
        let aspect = size.x / max(1, size.y), tall = max(52, 112 / max(0.2, aspect))
        let sy = 2 / tall, sx = sy / aspect, stretch = 1 + motion.lift
        let isSmall = pass.isThumbnail
        func z(_ base: Float) -> Float { base * stretch }
        let drift = motion.sway * 2.6 * sin(clock * 0.17)
        return Uniforms(
            right: SIMD4(right, sx), up: SIMD4(up, sy), forward: SIMD4(forward, 1 / 120), target: SIMD4(drift, 1.5, 0, 0.02),
            z0: SIMD4(z(1.5), z(2.2), z(3.2), z(4.0)), z1: SIMD4(z(6.2), z(7.0), 0, ChipGeometry.slabHeight),
            look: SIMD4(settings.quality == .high ? 1 : 0, motion.flow, motion.traffic, settings.quality == .low || isSmall ? 0 : 0.9 * pass.scale * min(2, size.y / 155)),
            pulse: SIMD4(ChipLayout.clockReach, 0.26, 0.4 + 0.6 * amount, 0),
            fade: SIMD4(min(size.x * 0.085, 48), min(size.y * 0.05, 8), 0, 0),
            deep: SIMD4(colors.deep, 1), tint: SIMD4(colors.tint, 1), clock: SIMD4(colors.clock, 1), accent: SIMD4(colors.accent, 1),
            metal0: SIMD4(colors.metal[0], 1), metal1: SIMD4(colors.metal[1], 1), metal2: SIMD4(colors.metal[2], 1), metal3: SIMD4(colors.metal[3], 1))
    }

    /// 尺寸或取樣數改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass, samples: Int) -> Bool {
        if samples > 1, msaa?.width != pass.width || msaa?.height != pass.height || msaa?.sampleCount != samples {
            msaa = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, samples: samples, label: "chip msaa")
        }
        let w = max(1, pass.width / 2), h = max(1, pass.height / 2)
        if glowSource?.width != w || glowSource?.height != h { glowSource = context.texture(width: w, height: h, label: "chip glow") }
        return glowSource != nil && (samples == 1 || msaa != nil)
    }

    /// 邊緣淡出的混合方式是「目的色 × 來源 alpha」，`GPUContext` 沒有這種，自己建立一次。
    private func fade(_ samples: Int) -> (any MTLRenderPipelineState)? {
        if let hit = fadePipeline[samples] { return hit }
        guard let library = context.library(ChipShaders.source) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "chip fade"
        descriptor.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "chip_fade")
        descriptor.rasterSampleCount = samples
        if let color = descriptor.colorAttachments[0] {
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .zero
            color.sourceAlphaBlendFactor = .zero
            color.destinationRGBBlendFactor = .sourceAlpha
            color.destinationAlphaBlendFactor = .sourceAlpha
        }
        do {
            let made = try context.device.makeRenderPipelineState(descriptor: descriptor)
            fadePipeline[samples] = made
            return made
        } catch {
            context.report("chip fade：\(error.localizedDescription)")
            return nil
        }
    }
}
