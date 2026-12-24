import Metal
import PulseFloatCore
import simd

/// 祥龍：在雲海裡游動的龍，背鰭是頻譜，大鼓沿著身體傳下去（Metal）。
@MainActor
final class DragonTheme: GPUTheme {
    /// 與 MSL 的 `DragonScene` 逐位元相同；欄位說明見 `DragonShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, eye, headX, headY, headZ, headP, pearl, pearlLight, look: SIMD4<Float>
        var wave0, wave1, wave2, flash, wind, burst, center, legs: SIMD4<Float>
        var deep, main, glow, metal, mane, cloudLow, cloudHigh, gold: SIMD4<Float>
    }

    private static let distance: Float = 6
    private static let leafCount = (high: 420, medium: 260, low: 140)

    private let context: GPUContext
    private let pipelines: DragonPipelines?
    private let bloom: GlowPass
    private let stationRing, cloudRing: GPURing
    private var settings = SceneSettings()
    private var tones = DragonTones(.glacier)
    private var beat = BeatField()
    private var pointer = PointerField()
    private var motion = DragonMotion()
    private var sky = DragonSky()
    private var rows = [SIMD4<Float>](repeating: .zero, count: DragonMotion.spineCount / 4)
    private var targetSize = SIMD2(0, 0)
    private var colorMSAA, glowMSAA, depthMSAA, glow, depth, shadow: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        pipelines = DragonPipelines.shared(context)
        bloom = GlowPass(context: context)
        stationRing = GPURing(device: context.device, label: "dragon spine")
        cloudRing = GPURing(device: context.device, label: "dragon clouds")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = DragonTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount, pointer: pointer)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        sky.arrange(beat: beat, motion: motion, amount: settings.effects.amount)
        guard let pipelines, prepareTargets(pass), let stations = stationRing.upload(motion.spine.stations), let clouds = cloudRing.upload(sky.clouds) else {
            pass.encoder(label: "dragon clear")?.endEncoding()
            return
        }
        let scene = uniforms(pass)
        fillLevels()
        if scene.burst.w > 0 { encodeShadow(pass, pipelines, scene, stations) }
        encodeDragon(pass, pipelines, scene, stations, clouds)
        encodeAir(pass, pipelines, scene, clouds)
        if settings.quality != .low, let glow,
           let light = bloom.blur(glow, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : (settings.quality == .high ? 6 : 5), spread: 0.55) {
            bloom.composite(light, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.42, haze: 0.9, scale: pass.scale)
        }
        pass.fullscreen(pipelines.mask, clear: false, label: "dragon edge") {
            $0.setUniforms(SIMD4(Float(pass.width), Float(pass.height), pass.scale, pass.isThumbnail ? 4 : 13), index: 0)
        }
    }

    /// 第一趟：遠處的雲與龍（MSAA、深度）。
    private func encodeDragon(_ pass: GPUPass, _ pipelines: DragonPipelines, _ scene: Uniforms, _ stations: any MTLBuffer, _ clouds: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, (texture, resolve)) in [(colorMSAA, pass.target), (glowMSAA, glow)].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].resolveTexture = resolve
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = .multisampleResolve
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.resolveTexture = depth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .multisampleResolve
        descriptor.depthAttachment.depthResolveFilter = .min
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "dragon"
        bind(encoder, pass, scene)
        encoder.setVertexBuffer(clouds, offset: 0, index: 4)
        encoder.setFragmentTexture(pipelines.atlas, index: 0)
        encoder.setFragmentTexture(shadow, index: 2)
        encoder.setDepthStencilState(pipelines.ignore)
        encoder.setRenderPipelineState(pipelines.far)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: DragonSky.farCount)

        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setVertexBuffer(stations, offset: 0, index: 2)
        drawParts(encoder, pipelines, (pipelines.body, pipelines.spines, pipelines.tubes, pipelines.locks, pipelines.head))
        encoder.endEncoding()
    }

    private typealias PartStates = (body: any MTLRenderPipelineState, spines: any MTLRenderPipelineState, tubes: any MTLRenderPipelineState,
                                    locks: any MTLRenderPipelineState, head: any MTLRenderPipelineState)

    /// 畫整條龍；彩色與影子兩趟用同樣的零件。
    private func drawParts(_ encoder: any MTLRenderCommandEncoder, _ pipelines: DragonPipelines, _ states: PartStates) {
        func draw(_ pipeline: any MTLRenderPipelineState, _ grid: DragonPipelines.Grid, _ instances: Int) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: grid.count, indexType: .uint16, indexBuffer: grid.indices, indexBufferOffset: 0, instanceCount: instances)
        }
        draw(states.body, pipelines.bodyGrid, 1)
        draw(states.spines, pipelines.spineGrid, DragonMotion.spineCount)
        encoder.setVertexBuffer(pipelines.tubeData, offset: 0, index: 4)
        draw(states.tubes, pipelines.tubeGrid, pipelines.tubeCount)
        encoder.setVertexBuffer(pipelines.lockData, offset: 0, index: 4)
        draw(states.locks, pipelines.lockGrid, pipelines.lockCount)
        encoder.setRenderPipelineState(states.head)
        encoder.setVertexBuffer(pipelines.headVertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexType: .uint32, indexBuffer: pipelines.headIndices, indexBufferOffset: 0,
                                      indirectBuffer: pipelines.headDraw, indirectBufferOffset: 0)
    }

    private func encodeShadow(_ pass: GPUPass, _ pipelines: DragonPipelines, _ scene: Uniforms, _ stations: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.depthAttachment.texture = shadow
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .store
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "dragon shadow"
        var moon = scene
        moon.burst.w = 2
        bind(encoder, pass, moon)
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setVertexBuffer(stations, offset: 0, index: 2)
        drawParts(encoder, pipelines, (pipelines.shadowBody, pipelines.shadowSpines, pipelines.shadowTubes, pipelines.shadowLocks, pipelines.shadowHead))
        encoder.endEncoding()
    }

    /// 第二趟：衝擊環、龍珠、前景的雲、眼光與金箔；讀第一趟的深度。
    private func encodeAir(_ pass: GPUPass, _ pipelines: DragonPipelines, _ scene: Uniforms, _ clouds: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [pass.target, glow].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .load
            descriptor.colorAttachments[index].storeAction = .store
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "dragon air"
        bind(encoder, pass, scene)
        encoder.setFragmentTexture(pipelines.atlas, index: 0)
        encoder.setFragmentTexture(depth, index: 1)
        encoder.setFragmentTexture(shadow, index: 2)
        func quad(_ pipeline: any MTLRenderPipelineState, _ instances: Int = 1, from base: Int = 0) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances, baseInstance: base)
        }
        func mist(_ layer: SIMD4<Float>) {
            encoder.setUniforms(layer, index: 5, fragment: false)
            quad(pipelines.mist)
        }
        if scene.burst.y > 0.002 { quad(pipelines.ring) }
        quad(pipelines.pearl)
        encoder.setVertexBuffer(clouds, offset: 0, index: 4)
        let middle = DragonSky.middleCount
        mist(SIMD4(-0.78, -0.15, 0.62, 0))
        quad(pipelines.near, middle, from: DragonSky.farCount)
        mist(SIMD4(-0.92, 0.50, 0.62, 0))
        quad(pipelines.near, DragonSky.count - DragonSky.farCount - middle, from: DragonSky.farCount + middle)
        if scene.burst.z > 0.002 { quad(pipelines.gaze, 2) }
        let snapped = motion.touch.map { $0.burst >= 0 } ?? false
        if snapped || (beat.drop.strength > 0 && beat.drop.age > DragonDrop.catchTime) {
            encoder.setUniforms(SIMD4(motion.touch.flatMap { snapped ? $0.bite : nil } ?? motion.bite, 0), index: 4, fragment: false)
            let count = settings.quality == .high ? Self.leafCount.high : (settings.quality == .low ? Self.leafCount.low : Self.leafCount.medium)
            quad(pipelines.leaves, pass.isThumbnail || snapped ? Self.leafCount.low : count)
        }
        encoder.endEncoding()
    }

    private func bind(_ encoder: any MTLRenderCommandEncoder, _ pass: GPUPass, _ scene: Uniforms) {
        encoder.setUniforms(beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects), index: 0, vertex: false)
        encoder.setUniforms(scene, index: 1)
        rows.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            encoder.setVertexBytes(base, length: raw.count, index: 3)
            encoder.setFragmentBytes(base, length: raw.count, index: 3)
        }
    }

    private func fillLevels() {
        var i = 0
        while i < DragonMotion.spineCount {
            rows[i / 4][i % 4] = motion.levels[i]
            i += 1
        }
    }

    private func uniforms(_ pass: GPUPass) -> Uniforms {
        let amount = settings.effects.amount, width = Float(pass.width), height = Float(pass.height), swing = motion.swing
        let drop = beat.drop.strength > 0, t = beat.drop.age, coil = simd_smoothstep(0, 1, motion.coil)
        let unit = min(width / 5.2, height / 2), axes = motion.headAxes, waves = DragonMotion.waves(beat, amount: amount)
        let shake = drop ? 0.030 * exp(-t / 0.22) * sin(t * 62) * min(1.3, amount) : 0
        let halo = drop && t >= DragonDrop.catchTime, ring = drop ? (halo ? DragonDrop.halo(t) : DragonDrop.ring(t)) : .zero, gold = drop ? DragonDrop.gold(t) * min(1.3, amount) : 0
        let ambient = (0.80 + 0.20 * swing) * (1 - 0.955 * coil) + (drop ? 0.25 * exp(-t / 0.5) : 0)
        let gaze = drop ? 0 : simd_smoothstep(0.35, 0.95, motion.coil)
        let eyes = 0.55 + 0.35 * swing + 1.3 * beat.kick * amount + 1.1 * coil + 1.5 * motion.roar
        let light = motion.pearlPower + gold * 5
        let camera = DragonMotion.camera(beat, swing: swing)
        var scene = Uniforms(
            view: SIMD4(2 * unit / width, 2 * unit / height, Self.distance, unit),
            eye: SIMD4(camera.x + shake, camera.y + shake * 0.6, Float(beat.angle(0.5)), swing),
            headX: SIMD4(axes.columns.0, motion.jaw), headY: SIMD4(axes.columns.1, DragonMotion.headSize), headZ: SIMD4(axes.columns.2, eyes),
            headP: SIMD4(motion.headPlace, motion.roar),
            pearl: gold > 0.02 && motion.pearl.w < 0.01 ? SIMD4(motion.bite, motion.pearl.w) : motion.pearl, pearlLight: SIMD4(tones.pearl.x, tones.pearl.y, tones.pearl.z, light),
            look: SIMD4(ambient, coil, gold, drop ? max(0, t - DragonDrop.catchTime) : 0),
            wave0: waves.0, wave1: waves.1, wave2: waves.2, flash: sky.flash, wind: SIMD4(motion.wind, motion.whip),
            burst: SIMD4(ring.x, ring.y * min(1.3, amount), gaze < 0.002 ? 0 : gaze, settings.quality == .low || pass.isThumbnail ? 0 : 1),
            center: halo ? SIMD4(motion.bite, 1) : SIMD4(0, 0, -0.45, 0),
            legs: SIMD4(motion.stride, -motion.stride, motion.stride * 0.8, -motion.stride * 0.8),
            deep: tones.deep, main: tones.main, glow: tones.glow, metal: tones.metal, mane: tones.mane, cloudLow: tones.cloudLow, cloudHigh: tones.cloudHigh,
            gold: tones.gold)
        if let touch = motion.touch { add(touch, to: &scene) }
        return scene
    }

    /// 被碰到時的光：眼睛亮起來；咬碎龍珠的金光、光環與金箔。
    private func add(_ touch: DragonTouch, to scene: inout Uniforms) {
        scene.headZ.w += touch.eyes
        scene.wind += SIMD4(touch.gust, 0)
        scene.look.x += 0.16 * touch.glow * (1 - motion.swing)
        let gold = touch.gold
        guard gold > 0 || touch.burst >= 0 else { return }
        scene.look.z += gold
        scene.pearlLight.w += gold * 5
        guard touch.burst >= 0 else { return }
        if gold > 0.02, motion.pearl.w < 0.01 { scene.pearl = SIMD4(touch.bite, motion.pearl.w) }
        scene.look.w = touch.burst
        (scene.burst.x, scene.burst.y) = (touch.halo.x, touch.halo.y)
        scene.center = SIMD4(touch.bite, 1)
    }

    /// 尺寸改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        let size = SIMD2(pass.width, pass.height)
        if size != targetSize {
            targetSize = size
            let samples = DragonPipelines.samples
            colorMSAA = context.texture(width: size.x, height: size.y, format: .bgra8Unorm, samples: samples, label: "dragon msaa")
            glowMSAA = context.texture(width: size.x, height: size.y, format: DragonPipelines.glowFormat, samples: samples, label: "dragon glow msaa")
            depthMSAA = context.texture(width: size.x, height: size.y, format: DragonPipelines.depthFormat, samples: samples, label: "dragon depth msaa")
            glow = context.texture(width: size.x, height: size.y, format: DragonPipelines.glowFormat, label: "dragon glow")
            depth = context.texture(width: size.x, height: size.y, format: DragonPipelines.depthFormat, label: "dragon depth")
        }
        if shadow == nil { shadow = context.texture(width: 1536, height: 768, format: DragonPipelines.depthFormat, label: "dragon shadow map") }
        return shadow != nil && colorMSAA != nil && glowMSAA != nil && depthMSAA != nil && glow != nil && depth != nil
    }
}
