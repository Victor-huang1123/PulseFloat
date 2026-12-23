import Foundation
import Metal
import PulseFloatCore
import simd

/// 「星圖」：每個頻段是一顆星，沿著銀河分布；響亮的峰值由一束光連成星座，並照亮附近的雲氣。
/// 大鼓從低音星送出重力波，推開星星、彎曲連線並照亮座標網；高頻起音讓星星閃爍、偶爾劃過流星。
/// 星雲以低解析度計算，星星與連線是 instanced quad；沒有聲音時是一張安靜的星圖。
/// 顏色見 `SpaceInk`：深色桌布上是夜空，淺色桌布上是印在紙上的彩色星圖。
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
    /// 讀數的字級（155 pt 高時的 pt）與可以放的方向，前面的優先。
    private static let noteSize: Float = 9
    private static let sides: [SIMD2<Float>] = [SIMD2(1, -1), SIMD2(1, 0), SIMD2(-1, -1), SIMD2(-1, 0), SIMD2(1, 1), SIMD2(-1, 1), SIMD2(0, -1), SIMD2(0, 1)]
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
    private var ink = SpaceInk(.aurora)
    private var beat = BeatField()
    private var drums = SpaceDrums()
    private var sky = ConstellationSky()
    private var waves = [Wave](repeating: Wave(), count: 6)
    private var meteors = [Meteor](repeating: Meteor(), count: 3)
    private var nextMeteor = 0
    private var meteorCount = 0
    private var sinceMeteor: Float = 1
    private var starData: [StarInstance] = []
    private var linkData: [LinkInstance] = []

    /// 準星指著的星（−1 表示沒有）、鎖定程度 0...1、讀數與它相對於星的位置（以視窗高度為 1）。
    private var reticleStar = -1
    private var lock: Float = 0
    private var reticleText = ""
    private var noteSlot = 0
    private var noteOffset = SIMD2<Float>(0, 0)
    private var sinceSlot: Float = 0

    init(context: GPUContext) {
        self.context = context
        stage = SpaceStage(context: context)
        canvas = Canvas2D(context: context)
        starRing = GPURing(device: context.device, label: "constellation stars")
        linkRing = GPURing(device: context.device, label: "constellation links")
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        ink = SpaceInk(settings.palette)
    }

    var isAtRest: Bool {
        guard beat.isAtRest, drums.isAtRest, sky.isAtRest, lock == 0 else { return false }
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
        drums.update(beat)
        let step = beat.dt, amount = settings.effects.amount
        sky.update(values: frame.values, aspect: Float(settings.aspect), beat: beat, amount: amount)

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
        if let hit = beat.kickHit, let star = sky.bassStar, star < sky.stars.count {
            launch(Wave(source: sky.stars[star].place, age: 0, strength: hit.strength * pow(amount, 0.85)))
        }
        sinceMeteor = min(60, sinceMeteor + step * beat.activity)
        if let hit = beat.snapHit?.strength, hit > 0.6, sinceMeteor > 2.8 / max(0.6, amount) { launchMeteor(hit) }
        moveReticle(dt: step)
    }

    /// 取代目前最不顯眼的一道波；密集的輕拍不會擠掉還在路上的重拍。
    private func launch(_ wave: Wave) {
        var slot = 0, least = Float.infinity, index = 0
        while index < waves.count {
            let weight = waves[index].strength * (1 - waves[index].age / Ripple.life)
            if weight < least { least = weight; slot = index }
            index += 1
        }
        waves[slot] = wave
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

    /// 準星鎖定最大聲的星：換目標時先鬆開、在新的星上重新收緊，不會拖著讀數橫越畫面。
    private func moveReticle(dt: Float) {
        guard let loudest = sky.loudest, loudest < sky.stars.count, reticleStar == loudest else {
            lock = approach(lock, 0, dt: dt, attack: 0.05, release: 0.05, snap: 0.02)
            if lock == 0 {
                reticleStar = sky.loudest ?? -1
                reticleText = reticleStar < 0 ? "" : Self.frequency(reticleStar, of: sky.stars.count)
                sinceSlot = 9
            }
            return
        }
        let star = sky.stars[loudest]
        lock = approach(lock, simd_smoothstep(0.22, 0.6, star.level) * beat.activity, dt: dt, attack: 0.11, release: 0.20, snap: 0.004)
        placeNote(beside: star.place, dt: dt)
    }

    /// 讀數放在星的八個方向中最空的地方；目前的位置變擠了才搬。
    private func placeNote(beside star: SIMD2<Float>, dt: Float) {
        sinceSlot = min(9, sinceSlot + dt)
        let half = noteHalf
        func offset(_ slot: Int) -> SIMD2<Float> {
            let side = Self.sides[slot], diagonal = side.x != 0 && side.y != 0
            return side * (half + SIMD2(repeating: diagonal ? 0.040 : 0.072))
        }
        if sinceSlot > 0.7 {
            var best = noteSlot, least = sky.crowding(star + offset(noteSlot), half) - (sinceSlot < 9 ? 1.2 : 0), slot = 0
            while slot < Self.sides.count {
                let crowd = sky.crowding(star + offset(slot), half) + 0.04 * Float(slot)
                if crowd < least { least = crowd; best = slot }
                slot += 1
            }
            if sinceSlot >= 9 { noteOffset = offset(best) }
            if best != noteSlot || sinceSlot >= 9 { sinceSlot = 0 }
            noteSlot = best
        }
        noteOffset += (offset(noteSlot) - noteOffset) * (1 - exp(-dt / 0.09))
    }

    /// 讀數的半寬與半高（以視窗高度為 1）；等寬字每個字寬是字級的 0.6 倍。
    private var noteHalf: SIMD2<Float> { SIMD2(Float(reticleText.count) * 0.30 + 0.15, 0.48) * (Self.noteSize / 155) }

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
        let labelled = !small && size.x >= 160
        let note = lock > 0 && reticleStar >= 0 && reticleStar < sky.stars.count && labelled ? noteCenter(toPoints) : nil
        let half = noteHalf * size.y * lock
        func letters(_ index: Int) -> SIMD4<Float> {
            func place(_ k: Int) -> SIMD2<Float> { labelled && k < sky.letters.count ? sky.letters[k] * toPoints : SIMD2(repeating: -1e4) }
            let a = place(2 * index), b = place(2 * index + 1)
            return SIMD4(a.x, a.y, b.x, b.y)
        }
        let uniforms = StarUniforms(
            audio: beat.uniforms(pass, colors: ink.tint, effects: settings.effects),
            ink0: SIMD4(ink.line.0, ink.neutral), ink1: SIMD4(ink.line.1, 0), ink2: SIMD4(ink.line.2, 0),
            field: SIMD4(unit, stage.scale, small ? 1 : 0, quality == .high ? 2 : (quality == .medium ? 1 : 0)),
            spine: SIMD4(size.x * ConstellationSky.margin, size.x * (1 - 2 * ConstellationSky.margin), size.x, size.y),
            well: well,
            wave0: uniform(waves[0], toPoints), wave1: uniform(waves[1], toPoints), wave2: uniform(waves[2], toPoints), wave3: uniform(waves[3], toPoints),
            wave4: uniform(waves[4], toPoints), wave5: uniform(waves[5], toPoints),
            meteor0: line(meteors[0], toPoints), meteor1: line(meteors[1], toPoints), meteor2: line(meteors[2], toPoints),
            meteorLight: SIMD4(light(meteors[0]), light(meteors[1]), light(meteors[2]), 0),
            zone0: sky.zones.lowHalf, zone1: sky.zones.highHalf,
            note: note.map { SIMD4($0.x, $0.y, half.x, half.y) } ?? SIMD4(0, 0, -1e4, -1e4),
            letter0: letters(0), letter1: letters(1), letter2: letters(2), letter3: letters(3), letter4: letters(4), letter5: letters(5))
        gather(toPoints: toPoints, unit: unit, small: small)
        drawCloud(pass, uniforms, quality: quality)
        drawScene(pass, uniforms, to: scene)
        drawLabels(pass, size: size, toPoints: toPoints, unit: unit)
        let grade = SpaceStage.Grade(light: SIMD4((0.90 + 0.20 * settings.effects.amount) * (small ? 0.55 : 1), 1, 16 * max(0.3, size.y / 155), 11 * max(0.3, size.y / 155)),
                                     frame: SIMD4(size.x, size.y, labels == nil ? 0 : 1, 1.25))
        stage.finish(pass, grade: grade, levels: small ? 3 : (quality == .low ? 4 : 5), spread: 0.55, threshold: 0.60, labels: labels)
        if let note { drawReticle(pass, size: size, toPoints: toPoints, unit: unit, note: note) }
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
            if small && star.light < 0.32 { continue }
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
        canvas.begin(pass)
        canvas.text("Σ|X[k]|²", x: size.x * 0.065, y: size.y * 0.165, size: 8 * unit, color: SIMD4(ink.text, 0.80))
        canvas.text("f = k·fs/N", x: size.x * 0.935, y: size.y * 0.885, size: 8 * unit, color: SIMD4(ink.text, 0.80), align: .right)
        if size.x >= 520 { canvas.text("h = ΔL/L", x: size.x * 0.40, y: size.y * 0.905, size: 8 * unit, color: SIMD4(ink.text, 0.80), align: .center) }
        var index = 0
        while index < sky.letters.count && index < Self.letters.count {
            let place = sky.letters[index] * toPoints
            canvas.text(Self.letters[index], x: place.x, y: place.y + 2.8 * unit, size: 8.5 * unit, mono: false, color: SIMD4(ink.text, 0.92), align: .center)
            index += 1
        }
        canvas.end(pass, to: labels, bloom: 0)
    }

    /// 讀數的中心（pt）；跟著重力波一起晃。
    private func noteCenter(_ toPoints: SIMD2<Float>) -> SIMD2<Float> {
        reticleCenter(toPoints) + noteOffset * toPoints.y
    }

    private func reticleCenter(_ toPoints: SIMD2<Float>) -> SIMD2<Float> {
        let center = sky.stars[reticleStar].place * toPoints
        var shift = SIMD2<Float>(0, 0), index = 0
        while index < waves.count {
            let wave = waves[index]
            shift += Ripple.displacement(center, source: wave.source * toPoints, age: wave.age, strength: wave.strength, height: toPoints.y)
            index += 1
        }
        return center + shift
    }

    /// 最大聲的星：慢慢轉動的細圈準星與頻率讀數。
    private func drawReticle(_ pass: GPUPass, size: SIMD2<Float>, toPoints: SIMD2<Float>, unit: Float, note: SIMD2<Float>) {
        let center = reticleCenter(toPoints), alpha = lock * lock
        let radius = (8.5 + 2.5 * drums.thump + 9 * (1 - lock)) * unit, turn = Float(beat.time.truncatingRemainder(dividingBy: 40)) * 0.157_08
        canvas.begin(pass)
        var quarter = 0
        while quarter < 4 {
            let start = turn + 0.9 * (1 - lock) + Float(quarter) * .pi / 2 + 0.28
            canvas.arc(center: center, radius: radius, width: 0.9 * unit, start: start, end: start + 1.0, color: SIMD4(ink.text, 0.95 * alpha))
            quarter += 1
        }
        canvas.text(reticleText, x: note.x, y: note.y + 0.35 * Self.noteSize * unit, size: Self.noteSize * unit, weight: .bold,
                    color: SIMD4(ink.text, alpha), align: .center)
        canvas.end(pass, clear: false, bloom: 0)
    }
}
