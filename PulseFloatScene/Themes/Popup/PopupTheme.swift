import Metal
import PulseFloatCore
import simd

/// 立體書：紙做的世界從書頁裡站起來，頻譜是一排由切縫往上滑的紙片，爆點翻到下一章（Metal、真正的 3D 紙片與一盞檯燈）。
@MainActor
final class PopupTheme: GPUTheme {
    /// 與 MSL 的 `PopupScene` 逐位元相同；欄位說明見 `PopupShaders`。
    private struct Uniforms: BitwiseCopyable {
        var right, up, back, eye, lightRight, lightUp, lightDir, lightAt, hero, lamp, turn, prints, fine: SIMD4<Float>
        var paper0, paper1, paper2, paper3, paper4, paper5, paper6, paper7, paper8, paper9: SIMD4<Float>
        var page0, page1, page2, page3: SIMD4<Float>
    }

    // 鏡頭：由正前方往下看 24 度。
    nonisolated static let pitch: Float = 0.42, cameraDistance: Float = 24
    nonisolated static let cameraBack = SIMD3<Float>(0, sin(pitch), cos(pitch)), cameraUp = SIMD3<Float>(0, cos(pitch), -sin(pitch))
    /// 書攤開佔的寬與高（書的單位）；bottom 是封底前緣在畫面上的位置。
    nonisolated static let span = SIMD2<Float>(11.95, 4.55), bottom: Float = -1.08
    /// 離鏡頭 distance 遠的東西要在畫面正中央，得放在視線上方多少。
    nonisolated static func sightline(_ distance: Float) -> Float { (bottom + span.y / 2) * distance / cameraDistance }

    private let context: GPUContext
    private let pipelines: PopupPipelines?
    private let cardRing: GPURing
    private var settings = SceneSettings()
    private var tones = PopupTones(.glacier)
    private var colors = Palette(.glacier).simd
    private var beat = BeatField()
    private var motion = PopupMotion()
    private var pointer = PointerField()
    private var touch: PopupTouch?
    private var cards: [PopupCard] = [], wide: [PopupCard] = []
    private var targetSize = SIMD2(0, 0)
    private var colorMSAA, depthMSAA, shadowMap, heroMap: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        pipelines = PopupPipelines.shared(context)
        cardRing = GPURing(device: context.device, label: "popup cards")
        cards.reserveCapacity(320)
        wide.reserveCapacity(32)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && touch == nil }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = PopupTones(settings.palette)
        colors = Palette(settings.palette).simd
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
        react()
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    private func react() {
        if touch == nil {
            guard !pointer.isIdle else { return }
            touch = PopupTouch()
        }
        // 爆點翻頁的短片裡只留一點點；張力掀起頁角時不搶。
        let isBusy = beat.drop.strength > 0 || motion.fold > 0.02
        touch?.update(pointer, lens: lens(width: pointer.size.x, height: pointer.size.y), dt: beat.dt, amount: beat.drop.strength > 0 ? 0.3 : 1 - 0.5 * motion.fold, isBusy: isBusy)
        if pointer.isIdle, touch?.isOver == true { touch = nil }
    }

    private func lens(width: Float, height: Float) -> PopupLens {
        PopupLens(width: width, height: height, thump: PopupMotion.bounce(beat, layer: 2) * min(1.4, settings.effects.amount), yaw: 0.022 * motion.swing * beat.wave(0.21))
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let pipelines, prepareTargets(pass) else {
            pass.encoder(label: "popup clear")?.endEncoding()
            return
        }
        pipelines.bake(pass)
        let stage = PopupStage(motion: motion, beat: beat, amount: settings.effects.amount, isThumbnail: pass.isThumbnail, touch: touch)
        stage.build(into: &cards)
        partition()
        guard let buffer = cardRing.upload(cards) else { return }
        let scene = uniforms(pass, hero: heroMap == nil ? .zero : stage.heroLight), audio = beat.uniforms(pass, colors: colors, effects: settings.effects)
        encodeShadows(pass, pipelines, scene, buffer, to: shadowMap)
        if scene.hero.w > 0 {
            var close = scene
            (close.lightAt, close.lightRight.w, close.lightUp.w) = (scene.hero, scene.hero.w, scene.hero.w)
            encodeShadows(pass, pipelines, close, buffer, to: heroMap)
        }

        guard let encoder = sceneEncoder(pass) else { return }
        encoder.label = "popup"
        encoder.setUniforms(audio, index: 0, vertex: false)
        encoder.setUniforms(scene, index: 1)
        encoder.setFragmentTexture(pipelines.atlas, index: 0)
        encoder.setFragmentTexture(pipelines.fibre, index: 1)
        encoder.setFragmentTexture(shadowMap, index: 2)
        encoder.setFragmentTexture(heroMap ?? shadowMap, index: 3)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)

        encoder.setDepthStencilState(pipelines.ignore)
        encoder.setRenderPipelineState(pipelines.desk)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        encoder.setDepthStencilState(pipelines.nearest)
        if scene.turn.w > 0 {
            encoder.setRenderPipelineState(pipelines.sheet)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 40 * 10 * 6)
        }
        encoder.setRenderPipelineState(pipelines.card)
        draw(encoder)
        encoder.setRenderPipelineState(pipelines.book)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 41 * 2, instanceCount: 8)

        encoder.setDepthStencilState(pipelines.readOnly)
        encoder.setRenderPipelineState(pipelines.contact)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 14, instanceCount: cards.count)
        encoder.endEncoding()
    }

    /// 橫向切 16 格的寬紙片；和 MSL 的 `card_cols` 用同一個界線。
    private static let wideCard: Float = 1.4

    /// 寬的紙片（多半在後面）移到陣列最後，和其他的分兩次畫。
    private func partition() {
        wide.removeAll(keepingCapacity: true)
        var kept = 0, i = 0
        while i < cards.count {
            if cards[i].right.w > Self.wideCard {
                wide.append(cards[i])
            } else {
                cards[kept] = cards[i]
                kept += 1
            }
            i += 1
        }
        cards.replaceSubrange(kept..<cards.count, with: wide)
    }

    private func draw(_ encoder: any MTLRenderCommandEncoder) {
        let narrow = cards.count - wide.count
        if narrow > 0 { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 4 * 12 * 6, instanceCount: narrow) }
        if !wide.isEmpty { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 16 * 12 * 6, instanceCount: wide.count, baseInstance: narrow) }
    }

    private func encodeShadows(_ pass: GPUPass, _ pipelines: PopupPipelines, _ scene: Uniforms, _ buffer: any MTLBuffer, to map: (any MTLTexture)?) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.depthAttachment.texture = map
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .store
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "popup shadows"
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setUniforms(scene, index: 1, fragment: false)
        encoder.setFragmentTexture(pipelines.atlas, index: 0)
        encoder.setRenderPipelineState(pipelines.cardShadow)
        draw(encoder)
        if scene.turn.w > 0 {
            encoder.setRenderPipelineState(pipelines.sheetShadow)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 40 * 10 * 6)
        }
        encoder.endEncoding()
    }

    private func sceneEncoder(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = colorMSAA
        descriptor.colorAttachments[0].resolveTexture = pass.target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        return pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
    }

    // MARK: - 鏡頭、檯燈與翻頁

    private func uniforms(_ pass: GPUPass, hero: SIMD4<Float>) -> Uniforms {
        let amount = settings.effects.amount, width = Float(pass.width), height = Float(pass.height), small = pass.isThumbnail
        let isDropping = beat.drop.strength > 0, age = beat.drop.age, thump = PopupMotion.bounce(beat, layer: 2) * min(1.4, amount)
        let lens = lens(width: width, height: height), unit = lens.unit, center = lens.center, right = lens.right, up = lens.up, back = lens.back

        // 檯燈被震得晃一下：影子跟著變長再縮回來。
        let light = simd_normalize(SIMD3(-0.50 - 0.16 * thump, 0.80 - 0.12 * thump, 0.64))
        let lightRight = simd_normalize(simd_cross(SIMD3(0, 1, 0), light)), lightUp = simd_cross(light, lightRight)
        let lamp = 1 - 0.62 * PopupDrop.smooth(0.05, 1, motion.fold)

        var turn = SIMD4<Float>.zero, prints = SIMD4<Float>(repeating: Float(motion.chapter.rawValue))
        if isDropping, age < PopupDrop.turned {
            turn = SIMD4(PopupDrop.turn(age), 1)
            prints.x = Float(motion.previous.rawValue)
            prints.z = prints.x
        } else if motion.fold > 0 {
            // 張力最滿時右頁按不住了：前角微微掀起、發抖。
            let lift = PopupDrop.smooth(0.45, 1, motion.fold), tremble = 0.045 * beat.wave(31) + 0.03 * beat.wave(47, 1)
            turn = SIMD4(0, lift * max(0, 0.13 + tremble), lift * (0.26 - tremble), min(0.5, lift * 5))
            prints.w = Float(motion.chapter.next.rawValue)
            if lift > 0 { prints.y = prints.w }
        }
        var flash: Float = 0, i = 0, pool: Float = -2.6, bright: Float = 0
        if let touch {
            flash = 0.9 * touch.glow * touch.glow + 1.3 * touch.flash * touch.flash
            bright = (0.16 + 0.10 * touch.flash) * touch.glow * touch.glow
            pool += (max(-6, min(6, touch.lampX)) + 2.6) * touch.glow * touch.glow
            let peek = touch.peek
            if peek > 0, turn.w == 0 {
                // 指尖掀起前角：底下已經是下一章。
                turn = SIMD4(0.02 * peek, 0.34 * peek, 0.95 * peek, min(0.5, peek * 5))
                prints.y = Float(motion.chapter.next.rawValue)
                prints.w = prints.y
            }
        }
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0 { flash = max(flash, (0.35 + 0.65 * hit.strength) * exp(-hit.age / 0.075)) }
            i += 1
        }
        let taps: Float = small || settings.quality == .low ? 4 : (settings.quality == .high ? 24 : 10)
        let p = tones.papers, g = tones.pages
        return Uniforms(
            right: SIMD4(right, 2 * unit * Self.cameraDistance / width), up: SIMD4(up, 2 * unit * Self.cameraDistance / height), back: SIMD4(back, Self.cameraDistance),
            eye: SIMD4(back * Self.cameraDistance, -2 * center * unit / height),
            lightRight: SIMD4(lightRight, 1 / 6.3), lightUp: SIMD4(lightUp, 1 / 3.3), lightDir: SIMD4(light, 1 / 14), lightAt: SIMD4(lightUp * 0.66, 0), hero: hero,
            lamp: SIMD4(lamp + bright, pool, flash * min(1.3, amount), taps), turn: turn, prints: prints,
            fine: SIMD4(unit, small || settings.quality == .low ? 0 : 1, motion.flashSeed, 0.014),
            paper0: p[0], paper1: p[1], paper2: p[2], paper3: p[3], paper4: p[4], paper5: p[5], paper6: p[6], paper7: p[7], paper8: p[8], paper9: p[9],
            page0: g[0], page1: g[1], page2: g[2], page3: g[3])
    }

    /// 尺寸或畫質改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        let size = SIMD2(pass.width, pass.height)
        if size != targetSize {
            targetSize = size
            colorMSAA = context.texture(width: size.x, height: size.y, format: .bgra8Unorm, samples: PopupPipelines.samples, label: "popup msaa")
            depthMSAA = context.texture(width: size.x, height: size.y, format: PopupPipelines.depthFormat, samples: PopupPipelines.samples, label: "popup depth")
        }
        let isSmall = pass.isThumbnail || settings.quality == .low, shadow = isSmall ? 768 : 1536
        if shadowMap?.width != shadow {
            shadowMap = context.texture(width: shadow, height: shadow * 9 / 16, format: PopupPipelines.depthFormat, label: "popup shadow map")
            heroMap = nil
        }
        // 主角的陰影貼圖在第一次爆點時才配置。
        if beat.drop.strength > 0, heroMap == nil, !pass.isThumbnail {
            heroMap = context.texture(width: shadow * 2 / 3, height: shadow * 2 / 3, format: PopupPipelines.depthFormat, label: "popup hero shadow map")
        }
        return colorMSAA != nil && depthMSAA != nil && shadowMap != nil
    }
}
