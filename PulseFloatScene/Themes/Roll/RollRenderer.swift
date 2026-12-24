import Foundation
import Metal
import PulseFloatCore
import simd

/// 琴譜在畫面上的位置。
enum RollStage {
    /// 琴鍵上緣在畫面高度的哪裡；上面全部給音條。
    static let lane: Float = 0.765
    /// 左右邊緣淡出的寬度（pt）。
    static let soft: Float = 12
    /// 琴鍵下緣。
    static let floor: Float = 0.985
}

/// 把 `RollMotion` 畫出來：背後的光、音條、琴鍵、琴鍵根部的亮光與火花，最後是音名。
@MainActor
struct RollRenderer {
    /// 以下與 MSL 的同名結構逐位元相同；欄位說明在 shader。
    private struct Frame: BitwiseCopyable { var view, stage, state, left, right, drop: SIMD4<Float> }
    private struct Bar: BitwiseCopyable { var place, look, hand: SIMD4<Float> }
    private struct Key: BitwiseCopyable { var place, light: SIMD4<Float> }

    private let context: GPUContext
    private let glyphs: NoteGlyphs
    private let barRing, keyRing, nameRing: GPURing
    private var bars: [Bar] = []
    private var keys: [Key] = []
    private var names: [NoteGlyph] = []

    init(context: GPUContext) {
        self.context = context
        glyphs = NoteGlyphs(context: context)
        func ring(_ label: String) -> GPURing { GPURing(device: context.device, label: "roll " + label) }
        (barRing, keyRing, nameRing) = (ring("bars"), ring("keys"), ring("names"))
        bars.reserveCapacity(RollMotion.capacity)
        keys.reserveCapacity(HeardKeys.count)
        names.reserveCapacity((RollMotion.capacity + 8) * 3)
    }

    mutating func encode(_ pass: GPUPass, motion: RollMotion, beat: BeatField, settings: SceneSettings) {
        let hands = HandColors(settings.palette), stage = Stage(pass, view: motion.view)
        fillKeys(motion, stage)
        fillBars(motion, stage, drop: beat.drop)
        names.removeAll(keepingCapacity: true)
        if !pass.isThumbnail {
            labelOctaves(motion, stage, hands)
            nameBars(motion, stage, hands, drop: beat.drop)
        }
        guard let encoder = pass.encoder(label: "roll") else { return }
        defer { encoder.endEncoding() }
        let quality: Float = settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        encoder.setUniforms(Frame(
            view: SIMD4(Float(pass.width), Float(pass.height), pass.scale, stage.white),
            stage: SIMD4(stage.top, stage.floor, motion.view.low, stage.top / RollMotion.travel),
            state: SIMD4(motion.live, motion.tension, beat.kick * settings.amount, settings.amount),
            left: SIMD4(hands.left, quality), right: SIMD4(hands.right, pass.isThumbnail ? 1 : 0),
            drop: SIMD4(beat.drop.age, beat.drop.strength, beat.drop.seed, 0)), index: 0)

        let format = pass.target.pixelFormat, barBuffer = barRing.upload(bars), keyBuffer = keyRing.upload(keys)
        func draw(_ vertex: String, _ fragment: String, _ buffer: (any MTLBuffer)?, _ count: Int) {
            guard count > 0, let pipeline = context.renderPipeline(RollShaders.source, vertex: vertex, fragment: fragment, format: format, blend: .premultiplied) else { return }
            encoder.setRenderPipelineState(pipeline)
            if let buffer {
                encoder.setVertexBuffer(buffer, offset: 0, index: 1)
                encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        draw("roll_air_vertex", "roll_air", nil, 1)
        if beat.drop.strength > 0 { draw("roll_streak_vertex", "roll_streak", keyBuffer, keys.count * 2) }
        draw("roll_bar_vertex", "roll_bar", barBuffer, bars.count)
        draw("roll_key_vertex", "roll_key", keyBuffer, keys.count)
        if motion.live > 0 { draw("roll_foot_vertex", "roll_foot", keyBuffer, keys.count) }
        if !pass.isThumbnail { draw("roll_spark_vertex", "roll_spark", barBuffer, bars.count * (quality == 0 ? 6 : 16)) }
        if let buffer = nameRing.upload(names) {
            encoder.setFragmentTexture(glyphs.texture, index: 0)
            draw("roll_name_vertex", "roll_name", buffer, names.count)
        }
    }

    // MARK: - 位置

    /// 這一幀的尺寸，全部是像素。
    private struct Stage {
        let size: SIMD2<Float>
        let scale, white, low: Float
        let top, floor: Float

        init(_ pass: GPUPass, view: RollView) {
            size = SIMD2(Float(pass.width), Float(pass.height))
            scale = pass.scale
            white = size.x / max(1, view.high - view.low)
            low = view.low
            (top, floor) = (size.y * RollStage.lane, size.y * RollStage.floor)
        }

        func x(_ at: Float) -> Float { (at - low) * white }
        /// 走了 seconds 秒的光在哪個高度。
        func y(_ seconds: Float) -> Float { top * (1 - seconds / RollMotion.travel) }
        /// 視窗左右的邊緣淡出。
        func edge(_ x: Float) -> Float {
            let soft = min(RollStage.soft * scale, size.x * 0.1)
            return PianoDrop.smooth(0, soft, x) * PianoDrop.smooth(0, soft, size.x - x)
        }
        /// 音條走到最上面之前淡掉；與 MSL 的 `roll_top` 相同。
        func fade(_ y: Float) -> Float { PianoDrop.smooth(0.02, 0.30, y / top) }
    }

    // MARK: - 資料

    private mutating func fillKeys(_ motion: RollMotion, _ stage: Stage) {
        keys.removeAll(keepingCapacity: true)
        var i = 0
        while i < PianoLayout.drawOrder.count {
            let index = PianoLayout.drawOrder[i], key = PianoLayout.keys[index], state = motion.keys[index]
            keys.append(Key(place: SIMD4(stage.x(key.x), key.halfWidth * stage.white, key.isBlack ? 1 : 0, key.along),
                            light: SIMD4(max(-0.1, state.action.press), state.glow, state.flash, state.isLeft ? 1 : 0)))
            i += 1
        }
    }

    /// 白鍵的音條先畫，黑鍵的疊在前面。
    private mutating func fillBars(_ motion: RollMotion, _ stage: Stage, drop: BeatPulse) {
        bars.removeAll(keepingCapacity: true)
        var layer = 0
        while layer < 2 {
            var i = 0
            while i < motion.bars.count {
                let bar = motion.bars[i]
                if bar.isAlive, PianoLayout.keys[bar.key].isBlack == (layer == 1) {
                    let key = PianoLayout.keys[bar.key], half = key.halfWidth * stage.white, x = stage.x(key.x)
                    // 放開的音條下緣留一道縫，緊接著的下一次才分得開；再短的音也看得到一小顆。
                    let gap = min(2.2 * stage.scale, max(0, bar.gone) * stage.top / RollMotion.travel)
                    let head = stage.y(bar.age), end = stage.y(bar.gone) - gap
                    let foot = bar.isHeld ? stage.top + half : (bar.isCut ? max(head + 1, end) : max(head + min(half * 1.7, 9 * stage.scale), end))
                    let isLoose = drop.strength > 0 && !bar.isHeld && bar.age > drop.age
                    bars.append(Bar(place: SIMD4(x, half, head, foot),
                                    look: SIMD4(bar.strength, bar.age, bar.gone, (1 - motion.hush) * stage.edge(x)),
                                    hand: SIMD4(bar.isLeft ? 1 : 0, bar.seed, isLoose ? 1 : 0, key.isBlack ? 1 : 0)))
                }
                i += 1
            }
            layer += 1
        }
    }

    /// 每個 C 的琴鍵上一個安靜的小字。
    private mutating func labelOctaves(_ motion: RollMotion, _ stage: Stage, _ hands: HandColors) {
        let size = min(8.4 * stage.scale, stage.white * 0.56, (stage.floor - stage.top) * 0.3)
        guard size > 5 * stage.scale else { return }
        var key = 3
        while key < HeardKeys.count {
            let state = motion.keys[key], x = stage.x(PianoLayout.keys[key].x), fade = stage.edge(x)
            if fade > 0.02 {
                let ink = simd_mix(SIMD4<Float>(0.05, 0.08, 0.14, 0.62), SIMD4(0.02, 0.03, 0.08, 0.9), SIMD4(repeating: state.glow))
                NoteGlyphs.append(key, to: &names, center: SIMD2(x, stage.floor - size * 1.05 + max(0, state.action.press) * 1.2 * stage.scale), size: size,
                                  ink: ink * SIMD4(1, 1, 1, fade), rim: SIMD4(1, 1, 1, 0.30 * fade))
            }
            key += 12
        }
    }

    private mutating func nameBars(_ motion: RollMotion, _ stage: Stage, _ hands: HandColors, drop: BeatPulse) {
        let size = min(motion.nameSize, stage.white / stage.scale * 1.1) * stage.scale
        guard size > 5.5 * stage.scale else { return }
        var pass = 0
        // 還按著的最後畫，永遠在最上面。
        while pass < 2 {
            var i = 0
            while i < motion.bars.count {
                let bar = motion.bars[i]
                if bar.isAlive, bar.name > 0.01, bar.isHeld == (pass == 1) {
                    let x = stage.x(PianoLayout.keys[bar.key].x), natural = stage.y(bar.age) + RollMotion.nameOffset(bar) * size
                    // 按得很久的音，名字停在上緣等它放開；同一個鍵又彈下時立刻讓給新的。
                    let held = bar.isHeld ? 1 : 1 - PianoDrop.smooth(0, bar.isCut ? 0.05 : 0.35, bar.gone), y = natural + max(0, size * 0.75 - natural) * held
                    var alpha = max(held, stage.fade(natural)) * bar.name * (1 - motion.hush) * stage.edge(x)
                    if drop.strength > 0, !bar.isHeld, bar.age > drop.age { alpha *= 1 - PianoDrop.smooth(0.02, 0.20, drop.age) }
                    if alpha > 0.01 {
                        let tag = hands.tag(isLeft: bar.isLeft, lit: held)
                        NoteGlyphs.append(bar.key, to: &names, center: SIMD2(x, y), size: size,
                                          ink: SIMD4(tag.ink, alpha), rim: SIMD4(tag.rim, alpha * 0.95))
                    }
                }
                i += 1
            }
            pass += 1
        }
    }
}
