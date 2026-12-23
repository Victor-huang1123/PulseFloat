import Foundation
import Metal
import PulseFloatCore
import simd

/// 「星圖」：每個頻段是一顆星，沿著銀河分布；響亮的峰值由一束光連成星座。
/// 大鼓從低音星送出重力波，推開星星、彎曲連線並照亮座標網；高頻起音讓星星閃爍、偶爾劃過流星。
/// 星雲以低解析度計算，星星與連線是 instanced quad；沒有聲音時是一張安靜的星圖。
@MainActor
final class ConstellationTheme: GPUTheme {
    private struct Wave {
        var source = SIMD2<Float>(0, 0)
        var age: Float = 0
        var strength: Float = 0
    }

    private struct Meteor {
        /// 起點與每秒位移（以視窗高度為 1）。
        var start = SIMD2<Float>(0, 0)
        var velocity = SIMD2<Float>(0, 0)
        var age: Float = 0
        var strength: Float = 0
    }

    private static let meteorLife: Float = 0.62
    private static let letters = ["α", "β", "γ", "δ", "ε", "ζ", "η", "θ", "κ", "λ", "μ"]
    /// 每條連線的頂點數：切成 18 段，重力波經過時才彎得順。
    private static let linkVertices = 38

    private let context: GPUContext
    private let stage: SpaceStage
    private let canvas: Canvas2D
    private let starRing: GPURing
    private let linkRing: GPURing
    private var cloud: (any MTLTexture)?
    private var labels: (any MTLTexture)?
    private var labelKey = ""

    private var settings = SceneSettings()
    private var colors = Palette(.aurora).simd
    private var beat = BeatField()
    private var drums = SpaceDrums()
    private var sky = ConstellationSky()
    private var waves = [Wave](repeating: Wave(), count: 6)
    private var nextWave = 0
    private var meteors = [Meteor](repeating: Meteor(), count: 3)
    private var nextMeteor = 0
    private var meteorCount = 0
    private var sinceMeteor: Float = 1
    private var starData: [StarInstance] = []
    private var linkData: [LinkInstance] = []

    /// 準星：以彈簧追著最大聲的星。
    private var reticle = SIMD2<Float>(0, 0)
    private var reticleAlpha: Float = 0
    private var reticleStar = -1
    private var reticleText = ""

    init(context: GPUContext) {
        self.context = context
        stage = SpaceStage(context: context)
        canvas = Canvas2D(context: context)
        starRing = GPURing(device: context.device, label: "constellation stars")
        linkRing = GPURing(device: context.device, label: "constellation links")
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = Palette(settings.palette).simd
    }

    var isAtRest: Bool {
        guard beat.isAtRest, drums.isAtRest, sky.isAtRest, reticleAlpha == 0 else { return false }
        var index = 0
        while index < waves.count {
            if waves[index].strength > 0 { return false }
            index += 1
        }
        index = 0
        while index < meteors.count {
            if meteors[index].strength > 0 { return false }
            index += 1
        }
        return true
    }

    // MARK: - 狀態

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drums.update(values: frame.values, beat: beat)
        let step = beat.dt, amount = settings.effects.amount
        sky.update(values: frame.values, aspect: Float(settings.aspect), drums: drums, dt: step, amount: amount)

        var index = 0
        while index < waves.count {
            if waves[index].strength > 0 {
                waves[index].age += step
                if waves[index].age >= Ripple.life { waves[index] = Wave() }
            }
            index += 1
        }
        index = 0
        while index < meteors.count {
            if meteors[index].strength > 0 {
                meteors[index].age += step
                if meteors[index].age >= Self.meteorLife { meteors[index] = Meteor() }
            }
            index += 1
        }
        if let hit = drums.kickHit, let star = sky.bassStar, star < sky.stars.count {
            waves[nextWave] = Wave(source: sky.stars[star].place, age: 0, strength: hit * pow(amount, 0.85))
            nextWave = (nextWave + 1) % waves.count
        }
        sinceMeteor = min(60, sinceMeteor + step * beat.activity)
        if let hit = drums.trebleHit, hit > 0.55, sinceMeteor > 1.5 / max(0.5, amount) { launchMeteor(hit) }
        moveReticle(dt: step)
    }

    /// 流星從上方斜斜劃過，方向交替，不穿過整個畫面。
    private func launchMeteor(_ strength: Float) {
        sinceMeteor = 0
        meteorCount &+= 1
        var seed = Float(meteorCount) * 0.618_034
        seed -= seed.rounded(.down)
        let aspect = Float(settings.aspect), leftward: Float = meteorCount % 2 == 0 ? -1 : 1
        let x = leftward > 0 ? aspect * (0.18 + 0.42 * seed) : aspect * (0.92 - 0.42 * seed)
        meteors[nextMeteor] = Meteor(start: SIMD2(x, 0.07 + 0.16 * seed), velocity: SIMD2(leftward * (1.7 + 0.5 * seed), 0.62 + 0.3 * (1 - seed)),
                                     age: 0, strength: min(1, strength))
        nextMeteor = (nextMeteor + 1) % meteors.count
    }

    private func moveReticle(dt: Float) {
        var target: Float = 0
        if let loudest = sky.loudest, loudest < sky.stars.count {
            let star = sky.stars[loudest]
            target = simd_smoothstep(0.22, 0.6, star.level) * beat.activity
            if reticleAlpha < 0.02 { reticle = star.place }
            let follow = 1 - exp(-dt / 0.075)
            reticle += (star.place - reticle) * follow
            if reticleStar != loudest {
                reticleStar = loudest
                reticleText = Self.frequency(loudest, of: sky.stars.count)
            }
        }
        reticleAlpha = approach(reticleAlpha, target, dt: dt, attack: 0.12, release: 0.22, snap: 0.004)
    }

    private static func frequency(_ index: Int, of count: Int) -> String {
        let hertz = 30 * pow(16000.0 / 30, (Double(index) + 0.5) / Double(max(1, count)))
        if hertz < 1000 { return "\(Int(hertz.rounded())) Hz" }
        return String(format: hertz < 9950 ? "%.1f kHz" : "%.0f kHz", hertz / 1000)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let quality = settings.quality, small = pass.isThumbnail
        guard let scene = stage.prepare(pass, resolution: quality == .low && !small ? 0.75 : 1) else { return }
        let size = pass.size, aspect = max(0.5, min(8, Float(settings.aspect)))
        let toPoints = SIMD2(size.x / aspect, size.y)
        // 縮圖裡的星星相對要大一些才看得到。
        let unit = small ? max(0.12, size.y / 62) : max(0.25, size.y / 155)
        var well = SIMD4<Float>(0, 0, drums.anticipation * settings.effects.amount, min(1.4, drums.thump * settings.effects.amount))
        if let star = sky.bassStar, star < sky.stars.count {
            let place = sky.stars[star].place * toPoints
            well.x = place.x
            well.y = place.y
        }
        let uniforms = StarUniforms(
            audio: beat.uniforms(pass, colors: colors, effects: settings.effects),
            field: SIMD4(unit, stage.scale, small ? 1 : 0, quality == .high ? 2 : (quality == .medium ? 1 : 0)),
            spine: SIMD4(size.x * ConstellationSky.margin, size.x * (1 - 2 * ConstellationSky.margin), size.x, size.y),
            well: well,
            wave0: uniform(waves[0], toPoints), wave1: uniform(waves[1], toPoints), wave2: uniform(waves[2], toPoints), wave3: uniform(waves[3], toPoints),
            wave4: uniform(waves[4], toPoints), wave5: uniform(waves[5], toPoints),
            meteor0: line(meteors[0], toPoints), meteor1: line(meteors[1], toPoints), meteor2: line(meteors[2], toPoints),
            meteorLight: SIMD4(light(meteors[0]), light(meteors[1]), light(meteors[2]), 0))
        gather(toPoints: toPoints, unit: unit, small: small)
        drawCloud(pass, uniforms, quality: quality)
        drawScene(pass, uniforms, to: scene)
        drawLabels(pass, size: size, toPoints: toPoints, unit: unit)
        let grade = SpaceStage.Grade(light: SIMD4(0.90 + 0.20 * settings.effects.amount, 0.85, 16 * max(0.3, size.y / 155), 11 * max(0.3, size.y / 155)),
                                     frame: SIMD4(size.x, size.y, labels == nil ? 0 : 1, 0))
        stage.finish(pass, grade: grade, levels: small ? 3 : (quality == .low ? 4 : 5), spread: 0.55, threshold: 0.60, labels: labels)
        drawReticle(pass, size: size, toPoints: toPoints, unit: unit, well: well)
    }

    private func gather(toPoints: SIMD2<Float>, unit: Float, small: Bool) {
        starData.removeAll(keepingCapacity: true)
        linkData.removeAll(keepingCapacity: true)
        let stars = sky.stars
        var index = 0
        while index < sky.figure.count {
            let a = stars[Int(sky.figure[index].x)], b = stars[Int(sky.figure[index].y)]
            append(from: a, to: b, head: 1.2, tail: -0.1, alpha: small ? 0.45 : 0.34, seed: 0, toPoints: toPoints, unit: unit)
            index += 1
        }
        index = 0
        while index < sky.links.count {
            let link = sky.links[index]
            let a = stars[link.from], b = stars[link.to]
            let loud = 0.60 + 0.55 * min(1, min(a.level, b.level))
            append(from: a, to: b, head: link.head, tail: link.tail - 0.1, alpha: link.alpha * loud, seed: link.seed, toPoints: toPoints, unit: unit)
            index += 1
        }
        // 縮圖只畫主星與響亮的星，免得變成一片雜點。
        index = 0
        while index < stars.count {
            let star = stars[index]
            index += 1
            if small && star.light < 0.24 { continue }
            let place = star.place * toPoints
            starData.append(StarInstance(place: SIMD4(place.x, place.y, star.light, star.flash), look: SIMD4(star.tone, star.seed, 0, 0)))
        }
    }

    private func append(from a: ConstellationSky.Star, to b: ConstellationSky.Star, head: Float, tail: Float, alpha: Float, seed: Float,
                        toPoints: SIMD2<Float>, unit: Float) {
        let p = a.place * toPoints, q = b.place * toPoints
        linkData.append(LinkInstance(ends: SIMD4(p.x, p.y, q.x, q.y), travel: SIMD4(head, tail, alpha, seed),
                                     look: SIMD4(a.tone, b.tone, (2.2 + 3 * a.light) * unit, (2.2 + 3 * b.light) * unit)))
    }

    /// 星雲變化緩慢又沒有細節，長寬各三分之一（低畫質四分之一）就夠。
    private func drawCloud(_ pass: GPUPass, _ uniforms: StarUniforms, quality: RenderQuality) {
        let divisor = quality == .low ? 4 : 3
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if cloud?.width != width || cloud?.height != height {
            cloud = context.texture(width: width, height: height, format: .rgba16Float, label: "constellation nebula")
        }
        pass.fullscreen(context.renderPipeline(ConstellationShaders.source, fragment: "nebula", format: .rgba16Float), to: cloud, label: "nebula") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
        }
    }

    private func drawScene(_ pass: GPUPass, _ uniforms: StarUniforms, to scene: any MTLTexture) {
        guard let cloud, let encoder = pass.encoder(to: scene, clear: true, label: "constellation") else { return }
        defer { encoder.endEncoding() }
        encoder.setUniforms(uniforms, index: 0)
        if let back = context.renderPipeline(ConstellationShaders.source, fragment: "sky_back", format: .rgba16Float) {
            encoder.setRenderPipelineState(back)
            encoder.setFragmentTexture(cloud, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let buffer = linkRing.upload(linkData),
           let link = context.renderPipeline(ConstellationShaders.source, vertex: "link_vertex", fragment: "link_fragment", format: .rgba16Float, blend: .premultiplied) {
            encoder.setRenderPipelineState(link)
            encoder.setVertexBuffer(buffer, offset: 0, index: 1)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Self.linkVertices, instanceCount: linkData.count)
        }
        if let buffer = starRing.upload(starData),
           let star = context.renderPipeline(ConstellationShaders.source, vertex: "star_vertex", fragment: "star_fragment", format: .rgba16Float, blend: .premultiplied) {
            encoder.setRenderPipelineState(star)
            encoder.setVertexBuffer(buffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: starData.count)
        }
    }

    private func uniform(_ wave: Wave, _ toPoints: SIMD2<Float>) -> SIMD4<Float> {
        SIMD4(wave.source.x * toPoints.x, wave.source.y * toPoints.y, wave.age, wave.strength)
    }

    private func light(_ meteor: Meteor) -> Float {
        guard meteor.strength > 0 else { return 0 }
        let t = meteor.age / Self.meteorLife
        return meteor.strength * simd_smoothstep(0, 0.2, t) * (1 - simd_smoothstep(0.4, 1, t))
    }

    private func line(_ meteor: Meteor, _ toPoints: SIMD2<Float>) -> SIMD4<Float> {
        guard meteor.strength > 0 else { return .zero }
        let velocity = meteor.velocity * toPoints
        let head = meteor.start * toPoints + velocity * meteor.age
        let length = min(meteor.age, 0.20) * (1 - 0.55 * simd_smoothstep(0.45, 1, meteor.age / Self.meteorLife))
        let tail = head - velocity * length
        return SIMD4(head.x, head.y, tail.x, tail.y)
    }

    /// 註記用的偏亮中間調；配上錯開半個 pt 的深色影子，深色、中間調、淺色桌布都讀得到，也不會糊。
    private var labelInk: SIMD3<Float> {
        let bright = max(0.25, simd_dot(colors.1, SIMD3(0.2126, 0.7152, 0.0722)))
        return simd_mix(colors.1 * min(1.7, 0.70 / bright), SIMD3(repeating: 0.70), SIMD3(repeating: 0.25))
    }

    /// 固定的註記（公式、主星的希臘字母）只在尺寸、配色或頻段數改變時畫一次。
    private func drawLabels(_ pass: GPUPass, size: SIMD2<Float>, toPoints: SIMD2<Float>, unit: Float) {
        guard !pass.isThumbnail, size.x >= 160 else {
            labels = nil
            labelKey = ""
            return
        }
        let key = "\(pass.width)x\(pass.height)x\(pass.scale)/\(settings.palette.rawValue)/\(sky.stars.count)/\(settings.aspect)"
        guard key != labelKey else { return }
        labelKey = key
        if labels?.width != pass.width || labels?.height != pass.height {
            labels = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, label: "constellation labels")
        }
        guard let labels else { return }
        let ink = labelInk
        canvas.begin(pass)
        note("Σ|X[k]|²", SIMD2(size.x * 0.065, size.y * 0.165), size: 8 * unit, SIMD4(ink, 0.52))
        note("f = k·fs/N", SIMD2(size.x * 0.935, size.y * 0.885), size: 8 * unit, SIMD4(ink, 0.52), align: .right)
        if size.x >= 330 { note("h = ΔL/L", SIMD2(size.x * 0.40, size.y * 0.905), size: 8 * unit, SIMD4(ink, 0.45), align: .center) }
        var index = 0
        while index < sky.principals.count && index < Self.letters.count && sky.principals.count == Self.letters.count {
            let star = sky.stars[sky.principals[index]], p = star.home * toPoints
            note(Self.letters[index], p + SIMD2(5.5, -4) * unit, size: 7.5 * unit, SIMD4(lifted(ink, 0.15), 0.72), mono: false)
            index += 1
        }
        canvas.end(pass, to: labels, bloom: 0)
    }

    private func note(_ text: String, _ place: SIMD2<Float>, size: Float, _ color: SIMD4<Float>, align: Canvas2D.Align = .left, mono: Bool = true) {
        canvas.text(text, x: place.x + 0.5, y: place.y + 0.5, size: size, mono: mono, color: SIMD4(0.05, 0.08, 0.16, color.w * 0.62), align: align)
        canvas.text(text, x: place.x, y: place.y, size: size, mono: mono, color: color, align: align)
    }

    /// 最大聲的星：細圈準星與頻率讀數，跟著重力波一起晃。
    private func drawReticle(_ pass: GPUPass, size: SIMD2<Float>, toPoints: SIMD2<Float>, unit: Float, well: SIMD4<Float>) {
        guard !pass.isThumbnail, size.x >= 160, reticleAlpha > 0.01, sky.loudest != nil else { return }
        var center = reticle * toPoints
        var shift = SIMD2<Float>(0, 0), index = 0
        while index < waves.count {
            let wave = waves[index]
            shift += Ripple.displacement(center, source: wave.source * toPoints, age: wave.age, strength: wave.strength, height: size.y)
            index += 1
        }
        center += shift
        let ink = lifted(labelInk, 0.55), color = SIMD4(ink, 0.75 * reticleAlpha), shade = SIMD4<Float>(0.02, 0.03, 0.07, 0.14 * reticleAlpha)
        let radius = (8.5 + 2.5 * drums.thump) * unit, turn = Float(beat.time.truncatingRemainder(dividingBy: 40)) * 0.157_08
        canvas.begin(pass)
        var quarter = 0
        while quarter < 4 {
            let start = turn + Float(quarter) * .pi / 2 + 0.28
            canvas.arc(center: center, radius: radius, width: 2 * unit, start: start, end: start + 1.0, color: shade)
            canvas.arc(center: center, radius: radius, width: 0.75 * unit, start: start, end: start + 1.0, color: color)
            quarter += 1
        }
        let left = center.x > size.x * 0.80, above = center.y > size.y * 0.24
        let x = center.x + (left ? -1 : 1) * (radius + 4 * unit), y = center.y + (above ? -radius * 0.55 : radius * 0.55 + 6 * unit)
        canvas.text(reticleText, x: x, y: y, size: 7.5 * unit, color: SIMD4(ink, 0.95 * reticleAlpha), align: left ? .right : .left,
                    halo: SIMD4(0.03, 0.05, 0.10, 0.30 * reticleAlpha))
        canvas.end(pass, clear: false, bloom: 0)
    }
}
