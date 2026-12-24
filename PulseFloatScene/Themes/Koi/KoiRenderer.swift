import Metal
import PulseFloatCore
import simd

/// 畫一幀需要的狀態。
struct KoiScene {
    let beat: BeatField
    let tones: KoiTones
    let effects: EffectLevel
    let palette: PaletteID
    /// 完整的水面解析度與細節；低畫質與縮圖關掉。
    let isFine: Bool
    let isRich: Bool
    let live: Float
    /// 兩層焦散的捲動量。
    let scroll: SIMD4<Float>
    let energy, spin, radiance: Float
    let levels: [Float]
    let school: KoiSchool
    let dragon: KoiDragon
    let spray: KoiSpray
    let touch: KoiTouch?

    var hasFront: Bool { !spray.isEmpty || dragon.isFlying || touch?.spray.isEmpty == false }
}

/// 錦鯉池的繪製順序：波動方程式 → 水下（池底、影子、魚）→ 前景（水滴、龍）→ 合成 → 光暈。
@MainActor
final class KoiRenderer {
    /// 每尾魚的向量數，與 MSL 的 KoiFish 相同。
    private static let fishStride = KoiFishState.joints + 6
    private static let source = KoiShaders.source

    private let context: GPUContext
    private let stage: KoiStage
    private let glow: GlowPass
    private let frameRing: GPURing
    private let fishRing: GPURing
    private let bodyRing: GPURing
    private let strandRing: GPURing
    private let markRing: GPURing
    private var frame: [SIMD4<Float>] = []
    /// 最後多一尾：躍出水面的黃金。
    private var fish = [SIMD4<Float>](repeating: .zero, count: fishStride * (KoiBreed.school.count + 1))
    private var marks: [KoiMark] = []
    /// 給 `koi_surface_touch` 的向量。
    private var hand: [SIMD4<Float>] = []

    init(context: GPUContext) {
        self.context = context
        stage = KoiStage(context: context)
        glow = GlowPass(context: context)
        frameRing = GPURing(device: context.device, label: "koi frame")
        fishRing = GPURing(device: context.device, label: "koi fish")
        bodyRing = GPURing(device: context.device, label: "koi body")
        strandRing = GPURing(device: context.device, label: "koi strands")
        markRing = GPURing(device: context.device, label: "koi marks")
        frame.reserveCapacity(40)
        marks.reserveCapacity(KoiSpray.capacity + 8)
        hand.reserveCapacity(KoiTouch.vectorCount)
    }

    func draw(_ scene: KoiScene, water: KoiWater, pass: GPUPass) {
        let world = scene.school.world, hasFront = scene.hasFront
        fillFrame(scene, pass: pass, hasFront: hasFront)
        fillFish(scene)
        guard let frameBuffer = frameRing.upload(frame), let fishBuffer = fishRing.upload(fish) else { return }
        stage.prepare(pass, frame: frameBuffer, world: world, palette: scene.palette, fine: scene.isFine)
        guard let mask = stage.mask, let under = stage.under else { return }
        water.encode(pass, world: world, mask: mask, fine: scene.isFine)
        guard let surface = water.surface else { return }
        drawUnder(to: under, surface: surface, frame: frameBuffer, fish: fishBuffer, leaping: scene.dragon.isFlying, pass: pass)
        if hasFront {
            stage.prepareFront(pass)
            fillMarks(scene)
            drawFront(scene, frame: frameBuffer, fish: fishBuffer, pass: pass)
        }
        let audio = scene.beat.uniforms(pass, colors: Palette(scene.palette).simd, effects: scene.effects)
        pass.fullscreen(context.renderPipeline(Self.source, fragment: scene.touch == nil ? "koi_surface" : "koi_surface_touch"), label: "koi surface") { encoder in
            encoder.setFragmentTexture(under, index: 0)
            encoder.setFragmentTexture(surface, index: 1)
            encoder.setFragmentTexture(stage.flora, index: 2)
            encoder.setFragmentTexture(stage.shore, index: 3)
            encoder.setFragmentTexture(mask, index: 4)
            // 沒有前景時 shader 不會取樣，綁任何一張都可以。
            encoder.setFragmentTexture(hasFront ? stage.front : mask, index: 5)
            encoder.setFragmentBuffer(frameBuffer, offset: 0, index: 0)
            encoder.setUniforms(audio, index: 1, vertex: false)
            if let touch = scene.touch { bind(touch, world: world, to: encoder) }
        }
        if hasFront, let halo = stage.halo, let bloom = glow.blur(halo, commandBuffer: pass.commandBuffer, levels: scene.isRich ? 5 : 4, spread: 0.6, threshold: 0.35) {
            glow.composite(bloom, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.52 + 0.20 * scene.effects.amount, haze: 0.8,
                           edge: 16, scale: pass.scale)
        }
    }

    private func bind(_ touch: KoiTouch, world: SIMD2<Float>, to encoder: any MTLRenderCommandEncoder) {
        touch.fill(&hand, world: world)
        hand.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 2) }
        }
    }

    // MARK: - 資料

    private func fillFrame(_ scene: KoiScene, pass: GPUPass, hasFront: Bool) {
        let world = scene.school.world, beat = scene.beat, tones = scene.tones, amount = scene.effects.amount
        frame.removeAll(keepingCapacity: true)
        frame.append(SIMD4(world.x, world.y, Float(pass.height) / world.y, scene.live))
        frame.append(SIMD4(0.80 + 0.40 * scene.energy, beat.kick * scene.live * amount, beat.snap * scene.live, scene.energy))
        let gate = scene.school.gate
        frame.append(SIMD4(gate.x, gate.y, scene.school.gather * scene.live, scene.spin))
        frame.append(scene.scroll)
        frame.append(SIMD4(scene.isFine ? (scene.isRich ? 2 : 1) : 0, pass.isThumbnail ? 1 : 0, hasFront ? 1 : 0, scene.dragon.presence * (1 - scene.dragon.returned) * scene.radiance))
        let origin = scene.dragon.origin
        frame.append(SIMD4(origin.x, origin.y, beat.drop.age, beat.drop.strength * scene.live * scene.radiance))
        var index = 0
        while index < 12 {
            let isKick = index < 6, pulses = isKick ? beat.kicks : beat.snaps, slot = isKick ? index : index - 6
            if slot < pulses.slots.count, pulses.slots[slot].strength > 0 {
                let pulse = pulses.slots[slot], place = KoiTheme.spot(pulse.seed, isKick: isKick, world: world)
                frame.append(SIMD4(place.x, place.y, pulse.age, pulse.strength * (0.55 + 0.45 * amount)))
            } else {
                frame.append(.zero)
            }
            index += 1
        }
        index = 0
        while index < 32 {
            frame.append(SIMD4(scene.levels[index], scene.levels[index + 1], scene.levels[index + 2], scene.levels[index + 3]))
            index += 4
        }
        frame.append(KoiTones.packed(tones.deep))
        frame.append(KoiTones.packed(tones.shallow))
        frame.append(KoiTones.packed(tones.sky))
        frame.append(KoiTones.packed(tones.glint))
        frame.append(KoiTones.packed(tones.stone))
        frame.append(KoiTones.packed(tones.moss))
        frame.append(KoiTones.packed(tones.lotus))
        frame.append(KoiTones.packed(tones.gold))
    }

    private func fillFish(_ scene: KoiScene) {
        let hero = KoiBreed.hero, dragon = scene.dragon, school = scene.touch?.visitors.fish ?? scene.school.fish
        // 拖動視窗時魚跟著水漂，越靠近水面漂得越遠。
        let drift = (scene.touch?.sway ?? .zero) * 11
        // 躍起的黃金：0.3 秒內升高、放大、融進光裡。
        let age = scene.beat.drop.age, rise = dragon.isFlying ? min(1, age / 0.30) : 0
        var index = 0
        while index <= KoiBreed.school.count {
            let isLeap = index == KoiBreed.school.count, which = isLeap ? hero : index
            let breed = KoiBreed.school[which], base = index * Self.fishStride
            var state = school[which]
            state.position += drift * (1 - 0.5 * breed.depth)
            var alpha: Float = 1, lift: Float = 0, grow: Float = 1, shine: Float = 0
            if which == hero, dragon.isFlying {
                alpha = max(dragon.returned, 1 - scene.radiance)
                shine = 0.55 * (1 - dragon.returned) * scene.radiance
            }
            if isLeap {
                lift = sin(rise * .pi * 0.5)
                grow = 1 + 0.95 * lift
                shine = 0.12 + 0.30 * lift
                alpha = dragon.isFlying ? (1 - KoiFishState.smooth(0.55, 1, rise)) * scene.radiance : 0
            }
            state.spine(breed, length: breed.length * grow, into: &fish, at: base)
            let (body, patch, accent) = scene.tones.fish(breed.pattern)
            let scull = state.scull, at = base + KoiFishState.joints
            fish[at] = SIMD4(breed.length, alpha, lift, breed.depth)
            fish[at + 1] = SIMD4(breed.pattern.rawValue, breed.seed, state.fin + scull, state.fin - scull)
            fish[at + 2] = SIMD4(body, 1)
            fish[at + 3] = SIMD4(patch, 1)
            fish[at + 4] = SIMD4(accent, 1)
            fish[at + 5] = SIMD4(shine, max(-1, min(1, state.bend + (breed.bend - state.bend) * state.pose)), grow, 0.7 + 0.5 * scene.energy)
            index += 1
        }
    }

    private func fillMarks(_ scene: KoiScene) {
        marks.removeAll(keepingCapacity: true)
        let tone = scene.tones.gold, dragon = scene.dragon
        if dragon.isFlying {
            dragon.claws(tone: tone, alpha: scene.radiance, into: &marks)
            marks.append(dragon.headMark(tone: tone, alpha: scene.radiance))
        }
        scene.spray.marks(water: scene.tones.glint, gold: lifted(tone, 0.2), alpha: min(1, scene.live * 1.6), into: &marks)
        scene.touch?.spray.marks(water: scene.tones.glint, gold: tone, alpha: 1, into: &marks)
    }

    // MARK: - 圖層

    private func drawUnder(to under: any MTLTexture, surface: any MTLTexture, frame: any MTLBuffer, fish: any MTLBuffer, leaping: Bool, pass: GPUPass) {
        guard let ground = context.renderPipeline(Self.source, fragment: "koi_under", format: .rgba16Float),
              let shadow = context.renderPipeline(Self.source, vertex: "koi_shadow_vertex", fragment: "koi_shadow_fragment", format: .rgba16Float, blend: .premultiplied),
              let body = context.renderPipeline(Self.source, vertex: "koi_fish_vertex", fragment: "koi_fish_fragment", format: .rgba16Float, blend: .premultiplied),
              let encoder = pass.encoder(to: under, label: "koi under") else { return }
        encoder.setRenderPipelineState(ground)
        encoder.setFragmentTexture(stage.bottom, index: 0)
        encoder.setFragmentTexture(stage.tile, index: 1)
        encoder.setFragmentTexture(surface, index: 2)
        encoder.setFragmentBuffer(frame, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setVertexBuffer(frame, offset: 0, index: 0)
        encoder.setVertexBuffer(fish, offset: 0, index: 1)
        encoder.setFragmentBuffer(fish, offset: 0, index: 1)
        encoder.setFragmentTexture(stage.tile, index: 0)
        encoder.setRenderPipelineState(shadow)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 180, instanceCount: KoiBreed.school.count + (leaping ? 1 : 0))
        encoder.setRenderPipelineState(body)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 180, instanceCount: KoiBreed.school.count)
        encoder.endEncoding()
    }

    private func drawFront(_ scene: KoiScene, frame: any MTLBuffer, fish: any MTLBuffer, pass: GPUPass) {
        guard let front = stage.front, let halo = stage.halo else { return }
        let isFlying = scene.dragon.isFlying
        let bodyPoints = isFlying ? bodyRing.upload(scene.dragon.body) : nil
        let strandPoints = isFlying ? strandRing.upload(scene.dragon.strandsBuffer) : nil
        let marks = markRing.upload(marks)
        func layer(_ target: any MTLTexture) {
            guard let encoder = pass.encoder(to: target, label: "koi front") else { return }
            encoder.setVertexBuffer(frame, offset: 0, index: 0)
            encoder.setFragmentBuffer(frame, offset: 0, index: 0)
            if let bodyPoints, let strandPoints, let marks {
                drawDragon(encoder, scene, body: bodyPoints, strands: strandPoints, marks: marks)
                if let pipeline = context.renderPipeline(Self.source, vertex: "koi_fish_vertex", fragment: "koi_fish_fragment", format: .rgba16Float, blend: .premultiplied) {
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setVertexBuffer(fish, offset: 0, index: 1)
                    encoder.setFragmentBuffer(fish, offset: 0, index: 1)
                    encoder.setFragmentTexture(stage.tile, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 180, instanceCount: 1, baseInstance: KoiBreed.school.count)
                }
            }
            let first = isFlying ? 5 : 0
            if let marks, self.marks.count > first, let pipeline = markPipeline {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(marks, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: self.marks.count - first, baseInstance: first)
            }
            encoder.endEncoding()
        }
        // 半解析度的那一份只給光暈用。
        layer(front)
        layer(halo)
    }

    private var markPipeline: (any MTLRenderPipelineState)? {
        context.renderPipeline(Self.source, vertex: "koi_mark_vertex", fragment: "koi_mark_fragment", format: .rgba16Float, blend: .premultiplied)
    }

    /// 影子 → 爪 → 身體 → 鬃毛與鬚 → 頭。
    private func drawDragon(_ encoder: any MTLRenderCommandEncoder, _ scene: KoiScene, body: any MTLBuffer, strands: any MTLBuffer, marks: any MTLBuffer) {
        guard let strand = context.renderPipeline(Self.source, vertex: "koi_strand_vertex", fragment: "koi_strand_fragment", format: .rgba16Float, blend: .premultiplied),
              let mark = markPipeline else { return }
        let gold = scene.tones.gold, ember = gold * gold * SIMD3(0.92, 0.74, 0.62)
        func draw(_ kind: Float, _ points: any MTLBuffer, count: Int, instances: Int, first: Int = 0, tone: SIMD3<Float>, rim: SIMD3<Float>) {
            let setup = (SIMD4<Float>(kind, Float(count), scene.radiance, scene.beat.drop.age * 13), SIMD4<Float>(tone, 1), SIMD4<Float>(rim, 1))
            encoder.setRenderPipelineState(strand)
            encoder.setVertexBuffer(points, offset: 0, index: 1)
            encoder.setUniforms(setup, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: count * 2, instanceCount: instances, baseInstance: first)
        }
        func place(_ first: Int, _ count: Int) {
            encoder.setRenderPipelineState(mark)
            encoder.setVertexBuffer(marks, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count, baseInstance: first)
        }
        draw(2, body, count: KoiDragon.bodyPoints, instances: 1, tone: .zero, rim: .zero)
        place(0, 4)
        draw(0, body, count: KoiDragon.bodyPoints, instances: 1, tone: gold, rim: ember)
        draw(1, strands, count: KoiDragon.strandPoints, instances: KoiDragon.strands - 2, first: 2, tone: lifted(gold, 0.35), rim: ember)
        draw(1, strands, count: KoiDragon.strandPoints, instances: 2, tone: scene.tones.glint, rim: gold)
        place(4, 1)
    }
}
