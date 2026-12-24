import Foundation
import Metal
import PulseFloatCore
import simd

/// 城市煙火：隔著河看跨年夜的天際線（Metal）。
///
/// 每棟樓的窗戶由下往上亮到該頻段的音量；天空一直有煙火在升空，大鼓引爆最高的那一發，
/// 爆炸的光沿著樓緣勾邊，並拉長映在水面上。`CityLayout` 排樓、`CityFireworks` 決定何時何地開花，
/// 火花的軌跡、窗格與倒影都在 shader 裡解析計算，沒有任何跨幀的 GPU 狀態。
@MainActor
final class CityTheme: GPUTheme {
    private struct Tower: BitwiseCopyable {
        var box, look, state: SIMD4<Float>
    }

    /// 與 MSL 的 `CityBurst` 逐位元相同。
    struct Burst: BitwiseCopyable {
        var place, look, first, second, path: SIMD4<Float>
    }

    struct Colors {
        var tones = [SIMD3<Float>](repeating: SIMD3(repeating: 1), count: 3)
        var gold = SIMD3<Float>(1, 0.7, 0.36), silver = SIMD3<Float>(0.9, 0.95, 1)
        var warm = SIMD3<Float>(1, 0.76, 0.46), cool = SIMD3<Float>(0.78, 0.88, 1)
        var body = SIMD3<Float>(0.03, 0.04, 0.08), haze = SIMD3<Float>(0.1, 0.16, 0.3)
        var neutral: Float = 0
    }

    private static let bandCount = 48
    private static let lightCount = 10

    let context: GPUContext
    private let glow: GlowPass
    private let ring: GPURing
    private var settings = SceneSettings()
    private(set) var colors = Colors()
    private var beat = BeatField()
    private(set) var show = CityFireworks()
    private(set) var drop = CityDrop()
    /// 只在跨年的兩天存在；平常是 nil，畫面與成本完全不變。
    private(set) var season: CitySeason?
    private var pointer = PointerField()
    private(set) var touch: CityTouch?
    /// 演出中沒有音樂時水面照樣流動；之後停在那裡，不跳回去。
    private var drift: Float = 0

    private var levels = [Float](repeating: 0, count: CityTheme.bandCount)
    private var peaks = [Float](repeating: 0, count: CityTheme.bandCount)
    private var tower: Float = 0, crown: Float = 0, snapSeed: Float = 0

    private var city: [CityBuilding] = []
    private var cityWidth: Float = 0
    private var towers: [Tower] = []
    private var view: [SIMD4<Float>] = []
    private var sparkTexture: (any MTLTexture)?, cityTexture: (any MTLTexture)?, lightTexture: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "city towers")
        view.reserveCapacity(64)
    }

    var isAtRest: Bool {
        guard touch == nil, beat.isAtRest, show.isEmpty, drop.dark == 0, tower == 0, crown == 0, season?.isAtRest != false else { return false }
        var i = 0
        while i < Self.bandCount {
            if levels[i] != 0 || peaks[i] != 0 { return false }
            i += 1
        }
        return true
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = Self.colors(settings.palette)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func setOccasion(_ occasion: Occasion?, calm: Bool) {
        guard case .newYear(let year, let countdown) = occasion else { season = nil; return }
        if season == nil { season = CitySeason(context: context, year: year) }
        season?.set(year: year, countdown: countdown, calm: calm)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        let frame = season?.tamed(frame) ?? frame
        beat.update(frame: frame, dt: dt)
        let step = beat.dt
        var i = 0
        while i < Self.bandCount {
            // 分析端的尾音以指數趨近 0，永遠不會剛好是 0：看不見的部分直接歸零，才進得了靜止。
            let level = BeatField.resample(frame.values, i, of: Self.bandCount), peak = BeatField.resample(frame.peaks, i, of: Self.bandCount)
            levels[i] = approach(levels[i], level < 1e-3 ? 0 : level, dt: step, attack: 0.015, release: 0.10, snap: 2e-3)
            peaks[i] = peak < 1e-3 ? 0 : peak
            i += 1
        }
        tower = approach(tower, min(1, 0.25 * beat.level + 0.85 * beat.bass), dt: step, attack: 0.02, release: 0.16)
        crown = max(approach(crown, 0, dt: step, attack: 0.02, release: 0.18), beat.kickNow)
        if let hit = beat.snapHit { snapSeed = hit.seed }
        drop.update(beat: beat)
        // 張力與爆點的開頭不再有新的煙火升空；打擊仍然會開花。
        show.update(beat: beat, amount: settings.effects.amount, holding: drop.holdsLaunches, muted: season?.mutesFireworks == true)
        if let season {
            season.update(beat: beat, dt: dt, amount: settings.effects.amount, width: max(100, cityWidth))
            if season.flows { drift += beat.dt }
        }
        react(dt: step)
    }

    private func react(dt: Float) {
        guard touch != nil || !pointer.isIdle, cityWidth > 0 else { return }
        var hand = touch ?? CityTouch()
        touch = nil
        let story = max(beat.tension, drop.isActive ? max(0, 1.2 - drop.pulse.age / 1.6) : 0)
        hand.update(pointer, city: city, width: cityWidth, weight: 1 - 0.6 * min(1, story * 1.5), amount: settings.effects.amount, dt: dt)
        if hand.isActive { touch = hand }
    }

    func encode(_ pass: GPUPass) {
        // 比例接近方形的視窗以寬度決定大小，多出來的高度是天空。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(0.01, min(height / CityLayout.designHeight, width / (CityLayout.designHeight * 1.2)))
        let size = SIMD2(width, height) / unit
        if abs(size.x - cityWidth) > 0.01 {
            cityWidth = size.x
            city = CityLayout.make(width: size.x)
        }
        show.resize(size)
        prepareTextures(pass)
        fillView(pass, size: size, unit: unit)
        season?.adjust(&view, paint: (colors.tones, colors.gold, colors.silver), amount: 0.55 + 0.45 * settings.effects.amount, kick: beat.kick)
        let staged = drop.isStaged || season?.isStaged == true || touch != nil
        fillTowers()
        guard let sparkTexture, let cityTexture, let lightTexture, let towerBuffer = ring.upload(towers) else {
            pass.encoder()?.endEncoding()
            return
        }

        if let encoder = pass.encoder(to: sparkTexture, label: "city fireworks") {
            drawFireworks(encoder)
            encoder.endEncoding()
        }
        if let encoder = pass.encoder(to: cityTexture, label: "city skyline") {
            let look = staged ? "city_tower_staged" : "city_tower_fragment"
            if let pipeline = context.renderPipeline(CityShaders.source, vertex: "city_tower_vertex", fragment: look, blend: .premultiplied) {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(towerBuffer, offset: 0, index: 0)
                bindView(encoder, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: towers.count)
            }
            encoder.endEncoding()
        }
        pass.fullscreen(context.renderPipeline(CityShaders.source, fragment: staged ? "city_lights_staged" : "city_lights", format: .rgba16Float), to: lightTexture, label: "city lights") {
            $0.setFragmentTexture(sparkTexture, index: 0)
            $0.setFragmentTexture(cityTexture, index: 1)
            bindView($0, index: 0)
        }
        let levels = switch settings.quality { case .low: 3; case .medium: 4; case .high: 5 }
        let soft = glow.blur(lightTexture, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.55) ?? lightTexture
        pass.fullscreen(context.renderPipeline(CityShaders.source, fragment: staged ? "city_composite_staged" : "city_composite"), label: "city composite") {
            $0.setFragmentTexture(sparkTexture, index: 0)
            $0.setFragmentTexture(cityTexture, index: 1)
            $0.setFragmentTexture(lightTexture, index: 2)
            $0.setFragmentTexture(soft, index: 3)
            bindView($0, index: 0)
        }
    }

    // MARK: - 每幀資料

    private func prepareTextures(_ pass: GPUPass) {
        if cityTexture?.width != pass.width || cityTexture?.height != pass.height {
            cityTexture = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, label: "city skyline")
            lightTexture = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "city lights")
        }
        let divide = settings.quality == .low && pass.scale > 1 ? 2 : 1
        let width = max(1, pass.width / divide), height = max(1, pass.height / divide)
        if sparkTexture?.width != width || sparkTexture?.height != height {
            sparkTexture = context.texture(width: width, height: height, format: .rgba16Float, label: "city fireworks")
        }
    }

    private func bindView(_ encoder: any MTLRenderCommandEncoder, index: Int) {
        view.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            encoder.setVertexBytes(base, length: raw.count, index: index)
            encoder.setFragmentBytes(base, length: raw.count, index: index)
        }
    }

    private func fillView(_ pass: GPUPass, size: SIMD2<Float>, unit: Float) {
        let surface = size.y - CityLayout.designHeight * (1 - CityLayout.waterline)
        let quality: Float = switch settings.quality { case .low: 0; case .medium: 1; case .high: 2 }
        // 視窗放大時窗格放大得慢一點：大畫面有更多窗。
        let grid = max(0.5, pow(unit / 2, 0.38))
        view.removeAll(keepingCapacity: true)
        view.append(SIMD4(size.x, size.y, unit, pass.scale))
        view.append(SIMD4(surface, size.y - surface, quality, settings.effects.amount))
        view.append(SIMD4(beat.kick, beat.snap * min(1.2, 0.4 + 0.6 * settings.effects.amount), snapSeed, Float(beat.time) + drift))
        view.append(SIMD4(beat.activity, tower, crown, grid))
        var i = 0
        while i < 3 { view.append(SIMD4(colors.tones[i], 1)); i += 1 }
        view.append(SIMD4(colors.warm, 1))
        view.append(SIMD4(colors.cool, 1))
        view.append(SIMD4(colors.body, colors.neutral))
        view.append(SIMD4(colors.haze, (0.80 + 0.30 * beat.activity * beat.energy) * (1 - 0.45 * drop.dark)))
        // 每一發爆炸都是一盞燈，引爆的那一幀最亮。
        let amount = 0.55 + 0.45 * settings.effects.amount
        var lights = 0
        let mark = view.count
        while drop.isActive, lights <= CityDrop.willowCount { view.append(dropLight(lights, size: size, surface: surface, amount: amount)); lights += 1 }
        let staged = lights
        while lights < Self.lightCount - 1, let extra = touchLight(lights - staged, size: size, surface: surface, amount: amount) { view.append(extra.light); lights += 1 }
        i = show.bursts.count - 1
        while i >= 0, lights < Self.lightCount - 1 {
            let burst = show.bursts[i]
            let power = burst.strength * amount * (0.75 * exp(-burst.age / 0.16) + 0.42 * max(0, 1 - burst.age / burst.life))
            view.append(SIMD4(burst.center.x, burst.center.y, power, burst.radius * 1.15 + 8))
            lights += 1
            i -= 1
        }
        if let jets = show.jets {
            view.append(SIMD4(jets.center.x, jets.center.y - 56, 0.7 * amount * exp(-jets.age / 0.3), 26))
            lights += 1
        }
        while view.count < mark + Self.lightCount { view.append(.zero) }
        while view.count < mark + Self.lightCount + staged { view.append(SIMD4(colors.gold, 1)) }
        var extra = 0
        while extra < Self.lightCount - 1 - staged, let light = touchLight(extra, size: size, surface: surface, amount: amount) { view.append(light.color); extra += 1 }
        i = show.bursts.count - 1
        while i >= 0, view.count < mark + Self.lightCount + Self.lightCount - 1 {
            view.append(SIMD4(tint(show.bursts[i]).first, 1))
            i -= 1
        }
        if show.jets != nil { view.append(SIMD4(colors.gold, 1)) }
        while view.count < mark + 2 * Self.lightCount { view.append(.zero) }
        let tower = size.x * CityLayout.landmark
        view.append(SIMD4(drop.pulse.age, drop.pulse.strength, beat.tension, drop.pulse.seed))
        view.append(SIMD4(drop.dark, drop.held, tower, max(1, tower, size.x - tower)))
    }

    private func fillTowers() {
        towers.removeAll(keepingCapacity: true)
        var i = 0
        while i < city.count {
            let b = city[i]
            // 遠景略微錯開頻率，前後的樓才不會同高同亮。
            let place = min(1, max(0, b.band + (b.seed - 0.5) * 0.05))
            let drift: Float = b.layer == 0 ? 0.85 : 1
            towers.append(Tower(box: SIMD4(b.x, b.halfWidth, b.height, Float(b.layer)),
                                look: SIMD4(Float(b.roof.rawValue), Float(b.facade), b.seed, b.corner),
                                state: SIMD4(BeatField.sample(levels, at: place) * drift, BeatField.sample(peaks, at: place), place, 0)))
            i += 1
        }
    }

    /// 花的主色與花蕊：垂柳與噴花是金色，其餘在配色裡輪流。
    func tint(_ burst: CityFireworks.Burst) -> (first: SIMD3<Float>, second: SIMD3<Float>) {
        let own = colors.tones[burst.tone % 3], next = colors.tones[(burst.tone + 1) % 3]
        return switch burst.kind {
        case .willow, .jet: (colors.gold, colors.gold)
        case .crackle: (simd_mix(colors.silver, colors.tones[0], SIMD3(repeating: 0.55)), colors.silver)
        case .palm: (burst.seed < 0.5 ? colors.gold : own, colors.gold)
        case .crossette: (own, next)
        default: (own, burst.seed < 0.5 ? colors.gold : next)
        }
    }

    // MARK: - 煙火

    private func drawFireworks(_ encoder: any MTLRenderCommandEncoder) {
        guard let pipeline = context.renderPipeline(CityShaders.source, vertex: "city_spark_vertex", fragment: "city_spark_fragment",
                                                    format: .rgba16Float, blend: .additive) else { return }
        encoder.setRenderPipelineState(pipeline)
        bindView(encoder, index: 1)
        let sparks: Float = switch settings.quality { case .low: 90; case .medium: 160; case .high: 208 }
        let points: Float = switch settings.quality { case .low: 6; case .medium: 9; case .high: 13 }
        var i = 0
        while i < show.shells.count {
            let s = show.shells[i], embers: Float = settings.quality == .low ? 6 : 14
            draw(encoder, Burst(place: SIMD4(s.from.x, s.from.y, s.age, 0), look: SIMD4(8, s.seed, 1, s.climb), first: SIMD4(colors.gold, embers),
                                second: SIMD4(colors.gold, points), path: SIMD4(s.apex.x, s.apex.y, s.climb, s.spent)))
            i += 1
        }
        i = 0
        while i < show.bursts.count { draw(encoder, packed(show.bursts[i], sparks: sparks, points: points)); i += 1 }
        i = 0
        while i < show.crackles.count { draw(encoder, packed(show.crackles[i], sparks: sparks * 0.2, points: 3)); i += 1 }
        if let jets = show.jets { draw(encoder, packed(jets, sparks: sparks * 0.55, points: points)) }
        drawTouch(encoder, size: SIMD2(view[0].x, view[0].y), surface: view[1].x, sparks: sparks, points: points)
        let paint = (tones: colors.tones, gold: colors.gold, silver: colors.silver)
        season?.draw(encoder, flower: pipeline, view: view, paint: paint, beat: beat, amount: settings.effects.amount, quality: settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2)
        if drop.isActive {
            drawDrop(encoder, points: points)
            season?.drawYear(encoder, pulse: drop.pulse, view: view, paint: paint, amount: settings.effects.amount)
        }
    }

    /// 爆點的火花：地標、河岸、三朵金柳，各是一次 instanced draw，位置全在 shader 裡解析計算。
    private func drawDrop(_ encoder: any MTLRenderCommandEncoder, points: Float) {
        guard let pipeline = context.renderPipeline(CityShaders.source, vertex: "city_drop_vertex", fragment: "city_drop_fragment",
                                                    format: .rgba16Float, blend: .additive) else { return }
        encoder.setRenderPipelineState(pipeline)
        let rich: Float = switch settings.quality { case .low: 0.5; case .medium: 0.75; case .high: 1 }
        let bank = CityDrop.mortars(width: view[0].x), gold = SIMD4(colors.gold, 1)
        let tones = (SIMD4(colors.tones[1], 1), SIMD4(colors.tones[2], 1))
        func draw(_ group: Float, _ count: Float, _ place: SIMD4<Float>) {
            let call = CityDropCall(call: SIMD4(group, count, points, 0), place: place, first: gold, second: tones.0, third: tones.1)
            encoder.setUniforms(call, index: 0, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * Int(points), instanceCount: Int(count))
        }
        let shrink = min(1, view[0].x / 402)
        var i = 0
        while i < CityDrop.willowCount, season?.writesYear != true {
            draw(2, (190 * rich).rounded(), drop.willow(i, size: SIMD2(view[0].x, view[0].y), amount: settings.effects.amount))
            i += 1
        }
        draw(0, 176 * (6 * rich).rounded(), SIMD4(0, CityLayout.landmarkHeight, 88 * (0.55 + 0.45 * shrink), 0))
        draw(1, Float(bank.count) * 5 * 6 * 2, SIMD4(Float(bank.count), bank.gap, 98, 0))
    }

    /// 爆點打在城市與空氣上的光：0 是沿著塔身往上爬的火光，其餘是金柳。
    private func dropLight(_ index: Int, size: SIMD2<Float>, surface: Float, amount: Float) -> SIMD4<Float> {
        let age = drop.pulse.age, power = drop.pulse.strength * amount
        if index == 0 {
            let rise = min(1, 0.15 + age / CityDrop.climb), glow = 0.5 * max(0, 1 - age / 1.9) + 0.5 * exp(-age / 0.2)
            return SIMD4(size.x * CityLayout.landmark, surface - CityLayout.landmarkHeight * 0.75 * rise, power * glow, 62)
        }
        let w = drop.willow(index - 1, size: size, amount: settings.effects.amount), since = age - w.w
        return since > 0 ? SIMD4(w.x, w.y, power * (0.7 * exp(-since / 0.2) + 0.40 * max(0, 1 - since / 1.6)), w.z) : .zero
    }

    func packed(_ burst: CityFireworks.Burst, sparks: Float, points: Float) -> Burst {
        let color = tint(burst)
        let share: Float = switch burst.kind { case .ring: 0.5; case .palm: 0.6; case .crossette: 0.62; case .willow: 0.75; default: 1 }
        let count = max(8, (sparks * share * (0.3 + 0.7 * burst.strength) / 4).rounded(.down) * 4)
        // 半幀的提前量：引爆的那一幀就看得到花，不是一個點。
        return Burst(place: SIMD4(burst.center.x, burst.center.y, burst.age + 0.05, burst.radius), look: SIMD4(Float(burst.kind.rawValue), burst.seed, burst.strength, burst.life),
                     first: SIMD4(color.first, count), second: SIMD4(color.second, points), path: .zero)
    }

    func draw(_ encoder: any MTLRenderCommandEncoder, _ burst: Burst) {
        encoder.setUniforms(burst, index: 0, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * Int(burst.second.w), instanceCount: Int(burst.first.w))
    }

    // MARK: - 配色

    private static func colors(_ id: PaletteID) -> Colors {
        let neutral = id == .mono || id == .graphite || id == .lab
        let base = luminous(id, saturation: 0.58, boost: 0.4, light: neutral ? 0.72 : 0.92)
        var colors = Colors()
        colors.tones = [base.0, base.1, base.2]
        let middle = (base.0 + base.1 + 2 * base.2) / 4
        if neutral {
            colors.neutral = 1
            colors.gold = lifted(SIMD3(1, 0.86, 0.66), id == .lab ? 0 : 0.35)
            colors.warm = lifted(SIMD3(1, 0.84, 0.62), id == .lab ? 0 : 0.3)
            colors.body = SIMD3(0.045, 0.048, 0.056)
            colors.haze = middle * 0.20
        } else {
            colors.body = SIMD3(0.026, 0.036, 0.075) + middle * 0.018
            colors.haze = simd_mix(SIMD3(0.10, 0.16, 0.36), middle * 0.42, SIMD3(repeating: 0.55))
        }
        return colors
    }
}
