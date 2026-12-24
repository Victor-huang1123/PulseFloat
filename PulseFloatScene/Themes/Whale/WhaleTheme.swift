import Foundation
import Metal
import PulseFloatCore
import simd

/// 星鯨：體內裝著銀河的座頭鯨帶著幼鯨游在月光的雲海上；體內的光隨頻譜漲落，大鼓是拍尾，爆點是破雲躍身（Metal）。
@MainActor
final class WhaleTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = WhaleMotion()
    private var tones = WhaleTones(.glacier)

    private let nodeRing: GPURing
    private let frameRing: GPURing
    private let glowPass: GlowPass
    private var mesh: WhaleMesh?
    private var trail: (any MTLBuffer)?
    private var textures: WhaleTextures?
    private var targets: WhaleTargets?

    init(context: GPUContext) {
        self.context = context
        nodeRing = GPURing(device: context.device, label: "whale nodes")
        frameRing = GPURing(device: context.device, label: "whale frame")
        glowPass = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = WhaleTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, values: frame.values, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        prepare(pass)
        let frame = WhaleFrame(pass, beat: beat, motion: motion, tones: tones, settings: settings)
        guard let mesh, let trail, let textures, let targets, let nodes = nodeRing.upload(motion.mother.nodes + motion.calf.nodes),
              let uniforms = frameRing.upload([frame]) else {
            pass.encoder(label: "whale")?.endEncoding()
            return
        }
        let audio = beat.uniforms(pass, colors: (tones.low, tones.mid, tones.high), effects: settings.effects)
        drawWhales(pass, targets, mesh, textures, uniforms, nodes, audio)
        drawClouds(pass, targets, textures, uniforms, trail)
        pass.fullscreen(pipeline(fragment: "whale_scene", targets.scene), to: targets.scene, label: "whale scene") {
            $0.setFragmentBuffer(uniforms, offset: 0, index: 0)
            $0.setFragmentTexture(textures.noise, index: 0)
            $0.setFragmentTexture(targets.whale, index: 1)
            $0.setFragmentTexture(targets.front, index: 2)
            $0.setFragmentTexture(targets.back, index: 3)
        }
        drawStars(pass, targets, uniforms, nodes)
        pass.fullscreen(pipeline(fragment: "whale_emit", targets.emission), to: targets.emission, label: "whale emit") {
            $0.setFragmentTexture(targets.scene, index: 0)
        }
        let levels = pass.isThumbnail ? 3 : (settings.quality == .high ? 6 : 4)
        let glow = glowPass.blur(targets.emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.6) ?? targets.emission
        pass.fullscreen(pipeline(fragment: "whale_compose", pass.target), label: "whale compose") {
            $0.setFragmentBuffer(uniforms, offset: 0, index: 0)
            $0.setFragmentTexture(targets.scene, index: 0)
            $0.setFragmentTexture(glow, index: 1)
        }
    }

    private func pipeline(fragment: String, _ target: any MTLTexture) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(WhaleShaders.source, fragment: fragment, format: target.pixelFormat)
    }

    private func drawWhales(_ pass: GPUPass, _ targets: WhaleTargets, _ mesh: WhaleMesh, _ textures: WhaleTextures,
                            _ uniforms: any MTLBuffer, _ nodes: any MTLBuffer, _ audio: GPUAudio) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, pair) in [(targets.whaleSamples, targets.whale), (targets.depthSamples, targets.depth)].enumerated() {
            descriptor.colorAttachments[index].texture = pair.0 ?? pair.1
            descriptor.colorAttachments[index].resolveTexture = pair.0 == nil ? nil : pair.1
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = pair.0 == nil ? .store : .multisampleResolve
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        descriptor.depthAttachment.texture = targets.zBuffer
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "whales"
        if let pipeline = context.renderPipeline(WhaleShaders.source, vertex: "whale_vertex", fragment: "whale_fragment", format: targets.whale.pixelFormat,
                                                 extraFormats: [targets.depth.pixelFormat], samples: targets.samples, depth: .depth32Float), let state = targets.zState {
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(state)
            encoder.setVertexBuffer(uniforms, offset: 0, index: 0)
            encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 1)
            encoder.setVertexBuffer(nodes, offset: 0, index: 2)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentTexture(textures.noise, index: 0)
            encoder.setFragmentTexture(textures.stars, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint16, indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: 2)
        }
        encoder.endEncoding()
    }

    private func drawClouds(_ pass: GPUPass, _ targets: WhaleTargets, _ textures: WhaleTextures, _ uniforms: any MTLBuffer, _ trail: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [targets.front, targets.back].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = .store
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "whale clouds"
        encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
        encoder.setFragmentTexture(textures.noise, index: 0)
        encoder.setFragmentTexture(targets.depth, index: 1)
        let format = targets.front.pixelFormat
        if let pipeline = context.renderPipeline(WhaleShaders.source, fragment: "whale_cloud", format: format, extraFormats: [format]) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if beat.drop.strength > 0, beat.drop.age < 2.35, let pipeline = context.renderPipeline(
            WhaleShaders.source, vertex: "whale_puff_vertex", fragment: "whale_puff", format: format, extraFormats: [format], blend: .premultiplied) {
            let share = pass.isThumbnail ? 0.3 : (settings.quality == .low ? 0.55 : 1)
            let counts = SIMD4<Int32>(Int32(180 * share), Int32(Double(WhaleTrail.count) * share), Int32(170 * share), 0)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(uniforms, offset: 0, index: 0)
            encoder.setVertexBuffer(trail, offset: 0, index: 1)
            encoder.setUniforms(counts, index: 2, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(counts.x + counts.y + counts.z))
        }
        encoder.endEncoding()
    }

    private func drawStars(_ pass: GPUPass, _ targets: WhaleTargets, _ uniforms: any MTLBuffer, _ nodes: any MTLBuffer) {
        guard !motion.isSettled || beat.drop.strength > 0, !pass.isThumbnail || beat.drop.strength > 0 else { return }
        guard let pipeline = context.renderPipeline(WhaleShaders.source, vertex: "whale_star_vertex", fragment: "whale_star",
                                                    format: targets.scene.pixelFormat, blend: .premultiplied),
              let encoder = pass.encoder(to: targets.scene, clear: false, label: "whale stars") else { return }
        let counts: SIMD3<Int32> = switch settings.quality {
        case .low: SIMD3(18, 12, 420)
        case .medium: SIMD3(32, 22, 900)
        case .high: SIMD3(48, 34, 1700)
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(uniforms, offset: 0, index: 0)
        motion.kickSprays.withUnsafeBytes { if let base = $0.baseAddress { encoder.setVertexBytes(base, length: $0.count, index: 1) } }
        motion.snapSprays.withUnsafeBytes { if let base = $0.baseAddress { encoder.setVertexBytes(base, length: $0.count, index: 2) } }
        encoder.setUniforms(SIMD4<Int32>(counts, 0), index: 3, fragment: false)
        encoder.setVertexBuffer(nodes, offset: 0, index: 4)
        let total = Int(counts.x + counts.y) * 6 + (beat.drop.strength > 0 ? Int(counts.z) : 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: total)
        encoder.endEncoding()
    }

    private func prepare(_ pass: GPUPass) {
        if mesh == nil { mesh = WhaleMesh(device: context.device) }
        if trail == nil { trail = WhaleTrail.buffer(device: context.device) }
        if textures == nil { textures = WhaleTextures(context: context, commandBuffer: pass.commandBuffer) }
        let wanted = WhaleTargets.Key(pass, quality: settings.quality)
        if targets?.key != wanted { targets = WhaleTargets(context: context, key: wanted) }
    }
}
