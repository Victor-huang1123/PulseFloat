import Metal
import PulseFloatCore
import simd

/// 雪夜：掛滿燈串的雪地森林（Metal）。
///
/// 不動的場景（天空、雪坡、冷杉、小木屋、聖誕樹）在尺寸改變時由 `SnowBake` 畫一次；每幀只算光：
/// `SnowLights` 排出所有的燈，畫進半解析度的光貼圖模糊後照亮雪與枝葉，再疊上燈的本體與 shader 裡解析計算的雪。
@MainActor
final class SnowTheme: GPUTheme {
    private let context: GPUContext
    private let bake: SnowBake
    private let glow: GlowPass
    private let ring: GPURing
    private var settings = SceneSettings()
    private var colors = SnowColors(.glacier)
    private var beat = BeatField()
    private(set) var motion = SnowMotion()
    private(set) var layout = SnowLayout(width: 402)
    private var lights = SnowLights()
    private var warm = false
    /// 只在聖誕節存在；平常是 nil，畫面與成本完全不變。
    private(set) var season: SnowSeason?
    private var calm = false
    private var forest: (any MTLBuffer)?
    private var lightTexture: (any MTLTexture)?, poolTexture: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        bake = SnowBake(context: context)
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "snow lights")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest && season?.isAtRest != false }

    func setOccasion(_ occasion: Occasion?, calm: Bool) {
        self.calm = calm
        if occasion != .christmas { season = nil } else if season == nil { season = SnowSeason(context: context) }
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = SnowColors(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
        season?.update(beat: beat, calm: calm)
    }

    func encode(_ pass: GPUPass) {
        // 比例接近方形的視窗以寬度決定大小，上下多出來的部分是透明的。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(0.01, min(height / SnowLayout.height, width / (SnowLayout.height * 1.7)))
        if abs(width / unit - layout.width) > 0.01 || forest == nil {
            layout = SnowLayout(width: width / unit)
            forest = context.device.makeBuffer(bytes: layout.forest, length: layout.forest.count * MemoryLayout<SnowLayout.ForestBulb>.stride, options: .storageModeShared)
        }
        let quality = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        let amount = settings.effects.amount
        lights.fill(layout: layout, motion: motion, beat: beat, colors: colors, amount: amount, detail: pass.isThumbnail ? 0 : quality + 1)
        let view = makeView(pass, unit: unit, quality: quality)
        bake.prepare(pass, layout: layout, view: view)
        prepareTextures(pass, quality: quality)
        guard let scene = bake.scene, let matter = bake.matter, let lightTexture, let poolTexture, let forest, let sprites = ring.upload(lights.sprites) else {
            pass.encoder()?.endEncoding()
            return
        }
        warmUp()
        season?.prepare(layout: layout)
        let bulbs = beat.drop.strength > 0 ? layout.forest.count : 0
        drawLight(pass, to: lightTexture, sprites, 0..<lights.lightEnd, view: view, forest: forest, bulbs: bulbs, matter: matter)
        if let season, !season.isAtRest { drawSeasonLight(pass, to: lightTexture, season.lights(colors: colors, amount: amount), view: view) }
        drawLight(pass, to: poolTexture, sprites, lights.lightEnd..<lights.poolEnd, view: view, forest: forest, bulbs: 0, matter: matter)
        let soft = glow.blur(lightTexture, commandBuffer: pass.commandBuffer, levels: quality == 0 ? 3 : 5, spread: 0.5) ?? lightTexture

        let audio = beat.uniforms(pass, colors: (colors.tones[0], colors.tones[1], colors.tones[2]), effects: settings.effects)
        guard let encoder = pass.encoder(label: "snow") else { return }
        defer { encoder.endEncoding() }
        guard let composite = context.renderPipeline(SnowShaders.source, fragment: "snow_composite_fragment") else { return }
        encoder.setRenderPipelineState(composite)
        encoder.setUniforms(view, index: 0)
        encoder.setUniforms(audio, index: 1)
        encoder.setFragmentTexture(scene, index: 0)
        encoder.setFragmentTexture(matter, index: 1)
        encoder.setFragmentTexture(soft, index: 2)
        encoder.setFragmentTexture(poolTexture, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawWeather(encoder, soft: soft, matter: matter, quality: quality, forest: forest, bulbs: bulbs, sprites: sprites, view: view, audio: audio, thumbnail: pass.isThumbnail)
    }

    /// 只在爆點、大鼓或流星時才用到的 pipeline 也在第一次繪製就建立，大場面的那一幀才不會停頓。
    private func warmUp() {
        guard !warm else { return }
        warm = true
        for vertex in ["snow_forest_vertex", "snow_crystal_vertex", "snow_powder_vertex", "snow_meteor_vertex", "snow_flake_vertex"] { _ = weather(vertex) }
        _ = context.renderPipeline(SnowShaders.source, vertex: "snow_forest_vertex", fragment: "snow_flake_fragment", format: .rgba16Float, blend: .additive)
    }

    private func weather(_ vertex: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(SnowShaders.source, vertex: vertex, fragment: "snow_flake_fragment", blend: .premultiplied)
    }

    // MARK: - 每幀

    private func makeView(_ pass: GPUPass, unit: Float, quality: Int) -> SnowView {
        let amount = settings.effects.amount, radius = SnowMotion.ring(beat), drop = beat.drop
        let aurora = drop.strength * (colors.neutral ? 0.62 : 1) * (0.6 + 0.4 * min(1.25, amount)) * SnowMotion.smooth(0.02, 0.45, drop.age) * (1 - SnowMotion.smooth(1.25, 2.36, drop.age))
        return SnowView(
            frame: SIMD4(layout.width, SnowLayout.height, max(0, Float(pass.height) / unit - SnowLayout.height) / 2, unit),
            hero: layout.hero,
            star: SIMD4(layout.star.x, layout.star.y, lights.starPower(motion: motion, beat: beat, amount: amount), radius),
            cabin: SIMD4(layout.cabin.x, layout.cabin.y, 1.12, lights.windowPower(motion: motion, beat: beat, ring: radius, layout: layout)),
            air: SIMD4(motion.air, motion.density, motion.fall, motion.drift),
            mood: SIMD4(Float(quality), amount, motion.tension, motion.air),
            drop: SIMD4(drop.age, drop.strength * (0.65 + 0.35 * min(1.3, amount)), aurora, Float(motion.smoke)),
            meteor: SIMD4(motion.meteorProgress, motion.meteor.seed, motion.meteor.strength * min(1.2, 0.5 + 0.5 * amount), 0),
            sky: SIMD4(colors.sky, 1), gold: SIMD4(colors.gold, 1),
            tone0: SIMD4(colors.tones[0], colors.neutral ? 0 : 1), tone1: SIMD4(colors.tones[1], 1), tone2: SIMD4(colors.tones[2], 1))
    }

    private func prepareTextures(_ pass: GPUPass, quality: Int) {
        let divide = quality == 0 && pass.scale > 1 ? 4 : 2
        let width = max(1, pass.width / divide), height = max(1, pass.height / divide)
        guard lightTexture?.width != width || lightTexture?.height != height else { return }
        lightTexture = context.texture(width: width, height: height, label: "snow light")
        poolTexture = context.texture(width: max(1, width / 2), height: max(1, height / 2), label: "snow pools")
    }

    private func drawLight(_ pass: GPUPass, to texture: any MTLTexture, _ sprites: any MTLBuffer, _ range: Range<Int>, view: SnowView,
                           forest: any MTLBuffer, bulbs: Int, matter: any MTLTexture) {
        guard let encoder = pass.encoder(to: texture, label: "snow light") else { return }
        defer { encoder.endEncoding() }
        if let pipeline = context.renderPipeline(SnowShaders.source, vertex: "snow_sprite_vertex", fragment: "snow_light_fragment", format: .rgba16Float, blend: .additive) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(view, index: 1)
            encoder.setVertexBuffer(sprites, offset: range.lowerBound * MemoryLayout<SnowLights.Sprite>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
        }
        guard bulbs > 0, let pipeline = context.renderPipeline(SnowShaders.source, vertex: "snow_forest_vertex", fragment: "snow_flake_fragment",
                                                               format: .rgba16Float, blend: .additive) else { return }
        encoder.setRenderPipelineState(pipeline)
        drawForest(encoder, forest, bulbs, spread: 3.4, matter: matter, view: view)
    }

    private func drawSeasonLight(_ pass: GPUPass, to texture: any MTLTexture, _ sprites: [SnowLights.Sprite], view: SnowView) {
        guard !sprites.isEmpty, let encoder = pass.encoder(to: texture, clear: false, label: "snow season light") else { return }
        defer { encoder.endEncoding() }
        guard let pipeline = context.renderPipeline(SnowShaders.source, vertex: "snow_sprite_vertex", fragment: "snow_light_fragment", format: .rgba16Float, blend: .additive) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(view, index: 1)
        sprites.withUnsafeBytes { raw in if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 0) } }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: sprites.count)
    }

    private func drawForest(_ encoder: any MTLRenderCommandEncoder, _ forest: any MTLBuffer, _ count: Int, spread: Float, matter: any MTLTexture, view: SnowView) {
        encoder.setUniforms(view, index: 0)
        encoder.setVertexBuffer(forest, offset: 0, index: 1)
        encoder.setUniforms(spread, index: 2, fragment: false)
        encoder.setVertexTexture(matter, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private func drawWeather(_ encoder: any MTLRenderCommandEncoder, soft: any MTLTexture, matter: any MTLTexture, quality: Int, forest: any MTLBuffer, bulbs: Int,
                             sprites: any MTLBuffer, view: SnowView, audio: GPUAudio, thumbnail: Bool) {
        season?.drawGifts(encoder, soft: soft, view: view, audio: audio)
        if motion.meteor.strength > 0, let meteor = weather("snow_meteor_vertex") {
            encoder.setRenderPipelineState(meteor)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if bulbs > 0, let lamps = weather("snow_forest_vertex") {
            encoder.setRenderPipelineState(lamps)
            drawForest(encoder, forest, bulbs, spread: 1, matter: matter, view: view)
        }
        if let body = context.renderPipeline(SnowShaders.source, vertex: "snow_sprite_vertex", fragment: "snow_sprite_fragment", blend: .premultiplied) {
            encoder.setRenderPipelineState(body)
            encoder.setUniforms(view, index: 1, fragment: false)
            encoder.setVertexBuffer(sprites, offset: lights.poolEnd * MemoryLayout<SnowLights.Sprite>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lights.sprites.count - lights.poolEnd)
        }
        season?.drawFlight(encoder, matter: matter, view: view, audio: audio, quality: thumbnail ? 0 : quality)
        encoder.setUniforms(view, index: 0)
        encoder.setVertexTexture(soft, index: 0)
        encoder.setVertexTexture(matter, index: 1)
        if !beat.kicks.isEmpty, !thumbnail, let powder = weather("snow_powder_vertex") {
            let grains: Int32 = switch quality { case 0: 64; case 1: 150; default: 320 }
            encoder.setRenderPipelineState(powder)
            encoder.setUniforms(audio, index: 1, fragment: false)
            encoder.setUniforms(grains, index: 2, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: beat.kicks.slots.count * Int(grains))
        }
        if motion.air > 0, let flakes = weather("snow_flake_vertex") {
            encoder.setRenderPipelineState(flakes)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: thumbnail ? 50 : quality == 0 ? 120 : quality == 1 ? 300 : 600)
        }
        if beat.drop.strength > 0, let crystals = weather("snow_crystal_vertex") {
            encoder.setRenderPipelineState(crystals)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quality == 0 ? 14 : 30)
        }
    }
}
