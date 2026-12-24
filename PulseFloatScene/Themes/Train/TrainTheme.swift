import Foundation
import Metal
import PulseFloatCore
import simd

/// 銀河列車：星光高架橋上的蒸汽列車，一扇扇車窗是頻譜（Metal、真正的 3D 網格）。
@MainActor
final class TrainTheme: GPUTheme {
    private let context: GPUContext
    private let bloom: GlowPass
    private let trainRing, puffRing: GPURing
    private var settings = SceneSettings()
    private var tones = TrainTones(.glacier)
    private var beat = BeatField()
    private var motion = TrainMotion()
    private var steam = TrainSteam()
    private var consist = TrainRig.Consist()
    private var instances: [TrainInstance] = []
    private var starts = [TrainRig.Range](repeating: TrainRig.Range(), count: TrainRig.Part.allCases.count)
    private var puffs: [TrainPuffInstance] = []
    private var drawSize = SIMD2(0, 0)
    private var colorMSAA, depthMSAA, scene, mirror, mirrorDepth: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        bloom = GlowPass(context: context)
        trainRing = GPURing(device: context.device, label: "train parts")
        puffRing = GPURing(device: context.device, label: "train steam")
        instances.reserveCapacity(96)
        puffs.reserveCapacity(TrainSteam.capacity + 16)
        consist.place(beat, amount: 1)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && steam.isEmpty }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = TrainTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        let amount = settings.effects.amount
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: amount)
        consist.place(beat, amount: amount)
        steam.update(beat, motion: motion, engine: consist.engine, amount: amount)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let pipelines = TrainPipelines.shared(context), prepareTargets(pass), let scene, let mirror else {
            pass.encoder(label: "train clear")?.endEncoding()
            return
        }
        pipelines.bake(pass)
        let small = pass.isThumbnail, low = settings.quality == .low
        TrainRig.shared.fill(&instances, starts: &starts, consist: consist, motion: motion)
        steam.fill(&puffs, calm: motion.calm, funnel: consist.engine.point(TrainEngine.funnel), limit: small ? 40 : low ? 80 : TrainSteam.capacity)
        guard let parts = trainRing.upload(instances) else { return }
        let uniforms = makeScene(pass), white = SIMD3<Float>(repeating: 1)
        let audio = beat.uniforms(pass, colors: (white, white, white), effects: settings.effects)
        encodeMirror(pass, pipelines, uniforms, parts)
        encodeScene(pass, pipelines, uniforms, audio, parts, mirror: mirror)
        guard let glow = bloom.blur(scene, commandBuffer: pass.commandBuffer, levels: small ? 3 : low ? 4 : 6, spread: 0.5, threshold: 0.55) else { return }
        pass.fullscreen(pipelines.composite, label: "train composite") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(SIMD4<Float>(0.34 * (0.75 + 0.25 * settings.effects.amount), 0, pass.size.x, pass.size.y), index: 1, vertex: false)
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(glow, index: 1)
        }
    }

    private func drawTrain(_ encoder: any MTLRenderCommandEncoder, _ pipelines: TrainPipelines, _ parts: any MTLBuffer, _ scene: TrainScene, mirrored: Bool) {
        encoder.setVertexBuffer(pipelines.vertices, offset: 0, index: 2)
        encoder.setVertexBuffer(parts, offset: 0, index: 3)
        encoder.setUniforms(scene, index: 0)
        encoder.setUniforms(SIMD4<Float>(mirrored ? 1 : 0, 0, 0, 0), index: 4, fragment: false)
        let rig = TrainRig.shared
        var i = 0
        while i < starts.count {
            if starts[i].count > 0 {
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: rig.ranges[i].count, indexType: .uint32, indexBuffer: pipelines.indices,
                                              indexBufferOffset: rig.ranges[i].first * 4, instanceCount: starts[i].count, baseVertex: 0, baseInstance: starts[i].first)
            }
            i += 1
        }
    }

    private func encodeMirror(_ pass: GPUPass, _ pipelines: TrainPipelines, _ scene: TrainScene, _ parts: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = mirror
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = mirrorDepth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "train mirror"
        encoder.setDepthStencilState(pipelines.solid)
        encoder.setRenderPipelineState(pipelines.mirrorBody)
        drawTrain(encoder, pipelines, parts, scene, mirrored: true)
        if scene.rail.z > 0 {
            encoder.setDepthStencilState(pipelines.readOnly)
            encoder.setRenderPipelineState(pipelines.mirrorRail)
            encoder.setVertexBuffer(pipelines.path, offset: 0, index: 2)
            let span = railSpan(scene)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: span.first * 2, vertexCount: span.count * 2, instanceCount: 3)
        }
        encoder.endEncoding()
    }

    /// 目前看得見的光軌在曲線取樣中的範圍。
    private func railSpan(_ scene: TrainScene) -> TrainRig.Range {
        let total = TrainPath.shared.samples.count
        let from = max(0, min(total - 2, Int((max(-2, scene.rail.y - 150) + TrainPath.lead) / TrainPath.step)))
        let to = max(from + 2, min(total, Int((scene.rail.x + TrainPath.lead) / TrainPath.step) + 2))
        return TrainRig.Range(first: from, count: to - from)
    }

    private func encodeScene(_ pass: GPUPass, _ pipelines: TrainPipelines, _ scene: TrainScene, _ audio: GPUAudio, _ parts: any MTLBuffer, mirror: any MTLTexture) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = colorMSAA
        descriptor.colorAttachments[0].resolveTexture = self.scene
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "train"
        defer { encoder.endEncoding() }
        encoder.setUniforms(scene, index: 0)
        encoder.setUniforms(audio, index: 1)
        encoder.setFragmentTexture(pipelines.heaven, index: 0)
        encoder.setFragmentTexture(mirror, index: 1)
        encoder.setFragmentTexture(pipelines.noise, index: 2)
        encoder.setDepthStencilState(pipelines.ignore)
        encoder.setRenderPipelineState(pipelines.world)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        let small = pass.isThumbnail
        func layer(_ layer: TrainPipelines.Layer, count: Int, vertices: Int = 4, start: Int = 0, from: Int = 0) {
            guard count > 0, vertices > 0 else { return }
            encoder.setRenderPipelineState(pipelines[layer])
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: start, vertexCount: vertices, instanceCount: count, baseInstance: from)
        }
        layer(.mist, count: 1)
        layer(.streak, count: TrainWorld.windows)
        encoder.setDepthStencilState(pipelines.solid)
        encoder.setRenderPipelineState(pipelines.body)
        drawTrain(encoder, pipelines, parts, scene, mirrored: false)

        encoder.setDepthStencilState(pipelines.readOnly)
        layer(.mist, count: 1, from: 1)
        if scene.rail.z > 0 {
            encoder.setVertexBuffer(pipelines.path, offset: 0, index: 2)
            let span = railSpan(scene)
            layer(.rail, count: 3, vertices: span.count * 2, start: span.first * 2)
            let first = max(0, Int((scene.rail.y - 100) / 1.25)), last = Int(min(scene.rail.x, scene.arcs.y - 50) / 1.25)
            layer(.sleeper, count: (last - first) * 2, from: first * 2)
            layer(.ribbon, count: 2, vertices: span.count * 2, start: span.first * 2)
            layer(.halo, count: 1)
            layer(.ring, count: small ? 200 : settings.quality == .low ? 450 : 1100)
        }
        if let buffer = puffRing.upload(puffs) {
            encoder.setVertexBuffer(buffer, offset: 0, index: 3)
            layer(.puff, count: puffs.count)
        }
        layer(.beam, count: 2)
        if !small {
            layer(.spark, count: 6 * 18)
            layer(.glint, count: 6 * 6)
        }
    }

    // MARK: - 鏡頭與燈光

    private func makeScene(_ pass: GPUPass) -> TrainScene {
        guard let scene else { return TrainScene() }
        let width = Float(scene.width), height = Float(scene.height), small = pass.isThumbnail, amount = settings.effects.amount
        let isDrop = beat.drop.strength > 0, age = beat.drop.age, path = TrainPath.shared
        let shot = isDrop ? TrainDrop.camera(age) : (zoom: Float(1), drop: Float(0), pan: Float(0), roll: Float(0))
        let unit = min(width / 402, height / 155) * (small ? 2.4 : 1), pt = unit * (small ? 1 / 2.4 : 1)
        let lean = motion.lean * (small ? 0.4 : 1), kick = min(1, beat.kick) * amount * (isDrop ? 0.4 : 1)
        let zoom = shot.zoom * (1 + 0.07 * lean) * (1 + 0.012 * kick)
        var out = TrainScene()
        let c = cos(shot.roll), s = sin(shot.roll), vertical = SIMD3<Float>(0, 1, 0)
        let right = TrainWorld.right * c + vertical * s, up = vertical * c - TrainWorld.right * s
        let eye = SIMD3<Float>(0, TrainWorld.eyeHeight, 0) + TrainWorld.back * TrainWorld.distance + TrainWorld.right * (7.5 * lean + shot.pan)
        out.eye = SIMD4(eye, 470 * unit * zoom)
        out.right = SIMD4(right, width / 2 + (small ? -71 : 3) * unit)
        out.up = SIMD4(up, height / 2 + ((small ? 24 : 26) + shot.drop) * unit)
        out.back = SIMD4(TrainWorld.back, pt)
        let detail: Float = settings.quality == .low || small ? 0 : settings.quality == .high ? 2 : 1
        out.size = SIMD4(width, height, detail, small ? 1 : 0)
        func turn(_ speed: Double) -> Float { Float(beat.angle(speed) / (2 * .pi)) }
        out.water = SIMD4(TrainWorld.water, Float(motion.travel), turn(0.32), turn(0.47))
        out.sky = SIMD4(isDrop ? TrainDrop.ignite(age) : 0, 1 - 0.86 * motion.hush, turn(0.010), Float(beat.angle(0.8)))
        let fire = (0.30 + 0.25 * (1 - motion.calm) + 0.75 * beat.kick) * (1 - 0.3 * motion.hush)
        let lamp = 0.42 + 0.30 * (1 - motion.calm) + 0.35 * beat.kick * min(1.3, amount) + 0.95 * motion.hush + (isDrop ? 0.8 * TrainDrop.ribbon(age) : 0)
        out.light = SIMD4(motion.glow, lamp, fire, amount)
        let engine = consist.engine
        out.lamp = SIMD4(engine.point(TrainEngine.headlamp), 13 + 21 * motion.hush + (isDrop ? 6 * TrainDrop.ribbon(age) : 0))
        out.beam = SIMD4(simd_normalize(engine.x - engine.y * 0.13), motion.calm)
        let ring = path.sample(path.ringArc)
        out.ring = SIMD4(ring.place + ring.up * 2.3, age - TrainDrop.ringTime)
        out.axis = SIMD4(ring.along, 5.0)
        let fade = isDrop ? 1 - TrainDrop.ramp(1.95, 2.3, age) : 0
        out.rail = SIMD4(min(isDrop ? TrainDrop.railFront(age) : 0, path.length), consist.head - 58, fade, isDrop ? TrainDrop.ribbon(age) : 0)
        out.arcs = SIMD4(consist.head, path.length, TrainPath.step, TrainPath.lead)
        var signal: Float = 0, i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0.25 { signal = max(signal, hit.strength * exp(-hit.age / 0.13)) }
            i += 1
        }
        out.drop = SIMD4(age, isDrop ? 1 : 0, signal * min(1.3, amount) * (1 - motion.hush), zoom)
        fillTables(&out)
        return out
    }

    private func fillTables(_ out: inout TrainScene) {
        withUnsafeMutableBytes(of: &out.tint) { raw in
            let list = raw.bindMemory(to: SIMD4<Float>.self)
            var i = 0
            while i < list.count { list[i] = SIMD4(tones.values[i], 0); i += 1 }
        }
        withUnsafeMutableBytes(of: &out.levels) { raw in
            let list = raw.bindMemory(to: Float.self)
            var i = 0
            while i < motion.lights.count { list[i] = motion.lights[i]; i += 1 }
        }
        withUnsafeMutableBytes(of: &out.presence) { raw in
            let list = raw.bindMemory(to: Float.self)
            var i = 0
            while i < consist.presence.count { list[i] = consist.presence[i]; i += 1 }
            if beat.drop.strength > 0 {
                list[5] = TrainDrop.slip(beat.drop.age)
                list[6] = TrainDrop.streak(beat.drop.age)
            }
        }
    }

    /// 尺寸或畫質改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        // 高畫質在一般大小的視窗多畫一些像素：車窗、連桿與輪輻才銳利。
        let ratio = pass.isThumbnail ? 1 : settings.quality == .low ? 0.75 : settings.quality == .high ? min(1.5, max(1, 1500 / Double(pass.width))) : 1
        let size = SIMD2(max(1, Int(Double(pass.width) * ratio)), max(1, Int(Double(pass.height) * ratio)))
        if size != drawSize {
            drawSize = size
            let format = TrainPipelines.hdr, depth = TrainPipelines.depthFormat, half = SIMD2(max(1, size.x / 2), max(1, size.y / 2))
            colorMSAA = context.texture(width: size.x, height: size.y, format: format, samples: TrainPipelines.samples, label: "train msaa")
            depthMSAA = context.texture(width: size.x, height: size.y, format: depth, samples: TrainPipelines.samples, label: "train depth")
            scene = context.texture(width: size.x, height: size.y, format: format, label: "train scene")
            mirror = context.texture(width: half.x, height: half.y, format: format, label: "train mirror")
            mirrorDepth = context.texture(width: half.x, height: half.y, format: depth, usage: .renderTarget, label: "train mirror depth")
        }
        return colorMSAA != nil && depthMSAA != nil && scene != nil && mirror != nil && mirrorDepth != nil
    }
}
