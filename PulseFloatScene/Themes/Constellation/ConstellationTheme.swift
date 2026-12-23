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

    private var settings = SceneSettings()
    private var ink = SpaceInk(.aurora)
    private var beat = BeatField()
    private var drums = SpaceDrums()
    private var sky = ConstellationSky()
    private var drop = ConstellationDrop()
    private var art: FigureArt?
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

    var ownsDrop: Bool { true }

    var isAtRest: Bool {
        guard beat.isAtRest, drop.isAtRest, drums.isAtRest, sky.isAtRest, lock == 0 else { return false }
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
        drop.update(beat)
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
        // 爆點：一道最強的波從星團中央炸開。
        if let hit = beat.dropHit { launch(Wave(source: SIMD2(Float(settings.aspect) / 2, 0.5), age: 0, strength: hit.strength * 1.2 * pow(amount, 0.5))) }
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
        let hush = drop.hush, note = lock > 0 && hush < 0.9 && reticleStar >= 0 && reticleStar < sky.stars.count && labelled ? noteCenter(toPoints) : nil
        let half = noteHalf * size.y * lock
        func letters(_ index: Int) -> SIMD4<Float> {
            func place(_ k: Int) -> SIMD2<Float> { labelled && k < sky.letters.count ? sky.letters[k] * toPoints : SIMD2(repeating: -1e4) }
            let a = place(2 * index), b = place(2 * index + 1)
            return SIMD4(a.x, a.y, b.x, b.y)
        }
        var uniforms = StarUniforms(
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
        if drop.isActive { uniforms.figure = drop.uniforms(size: size, amount: settings.effects.amount) }
        // 剪影與線段在張力升起時就先準備好，爆點那一幀才不會卡住。
        if !drop.isActive || small { art = nil } else if art?.index != drop.index { art = FigureArt(context: context, index: drop.index) }
        gather(toPoints: toPoints, unit: unit, small: small)
        if drop.isActive { stage(size: size, toPoints: toPoints) }
        drawCloud(pass, uniforms, quality: quality)
        drawScene(pass, uniforms, to: scene)
        let grade = SpaceStage.Grade(light: SIMD4((0.90 + 0.20 * settings.effects.amount) * (small ? 0.55 : 1), 1, 16 * max(0.3, size.y / 155), 11 * max(0.3, size.y / 155)),
                                     frame: SIMD4(size.x, size.y, 0, 1.25))
        stage.finish(pass, grade: grade, levels: small ? 3 : (quality == .low ? 4 : 5), spread: 0.55, threshold: 0.60, labels: nil)
        if labelled { drawNotes(pass, size: size, toPoints: toPoints, unit: unit, note: note, hush: hush) }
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

    /// 爆點與張力：把已經排好的星星與連線搬到大場面的位置。頻段由低到高坐進圖形由左到右的節點，多的留在後面當背景。
    private func stage(size: SIMD2<Float>, toPoints: SIMD2<Float>) {
        let stars = sky.stars, count = stars.count, center = SIMD2(size.x / toPoints.x, 1) / 2, scale = ConstellationDrop.scale(size)
        guard count > 0 else { return }
        func rest(_ index: Int) -> SIMD2<Float> { drop.gathered(stars[index].place, center: center) * toPoints }
        var index = 0
        while index < linkData.count {
            let ends = linkData[index].ends / SIMD4(lowHalf: toPoints, highHalf: toPoints)
            let a = drop.gathered(ends.lowHalf, center: center) * toPoints, b = drop.gathered(ends.highHalf, center: center) * toPoints
            linkData[index].ends = SIMD4(lowHalf: a, highHalf: b)
            var seed = Float(index) * 0.618_034
            seed -= seed.rounded(.down)
            linkData[index].travel.z *= drop.linkAlpha(seed)
            index += 1
        }
        let nodes = drop.figure.nodes
        guard drop.isBurst, art != nil else {
            index = 0
            while index < starData.count {
                let place = drop.gathered(SIMD2(starData[index].place.x, starData[index].place.y) / toPoints, center: center) * toPoints
                starData[index].place.x = place.x
                starData[index].place.y = place.y
                index += 1
            }
            return
        }
        starData.removeAll(keepingCapacity: true)
        var node = 0
        index = 0
        while index < max(count, nodes.count) {
            let star = stars[count >= nodes.count ? index : index * count / nodes.count], home = rest(count >= nodes.count ? index : index * count / nodes.count)
            let seat = count >= nodes.count ? node * count / nodes.count : index
            if node < nodes.count && seat == index {
                let target = nodes[node], k = drop.seated(star.seed), shown = min(1, max(0, k))
                let place = size / 2 + (drop.posed(target.place) - StarFigure.size / 2) * scale
                // 沿弧線飛過去，不是直直滑過去。
                let way = place - home, bow = SIMD2(-way.y, way.x) * (0.22 * sin(.pi * shown) * (drop.age < 1 ? 1 : -1))
                let light = star.light + (drop.glow * (0.34 + 0.72 * pow(target.magnitude, 1.7)) + star.level * 0.18 - star.light) * shown
                let seen = home + way * k + bow
                // 衝出去時拖著一道光；1.2 表示這段光已經走完，不再畫光頭。
                let last = drop.seated(star.seed, before: 0.07)
                if drop.age < 0.6 && k - last > 0.02 {
                    let from = home + way * last + SIMD2(-way.y, way.x) * (0.22 * sin(.pi * min(1, last)))
                    linkData.append(LinkInstance(ends: SIMD4(from.x, from.y, seen.x, seen.y), travel: SIMD4(1.2, 0, 0.9, 0), look: SIMD4(star.tone, star.tone, -9, -9)))
                }
                starData.append(StarInstance(place: SIMD4(seen.x, seen.y, light, max(star.flash * (1 - 0.6 * shown), 1.1 * drop.flare(target))), look: SIMD4(star.tone, star.seed, 0, 0)))
                node += 1
            } else if count >= nodes.count {
                let quiet = 1 - 0.72 * drop.hush
                starData.append(StarInstance(place: SIMD4(home.x, home.y, star.light * quiet, star.flash * quiet), look: SIMD4(star.tone, star.seed, 0, 0)))
            }
            index += 1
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
        if drop.isBurst, let art,
           let gas = context.renderPipeline(ConstellationShaders.source, fragment: "figure_gas", format: .rgba16Float, blend: .premultiplied),
           let line = context.renderPipeline(ConstellationShaders.source, vertex: "figure_vertex", fragment: "figure_fragment", format: .rgba16Float, blend: .premultiplied) {
            encoder.setRenderPipelineState(gas)
            encoder.setFragmentTexture(art.mask, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.setRenderPipelineState(line)
            encoder.setVertexBuffer(art.lines, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: art.lineCount)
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

    /// 所有的字與準星：角落的公式、主星旁的希臘字母，以及最大聲的星（慢慢轉動的細圈與頻率讀數，note 是讀數的中心）。
    private func drawNotes(_ pass: GPUPass, size: SIMD2<Float>, toPoints: SIMD2<Float>, unit: Float, note: SIMD2<Float>?, hush: Float) {
        let formula = SIMD4(ink.text, 1 - hush), center = note == nil ? nil : reticleCenter(toPoints)
        canvas.begin(pass)
        if drop.isBurst {
            let place = size / 2 + (drop.figure.label - StarFigure.size / 2) * ConstellationDrop.scale(size)
            canvas.text(drop.figure.name, x: place.x, y: place.y + 3 * unit, size: 9.5 * unit, mono: false, weight: .bold,
                        color: SIMD4(ink.text, drop.glow * simd_smoothstep(0.45, 0.8, drop.age)), align: .center, tracking: 2.4 * unit)
        }
        canvas.text("Σ|X[k]|²", x: size.x * 0.065, y: size.y * 0.165, size: 8 * unit, color: formula)
        canvas.text("f = k·fs/N", x: size.x * 0.935, y: size.y * 0.885, size: 8 * unit, color: formula, align: .right)
        if size.x >= 520 { canvas.text("h = ΔL/L", x: size.x * 0.40, y: size.y * 0.905, size: 8 * unit, color: formula, align: .center) }
        var index = 0
        while index < sky.letters.count && index < Self.letters.count {
            let place = sky.letters[index] * toPoints
            // 準星壓到的字母讓開，圓圈才不會從字中間穿過去。
            let near = center.map { 1 - simd_smoothstep(15 * unit, 19 * unit, simd_distance($0, place)) } ?? 0
            canvas.text(Self.letters[index], x: place.x, y: place.y + 2.8 * unit, size: 8.5 * unit, mono: false,
                        color: SIMD4(ink.text, 0.92 * (1 - near * min(1, 2 * lock)) * (1 - hush)), align: .center)
            index += 1
        }
        if let note, let center {
            let alpha = lock * lock * (1 - hush), radius = (8.5 + 2.5 * drums.thump + 9 * (1 - lock)) * unit
            let turn = Float(beat.time.truncatingRemainder(dividingBy: 40)) * 0.157_08
            var quarter = 0
            while quarter < 4 {
                let start = turn + 0.9 * (1 - lock) + Float(quarter) * .pi / 2 + 0.28
                canvas.arc(center: center, radius: radius, width: 0.9 * unit, start: start, end: start + 1.0, color: SIMD4(ink.text, 0.95 * alpha))
                quarter += 1
            }
            canvas.text(reticleText, x: note.x, y: note.y + 0.35 * Self.noteSize * unit, size: Self.noteSize * unit, weight: .bold,
                        color: SIMD4(ink.text, alpha), align: .center)
        }
        canvas.end(pass, clear: false, bloom: 0)
    }
}
