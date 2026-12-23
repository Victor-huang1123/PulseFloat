import Foundation
import Metal
import PulseFloatCore
import simd

/// 「軌道」：頻譜從行星發光的地平線升起。整個場景是一個 fragment shader（`OrbitShaders`）：
/// 行星夜面隨音訊時鐘轉動，大氣隨低音變厚，大鼓讓右側的太陽探頭、晨昏線掃過地面、光沿地平線往兩側跑並升起激波。
/// CPU 只維護包絡、彈簧與事件；沒有聲音時停在黎明前的靜止構圖。顏色見 `SpaceInk`：深色與淺色桌布用同一組像素。
@MainActor
final class OrbitTheme: GPUTheme {
    private struct Wave {
        var age: Float = 0
        var strength: Float = 0
    }

    private struct Meteor {
        /// 起點與每秒位移（以視窗寬、高為 1）。
        var start = SIMD2<Float>(0, 0)
        var velocity = SIMD2<Float>(0, 0)
        var age: Float = 0
        var strength: Float = 0
    }

    private static let waveLife: Float = 1.5
    private static let meteorLife: Float = 0.85
    /// 日出點在頻段範圍內的位置（−1 左…+1 右）。
    private static let sunPosition: Float = 0.60
    /// 對數頻率尺上的十倍頻。
    private static let scaleLabels: [(hertz: Float, text: String)] = [(100, "100 Hz"), (1000, "1 kHz"), (10000, "10 kHz")]

    private let context: GPUContext
    private let stage: SpaceStage
    private let canvas: Canvas2D
    private let bandRing: GPURing
    private var labels: (any MTLTexture)?
    private var labelKey = ""

    private var settings = SceneSettings()
    private var ink = SpaceInk(.aurora)
    private var beat = BeatField()
    private var drums = SpaceDrums()
    private var drop = OrbitDrop()

    private var heights: [Float] = []
    private var speeds: [Float] = []
    private var averages: [Float] = []
    private var peaks: [Float] = []
    private var bands: [SIMD4<Float>] = []
    private var bandsMoving = false

    private var bass: Float = 0
    private var energy: Float = 0
    private var sunrise: Float = OrbitTheme.restingSunrise
    private var spin: Float = 0.9
    private var scroll: Float = 0
    private var satellite: Float = 3.9
    private var trail: Float = 0
    private var waves = [Wave](repeating: Wave(), count: 4)
    private var meteors = [Meteor](repeating: Meteor(), count: 2)
    private var sinceMeteor: Float = 2

    private static let restingSunrise: Float = 0.20

    init(context: GPUContext) {
        self.context = context
        stage = SpaceStage(context: context)
        canvas = Canvas2D(context: context)
        bandRing = GPURing(device: context.device, label: "orbit bands")
    }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        ink = SpaceInk(settings.palette)
    }

    var ownsDrop: Bool { true }

    var isAtRest: Bool {
        guard beat.isAtRest, drop.isAtRest, drums.isAtRest, !bandsMoving, bass == 0, energy == 0, trail == 0, sunrise == Self.restingSunrise else { return false }
        var index = 0
        while index < waves.count {
            if waves[index].strength > 0 { return false }
            index += 1
        }
        return meteors[0].strength == 0 && meteors[1].strength == 0
    }

    // MARK: - 狀態

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drums.update(beat)
        drop.update(beat)
        let step = beat.dt, amount = settings.effects.amount, activity = beat.activity
        moveBands(frame, dt: step, amount: amount)

        bass = approach(bass, beat.bass * activity, dt: step, attack: 0.05, release: 0.22)
        energy = approach(energy, min(1, beat.energy * 1.6) * activity, dt: step, attack: 0.06, release: 0.3)
        trail = approach(trail, activity * (0.35 + 0.5 * bass), dt: step, attack: 0.3, release: 0.28)
        let dawn = Self.restingSunrise + 0.10 * activity + 0.80 * amount * drums.thump - 0.10 * drums.anticipation
        sunrise = approach(sunrise, drop.sunrise(max(0.05, dawn), amount: amount), dt: step, attack: 0.012, release: 0.06)
        // 大鼓推一下自轉，像行星被低音撥動。
        spin = (spin + step * activity * (0.022 + 0.040 * bass + 0.10 * amount * drums.thump)).truncatingRemainder(dividingBy: 2 * .pi)
        scroll = (scroll + step * activity * (1.6 + 3 * bass)).truncatingRemainder(dividingBy: 5824)
        satellite = (satellite + step * activity * (0.16 + 0.42 * bass)).truncatingRemainder(dividingBy: 2 * .pi)
        moveEvents(dt: step, amount: amount)
    }

    /// 每個頻段一根有阻尼的彈簧：起音略微衝過頭再回來，並加重瞬間的變化。
    private func moveBands(_ frame: SpectrumFrame, dt: Float, amount: Float) {
        let count = frame.values.count
        if heights.count != count {
            heights = [Float](repeating: 0, count: count)
            speeds = heights
            averages = heights
            peaks = heights
        }
        bandsMoving = false
        let average = 1 - exp(-dt / 0.28)
        let steps = springSteps(dt), step = dt / Float(steps)
        var index = 0
        while index < count {
            let value = BeatField.sample(frame.values, index)
            averages[index] += (value - averages[index]) * average
            let punch = max(0, value - averages[index])
            let target = value < 0.004 ? 0 : min(1, value * 0.84 + punch * (0.35 + 0.45 * amount))
            var height = heights[index], speed = speeds[index]
            let stiffness: Float = target > height ? 3000 : 900, damping: Float = target > height ? 66 : 50
            var pass = 0
            while pass < steps {
                speed += ((target - height) * stiffness - speed * damping) * step
                height += speed * step
                pass += 1
            }
            if !height.isFinite || !speed.isFinite { height = target; speed = 0 }
            if target == 0 && height < 0.004 && abs(speed) < 0.2 { height = 0; speed = 0 }
            if height < 0 { height = 0; speed = max(0, speed) }
            heights[index] = min(1.08, height)
            speeds[index] = speed
            let peak = BeatField.sample(frame.peaks, index)
            peaks[index] = peak < 0.015 ? 0 : peak
            if averages[index] < 1e-4 { averages[index] = 0 }
            if heights[index] != 0 || peaks[index] != 0 { bandsMoving = true }
            index += 1
        }
    }

    private func moveEvents(dt: Float, amount: Float) {
        var index = 0
        while index < waves.count {
            if waves[index].strength > 0 {
                waves[index].age += dt
                if waves[index].age >= Self.waveLife { waves[index] = Wave() }
            }
            index += 1
        }
        index = 0
        while index < meteors.count {
            if meteors[index].strength > 0 {
                meteors[index].age += dt
                if meteors[index].age >= Self.meteorLife { meteors[index] = Meteor() }
            }
            index += 1
        }
        sinceMeteor = min(60, sinceMeteor + dt * beat.activity)
        guard let kick = beat.kickHit else { return }
        let hit = kick.strength, seed = kick.seed
        launch(Wave(age: 0, strength: hit * pow(amount, 0.8)))
        // 偶爾有一顆流星：夠強的起音、隔夠久，而且不是每次都有。
        guard hit > 0.6, sinceMeteor > 3.2 / max(0.5, amount), seed > 0.35 else { return }
        sinceMeteor = 0
        let slot = meteors[0].strength > 0 ? 1 : 0
        let leftward: Float = seed > 0.68 ? -1 : 1
        meteors[slot] = Meteor(start: SIMD2(leftward > 0 ? 0.10 + 0.4 * seed : 0.98 - 0.3 * seed, 0.06 + 0.16 * seed),
                               velocity: SIMD2(leftward * (0.62 + 0.2 * seed), 0.42 + 0.25 * (1 - seed)), age: 0, strength: min(1, hit * 1.1))
    }

    /// 取代目前最不顯眼的一道波；密集的輕拍不會擠掉還在路上的重拍。
    private func launch(_ wave: Wave) {
        var slot = 0, least = Float.infinity, index = 0
        while index < waves.count {
            let weight = waves[index].strength * (1 - waves[index].age / Self.waveLife)
            if weight < least { least = weight; slot = index }
            index += 1
        }
        waves[slot] = wave
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let quality = settings.quality, small = pass.isThumbnail
        guard let scene = stage.prepare(pass, resolution: quality == .low && !small ? 0.75 : 1) else { return }
        let size = pass.size, unit = max(0.25, size.y / 155)
        // 與舊版相同的地平線：頂點在 70% 高，頻段橫跨 76% 寬。
        let apex = size.y * (small ? 0.72 : 0.70), reach = max(1, size.x * 0.38), sag = max(1, size.y * 0.16)
        let radius = (reach * reach + sag * sag) / (2 * sag)
        let halfAngle = asin(min(1, reach / radius))
        let longest = max(1, apex - size.y * 0.075 - 8 * unit)
        let count = gatherBands(limit: Int(2 * reach / (small ? 2.6 : 2.0)))
        let center = SIMD2(size.x / 2, apex + radius), labelled = !small && size.x >= 160
        let fontSize = Self.fontSize(unit)
        func label(_ index: Int) -> SIMD4<Float> {
            guard labelled else { return SIMD4(-1e4, -1e4, 0, 0) }
            let place = labelPlace(index, center: center, radius: radius, halfAngle: halfAngle, unit: unit)
            return SIMD4(place.x, place.y, Float(Self.scaleLabels[index].text.count) * 0.30 * fontSize, 0.45 * fontSize)
        }

        let amount = settings.effects.amount, star = drop.star(unit: unit, amount: amount)
        let sunAngle = halfAngle * Self.sunPosition, sun = center + SIMD2(sin(sunAngle), -cos(sunAngle)) * (radius + star.x)
        // 張力把衛星的軌道拉向太陽、縮小。
        let path = SIMD4(size.x / 2, apex - size.y * 0.09, size.x * 0.42, size.y * 0.42), caught = SIMD4(sun.x, sun.y, size.x * 0.16, size.y * 0.17)
        var uniforms = OrbitUniforms(
            audio: beat.uniforms(pass, colors: ink.tint, effects: settings.effects),
            ink0: SIMD4(ink.line.0, ink.neutral), ink1: SIMD4(ink.line.1, 0), ink2: SIMD4(ink.line.2, 0), deep: SIMD4(ink.deep, 0),
            planet: SIMD4(center.x, center.y, radius, apex),
            span: SIMD4(halfAngle, longest, Float(count), stage.scale),
            sun: SIMD4(halfAngle * Self.sunPosition, sunrise, drums.anticipation, unit),
            motion: SIMD4(spin, scroll, bass, energy),
            orbit: drop.pull > 0 ? path + (caught - path) * drop.pull : path,
            satellite: SIMD4(cos(-0.07), sin(-0.07), satellite, trail),
            detail: SIMD4(quality == .high ? 2 : (quality == .medium ? 1 : 0), small ? 1 : 0, 0, 0),
            meteor0: line(meteors[0], size), meteor1: line(meteors[1], size),
            meteorLight: SIMD4(light(meteors[0]), light(meteors[1]), 0, 0),
            wave0: uniform(waves[0]), wave1: uniform(waves[1]), wave2: uniform(waves[2]), wave3: uniform(waves[3]),
            label0: label(0), label1: label(1), label2: label(2),
            star: star, rays: drop.rays(amount: amount))
        uniforms.audio.view.z = pass.scale
        let bandBuffer = bandRing.upload(bands)
        pass.fullscreen(context.renderPipeline(OrbitShaders.source, fragment: "orbit_scene", format: .rgba16Float), to: scene, label: "orbit scene") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
            $0.setFragmentBuffer(bandBuffer, offset: 0, index: 1)
        }
        if drop.isActive && !small { drawDrop(pass, to: scene, drop.uniforms(uniforms, size: size, sun: sun, amount: amount)) }
        drawLabels(pass, size: size, center: center, radius: radius, halfAngle: halfAngle, unit: unit)
        let grade = SpaceStage.Grade(light: SIMD4(0.85 + 0.15 * settings.effects.amount, 1, 20 * unit, 11 * unit),
                                     frame: SIMD4(size.x, size.y, labels == nil ? 0 : 1, 1.25))
        stage.finish(pass, grade: grade, levels: small ? 3 : (quality == .low ? 4 : 6), spread: 0.55, threshold: 0.55, labels: labels)
    }

    /// 軌道與震波、彗尾、行星，依序疊在場景上。
    private func drawDrop(_ pass: GPUPass, to scene: any MTLTexture, _ uniforms: OrbitDropUniforms) {
        let shader = OrbitShaders.source, format = MTLPixelFormat.rgba16Float
        guard let rings = context.renderPipeline(shader, fragment: "world_rings", format: format, blend: .premultiplied),
              let tails = context.renderPipeline(shader, vertex: "world_tail_vertex", fragment: "world_tail_fragment", format: format, blend: .premultiplied),
              let worlds = context.renderPipeline(shader, vertex: "world_vertex", fragment: "world_fragment", format: format, blend: .premultiplied),
              let encoder = pass.encoder(to: scene, clear: false, label: "orbit drop") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setRenderPipelineState(rings)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(tails)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (OrbitDropShaders.segments + 1), instanceCount: 2 * OrbitDropShaders.worlds)
        encoder.setRenderPipelineState(worlds)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 2 * OrbitDropShaders.worlds)
        encoder.endEncoding()
    }

    /// 把頻段裝進上傳用的陣列；視窗太窄時相鄰頻段取最大值合併。
    private func gatherBands(limit: Int) -> Int {
        let count = heights.count, shown = min(count, max(1, limit))
        bands.removeAll(keepingCapacity: true)
        var index = 0
        while index < shown {
            let from = index * count / shown, to = max(from + 1, (index + 1) * count / shown)
            var height: Float = 0, peak: Float = 0
            var k = from
            while k < to {
                height = max(height, heights[k])
                peak = max(peak, peaks[k])
                k += 1
            }
            if drop.isActive {
                let place = 0.5 + 0.38 * (2 * (Float(index) + 0.5) / Float(shown) - 1)
                height = min(1.15, height * drop.beamScale(reach: abs(place - 0.5 - 0.38 * Self.sunPosition), amount: settings.effects.amount))
            }
            bands.append(SIMD4(height, max(height, peak), 0, 0))
            index += 1
        }
        if bands.isEmpty { bands.append(.zero) }
        return shown
    }

    private func uniform(_ wave: Wave) -> SIMD4<Float> { SIMD4(wave.age, wave.strength, 0, 0) }

    private func light(_ meteor: Meteor) -> Float {
        guard meteor.strength > 0 else { return 0 }
        let t = meteor.age / Self.meteorLife
        return meteor.strength * simd_smoothstep(0, 0.18, t) * (1 - simd_smoothstep(0.45, 1, t))
    }

    private func line(_ meteor: Meteor, _ size: SIMD2<Float>) -> SIMD4<Float> {
        guard meteor.strength > 0 else { return .zero }
        let velocity = meteor.velocity * SIMD2(size.x, size.y)
        let head = meteor.start * size + velocity * meteor.age
        // 尾巴先拉長、熄滅時縮短。
        let length = min(meteor.age, 0.24) * (1 - 0.5 * simd_smoothstep(0.5, 1, meteor.age / Self.meteorLife))
        let tail = head - velocity * length
        return SIMD4(head.x, head.y, tail.x, tail.y)
    }

    /// 字級（pt）：小視窗不縮得比視窗快，大視窗也不等比例放大。
    private static func fontSize(_ unit: Float) -> Float { 9 * (unit < 1 ? unit : unit.squareRoot()) }

    /// 第 index 個頻率標籤的中心：在自己的刻度正下方，沿著地平線的弧排列。
    private func labelPlace(_ index: Int, center: SIMD2<Float>, radius: Float, halfAngle: Float, unit: Float) -> SIMD2<Float> {
        let position = log(Self.scaleLabels[index].hertz / 30) / log(16000.0 / 30)
        let angle = halfAngle * (2 * position - 1), distance = radius - 9.5 * unit - 0.5 * Self.fontSize(unit)
        return center + SIMD2(sin(angle), -cos(angle)) * distance
    }

    /// 文字只在尺寸或配色改變時畫一次到自己的貼圖，之後每幀由合成 shader 疊上。
    /// 平常的小視窗只留三個十倍頻，字才夠大；軌道方程式等視窗夠大才出現在左上角的天空。
    private func drawLabels(_ pass: GPUPass, size: SIMD2<Float>, center: SIMD2<Float>, radius: Float, halfAngle: Float, unit: Float) {
        guard !pass.isThumbnail, size.x >= 160 else {
            labels = nil
            labelKey = ""
            return
        }
        let key = "\(pass.width)x\(pass.height)x\(pass.scale)/\(settings.palette.rawValue)"
        guard key != labelKey else { return }
        labelKey = key
        if labels?.width != pass.width || labels?.height != pass.height {
            labels = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, label: "orbit labels")
        }
        guard let labels else { return }
        let fontSize = Self.fontSize(unit), bright = lifted(ink.tint.0, 0.60)
        canvas.begin(pass)
        var index = 0
        while index < Self.scaleLabels.count {
            let place = labelPlace(index, center: center, radius: radius, halfAngle: halfAngle, unit: unit)
            canvas.text(Self.scaleLabels[index].text, x: place.x, y: place.y + 0.35 * fontSize, size: fontSize, weight: .bold,
                        color: SIMD4(bright, 0.95), align: .center)
            index += 1
        }
        if size.x >= 520 {
            canvas.text("r = a(1−e²)/(1+e·cosθ)", x: size.x * 0.055, y: size.y * 0.125, size: 0.9 * fontSize, color: SIMD4(ink.text, 0.85))
        }
        canvas.end(pass, to: labels, bloom: 0)
    }
}
