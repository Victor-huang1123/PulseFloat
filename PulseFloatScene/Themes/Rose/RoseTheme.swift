import Foundation
import Metal
import PulseFloatCore
import simd

/// 彩繪花窗：哥德式玫瑰窗，頻段點亮一片片玻璃（Metal）。
@MainActor
final class RoseTheme: GPUTheme {
    /// 與 MSL 的 `RoseFrame` 逐位元相同；欄位說明在 `RoseShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, state, light, stone, drift, sky, more: SIMD4<Float>
    }

    private struct Shard: BitwiseCopyable {
        var place, path: SIMD4<Float>
    }

    /// 窗櫺的圖只和尺寸有關。
    private struct BakeKey: Equatable {
        var width, height: Int
        var scale: Float
    }

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = RoseMotion()
    private var tones = RoseTones(.glacier)

    private var maps: [any MTLTexture] = []
    private var bakeKey: BakeKey?
    private var glow: (any MTLTexture)?
    private var shafts: (any MTLTexture)?
    private let lightRing: GPURing
    private var toneBuffer: (any MTLBuffer)?
    private var shardBuffer: (any MTLBuffer)?
    private var stars = [SIMD4<Float>](repeating: .zero, count: 6)

    init(context: GPUContext) {
        self.context = context
        lightRing = GPURing(device: context.device, label: "rose lights")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        if settings.palette != self.settings.palette { toneBuffer = nil }
        self.settings = settings
        tones = RoseTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, values: frame.values, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        guard prepare(pass), let lights = lightRing.upload(motion.lights), let toneBuffer, let glow, let shafts else {
            pass.encoder(label: "rose")?.endEncoding()
            return
        }
        let uniforms = makeUniforms(pass), format = pass.target.pixelFormat, source = RoseShaders.source
        pass.fullscreen(context.renderPipeline(source, fragment: "rose_light", format: glow.pixelFormat), to: glow, label: "rose light") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(lights, offset: 0, index: 1)
            encoder.setFragmentBuffer(toneBuffer, offset: 0, index: 2)
            encoder.setFragmentTexture(maps[0], index: 0)
        }
        if glow.mipmapLevelCount > 1, let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: glow)
            blit.endEncoding()
        }
        pass.fullscreen(context.renderPipeline(source, fragment: "rose_shafts", format: shafts.pixelFormat), to: shafts, label: "rose shafts") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(glow, index: 0)
        }
        guard let scene = context.renderPipeline(source, fragment: "rose_scene", format: format),
              let encoder = pass.encoder(label: "rose") else { return }
        encoder.setRenderPipelineState(scene)
        encoder.setUniforms(uniforms, index: 0)
        encoder.setFragmentBuffer(lights, offset: 0, index: 1)
        encoder.setFragmentBuffer(toneBuffer, offset: 0, index: 2)
        encoder.setFragmentTexture(maps[0], index: 0)
        encoder.setFragmentTexture(maps[1], index: 1)
        encoder.setFragmentTexture(glow, index: 2)
        encoder.setFragmentTexture(shafts, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawShards(encoder, lights: lights, format: format)
        if !pass.isThumbnail { drawSparks(encoder, pass: pass, shafts: shafts, format: format) }
        encoder.endEncoding()
    }

    private func drawShards(_ encoder: any MTLRenderCommandEncoder, lights: any MTLBuffer, format: MTLPixelFormat) {
        guard motion.isFlying, let shardBuffer, let pipeline = context.renderPipeline(
            RoseShaders.source, vertex: "rose_shard_vertex", fragment: "rose_shard", format: format, blend: .premultiplied) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(lights, offset: 0, index: 1)
        encoder.setVertexBuffer(shardBuffer, offset: 0, index: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: RoseLayout.pieces.count)
    }

    private func drawSparks(_ encoder: any MTLRenderCommandEncoder, pass: GPUPass, shafts: any MTLTexture, format: MTLPixelFormat) {
        if motion.live > 0, settings.quality != .low, let pipeline = context.renderPipeline(
            RoseShaders.source, vertex: "rose_dust_vertex", fragment: "rose_spark", format: format, blend: .premultiplied) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(beat.uniforms(pass, colors: (tones.light, tones.light, tones.light), effects: settings.effects), index: 1, fragment: false)
            encoder.setVertexTexture(shafts, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: settings.quality == .high ? 150 : 80)
        }
        guard updateStars(), let pipeline = context.renderPipeline(
            RoseShaders.source, vertex: "rose_star_vertex", fragment: "rose_spark", format: format, blend: .premultiplied) else { return }
        encoder.setRenderPipelineState(pipeline)
        stars.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 1) }
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: stars.count)
    }

    /// 每一下夠重的小鼓一顆星；沒有任何一顆時回傳 false。
    private func updateStars() -> Bool {
        let snaps = beat.snaps.slots
        var index = 0, visible = false
        while index < stars.count {
            stars[index] = .zero
            if index < snaps.count, snaps[index].strength > 0.45 {
                let snap = snaps[index], piece = RoseLayout.pieces[RoseMotion.facet(snap.seed, 0)]
                let power = snap.strength * snap.strength * exp(-snap.age / 0.09) * settings.effects.amount
                if power > 0.01, motion.lights[piece.id].y == 0 {
                    stars[index] = SIMD4(piece.center.x, piece.center.y, min(1.4, power), 0.25 + 0.5 * snap.age)
                    visible = true
                }
            }
            index += 1
        }
        return visible
    }

    // MARK: - 預先計算

    private func viewVector(_ pass: GPUPass) -> SIMD4<Float> {
        let width = Float(pass.width), height = Float(pass.height)
        return SIMD4(width, height, max(1, min(height, width / RoseLayout.aspect)), pass.scale)
    }

    private func prepare(_ pass: GPUPass) -> Bool {
        if toneBuffer == nil {
            var values = [SIMD4<Float>](repeating: .zero, count: RoseLayout.idCount)
            for piece in RoseLayout.pieces {
                let tone = tones.glass[piece.role]
                // 同一種顏色的每一片仍有深淺：手工吹製的玻璃厚薄不一。
                values[piece.id] = SIMD4(tone * (0.72 + 0.56 * RoseLayout.hash(piece.id, 9)), piece.seed)
            }
            toneBuffer = context.device.makeBuffer(bytes: values, length: values.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        }
        if shardBuffer == nil {
            let values = RoseLayout.pieces.map { piece in
                Shard(place: SIMD4(piece.center.x, piece.center.y, piece.radius, Float(piece.id)),
                      path: SIMD4(piece.target.x, piece.target.y, piece.depth, piece.seed))
            }
            shardBuffer = context.device.makeBuffer(bytes: values, length: values.count * MemoryLayout<Shard>.stride, options: .storageModeShared)
        }
        let divisor = settings.quality == .low ? 4 : 2
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if glow?.width != width || glow?.height != height {
            glow = context.texture(width: width, height: height, mipmapped: true, label: "rose glow")
            shafts = context.texture(width: width, height: height, label: "rose shafts")
        }
        return bake(pass)
    }

    private func bake(_ pass: GPUPass) -> Bool {
        let key = BakeKey(width: pass.width, height: pass.height, scale: pass.scale)
        guard key != bakeKey else { return true }
        bakeKey = nil
        if maps.count != 2 || maps[0].width != pass.width || maps[0].height != pass.height {
            maps.removeAll()
            guard let shape = context.texture(width: pass.width, height: pass.height, label: "rose shape"),
                  let surface = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "rose surface") else { return false }
            maps = [shape, surface]
        }
        guard let pipeline = context.renderPipeline(RoseShaders.source, fragment: "rose_bake", format: maps[0].pixelFormat, extraFormats: [maps[1].pixelFormat])
        else { return false }
        let descriptor = MTLRenderPassDescriptor()
        var index = 0
        while index < 2 {
            descriptor.colorAttachments[index].texture = maps[index]
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
            index += 1
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        encoder.label = "rose bake"
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(viewVector(pass), index: 0, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        bakeKey = key
        return true
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let samples: Float = settings.quality == .low ? 14 : (settings.quality == .medium ? 28 : 44)
        let detail: Float = settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        let live = motion.live
        return Uniforms(
            view: viewVector(pass),
            state: SIMD4(live, motion.white, motion.shaft, pass.isThumbnail ? 1 : 0),
            light: SIMD4(tones.light, pass.isThumbnail ? 10 : samples),
            stone: SIMD4(tones.stone, beat.tension),
            drift: live > 0 ? live * SIMD4(beat.wave(0.19), beat.wave(0.19, .pi / 2), beat.wave(0.13, 1), beat.wave(0.11, 2.4)) : .zero,
            sky: SIMD4(tones.glass[3], 0),
            more: SIMD4(settings.effects.amount, beat.drop.age, beat.snap, detail))
    }
}
