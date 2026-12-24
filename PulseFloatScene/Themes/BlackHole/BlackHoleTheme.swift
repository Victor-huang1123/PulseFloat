import Foundation
import Metal
import PulseFloatCore
import simd

/// 黑洞：每個像素都沿著彎曲時空裡的光線往回走。遠側的吸積盤拱過陰影上下、光子環、被拉成弧的星星都是同一條測地線算出來的。
///
/// 頻譜是盤緣由左到右的火舌；大鼓讓內緣噴出一圈熱物質往外跑，同時一道重力波推擠整個影像；小鼓是盤面上的亮斑，hi-hat 是光子環的火花。
@MainActor
final class BlackHoleTheme: GPUTheme {
    private let context: GPUContext
    private let glowPass: GlowPass
    private let artwork: ArtworkTexture
    private var settings = SceneSettings()
    private var palette = BlackHolePalette.make(style: .porcelain, palette: .aurora)
    private var camera = BlackHoleLens.camera
    private var beat = BeatField()
    private var motion = BlackHoleMotion()
    private var film = BlackHoleFilm()
    private var touch = BlackHoleTouch()
    private var pointer = PointerField()

    private var noise, blank, scene, emission: (any MTLTexture)?
    private var targetKey = SIMD3<Int>(0, 0, 0)

    init(context: GPUContext) {
        self.context = context
        glowPass = GlowPass(context: context)
        artwork = ArtworkTexture(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && film.isSettled && touch.isStill && artwork.isSettled }

    /// 陰影裡看得到歌曲封面（App 圖示不放）。
    var showsArtwork: Bool { artwork.current != nil && artwork.kind == .cover }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = .make(style: settings.style, palette: settings.palette)
        camera.presentation = settings.presentation
    }

    func setArtwork(_ next: CenterArtwork?) { artwork.set(next?.kind == .cover ? next : nil) }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func setUserCamera(yaw: Float, pitch: Float, zoom: Float) { camera.adjust(yaw: yaw, pitch: pitch, zoom: zoom) }

    /// 雕塑模式環繞的角度。
    private var orbit: Double { camera.presentation == .sculpture ? beat.angle(0.05) : 0 }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        film.update(beat)
        artwork.update(dt: dt, duration: 0.7)
        motion.update(beat: beat, values: frame.values, amount: settings.effects.amount, slow: 1 - 0.8 * film.pull)
        guard !pointer.isIdle || !touch.isStill else { return }
        let size = simd_max(pointer.size, SIMD2(repeating: 1))
        let lens = BlackHoleLens(camera: camera, aspect: size.x / size.y, orbit: orbit, film: film, touch: touch)
        touch.update(pointer, dt: beat.dt, isFilm: !film.isSettled, axes: (lens.right, lens.up, lens.out), pole: SIMD3(0, 1, 0)) { lens.locate($0, size: size) }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        prepare(pass)
        guard let noise, let blank, let scene, let emission else {
            pass.encoder(label: "black hole")?.endEncoding()
            return
        }
        let uniforms = makeFrame(pass, scene: scene), audio = beat.uniforms(pass, colors: (palette.hot, palette.mid, palette.cool), effects: settings.effects)
        pass.fullscreen(pipeline("hole_trace", scene), to: scene, label: "black hole light") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            motion.levels.withUnsafeBytes { if let base = $0.baseAddress { encoder.setFragmentBytes(base, length: $0.count, index: 2) } }
            encoder.setFragmentTexture(noise, index: 0)
            encoder.setFragmentTexture(artwork.current ?? blank, index: 1)
            encoder.setFragmentTexture(artwork.previous ?? blank, index: 2)
        }
        pass.fullscreen(pipeline("hole_emit", emission), to: emission, label: "black hole emission") { $0.setFragmentTexture(scene, index: 0) }
        let levels = pass.isThumbnail ? 3 : (settings.quality == .low ? 4 : 6)
        let glow = glowPass.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.62) ?? emission
        pass.fullscreen(pipeline("hole_finish", pass.target), label: "black hole finish") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(glow, index: 1)
        }
    }

    private func pipeline(_ fragment: String, _ target: any MTLTexture) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(BlackHoleShaders.source, fragment: fragment, format: target.pixelFormat)
    }

    private func makeFrame(_ pass: GPUPass, scene: any MTLTexture) -> BlackHoleFrame {
        let lens = BlackHoleLens(camera: camera, aspect: Float(pass.width) / Float(max(1, pass.height)), orbit: orbit, film: film, touch: touch)
        let amount = settings.effects.amount, small = pass.isThumbnail
        // 盤面的座標軸跟著鏡頭轉：低音永遠在左邊。
        let flat = SIMD3(lens.out.x, 0, lens.out.z), depth = simd_length(flat) > 1e-3 ? simd_normalize(flat) : SIMD3(0, 0, 1)
        let side = simd_cross(SIMD3(0, 1, 0), depth)
        let pole = simd_normalize(SIMD3(0, 1, 0) + side * touch.tilt.x + depth * touch.tilt.y)
        var front = lens.out - pole * simd_dot(lens.out, pole)
        front = simd_length(front) > 1e-3 ? simd_normalize(front) : depth
        let azimuth = atan2(depth.x, depth.z), phases = motion.phases, ignition = film.ignition, ripple = film.ripple
        let steps: Float = settings.quality == .high ? 84 : (settings.quality == .medium ? 66 : 48)
        let glow = 0.92 + 0.16 * motion.loudness
        let ring = 0.9 + 0.25 * motion.loudness + 0.9 * beat.kick * amount + film.ring + touch.flash + touch.glow
        let isCover = artwork.current != nil, fade = artwork.progress * artwork.progress * (3 - 2 * artwork.progress)
        // 靠近視界的地方看不到井底的封面。
        let depthFade = min(1, max(0, (lens.distance - 7) / 12))
        var frame = BlackHoleFrame(
            eye: SIMD4(lens.out, lens.distance), right: SIMD4(lens.right, lens.span.x), up: SIMD4(lens.up, lens.span.y),
            forward: SIMD4(lens.forward, 2 * lens.span.y / Float(max(1, scene.height))),
            axisX: SIMD4(simd_cross(pole, front), pass.scale), axisY: SIMD4(pole, small ? 0 : 1), axisZ: SIMD4(front, steps),
            view: SIMD4(lens.center.x, lens.center.y, pass.size.x, pass.size.y),
            flow: SIMD4(phases.x, phases.y, Float(motion.turn) - azimuth, Float(motion.scroll)),
            seeds: SIMD4(motion.seeds.x, motion.seeds.y, BlackHoleMotion.cycle * 1.15, small ? 0 : 1),
            shape: SIMD4(3, 13.2, film.squeeze, 2.5 * (0.7 + 0.3 * amount)),
            light: SIMD4(glow * (1 + touch.glow * 0.4), ring, 0.62, film.flames * (small ? 0.8 : 1)),
            mood: SIMD4(film.dim, ignition.x, ignition.y, motion.batch),
            jet: film.jet, ripple: SIMD4(ripple.x, ripple.y, amount, small ? 0 : motion.sparks * depthFade), iris: film.iris,
            cover: SIMD4(isCover ? fade * depthFade : 0, artwork.previous == nil ? 0 : (1 - fade) * depthFade, touch.lean * 0.9, touch.elevation * 0.6),
            hot: SIMD4(palette.hot, palette.whiteHot), mid: SIMD4(palette.mid, palette.opacity), cool: SIMD4(palette.cool, film.softness),
            dust: SIMD4(palette.dust, 1), nebula: SIMD4(palette.nebula, 1),
            starX0: .zero, starX1: .zero, starX2: .zero, starZ0: .zero, starZ1: .zero, starZ2: .zero, star0: film.star, star1: .zero, star2: .zero)
        // 爆點的恆星從右上方進場，光絲先繞到黑洞後面，被透鏡抬到陰影上方。
        let start = simd_normalize(side * 0.93 - SIMD3(0, 0.02, 0))
        var ahead = simd_cross(SIMD3(0, 1, 0), start) + SIMD3(0, 0.05, 0)
        ahead = simd_normalize(ahead - start * simd_dot(ahead, start))
        (frame.starX0, frame.starZ0) = (SIMD4(start, 12.6), SIMD4(ahead, 1.2 * 2 * .pi))
        let turns = BlackHoleTouch.Star.turns * 2 * Float.pi, first = touch.stars[0], second = touch.stars[1]
        (frame.starX1, frame.starZ1, frame.star1) = (SIMD4(first.start, first.radius), SIMD4(first.ahead, turns), first.strand)
        (frame.starX2, frame.starZ2, frame.star2) = (SIMD4(second.start, second.radius), SIMD4(second.ahead, turns), second.strand)
        return frame
    }

    /// 依尺寸與畫質配置貼圖；條紋只在第一次烘焙。
    private func prepare(_ pass: GPUPass) {
        if blank == nil {
            blank = context.texture(width: 1, height: 1, format: .bgra8Unorm, label: "black hole blank")
            if let blank { pass.encoder(to: blank, label: "black hole blank")?.endEncoding() }
        }
        if noise == nil, let made = context.texture(width: 1024, height: 512, format: .rgba8Unorm, mipmapped: true, label: "black hole streaks") {
            pass.fullscreen(pipeline("hole_bake", made), to: made, label: "black hole bake") { _ in }
            if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: made)
                blit.endEncoding()
            }
            noise = made
        }
        // 平常的視窗大小有餘裕，高畫質多畫一點再縮小，盤面的細紋才乾淨。
        let pixels = pass.width * pass.height, fine = settings.quality == .high ? (pixels <= 260_000 ? 1.5 : (pixels <= 450_000 ? 1.25 : 1)) : 1
        let ratio: Double = settings.quality == .low && !pass.isThumbnail ? 0.7 : fine
        let key = SIMD3(max(1, Int(Double(pass.width) * ratio)), max(1, Int(Double(pass.height) * ratio)), 1)
        guard key != targetKey || scene == nil || emission == nil else { return }
        targetKey = key
        scene = context.texture(width: key.x, height: key.y, label: "black hole scene")
        emission = context.texture(width: max(1, key.x / 2), height: max(1, key.y / 2), label: "black hole emission")
    }
}
