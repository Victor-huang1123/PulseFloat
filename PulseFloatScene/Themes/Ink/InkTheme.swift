import Metal
import PulseFloatCore
import simd

/// 水墨山水：攤開的手卷，山稜是頻譜（越遠是越早之前的），大鼓是落在紙上暈開的墨，同時推開山間的霧；
/// 小鼓驚起飛鳥或甩出飛白，hi-hat 是水面的雨點。
///
/// 紙、木軸、噪聲與墨暈開的順序只在需要時烘焙一次；每幀只有一個全畫面 fragment 與幾十個小圖形。
@MainActor
final class InkTheme: GPUTheme {
    /// 與 MSL 的 `InkUniforms` 逐位元相同；欄位說明見 `InkBakeShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view = SIMD4<Float>.zero, sheet = SIMD4<Float>.zero, clock = SIMD4<Float>.zero, beat = SIMD4<Float>.zero, boat = SIMD4<Float>.zero
        var paper = SIMD4<Float>.zero, ink = SIMD4<Float>.zero, mist = SIMD4<Float>.zero, disc = SIMD4<Float>.zero, border = SIMD4<Float>.zero
        var mineral0 = SIMD4<Float>.zero, mineral1 = SIMD4<Float>.zero, mineral2 = SIMD4<Float>.zero
        var gust0 = SIMD4<Float>.zero, gust1 = SIMD4<Float>.zero, gust2 = SIMD4<Float>.zero, gust3 = SIMD4<Float>.zero, gust4 = SIMD4<Float>.zero, gust5 = SIMD4<Float>.zero
        var ring0 = SIMD4<Float>.zero, ring1 = SIMD4<Float>.zero, ring2 = SIMD4<Float>.zero, ring3 = SIMD4<Float>.zero
        var ring4 = SIMD4<Float>.zero, ring5 = SIMD4<Float>.zero, ring6 = SIMD4<Float>.zero, ring7 = SIMD4<Float>.zero
        var bloom0 = InkMarks.Bloom(), bloom1 = InkMarks.Bloom(), bloom2 = InkMarks.Bloom(), bloom3 = InkMarks.Bloom(), bloom4 = InkMarks.Bloom()
        var veil = SIMD4<Float>.zero, path = SIMD4<Float>.zero
    }

    private struct SheetKey: Equatable {
        var width = 0, height = 0
        var scale: Float = 0
        var pigments: InkPigments
    }

    private let context: GPUContext
    private let ridgeRing: GPURing
    private let spriteRing: GPURing
    private let splashRing: GPURing
    private let craneRing: GPURing
    private var settings = SceneSettings()
    private var pigments = InkPigments(.aurora)
    private var beat = BeatField()
    private var ridges = InkRidges()
    private var marks = InkMarks()
    /// 張力（低通過）；爆點時停在當下的值，等山重新染好才歸零。
    private var gate: Float = 0
    private var splashes: [InkMarks.Sprite] = []
    private var cranes: [InkDrop.Crane] = []

    private var noise: (any MTLTexture)?
    private var arrival: (any MTLTexture)?
    private var art: (any MTLTexture)?
    private var paper: (any MTLTexture)?
    private var frame: (any MTLTexture)?
    private var sheetKey: SheetKey?

    init(context: GPUContext) {
        self.context = context
        ridgeRing = GPURing(device: context.device, label: "ink ridges")
        spriteRing = GPURing(device: context.device, label: "ink sprites")
        splashRing = GPURing(device: context.device, label: "ink splashes")
        craneRing = GPURing(device: context.device, label: "ink cranes")
        splashes.reserveCapacity(InkDrop.mostSplashes)
        cranes.reserveCapacity(InkDrop.mostCranes)
    }

    var ownsDrop: Bool { true }
    var isAtRest: Bool { beat.isAtRest && gate == 0 && beat.activity == 0 && ridges.isAtRest && marks.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        pigments = InkPigments(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        if beat.drop.strength > 0 {
            if beat.drop.age > 2.1 { gate = 0 }
        } else {
            gate = approach(gate, beat.tension, dt: beat.dt, attack: 0.30, release: 0.45, snap: 0.004)
        }
        ridges.update(beat: beat, values: frame.values, amount: settings.effects.amount)
        marks.update(beat: beat, ridges: ridges, amount: settings.effects.amount)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let uniforms = makeUniforms(pass)
        prepareMaterials(pass)
        prepareSheet(pass, uniforms)
        guard let noise, let arrival, let art, let paper, let frame, let heights = ridgeRing.upload(ridges.heights),
              let scene = context.renderPipeline(InkShaders.source, fragment: gate > 0 || beat.drop.strength > 0 ? "ink_drop_scene" : "ink_scene"),
              let encoder = pass.encoder(label: "ink scene") else {
            pass.encoder(label: "ink clear")?.endEncoding()
            return
        }
        encoder.setRenderPipelineState(scene)
        encoder.setUniforms(uniforms, index: 0)
        encoder.setFragmentBuffer(heights, offset: 0, index: 1)
        encoder.setFragmentTexture(paper, index: 0)
        encoder.setFragmentTexture(frame, index: 1)
        encoder.setFragmentTexture(noise, index: 2)
        encoder.setFragmentTexture(arrival, index: 3)
        encoder.setFragmentTexture(art, index: 4)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if !pass.isThumbnail, let sprites = spriteRing.upload(marks.sprites),
           let sprite = context.renderPipeline(InkShaders.source, vertex: "ink_sprite_vertex", fragment: "ink_sprite_fragment", blend: .premultiplied) {
            encoder.setRenderPipelineState(sprite)
            encoder.setVertexBuffer(sprites, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: marks.sprites.count)
        }
        if beat.drop.strength > 0, !pass.isThumbnail { drawDrop(encoder, uniforms) }
        encoder.endEncoding()
    }

    /// 甩出的墨點與鶴群。
    private func drawDrop(_ encoder: any MTLRenderCommandEncoder, _ uniforms: Uniforms) {
        let drop = InkDrop(beat.drop), amount = settings.effects.amount
        drop.splashes(into: &splashes, aspect: uniforms.sheet.z / uniforms.sheet.w, amount: amount)
        drop.cranes(into: &cranes, amount: amount)
        if let sprites = splashRing.upload(splashes),
           let sprite = context.renderPipeline(InkShaders.source, vertex: "ink_sprite_vertex", fragment: "ink_sprite_fragment", blend: .premultiplied) {
            encoder.setRenderPipelineState(sprite)
            encoder.setVertexBuffer(sprites, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: splashes.count)
        }
        if let flock = craneRing.upload(cranes),
           let crane = context.renderPipeline(InkShaders.source, vertex: "ink_crane_vertex", fragment: "ink_crane_fragment", blend: .premultiplied) {
            encoder.setRenderPipelineState(crane)
            encoder.setVertexBuffer(flock, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 26, instanceCount: cranes.count * 3)
        }
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let width = Float(pass.width), height = Float(pass.height), scale = pass.scale
        // 紙邊、木軸的粗細隨視窗長大，但大視窗不會變得笨重。
        let zoom = min(1.5, max(0.02, min(pass.size.y / 155, pass.size.x / 300)))
        let s = scale * zoom, left = 25 * s, top = 11 * s
        var u = Uniforms()
        u.view = SIMD4(width, height, scale, zoom)
        u.sheet = SIMD4(left, top, max(1, width - left * 2), max(1, height - top * 2))
        let quality: Float = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        u.clock = SIMD4(Float(beat.time), beat.activity, quality, pigments.isIndigo ? 1 : 0)
        u.beat = SIMD4(beat.kick * settings.effects.amount, beat.snap, beat.bass, beat.energy)
        let drift = beat.wave(0.11) * 0.035
        u.boat = SIMD4(0.545 + drift, 0.828, marks.boat.x * 0.22, marks.boat.y * 0.55)
        u.paper = SIMD4(pigments.paper, 1)
        u.ink = SIMD4(pigments.ink, 1)
        u.mist = SIMD4(pigments.mist, 1)
        u.disc = SIMD4(pigments.disc, 1)
        u.border = SIMD4(pigments.border, 1)
        u.mineral0 = SIMD4(pigments.mineral.0, 1)
        u.mineral1 = SIMD4(pigments.mineral.1, 1)
        u.mineral2 = SIMD4(pigments.mineral.2, 1)
        let gusts = marks.gusts, rings = marks.rings, blooms = marks.blooms
        (u.gust0, u.gust1, u.gust2, u.gust3, u.gust4, u.gust5) = (gusts[0], gusts[1], gusts[2], gusts[3], gusts[4], gusts[5])
        (u.ring0, u.ring1, u.ring2, u.ring3) = (rings[0], rings[1], rings[2], rings[3])
        (u.ring4, u.ring5, u.ring6, u.ring7) = (rings[4], rings[5], rings[6], rings[7])
        (u.bloom0, u.bloom1, u.bloom2, u.bloom3, u.bloom4) = (blooms[0], blooms[1], blooms[2], blooms[3], blooms[4])
        u.veil = SIMD4(gate, beat.drop.age, beat.drop.strength, beat.drop.seed)
        u.path = InkDrop(beat.drop).path
        return u
    }

    // MARK: - 烘焙

    /// 與尺寸、配色無關的材料：噪聲、墨暈開的順序、筆墨圖集。
    private func prepareMaterials(_ pass: GPUPass) {
        guard noise == nil else { return }
        art = InkArt.makeTexture(context)
        let made = context.texture(width: 512, height: 512, format: .rgba16Float, mipmapped: true, label: "ink noise")
        pass.fullscreen(context.renderPipeline(InkShaders.source, fragment: "ink_noise", format: .rgba16Float), to: made, label: "ink noise") { _ in }
        if let made, let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: made)
            blit.endEncoding()
        }
        noise = made
        arrival = growBlooms(pass)
    }

    /// 四種墨漬：在每格阻力不同的紙上算出墨到達的先後（反覆鬆弛的最短時間）。
    private func growBlooms(_ pass: GPUPass) -> (any MTLTexture)? {
        let side = 512, usage: MTLTextureUsage = [.shaderRead, .shaderWrite]
        guard let a = context.texture(width: side, height: side, format: .r32Float, usage: usage, label: "ink bloom a"),
              let b = context.texture(width: side, height: side, format: .r32Float, usage: usage, label: "ink bloom b"),
              let cost = context.texture(width: side, height: side, format: .r32Float, usage: usage, label: "ink bloom cost"),
              let result = context.texture(width: side, height: side, format: .r16Float, label: "ink bloom"),
              let seed = context.computePipeline(InkShaders.source, "ink_bloom_seed"),
              let relax = context.computePipeline(InkShaders.source, "ink_bloom_relax"),
              let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return nil }
        let grid = MTLSize(width: side, height: side, depth: 1), group = MTLSize(width: 16, height: 16, depth: 1)
        encoder.label = "ink bloom"
        encoder.setComputePipelineState(seed)
        encoder.setTexture(a, index: 0)
        encoder.setTexture(cost, index: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
        encoder.setComputePipelineState(relax)
        var step = 0
        while step < 210 {
            encoder.setTexture(step % 2 == 0 ? a : b, index: 0)
            encoder.setTexture(step % 2 == 0 ? b : a, index: 2)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
            step += 1
        }
        encoder.endEncoding()
        pass.fullscreen(context.renderPipeline(InkShaders.source, fragment: "ink_bloom_finish", format: .r16Float), to: result, label: "ink bloom finish") {
            $0.setFragmentTexture(a, index: 0)
            $0.setFragmentTexture(cost, index: 1)
        }
        return result
    }

    /// 紙與木軸：尺寸或配色改變時重畫。
    private func prepareSheet(_ pass: GPUPass, _ uniforms: Uniforms) {
        let key = SheetKey(width: pass.width, height: pass.height, scale: pass.scale, pigments: pigments)
        guard key != sheetKey, let noise else { return }
        if paper?.width != pass.width || paper?.height != pass.height {
            paper = context.texture(width: pass.width, height: pass.height, format: .rgba16Float, label: "ink paper")
            frame = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "ink frame")
        }
        pass.fullscreen(context.renderPipeline(InkShaders.source, fragment: "ink_paper", format: .rgba16Float), to: paper, label: "ink paper") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(noise, index: 0)
        }
        pass.fullscreen(context.renderPipeline(InkShaders.source, fragment: "ink_frame", format: .rgba8Unorm), to: frame, label: "ink frame") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
        }
        sheetKey = key
    }
}
