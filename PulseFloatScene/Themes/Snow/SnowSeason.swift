import Metal
import PulseFloatCore
import simd

/// 聖誕節的雪夜：平常的畫面多了樹下的禮物與門上的花圈；音樂中每隔一兩分鐘有一架小雪橇橫過月亮；
/// 爆點時雪橇由遠處飛到眼前再爬升進月亮，抖落的金粉排成 Merry Christmas。只在 12 月 24、25 日建立，平常完全不存在。
///
/// 位置全部由經過的秒數解析計算。停止播放時字立刻開始散開，3 秒內全部收斂。
@MainActor
final class SnowSeason {
    /// 與 MSL 的 `DustCall` 逐位元相同。
    private struct DustCall: BitwiseCopyable { var clock, text: SIMD4<Float> }

    /// 字停留到起飛後幾秒；散開需要的秒數。
    static let farewell: Float = 7.2
    static let dissolve: Float = 2.4
    private static let letters = 3000, loose = 1100, trackCount = 64
    /// 兩次月亮前的飛行至少隔多久：60...100 秒。
    private static func pause(_ count: Int) -> Float { 60 + 40 * SnowLayout.hash(count, 24) }

    private let context: GPUContext
    private let bodyRing: GPURing
    /// 大場面：起飛後的秒數；沒有時是 −1。
    private(set) var flight: Float = -1
    /// 字開始散開後的秒數；還沒開始是 −1。
    private(set) var leaving: Float = -1
    /// 月亮前的小雪橇飛了幾秒；沒有時是 −1。
    private(set) var pass: Float = -1
    private var passLeaving: Float = -1
    private var waited: Float = 0
    private var passes = 0

    private var bodies: [SnowSleigh.Body] = []
    private var width: Float = 0
    private var hero = SnowSleigh.flight(width: 402), moon = SnowSleigh.moonPass(width: 402)
    private var heroTrack: [SIMD4<Float>] = [], moonTrack: [SIMD4<Float>] = []
    private var gifts: [SIMD4<Float>] = []
    private var line: [SIMD2<Float>] = []
    private var marks: (any MTLBuffer)?
    private var text = SIMD4<Float>(0, 0, 0, 0)
    private var warm = false

    init(context: GPUContext) {
        self.context = context
        bodyRing = GPURing(device: context.device, label: "snow sleigh")
        bodies.reserveCapacity(48)
    }

    var isAtRest: Bool { flight < 0 && pass < 0 }

    /// calm：減少動態效果，只留裝飾（爆點在 `SceneRenderer` 就已經拿掉了）。
    func update(beat: BeatField, calm: Bool) {
        let dt = beat.dt, playing = beat.activity > 0.5
        if beat.dropHit != nil, !calm { (flight, leaving, pass) = (0, -1, -1) } else if flight >= 0 {
            flight += dt
            if leaving >= 0 { leaving += dt } else if !playing || flight >= Self.farewell { leaving = 0 }
            if leaving >= Self.dissolve, flight >= hero.duration { (flight, leaving) = (-1, -1) }
        }
        if pass >= 0 {
            pass += dt
            if passLeaving >= 0 { passLeaving += dt } else if !playing { passLeaving = 0 }
            if pass >= moon.duration + 1.2 || passLeaving >= 1.6 { pass = -1 }
        } else if playing {
            waited += dt
            if waited > Self.pause(passes), !calm, flight < 0, beat.tension < 0.1, let hit = beat.kickHit, hit.strength > 0.7 {
                (pass, passLeaving, waited) = (0, -1, 0)
                passes += 1
            }
        }
    }

    // MARK: - 佈局

    private func arrange(_ layout: SnowLayout) {
        guard width != layout.width || gifts.isEmpty else { return }
        width = layout.width
        hero = .flight(width: width)
        moon = .moonPass(width: width)
        func track(_ sleigh: SnowSleigh) -> [SIMD4<Float>] {
            (0..<Self.trackCount).map { SIMD4(sleigh.sleigh(at: sleigh.duration * Float($0) / Float(Self.trackCount - 1)), 0) }
        }
        (heroTrack, moonTrack) = (track(hero), track(moon))
        // 樹下的禮物：底部中心、半寬、高；種類、紙、花紋、側面。由後往前排。
        let foot = SIMD2(layout.hero.x, layout.hero.y)
        gifts = [
            SIMD4(foot.x - 15, foot.y + 4.0, 4.6, 8.6), SIMD4(0, 1, 2, 1.5), SIMD4(foot.x + 14, foot.y + 4.2, 5.4, 7.0), SIMD4(0, 3, 0, 1.6),
            SIMD4(foot.x - 26, foot.y + 6.2, 5.6, 6.2), SIMD4(0, 0, 1, 1.7), SIMD4(foot.x - 5, foot.y + 6.4, 4.9, 5.6), SIMD4(0, 2, 1, 1.4),
            SIMD4(foot.x + 25, foot.y + 6.6, 4.3, 7.6), SIMD4(0, 0, 2, 1.3), SIMD4(foot.x + 5.5, foot.y + 7.4, 3.6, 3.9), SIMD4(0, 1, 0, 1.1),
            // 門上的花圈。
            SIMD4(layout.cabin.x - 15.1 * 1.12, layout.cabin.y - 4.6 * 1.12, 2.7, 6.4), SIMD4(1, 0, 0, 0),
        ]
        writeLine()
    }

    /// 每一顆金粉在字上的位置，以及雪橇飛過它上方的時刻：字是跟在雪橇後面寫出來的。
    private func writeLine() {
        if line.isEmpty { line = GlyphPoints.sample("Merry Christmas", face: .script, count: Self.letters, even: false) }
        let half = max(0.5, line.reduce(0) { max($0, abs($1.x)) }), size = min(34, width * 0.262 / half)
        text = SIMD4(width * 0.312, 62 - size * 0.5, size, hero.duration)
        let made: [SIMD4<Float>] = line.enumerated().map { index, p in
            let x = text.x + p.x * size, seed = SnowLayout.hash(index, 11)
            var i = 0
            while i < Self.trackCount - 1, heroTrack[i].x < x { i += 1 }
            return SIMD4(p.x, p.y, hero.duration * Float(i) / Float(Self.trackCount - 1) + 0.16 * seed, seed)
        }
        marks = made.isEmpty ? nil : context.device.makeBuffer(bytes: made, length: made.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
    }

    // MARK: - 繪製

    /// 第一次繪製就準備好所有的 pipeline 與字，雪橇起飛的那一幀才不會停頓。
    func prepare(layout: SnowLayout) {
        arrange(layout)
        bodies.removeAll(keepingCapacity: true)
        if flight >= 0 { hero.bodies(at: flight, into: &bodies) } else if pass >= 0 { moon.bodies(at: pass, into: &bodies) }
        guard !warm else { return }
        warm = true
        for (vertex, fragment) in [("snow_gift_vertex", "snow_gift_fragment"), ("snow_sleigh_vertex", "snow_sleigh_fragment"), ("snow_dust_vertex", "snow_dust_fragment")] {
            _ = pipeline(vertex, fragment)
        }
    }

    private func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(SnowShaders.source, vertex: vertex, fragment: fragment, blend: .premultiplied)
    }

    /// 雪橇與字照在雪地、樹梢上的光（加進光貼圖）；沒有飛行時不必呼叫。
    func lights(colors: SnowColors, amount: Float) -> [SnowLights.Sprite] {
        guard flight >= 0 else { return [] }
        func sprite(_ at: SIMD2<Float>, _ radius: SIMD2<Float>, _ color: SIMD3<Float>, _ power: Float) -> SnowLights.Sprite {
            SnowLights.Sprite(place: SIMD4(at.x, at.y, radius.x, radius.y), look: SIMD4(1, 0, 0, 0), color: SIMD4(color, power * min(1.2, 0.5 + 0.5 * amount)))
        }
        var list: [SnowLights.Sprite] = []
        if flight < hero.duration {
            let p = hero.sleigh(at: flight)
            list.append(sprite(SIMD2(p.x + 6 * p.z, p.y + 16 * p.z), SIMD2(64, 44) * (0.25 + 0.75 * p.z), colors.gold * SIMD3(1, 0.86, 0.62), 0.42 * min(1, p.z + 0.3)))
        }
        for body in bodies where body.pose.z == 3 {
            // 紅鼻子的光。
            let nose = SIMD2(body.place.x + body.place.z * 0.87 + body.pose.x * 0.34, body.place.y + body.place.w * 0.87 + body.pose.y * 0.34)
            list.append(sprite(nose, SIMD2(repeating: 6 + 8 * body.look.x), SIMD3(1, 0.20, 0.10), 0.62 * body.look.z))
        }
        let shown = SnowMotion.smooth(1.2, 2.4, flight) * (leaving < 0 ? 1 : 1 - SnowMotion.smooth(0.1, 1.5, leaving))
        if shown > 0 {
            var i = 0
            while i < 5 {
                list.append(sprite(SIMD2(text.x + (Float(i) - 2) * width * 0.105, text.y + text.z * 0.5), SIMD2(width * 0.10, 30), colors.gold * SIMD3(1, 0.80, 0.50), 0.13 * shown))
                i += 1
            }
        }
        return list
    }

    /// 裝飾：疊在合成好的場景上、燈泡與雪的後面。
    func drawGifts(_ encoder: any MTLRenderCommandEncoder, soft: any MTLTexture, view: SnowView, audio: GPUAudio) {
        guard let pipeline = pipeline("snow_gift_vertex", "snow_gift_fragment") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(view, index: 0, vertex: false)
        encoder.setUniforms(view, index: 1, fragment: false)
        encoder.setUniforms(audio, index: 1, vertex: false)
        encoder.setFragmentTexture(soft, index: 0)
        gifts.withUnsafeBytes { raw in if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 0) } }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: gifts.count / 2)
    }

    /// 雪橇、馴鹿與金粉：在樹與燈的前面、近處的雪的後面。
    func drawFlight(_ encoder: any MTLRenderCommandEncoder, matter: any MTLTexture, view: SnowView, audio: GPUAudio, quality: Int) {
        guard !isAtRest else { return }
        encoder.setUniforms(view, index: 1)
        if let buffer = bodyRing.upload(bodies), let pipeline = pipeline("snow_sleigh_vertex", "snow_sleigh_fragment") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentTexture(matter, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bodies.count)
        }
        guard let marks, let pipeline = pipeline("snow_dust_vertex", "snow_dust_fragment") else { return }
        let big = flight >= 0, letters = big ? line.count : 0, share = quality == 0 ? 3 : 1
        let loose = big ? Self.loose / share : 90
        let call = DustCall(clock: SIMD4(big ? flight : pass, big ? leaving : passLeaving, Float(letters), big ? 0 : 1),
                            text: SIMD4(text.x, text.y, text.z, big ? hero.duration : moon.duration))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(marks, offset: 0, index: 0)
        encoder.setUniforms(call, index: 2, fragment: false)
        (big ? heroTrack : moonTrack).withUnsafeBytes { raw in if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 3) } }
        encoder.setUniforms(audio, index: 4, fragment: false)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: letters + loose)
    }
}
