import Metal
import PulseFloatCore
import simd

/// 跨年的城市：無人機倒數、最後十秒熄燈、午夜的 75 秒煙火，以及元旦的爆點用煙火寫出年份。只在 12 月 31 日與 1 月 1 日建立。
///
/// 除了跟著大鼓加開的幾朵花以外，一切都由倒數的秒數解析計算：沒有音樂也照樣演，睡到一半醒來會接在正確的地方。
@MainActor
final class CitySeason {
    typealias Paint = (tones: [SIMD3<Float>], gold: SIMD3<Float>, silver: SIMD3<Float>)

    /// 與 MSL 的 `CityShowCall`、`CityYearCall` 逐位元相同。
    private struct Call: BitwiseCopyable { var call, place, more, first, second: SIMD4<Float> }
    private struct YearCall: BitwiseCopyable { var place, first, second: SIMD4<Float> }

    private static let show = CityShow()
    private static let accentLimit = 5
    private static let pipelines = [("city_drone_vertex", "city_drone_fragment"), ("city_show_vertex", "city_drop_fragment"), ("city_smoke_vertex", "city_smoke_fragment"),
                                    ("city_year_vertex", "city_drop_fragment")]

    private let context: GPUContext
    private let ring: GPURing
    private(set) var drones = CityDrones()
    private var lights: [CityDrones.Light] = []
    private var points: (any MTLBuffer)?
    private var warmed = 0
    private var year: Int
    private var calm = false
    /// 宿主給的倒數，以及跟著畫面時鐘走的平滑版本：回呼的時間抖動不會變成動作的抖動。
    private var given = 0.0
    private(set) var countdown = Double.infinity
    private(set) var accents: [CityFireworks.Burst] = []
    private var accentCount = 0
    private var hover: Float = 0

    init(context: GPUContext, year: Int) {
        self.context = context
        self.year = year
        ring = GPURing(device: context.device, label: "city drones")
        lights.reserveCapacity(CityDrones.count)
    }

    /// 午夜後的秒數。
    private var t: Float { Float(-countdown) }
    /// 午夜的煙火正在進行（減少動態效果時不演）。
    private var isShowing: Bool { !calm && countdown <= 0 && t < CityShow.end }
    /// 最後十秒到煙火尾聲：平常的煙火與歌曲的爆點讓位。
    private var isStage: Bool { !calm && countdown < 10.2 && t < CityShow.end }
    var mutesFireworks: Bool { isStage && t < 69.5 }
    /// 要用能熄燈、讓光點疊在大樓前面的那一組著色器。
    var isStaged: Bool { isStage || (calm && countdown < 10.2 && t < 62.5) }
    /// 元旦當天的爆點用年份取代金柳。
    var writesYear: Bool { !calm && t > CityShow.end && drones.isReady }
    /// 沒有音樂時水面與硝煙也要流動。
    var flows: Bool { isStage }

    /// 倒數的最後十秒到煙火結束都不算靜止；其他時候只有無人機換隊形的那一瞬間在動。
    var isAtRest: Bool {
        guard drones.isReady, accents.isEmpty, hover == 0, countdown.isFinite else { return false }
        if countdown < 10.3, t < (calm ? 62.5 : CityShow.end + 0.2) { return false }
        guard let move = CityDrones.move(countdown, calm: calm) else { return true }
        return CityDrones.hasSettled(move)
    }

    func set(year: Int, countdown: Double, calm: Bool) {
        if year != self.year { (self.year, drones, points) = (year, CityDrones(), nil) }
        given = countdown
        self.calm = calm
    }

    /// 演出中歌曲自己的爆點不插隊；大鼓照常。
    func tamed(_ frame: SpectrumFrame) -> SpectrumFrame {
        guard isStage else { return frame }
        var frame = frame
        (frame.features.drop, frame.features.tension) = (0, 0)
        return frame
    }

    func update(beat: BeatField, dt: Double, amount: Float, width: Float) {
        _ = drones.prepare(year: year)
        let next = countdown - dt, error = given - next
        countdown = abs(error) < 0.12 ? next + error * min(1, dt * 3) : given
        hover = approach(hover, beat.activity > 0.05 ? 0.55 : 0, dt: beat.dt, attack: 0.6, release: 0.5, snap: 4e-3)
        var i = 0
        while i < accents.count { accents[i].age += beat.dt; i += 1 }
        accents.removeAll { $0.age >= $0.life }
        if !isShowing { return }
        guard let hit = beat.kickHit, hit.strength > 0.4, t > 7.6, t < 66 else { return }
        // 每一下大鼓多開一朵：熱鬧的段落是大花，安靜的段落只有細碎的銀花。
        accentCount += 1
        let quiet = (17...30).contains(t) || (43...55).contains(t), place = (Float(accentCount) * 0.618).truncatingRemainder(dividingBy: 1)
        let kind: CityFireworks.Kind = quiet ? .crackle : [.peony, .ring, .chrysanthemum][accentCount % 3], x = quiet ? 0.68 + 0.26 * place : 0.08 + 0.84 * place
        if accents.count >= Self.accentLimit { accents.removeFirst() }
        accents.append(CityFireworks.Burst(kind: kind, center: SIMD2(width * x, 26 + 30 * hit.seed), radius: (quiet ? 11 : 27) * (0.75 + 0.25 * amount) * (0.6 + 0.4 * hit.strength),
                                           strength: hit.strength, seed: hit.seed, life: quiet ? 0.6 : 1.3, tone: accentCount % 3))
    }

    // MARK: - 燈光

    /// 改寫 `CityTheme.fillView` 排好的 uniform：熄燈、塔身的火光、爆炸打在城市與煙霧上的光。
    func adjust(_ view: inout [SIMD4<Float>], paint: Paint, amount: Float, kick: Float) {
        guard isStage, view.count >= 33 else { return }
        let dark = CityShow.dark(Float(countdown)), size = view[0], ground = view[1].x, tower = size.x * CityLayout.landmark
        let calmRow = view.count - 1, dropRow = view.count - 2
        view[calmRow].x = max(view[calmRow].x, dark)
        view[10].w *= 1 - 0.45 * dark
        view[4].w = 1 + CityShow.smooth(10, 3, Float(countdown)) * (1 - CityShow.smooth(66, 74.5, t))
        // 皇冠點燃的那一刻，燈光從塔腳掃過全城（與爆點相同的燈光）。
        if t >= CityShow.relight, t < CityShow.relight + BeatField.dropLifetime {
            view[dropRow] = SIMD4(t - CityShow.relight, 1, 0, 0.42)
            view[calmRow].y = 1
        }
        guard t > 0 else { return }
        let tail = 1 - CityShow.smooth(64, 74, t), burn = CityShow.burning(t)
        view[3].y = max(view[3].y, burn * (t < CityShow.relight ? 1 : 0.72) * tail)
        view[3].z = max(view[3].z, tail * (t < CityShow.climb ? 0 : 0.35 + 0.9 * exp(-(t - CityShow.climb) / 1.2)))

        var used = 0
        while used < 10, view[11 + used].z > 0 { used += 1 }
        func add(_ at: SIMD2<Float>, _ power: Float, _ radius: Float, _ color: SIMD3<Float>) {
            guard used < 10, power > 0.01 else { return }
            view[11 + used] = SIMD4(at.x, at.y, power, radius)
            view[21 + used] = SIMD4(color, 1)
            used += 1
        }
        if t < CityShow.climb + 0.8 {
            let fade = min(1, t / 0.45, (CityShow.climb + 0.8 - t) / 0.8)
            add(SIMD2(tower, ground - CityLayout.landmarkHeight * (0.08 + 0.85 * burn)), amount * fade * (0.62 + 0.30 * kick), 46, paint.gold)
            add(SIMD2(tower, ground - CityLayout.landmarkHeight * 0.45 * burn), amount * fade * 0.30, 60, paint.tones[1])
        }
        var i = Self.show.cues.count - 1
        while i >= 0 {
            let cue = Self.show.cues[i], age = t - cue.at
            if age >= 0, age < cue.life {
                let left = max(0, 1 - age / cue.life), color = Self.color(cue.tone, paint), flash = exp(-age / 0.16)
                switch cue.effect {
                case .flower: add(SIMD2(size.x * cue.x, ground - cue.height), amount * (0.72 * flash + 0.42 * left), cue.radius * 1.15 + 8, color)
                case .banks: add(SIMD2(size.x * (cue.x == 0 ? age / 2 : cue.x == 1 ? 1 - age / 2 : 0.5), ground - 26), amount * 0.42 * left, 70, color)
                case .wings: add(SIMD2(tower, ground - 58), amount * (0.40 * flash + 0.42 * left), 52, color)
                case .crown: add(SIMD2(tower, ground - 98), amount * (0.7 * flash + 0.60 * min(1, 2 * left)), 64, color)
                case .rain: add(SIMD2(tower, ground - 46), amount * 0.42 * min(1, age, 3 * left), 48, color)
                case .strobe: add(SIMD2(size.x * cue.x, ground - cue.height), amount * 0.26 * min(1, 2 * left), cue.radius + 12, color)
                }
            }
            i -= 1
        }
    }

    private static func color(_ index: Int, _ paint: Paint) -> SIMD3<Float> { index < 3 ? paint.tones[index] : index == 3 ? paint.gold : paint.silver }

    // MARK: - 繪製

    private func pipeline(_ index: Int) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(CityShaders.source, vertex: Self.pipelines[index].0, fragment: Self.pipelines[index].1, format: .rgba16Float, blend: .additive)
    }

    /// 節日一開始就把 pipeline 準備好，一幀一個；大場面的那一幀不會停頓。
    private func warmUp() {
        if warmed < Self.pipelines.count { _ = pipeline(warmed); warmed += 1 }
        if points == nil, !drones.year.isEmpty {
            points = context.device.makeBuffer(bytes: drones.year, length: drones.year.count * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)
        }
    }

    /// 畫進火花貼圖。encoder 的 1 號緩衝區已經綁好 `CityView`；flower 是平常畫一朵花的 pipeline。
    func draw(_ encoder: any MTLRenderCommandEncoder, flower: any MTLRenderPipelineState, view: [SIMD4<Float>], paint: Paint, beat: BeatField, amount: Float, quality: Int) {
        warmUp()
        let size = SIMD2(view[0].x, view[0].y), ground = view[1].x
        if isShowing { drawShow(encoder, flower: flower, size: size, ground: ground, paint: paint, amount: amount, quality: quality) }
        guard drones.isReady, let move = CityDrones.move(countdown, calm: calm), move.light > 0, let pipeline = pipeline(0) else { return }
        // 倒數接近時由冷白變成金色。
        let near = CityShow.smooth(3.1, 2.7, Float(countdown)), cool = simd_mix(paint.tones[1], paint.silver, SIMD3(repeating: 0.45))
        let colors = (simd_mix(cool, paint.gold, SIMD3(repeating: near)), simd_mix(simd_mix(paint.tones[2], paint.silver, SIMD3(repeating: 0.30)), paint.gold, SIMD3(repeating: near)))
        drones.fill(&lights, move: move, calm: calm, size: size, ground: ground, colors: colors, hover: hover, pulse: beat.kick * min(1.2, amount), beat: beat)
        guard let buffer = ring.upload(lights) else { return }
        let front: Float = move.to == .small || move.from == .bank ? 0 : 0.96
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        let grain: Float = switch move.to { case .huge, .words, .scattered: 1.55; case .giant: 1.25; case .small: 0.95; default: 1.1 }
        encoder.setUniforms(SIMD2(front, grain), index: 2, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lights.count)
    }

    private func drawShow(_ encoder: any MTLRenderCommandEncoder, flower: any MTLRenderPipelineState, size: SIMD2<Float>, ground: Float, paint: Paint, amount: Float, quality: Int) {
        let rich: Float = quality == 0 ? 0.42 : quality == 1 ? 0.72 : 1, trail: Float = quality == 0 ? 6 : quality == 1 ? 9 : 13, fit = min(1.15, size.x / 402)
        let haze = CityShow.smooth(4, 14, t) * (1 - CityShow.smooth(68, CityShow.end, t))
        if haze > 0, let smoke = pipeline(2) {
            encoder.setRenderPipelineState(smoke)
            encoder.setUniforms(SIMD4<Float>(t, haze, 0, 0), index: 0, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quality == 0 ? 12 : quality == 1 ? 20 : 30)
        }
        // 花與升空的光跡：和平常同一個 pipeline。
        encoder.setRenderPipelineState(flower)
        func bloom(_ burst: CityTheme.Burst) {
            encoder.setUniforms(burst, index: 0, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * Int(burst.second.w), instanceCount: Int(burst.first.w))
        }
        func petals(_ kind: CityFireworks.Kind, _ radius: Float) -> Float {
            let share: Float = switch kind { case .ring: 0.5; case .palm: 0.7; case .crossette: 0.7; case .willow: 0.9; case .crackle: 0.3; default: 1.1 }
            return max(8, (230 * rich * share * min(1.4, max(0.55, radius / 40)) / 4).rounded(.down) * 4)
        }
        for cue in Self.show.cues {
            let age = t - cue.at
            guard age > -CityShow.rise, age < cue.life, case .flower(let kind) = cue.effect else { continue }
            let center = SIMD2(size.x * cue.x, ground - cue.height), first = Self.color(cue.tone, paint), second = Self.color(cue.second, paint)
            if cue.hasTail, age < 0.5 {
                let from = SIMD2(center.x + (cue.seed - 0.5) * 34, ground - 6)
                bloom(CityTheme.Burst(place: SIMD4(from.x, from.y, min(CityShow.rise, age + CityShow.rise), 0), look: SIMD4(8, cue.seed, 1, CityShow.rise),
                                      first: SIMD4(paint.gold, quality == 0 ? 6 : 14), second: SIMD4(paint.gold, trail), path: SIMD4(center.x, center.y, CityShow.rise, age >= 0 ? age : -1)))
            }
            if age >= 0 {
                let radius = cue.radius * fit * (0.80 + 0.20 * min(1.4, amount))
                bloom(CityTheme.Burst(place: SIMD4(center.x, center.y, age + 0.03, radius), look: SIMD4(Float(kind.rawValue), cue.seed, 1, cue.life),
                                      first: SIMD4(first, petals(kind, radius)), second: SIMD4(second, trail), path: .zero))
            }
        }
        for burst in accents {
            bloom(CityTheme.Burst(place: SIMD4(burst.center.x, burst.center.y, burst.age + 0.05, burst.radius), look: SIMD4(Float(burst.kind.rawValue), burst.seed, burst.strength, burst.life),
                                  first: SIMD4(paint.tones[burst.tone], petals(burst.kind, burst.radius)), second: SIMD4(paint.gold, trail), path: .zero))
        }
        guard let sparks = pipeline(1) else { return }
        encoder.setRenderPipelineState(sparks)
        let bank = CityDrop.mortars(width: size.x), tall = CityLayout.landmarkHeight
        func fire(_ group: Float, _ count: Float, age: Float, place: SIMD4<Float>, more: SIMD4<Float>, _ first: SIMD3<Float>, _ second: SIMD3<Float>, points: Float) {
            let call = Call(call: SIMD4(group, count, points, age), place: place, more: more, first: SIMD4(first, 1), second: SIMD4(second, 1))
            encoder.setUniforms(call, index: 0, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * Int(points), instanceCount: Int(count))
        }
        let line = max(5, trail - 3)
        if t < CityShow.climb + 4.2 {
            fire(0, 26 * 18 * (quality == 0 ? 1 : 4), age: t, place: SIMD4(0, tall, 84 * fit, 0), more: SIMD4(0.37, 0, 1, amount), paint.gold, paint.tones[1], points: line)
        }
        for cue in Self.show.cues {
            let age = t - cue.at
            guard age >= 0, age < cue.life, cue.effect.group > 0 else { continue }
            let more = SIMD4(cue.seed, cue.life, cue.strength, amount), first = Self.color(cue.tone, paint), second = Self.color(cue.second, paint)
            let tower = SIMD4(0, tall, cue.radius * fit, 0)
            switch cue.effect {
            case .flower: break
            case .banks: fire(1, Float(bank.count) * 24, age: age, place: SIMD4(Float(bank.count), bank.gap, cue.radius, cue.x), more: more, first, second, points: line)
            case .wings: fire(2, 140 * (3 * rich).rounded(), age: age, place: tower, more: more, first, second, points: line)
            case .crown: fire(3, (330 * rich).rounded(), age: age, place: tower, more: more, first, second, points: line)
            case .rain: fire(4, (1500 * rich).rounded(), age: age, place: tower, more: more, first, second, points: 5)
            case .strobe: fire(5, (120 * rich).rounded(), age: age, place: SIMD4(size.x * cue.x, ground - cue.height, cue.radius * fit, 0), more: more, first, second, points: 2)
            }
        }
    }

    /// 元旦的爆點：年份。
    func drawYear(_ encoder: any MTLRenderCommandEncoder, pulse: BeatPulse, view: [SIMD4<Float>], paint: Paint, amount: Float) {
        guard writesYear, let points, let pipeline = pipeline(3) else { return }
        let size = view[0], ground = view[1].x, fit = min(1.12, size.x / 402), half = drones.year.reduce(0) { max($0, abs($1.x)) }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(points, offset: 0, index: 2)
        encoder.setUniforms(YearCall(place: SIMD4(size.x * 0.315, ground - 78, 62 * fit, pulse.age + 0.03), first: SIMD4(paint.gold, pulse.strength * (0.65 + 0.35 * min(1.4, amount))),
                                     second: SIMD4(simd_mix(paint.tones[1], paint.silver, SIMD3(repeating: 0.2)), half)), index: 0, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 16, instanceCount: drones.year.count)
    }
}
