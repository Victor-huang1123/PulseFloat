import Foundation
import Metal
import PulseFloatCore
import simd

/// 黑膠唱機：封面在唱片中央旋轉，音溝的扇形高光隨頻段張開，配上有慣性的 VU 表與真空管（Metal）。
@MainActor
final class VinylTheme: GPUTheme {
    /// 與 MSL 的 `VUniforms` 逐位元相同；欄位說明在 `VinylShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, disc, stylus, needles, lamps, label: SIMD4<Float>
        var meter, glow, strobe, paper: SIMD4<Float>
        var low, mid, high: SIMD4<Float>
        var band0, band1, band2, band3, band4, band5, band6, band7: SIMD4<Float>
        var drop: SIMD4<Float>
    }

    private struct BakeParams: BitwiseCopyable {
        var view, trim: SIMD4<Float>
    }

    /// 預先算好的唱機用在哪個尺寸與配色。
    private struct BakeKey: Equatable {
        var width, height, samples: Int
        var scale: Float
        var palette: PaletteID
    }

    /// 一張唱片的圓標；沒有圖片時用印刷的圓標。
    private struct Label {
        var texture: (any MTLTexture)?
        var kind = CenterArtwork.Kind.cover
    }

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = VinylMotion()
    private var pointer = PointerField()
    /// 只在有人碰、還沒平復時存在。
    private var touch: VinylTouch?
    private var bands = [SIMD4<Float>](repeating: .zero, count: 8)
    private var tones = Tones(.glacier)

    private var label = Label()
    private var waiting: Label?
    private var artwork: CenterArtwork?
    private var hasStarted = false
    private var printed: (any MTLTexture)?
    private var printedPalette: PaletteID?
    private lazy var dials = VinylPrints.dials(context)

    private var baked: [any MTLTexture] = []
    private var bakeKey: BakeKey?
    /// 拖動縮放中：先把舊的底圖拉伸著用，尺寸停下來才重算。
    private var pendingSize = SIMD2(0, 0), steadyFrames = 0, bakeIsStale = false

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && waiting == nil && bandsAreZero && !bakeIsStale && touch == nil }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    private var bandsAreZero: Bool {
        var index = 0
        while index < bands.count {
            if bands[index] != .zero { return false }
            index += 1
        }
        return true
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = Tones(settings.palette)
    }

    var ownsSongChange: Bool { true }

    func setArtwork(_ next: CenterArtwork?) {
        guard next != artwork else { return }
        artwork = next
        let made = Label(texture: next.flatMap { ArtworkTexture.upload($0.image, context: context) }, kind: next?.kind ?? .cover)
        // 第一張唱片直接放在轉盤上，不演換片。
        guard hasStarted else {
            label = made
            return
        }
        waiting = made
        motion.changeRecord()
    }

    func update(frame: SpectrumFrame, dt: Double) {
        hasStarted = true
        beat.update(frame: frame, dt: dt)
        if motion.update(beat: beat, amount: settings.effects.amount), let next = waiting {
            label = next
            waiting = nil
        }
        if !pointer.isIdle || touch != nil {
            if touch == nil { touch = VinylTouch() }
            touch?.update(pointer, motion: motion, gain: beat.drop.strength > 0 || beat.tension > 0.05 ? 0.4 : 1, dt: beat.dt)
            if touch?.isActive == false { touch = nil }
        }
        var index = 0, mean: Float = 0
        while index < 32 {
            mean += BeatField.resample(frame.values, index, of: 32) / 32
            index += 1
        }
        index = 0
        while index < 32 {
            // 拉開頻段之間的差距：很滿的音樂裡，音溝的亮圈仍然看得出頻譜的形狀。
            let value = BeatField.resample(frame.values, index, of: 32)
            let target = BeatField.unit(value * 0.8 + (value - mean) * 1.2) * beat.activity
            bands[index / 4][index % 4] = approach(bands[index / 4][index % 4], target, dt: beat.dt, attack: 0.018, release: 0.13)
            index += 1
        }
    }

    func encode(_ pass: GPUPass) {
        bake(pass)
        guard baked.count == 3, let art = labelTexture() else { return }
        let uniforms = makeUniforms(pass, art: art)
        let audio = beat.uniforms(pass, colors: tones.spectrum, effects: settings.effects)
        // 兩個版本都在第一次繪製時備妥，爆點那一幀才不用等編譯。
        let calm = context.renderPipeline(VinylShaders.source, fragment: "vinyl_scene", format: pass.target.pixelFormat)
        let staged = context.renderPipeline(VinylShaders.source, fragment: "vinyl_scene_drop", format: pass.target.pixelFormat)
        pass.fullscreen(beat.drop.strength > 0 || !motion.drop.isAtRest ? staged : calm, label: "vinyl") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentTexture(baked[0], index: 0)
            encoder.setFragmentTexture(baked[1], index: 1)
            encoder.setFragmentTexture(baked[2], index: 2)
            encoder.setFragmentTexture(art, index: 3)
            encoder.setFragmentTexture(dials, index: 4)
        }
        guard let touch else { return }
        let light = (SIMD4<Float>(touch.contact, touch.turn.velocity), SIMD4<Float>(touch.tubes.x, touch.tubes.y, touch.ring.x, touch.ring.y))
        pass.fullscreen(context.renderPipeline(VinylShaders.source, fragment: "vinyl_touch", format: pass.target.pixelFormat, blend: .additive), clear: false, label: "vinyl touch") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setUniforms(light, index: 2, vertex: false)
        }
    }

    // MARK: - 圓標與預先計算

    private func labelTexture() -> (any MTLTexture)? {
        if let texture = label.texture { return texture }
        if printedPalette != settings.palette || printed == nil {
            printed = VinylPrints.label(tones.print, context: context)
            printedPalette = settings.palette
        }
        return printed
    }

    private func viewVector(_ pass: GPUPass) -> SIMD4<Float> { SIMD4(pass.size.x, pass.size.y, pass.scale, VinylView.scale(pass.size)) }

    /// 尺寸、畫質或配色改變時重算唱機本體；其餘每幀直接沿用。
    private func bake(_ pass: GPUPass) {
        let pixels = pass.width * pass.height
        let wanted = settings.quality == .low ? 2 : (settings.quality == .medium ? 3 : 4)
        // 大視窗的像素本來就密，少取樣一點。
        let samples = min(wanted, pixels > 900_000 ? 2 : (pixels > 450_000 ? 3 : 4))
        let key = BakeKey(width: pass.width, height: pass.height, samples: samples, scale: pass.scale, palette: settings.palette)
        guard key != bakeKey else {
            bakeIsStale = false
            return
        }
        bakeIsStale = isStretching(to: key)
        if bakeIsStale { return }
        if baked.count != 3 || baked[0].width != pass.width || baked[0].height != pass.height {
            baked.removeAll()
            while baked.count < 3 {
                guard let texture = context.texture(width: pass.width, height: pass.height, label: "vinyl bake \(baked.count)") else { return }
                baked.append(texture)
            }
        }
        let format = baked[0].pixelFormat
        guard let pipeline = context.renderPipeline(VinylShaders.source, fragment: "vinyl_bake", format: format, extraFormats: [format, format]) else { return }
        let descriptor = MTLRenderPassDescriptor()
        var index = 0
        while index < 3 {
            descriptor.colorAttachments[index].texture = baked[index]
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
            index += 1
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "vinyl bake"
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(BakeParams(view: viewVector(pass), trim: SIMD4(tones.trim, Float(samples))), index: 0, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        bakeKey = key
    }

    /// 只有尺寸在變、比例幾乎不變，而且還沒停住六幀：重算一次要 20...35 ms，拖動時每幀都算會卡。
    private func isStretching(to key: BakeKey) -> Bool {
        guard baked.count == 3, let old = bakeKey, old.palette == key.palette, old.scale == key.scale, old.height > 0, key.height > 0,
              abs(Float(old.width) / Float(old.height) / (Float(key.width) / Float(key.height)) - 1) < 0.02,
              old.width != key.width || old.height != key.height else { return false }
        let size = SIMD2(key.width, key.height)
        steadyFrames = size == pendingSize ? steadyFrames + 1 : 0
        pendingSize = size
        return steadyFrames < 6
    }

    private func makeUniforms(_ pass: GPUPass, art: any MTLTexture) -> Uniforms {
        let detail: Float = pass.isThumbnail || settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        let kind: Float = label.texture == nil ? 2 : (label.kind == .appIcon ? 1 : 0)
        // 張力像把整座唱機的電壓調低。
        let warmth = motion.warmth * (1 - 0.85 * motion.drop.hold)
        let heat = 0.30 + 0.70 * warmth
        // 燈泡調暗時色溫變低：靜止的錶面是溫暖的餘光。
        let meter = tones.meter + (SIMD3<Float>(1.0, 0.56, 0.21) - tones.meter) * 0.88 * (1 - warmth)
        var uniforms = Uniforms(
            view: viewVector(pass),
            disc: SIMD4(motion.slide, motion.height, motion.opacity, motion.angle),
            stylus: SIMD4(motion.stylus(), detail),
            needles: SIMD4(motion.left.value, motion.right.value, motion.left.peak, motion.right.peak),
            lamps: SIMD4(0.54 + 0.32 * warmth + 0.30 * motion.drop.rush * motion.warmth, heat, 0.03 + motion.plasma, motion.strobe),
            label: SIMD4(kind, Float(art.width), pass.isThumbnail ? 1 : 0, 0.62),
            meter: SIMD4(meter, 1), glow: SIMD4(tones.glow, 1), strobe: SIMD4(tones.strobe, 1), paper: SIMD4(tones.paper, 1),
            low: SIMD4(tones.lines.0, 1), mid: SIMD4(tones.lines.1, 1), high: SIMD4(tones.lines.2, 1),
            band0: bands[0], band1: bands[1], band2: bands[2], band3: bands[3], band4: bands[4], band5: bands[5], band6: bands[6], band7: bands[7],
            drop: SIMD4(motion.drop.hold, motion.smear, motion.drop.rush * beat.activity, 0))
        if let touch { apply(touch, to: &uniforms) }
        return uniforms
    }

    /// 手指的那一份疊在音樂上面。
    private func apply(_ touch: VinylTouch, to u: inout Uniforms) {
        u.disc.w += touch.turn.value
        u.stylus = SIMD4(motion.stylus(turned: touch.turn.value) + touch.arm, u.stylus.w)
        u.needles.x = min(1, max(0, u.needles.x + touch.left.offset.value))
        u.needles.y = min(1, max(0, u.needles.y + touch.right.offset.value))
        u.needles.z = max(u.needles.z, touch.left.peak)
        u.needles.w = max(u.needles.w, touch.right.peak)
        u.lamps += SIMD4(0.32 * touch.wake, 0.40 * touch.wake, 0.05 * touch.wake, 0.10 * touch.wake + 0.55 * touch.scratch)
        func lift(_ band: inout SIMD4<Float>, _ row: Int) {
            band = simd_max(band, SIMD4(touch.groove(row * 4), touch.groove(row * 4 + 1), touch.groove(row * 4 + 2), touch.groove(row * 4 + 3)))
        }
        lift(&u.band0, 0); lift(&u.band1, 1); lift(&u.band2, 2); lift(&u.band3, 3)
        lift(&u.band4, 4); lift(&u.band5, 5); lift(&u.band6, 6); lift(&u.band7, 7)
    }
}

extension VinylTheme {
    /// 配色換算成燈光與飾條的顏色。除了 `print` 與 `spectrum` 都是線性值；木頭、黑膠與金屬不受配色影響。
    struct Tones {
        let spectrum, print, lines: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        let meter, glow, strobe, trim, paper: SIMD3<Float>

        init(_ id: PaletteID) {
            let pure = luminous(id, saturation: 0.62, boost: 0.5, light: 0.75), soft = luminous(id, saturation: 0.30, boost: 0, light: 0.92)
            spectrum = pure
            print = luminous(id, saturation: 0.45, boost: 0.2, light: 0.6)
            let deep = luminous(id, saturation: 0.86, boost: 0.6, light: 0.85)
            lines = (Self.linear(deep.0), Self.linear(deep.1), Self.linear(deep.2))
            meter = Self.linear(lifted(soft.0 * 0.55 + soft.1 * 0.45, 0.18))
            glow = Self.linear(luminous(id, saturation: 0.86, boost: 0.6, light: 0.9).1)
            strobe = lines.0
            trim = Self.linear(print.1 * 0.75 + SIMD3(0.90, 0.80, 0.62) * 0.25)
            paper = Self.linear(lifted(soft.0, 0.55))
        }

        static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(channel(c.x), channel(c.y), channel(c.z)) }
        private static func channel(_ v: Float) -> Float { v <= 0.04045 ? max(0, v) / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    }
}
