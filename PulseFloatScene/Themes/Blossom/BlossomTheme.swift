import Foundation
import Metal
import PulseFloatCore
import simd

/// 夜櫻：水邊的枝垂櫻，節拍是吹過枝條的風（Metal）。
@MainActor
final class BlossomTheme: GPUTheme {
    /// 與 MSL 的 `BlossomFrame` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var view, place, state, water: SIMD4<Float>
        var tones: BlossomTones
        var flash0, flash1, flash2, flash3, flash4, flash5, flash6, flash7: SIMD4<Float>
        var ring0, ring1, ring2, ring3, ring4, ring5, ring6, ring7, ring8, ring9, ring10, ring11: SIMD4<Float>
    }

    private static let atlasSize = 640

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private let tree = BlossomTree.shared
    private var wind: BlossomWind
    private var petals = BlossomPetals()
    private var tones = BlossomTones(.glacier)
    private var flashes = [SIMD4<Float>](repeating: .zero, count: 8)

    private let nodeRing: GPURing
    private let petalRing: GPURing
    private let glowPass: GlowPass
    private var blossomBuffer: (any MTLBuffer)?
    private var barkBuffer: (any MTLBuffer)?
    private var atlas: (any MTLTexture)?
    private var canvas: (any MTLTexture)?
    private var bright: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        wind = BlossomWind(tree: tree)
        nodeRing = GPURing(device: context.device, label: "blossom nodes")
        petalRing = GPURing(device: context.device, label: "blossom petals")
        glowPass = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && wind.isSettled && petals.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = BlossomTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let amount = settings.effects.amount
        wind.update(beat: beat, values: frame.values, amount: amount)
        let capacity: Float = settings.quality == .high ? 1 : (settings.quality == .medium ? 0.65 : 0.35)
        petals.update(beat: beat, wind: wind, tree: tree, amount: amount, capacity: capacity)
        updateFlashes(amount)
    }

    /// 夠重的小鼓各照亮兩簇花。
    private func updateFlashes(_ amount: Float) {
        let snaps = beat.snaps.slots
        var best = 0
        while best < flashes.count { flashes[best] = .zero; best += 1 }
        var index = 0, slot = 0
        while index < snaps.count, slot < flashes.count {
            let snap = snaps[index]
            let power = snap.strength * snap.strength * exp(-snap.age / 0.12) * amount
            if snap.strength > 0.3, power > 0.02 {
                var c = 0
                while c < 2, slot < flashes.count {
                    let spot = tree.flash(snap.seed, c)
                    let node = wind.nodes[spot.strand * BlossomTree.stride + Int(spot.along * Float(BlossomTree.segments))]
                    flashes[slot] = SIMD4(node.x, node.y, power, 0.060 + 0.045 * snap.strength)
                    slot += 1
                    c += 1
                }
            }
            index += 1
        }
    }

    // MARK: - 繪圖

    func encode(_ pass: GPUPass) {
        guard prepare(pass), let canvas, let bright, let atlas, let blossomBuffer, let barkBuffer,
              let nodes = nodeRing.upload(wind.nodes), let flakes = petalRing.upload(petals.quads) else {
            pass.encoder(label: "blossom")?.endEncoding()
            return
        }
        let uniforms = makeUniforms(pass)
        let audio = beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects)
        if let encoder = pass.encoder(to: canvas, label: "blossom tree") {
            encoder.setUniforms(uniforms, index: 0)
            encoder.setUniforms(audio, index: 1)
            encoder.setVertexBuffer(nodes, offset: 0, index: 3)
            encoder.setFragmentTexture(atlas, index: 0)
            let far = tree.farBlossoms, all = tree.blossoms.count, step = pass.isThumbnail ? 3 : (settings.quality == .low ? 2 : 1)
            drawTwigs(encoder, from: 0, to: tree.farStrands)
            let flying = beat.drop.strength > 0
            drawBlossoms(encoder, blossomBuffer, from: 0, to: far, step: step, pick: flying ? 1 : 0)
            if let pipeline = pipeline("blossom_bark", vertex: "blossom_bark_vertex") {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(barkBuffer, offset: 0, index: 2)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: tree.bark.count)
            }
            if let pipeline = pipeline("blossom_bank", vertex: "fullscreen_vertex") {
                encoder.setRenderPipelineState(pipeline)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            drawTwigs(encoder, from: tree.farStrands, to: tree.strands.count)
            if flying { drawBlossoms(encoder, blossomBuffer, from: 0, to: far, step: step, pick: 2) }
            drawBlossoms(encoder, blossomBuffer, from: far, to: all, step: step)
            if !pass.isThumbnail { drawFlakes(encoder, flakes) }
            if !pass.isThumbnail, !beat.snaps.isEmpty, let pipeline = pipeline("blossom_dew", vertex: "blossom_dew_vertex") {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(blossomBuffer, offset: 0, index: 2)
                encoder.setUniforms(SIMD2<UInt32>(UInt32(far), UInt32(all)), index: 4, fragment: false)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: settings.quality == .low ? 24 : 54)
            }
            encoder.endEncoding()
        }
        let source = BlossomShaders.source
        pass.fullscreen(context.renderPipeline(source, fragment: "blossom_bright", format: bright.pixelFormat), to: bright, label: "blossom bright") { encoder in
            encoder.setFragmentTexture(canvas, index: 0)
        }
        let glow = glowPass.blur(bright, commandBuffer: pass.commandBuffer, levels: 4, spread: 0.5) ?? bright
        pass.fullscreen(context.renderPipeline(source, fragment: "blossom_scene", format: pass.target.pixelFormat), label: "blossom") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentTexture(canvas, index: 0)
            encoder.setFragmentTexture(glow, index: 1)
        }
    }

    private func pipeline(_ fragment: String, vertex: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(BlossomShaders.source, vertex: vertex, fragment: fragment, format: .rgba8Unorm, blend: .premultiplied)
    }

    private func drawTwigs(_ encoder: any MTLRenderCommandEncoder, from: Int, to: Int) {
        guard to > from, let pipeline = pipeline("blossom_twig", vertex: "blossom_twig_vertex") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(SIMD2<UInt32>(UInt32(from), 1), index: 4, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (BlossomTree.segments + 1), instanceCount: to - from)
    }

    private func drawBlossoms(_ encoder: any MTLRenderCommandEncoder, _ buffer: any MTLBuffer, from: Int, to: Int, step: Int, pick: UInt32 = 0) {
        guard to > from, let pipeline = pipeline("blossom_fragment", vertex: "blossom_vertex") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 2)
        encoder.setUniforms(SIMD4<UInt32>(UInt32(from), UInt32(step), pick, 0), index: 4, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: (to - from) / step)
    }

    private func drawFlakes(_ encoder: any MTLRenderCommandEncoder, _ flakes: any MTLBuffer) {
        guard let pipeline = pipeline("blossom_flake", vertex: "blossom_flake_vertex") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(flakes, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: petals.count)
    }

    // MARK: - 預先計算

    private func prepare(_ pass: GPUPass) -> Bool {
        if blossomBuffer == nil {
            blossomBuffer = context.device.makeBuffer(
                bytes: tree.blossoms, length: tree.blossoms.count * MemoryLayout<BlossomTree.Blossom>.stride, options: .storageModeShared)
            barkBuffer = context.device.makeBuffer(
                bytes: tree.bark, length: tree.bark.count * MemoryLayout<BlossomTree.Bark>.stride, options: .storageModeShared)
        }
        if atlas == nil { atlas = bakeAtlas(pass) }
        // 低畫質的樹畫小一點再放大，填色量剩一半。
        let shrink: Float = settings.quality == .low && !pass.isThumbnail ? 0.72 : 1
        let width = max(1, Int(Float(pass.width) * shrink)), height = max(1, Int(Float(pass.height) * shrink))
        if canvas?.width != width || canvas?.height != height {
            canvas = context.texture(width: width, height: height, format: .rgba8Unorm, label: "blossom tree")
            bright = context.texture(width: max(1, width / 4), height: max(1, height / 4), label: "blossom bright")
        }
        return true
    }

    private func bakeAtlas(_ pass: GPUPass) -> (any MTLTexture)? {
        guard let made = context.texture(width: Self.atlasSize, height: Self.atlasSize, format: .rgba8Unorm, mipmapped: true, label: "blossom atlas"),
              let pipeline = context.renderPipeline(BlossomShaders.source, fragment: "blossom_atlas", format: .rgba8Unorm) else { return nil }
        pass.fullscreen(pipeline, to: made, label: "blossom atlas") { _ in }
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: made)
            blit.endEncoding()
        }
        return made
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(1, min(height, width / 2.1))
        let stretch = min(1.5, max(0.8, width / (BlossomTree.width * unit)))
        let step: Float = pass.isThumbnail ? 3 : (settings.quality == .low ? 2 : 1)
        let detail: Float = settings.quality == .low || pass.isThumbnail ? 0 : (settings.quality == .medium ? 1 : 2)
        let presence = wind.presence, rough = presence * (0.16 + 0.22 * beat.energy + 0.25 * beat.kick) * (1 - 0.85 * wind.hush)
        let r = petals.rings
        return Uniforms(
            view: SIMD4(width, height, unit, stretch),
            place: SIMD4((height - unit) * 0.5, pass.scale, pow(step, 0.36), step),
            state: SIMD4(wind.lamp * 1.45, wind.hush, presence, detail),
            water: SIMD4(Float(beat.angle(0.9)), Float(beat.angle(1.7)), rough, 0),
            tones: tones,
            flash0: flashes[0], flash1: flashes[1], flash2: flashes[2], flash3: flashes[3],
            flash4: flashes[4], flash5: flashes[5], flash6: flashes[6], flash7: flashes[7],
            ring0: r[0], ring1: r[1], ring2: r[2], ring3: r[3], ring4: r[4], ring5: r[5],
            ring6: r[6], ring7: r[7], ring8: r[8], ring9: r[9], ring10: r[10], ring11: r[11])
    }
}
