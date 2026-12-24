import Metal
import PulseFloatCore
import simd

/// 天燈：山谷裡放天燈，前排每一盞的高度是一段頻率；爆點時整個山谷同時放手（Metal）。
@MainActor
final class LanternTheme: GPUTheme {
    /// 與 MSL 的 `LanternFrame` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var view, camera, fire, drop, clock, sparkle: SIMD4<Float>
        var tones: LanternTones
    }

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var row = LanternRow()
    private var tones = LanternTones(.glacier)
    private var aspect: Float = 2.594
    /// 最近一下高頻打擊的亂數：河面碎光的位置。
    private var glint: Float = 0
    private var pointer = PointerField()
    private var touch: LanternTouch?

    private let rowRing: GPURing
    private let glowPass: GlowPass
    private var glyphs: (any MTLTexture)?
    private var heights: (any MTLTexture)?
    private var town: (any MTLTexture)?
    private var bright: (any MTLTexture)?

    /// 山谷開口的 x（畫面高 = 1，中央為 0）。
    private static let vanish: Float = 0.34

    init(context: GPUContext) {
        self.context = context
        rowRing = GPURing(device: context.device, label: "lantern row")
        glowPass = GlowPass(context: context)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    var isAtRest: Bool { touch == nil && beat.isAtRest && row.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = LanternTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        if let hit = beat.snapHit { glint = hit.seed }
        row.update(beat: beat, values: frame.values, amount: settings.effects.amount, aspect: aspect)
        react(dt: beat.dt)
    }

    private func react(dt: Float) {
        guard touch != nil || !pointer.isIdle else { return }
        var hand = touch ?? LanternTouch(row: row)
        touch = nil
        let story = max(beat.tension, beat.drop.strength > 0 ? max(0, 1.3 - beat.drop.age / 2) : 0)
        hand.update(pointer, row: row, aspect: aspect, loud: row.presence, weight: 1 - 0.6 * min(1, story * 1.5), dt: dt)
        if hand.isActive { touch = hand }
    }

    // MARK: - 繪圖

    func encode(_ pass: GPUPass) {
        aspect = min(12, max(0.4, Float(pass.width) / Float(max(1, pass.height))))
        row.fit(aspect: aspect, thumbnail: pass.isThumbnail)
        let rise = rise, uniforms = makeUniforms(pass)
        row.arrange(beat: beat, aspect: aspect, lift: rise, vanish: Self.vanish, thumbnail: pass.isThumbnail)
        touch?.arrange(row, aspect: aspect, vanish: Self.vanish)
        let lit = touch?.lights.count ?? row.lights.count, blown = touch == nil ? "" : "_touch"
        guard prepare(pass), let glyphs, let heights, let town, let bright, let lights = rowRing.upload(touch?.lights ?? row.lights) else {
            pass.encoder(label: "lantern")?.endEncoding()
            return
        }
        let flying = beat.drop.strength > 0
        // 光暈的來源：同樣的燈畫在四分之一大小的貼圖上，模糊後同時照亮山坡、霧與河。
        if let encoder = pass.encoder(to: bright, label: "lantern light") {
            encoder.setUniforms(uniforms, index: 0)
            encoder.setVertexBuffer(lights, offset: 0, index: 1)
            bindDraught(encoder)
            drawLanterns(encoder, "lantern_drift\(blown)_vertex", "lantern_glow", count: drifting(pass), format: bright.pixelFormat)
            if flying {
                drawLanterns(encoder, "lantern_sea_vertex", "lantern_glow", count: Int(uniforms.drop.w), format: bright.pixelFormat)
                drawLanterns(encoder, "lantern_pass_vertex", "lantern_glow", count: 10, format: bright.pixelFormat)
            }
            drawLanterns(encoder, "lantern_vertex", "lantern_glow", count: lit, format: bright.pixelFormat)
            encoder.endEncoding()
        }
        let levels = pass.isThumbnail ? 3 : (settings.quality == .low ? 4 : 5)
        let glow = glowPass.blur(bright, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.72) ?? bright

        guard let encoder = pass.encoder(label: "lantern") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setVertexBuffer(lights, offset: 0, index: 1)
        bindDraught(encoder)
        fill(encoder, "lantern_valley", blend: .none, textures: [heights, town, glow])
        encoder.setFragmentTexture(glyphs, index: 0)
        encoder.setFragmentTexture(glow, index: 1)
        drawLanterns(encoder, "lantern_drift\(blown)_vertex", "lantern_paper", count: drifting(pass))
        if settings.quality == .high, !pass.isThumbnail { drawLanterns(encoder, "lantern_drift_mirror\(blown)_vertex", "lantern_paper", count: drifting(pass)) }
        drawLanterns(encoder, "lantern_mirror_vertex", "lantern_mirror", count: lit)
        encoder.setFragmentTexture(heights, index: 0)
        drawLanterns(encoder, "lantern_bank_vertex", "lantern_bank", count: 1)
        encoder.setFragmentTexture(glyphs, index: 0)
        if flying { drawLanterns(encoder, "lantern_sea_vertex", "lantern_paper", count: Int(uniforms.drop.w)) }
        drawLanterns(encoder, "lantern_vertex", "lantern_paper", count: lit)
        if flying { drawLanterns(encoder, "lantern_pass_vertex", "lantern_paper", count: 10) }
        if !pass.isThumbnail, !beat.snaps.isEmpty {
            encoder.setUniforms(beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects), index: 1, fragment: false)
            drawLanterns(encoder, "lantern_spark_vertex", "lantern_spark", count: 44 * 6)
        }
        fill(encoder, "lantern_bloom", blend: .premultiplied, textures: [glow])
        fill(encoder, "lantern_edge", blend: .mask, textures: [])
        encoder.endEncoding()
    }

    private func bindDraught(_ encoder: any MTLRenderCommandEncoder) {
        touch?.draught.withUnsafeBytes { raw in
            if let start = raw.baseAddress { encoder.setVertexBytes(start, length: raw.count, index: 2) }
        }
    }

    private func drawLanterns(_ encoder: any MTLRenderCommandEncoder, _ vertex: String, _ fragment: String, count: Int,
                              format: MTLPixelFormat = .bgra8Unorm) {
        guard count > 0, let pipeline = context.renderPipeline(LanternShaders.source, vertex: vertex, fragment: fragment, format: format, blend: .premultiplied)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private func fill(_ encoder: any MTLRenderCommandEncoder, _ fragment: String, blend: GPUContext.Blend, textures: [any MTLTexture]) {
        guard let pipeline = context.renderPipeline(LanternShaders.source, fragment: fragment, blend: blend) else { return }
        encoder.setRenderPipelineState(pipeline)
        var index = 0
        while index < textures.count { encoder.setFragmentTexture(textures[index], index: index); index += 1 }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func drifting(_ pass: GPUPass) -> Int {
        if pass.isThumbnail { return 24 }
        return switch settings.quality { case .low: 90; case .medium: 220; case .high: 420 }
    }

    // MARK: - 預先計算

    private func prepare(_ pass: GPUPass) -> Bool {
        if glyphs == nil { glyphs = LanternGlyphs.atlas(pass) }
        if heights == nil { heights = bake(pass, "lantern_heights", width: 2560, height: 2, format: .rgba16Float, mipmapped: false) }
        if town == nil { town = bake(pass, "lantern_town", width: 4096, height: 128, format: .rgba8Unorm, mipmapped: true) }
        let divisor = settings.quality == .low && !pass.isThumbnail ? 6 : (pass.isThumbnail ? 2 : 4)
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if bright?.width != width || bright?.height != height { bright = context.texture(width: width, height: height, label: "lantern light") }
        return true
    }

    private func bake(_ pass: GPUPass, _ fragment: String, width: Int, height: Int, format: MTLPixelFormat, mipmapped: Bool) -> (any MTLTexture)? {
        guard let made = context.texture(width: width, height: height, format: format, mipmapped: mipmapped, label: fragment) else { return nil }
        pass.fullscreen(context.renderPipeline(LanternShaders.source, fragment: fragment, format: format), to: made, label: fragment) { encoder in
            encoder.setUniforms(Self.vanish, index: 0, vertex: false)
        }
        if mipmapped, let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: made)
            blit.endEncoding()
        }
        return made
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let amount = settings.effects.amount, detail: Float, sea: Float
        switch settings.quality {
        case .low: (detail, sea) = (pass.isThumbnail ? 0 : 1, 900)
        case .medium: (detail, sea) = (pass.isThumbnail ? 0 : 1, 2400)
        case .high: (detail, sea) = (pass.isThumbnail ? 0 : 2, 5200)
        }
        let age = beat.drop.strength > 0 ? beat.drop.age : -1
        // 大鼓時鏡頭的光暈張開；爆點的前半段燈已經夠亮，反而要收一點。
        var bloom = 0.62 + 0.30 * beat.kick * amount * (age >= 0 ? glide(1.4, 2.3, age) : 1)
        var lift: Float = 0, moon: Float = 0, flash = 0.26 * beat.kick * beat.kick * amount * (1 - row.hush)
        if age >= 0 {
            // 升到燈海裡；燈往月亮聚的時候鏡頭往下看，山谷與河回到畫面下緣。
            lift = 1.28 * glide(0.06, 0.72, age) - 1.23 * glide(0.72, 1.20, age) - 0.05 * glide(1.56, 2.34, age)
            moon = glide(0.92, 1.28, age) * (1 - glide(1.44, 1.80, age))
            bloom -= 0.24 * exp(-age / 0.15) * (1 - glide(1, 2, age))
            flash += 1.15 * exp(-age / 0.28) * (1 - glide(0.6, 1.2, age))
        }
        // 燈海的光暈：在地面時很擠，散開之後才放亮。
        var tones = tones
        tones.moon.w = 0.28 + 0.47 * glide(0.05, 0.5, age) + 0.55 * glide(0.95, 1.25, age) * (1 - 0.35 * glide(1.5, 1.8, age))
        return Uniforms(
            view: SIMD4(Float(pass.width), Float(pass.height), aspect, 1 / Float(max(1, pass.height))),
            camera: SIMD4(lift, Self.vanish, detail, bloom),
            fire: SIMD4(row.glow + 0.35 * beat.kick * amount, row.hush, row.presence, flash),
            drop: SIMD4(age, moon, beat.kick * amount, pass.isThumbnail ? 260 : sea),
            clock: SIMD4(Float(beat.angle(0.085)), Float(beat.angle(0.75)), Float(beat.angle(1.15)), Float(beat.angle(0.9))),
            sparkle: SIMD4(min(1, beat.snap * amount), glint, LanternRow.bank + rise * 1.25, 0.715 + lift),
            tones: tones)
    }

    /// 近岸與前排的燈離鏡頭多遠：整段短片都在畫面下方，最後才升回來。
    private var rise: Float {
        let age = beat.drop.strength > 0 ? beat.drop.age : 0
        return 1.28 * (glide(0.06, 0.72, age) - glide(1.56, 2.34, age))
    }

    private func glide(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
}
