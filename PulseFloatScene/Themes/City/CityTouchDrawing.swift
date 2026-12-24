import Foundation
import Metal
import simd

/// 與 MSL 的 `CityBeam` 逐位元相同；欄位說明見 `CityTouchShader`。
struct CityBeam: BitwiseCopyable {
    var line, look, color: SIMD4<Float>
}

/// 觸碰的東西都畫進煙火那張貼圖：光暈、樓緣的反光與水面的倒影就會跟著來。
extension CityTheme {
    /// 觸碰帶來的燈（位置、強度、半徑與顏色），排在音樂的煙火前面。
    func touchLight(_ index: Int, size: SIMD2<Float>, surface: Float, amount: Float) -> (light: SIMD4<Float>, color: SIMD4<Float>)? {
        guard let touch else { return nil }
        if index == 0 {
            // 手所在的那團光也照亮附近的樓緣。
            let place = SIMD2(touch.spot.x * size.x, surface - max(2, touch.spot.y))
            return (SIMD4(place.x, place.y, (touch.calm ? 0.55 : 0.22) * touch.light, touch.calm ? 34 : 22), SIMD4(beamColor, 1))
        }
        guard index <= touch.rockets.count else { return nil }
        let rocket = touch.rockets[index - 1], since = rocket.age - CityTouch.climb
        let color = SIMD4(tint(flower(rocket, size: size, surface: surface)).first, 1)
        let goal = SIMD2(rocket.to.x * size.x, surface - rocket.to.y)
        if rocket.isQuiet {
            let rise = min(1, 0.35 + rocket.age / 0.25), fall = max(0, 1 - rocket.age / 1.6)
            return (SIMD4(goal.x, goal.y, 0.9 * rocket.power * rise * fall * fall, 40), color)
        }
        guard since >= 0 else {
            // 炮口的火光在按下的那一幀最亮，接著跟著光點往上竄。
            let s = min(1, rocket.age / CityTouch.climb), rise = 1 - (1 - s) * (1 - s)
            let from = SIMD2(rocket.from.x * size.x, surface - rocket.from.y - 2)
            return (SIMD4(from.x + (goal.x - from.x) * s, from.y + (goal.y - from.y) * rise, 0.55 + 1.1 * exp(-rocket.age / 0.08), 22), SIMD4(colors.gold, 1))
        }
        let power = rocket.power * amount * (0.85 * exp(-since / 0.16) + 0.42 * max(0, 1 - since / CityTouch.bloom))
        return (SIMD4(goal.x, goal.y, power, 52), color)
    }

    /// 探照燈的顏色：帶一點配色的冷白，淺色桌布上也看得出來。
    private var beamColor: SIMD3<Float> { simd_mix(colors.cool, colors.tones[1], SIMD3(repeating: 0.42)) }

    func drawTouch(_ encoder: any MTLRenderCommandEncoder, size: SIMD2<Float>, surface: Float, sparks: Float, points: Float) {
        guard let touch else { return }
        if touch.light > 0, !touch.calm, touch.lamps.count == 2,
           let pipeline = context.renderPipeline(CityShaders.source, vertex: "city_beam_vertex", fragment: "city_beam_fragment", format: .rgba16Float, blend: .additive) {
            encoder.setRenderPipelineState(pipeline)
            func spot(_ place: SIMD2<Float>) -> SIMD2<Float> { SIMD2(place.x * size.x, surface - place.y) }
            var index = 0
            while index < 3 {
                let lamp = touch.lamps[index % 2], middle = simd_mix(touch.lamps[0].aim, touch.lamps[1].aim, SIMD2(repeating: 0.5))
                let from = spot(lamp.home) - SIMD2(0, 1.5), aim = spot(index == 2 ? middle : lamp.aim)
                encoder.setUniforms(CityBeam(line: SIMD4(from.x, from.y, aim.x, aim.y), look: SIMD4(Float(index), touch.beam, touch.time, surface),
                                             color: SIMD4(beamColor, 1)), index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                index += 1
            }
        }
        var index = 0
        while index < touch.rockets.count {
            let rocket = touch.rockets[index]
            index += 1
            guard !rocket.isQuiet, let pipeline = context.renderPipeline(CityShaders.source, vertex: "city_spark_vertex",
                                                                          fragment: rocket.isNear ? "city_spark_near" : "city_spark_fragment",
                                                                          format: .rgba16Float, blend: .additive) else { continue }
            encoder.setRenderPipelineState(pipeline)
            let from = SIMD2(rocket.from.x * size.x, surface - rocket.from.y), flower = flower(rocket, size: size, surface: surface)
            let gold = SIMD4(colors.gold, 1), since = rocket.age - CityTouch.climb
            if since < 0.45 {
                let shell = Burst(place: SIMD4(from.x, from.y, min(rocket.age, CityTouch.climb) + 0.06, 0), look: SIMD4(8, rocket.seed, 1, CityTouch.climb),
                                  first: gold * SIMD4(4, 4, 4, 14), second: gold * SIMD4(1, 1, 1, points),
                                  path: SIMD4(flower.center.x, flower.center.y, CityTouch.climb + 0.06, since >= 0 ? since : -1))
                draw(encoder, shell)
            }
            if rocket.age < 0.34 {
                // 炮口噴出的一小把火星。
                draw(encoder, Burst(place: SIMD4(from.x, from.y - 1, rocket.age + 0.06, 13), look: SIMD4(0, rocket.seed, 1, 0.36),
                                    first: gold * SIMD4(1.8, 1.8, 1.8, 26), second: gold * SIMD4(1, 1, 1, points), path: .zero))
            }
            if since >= 0 {
                draw(encoder, packed(flower, sparks: sparks, points: points))
                // 花心再開一朵金色的，尾聲在外圍碎成一圈銀花。
                var heart = flower
                (heart.kind, heart.radius, heart.tone, heart.life) = (.peony, flower.radius * 0.46, flower.tone + 1, flower.life * 0.8)
                var core = packed(heart, sparks: sparks * 0.4, points: points)
                core.first = gold * SIMD4(1, 1, 1, core.first.w)
                draw(encoder, core)
                if since > 0.40, since < 0.95 {
                    (heart.kind, heart.radius, heart.age, heart.life) = (.crackle, flower.radius * 1.15, since - 0.40, 0.55)
                    draw(encoder, packed(heart, sparks: sparks * 0.45, points: 3))
                }
            }
        }
    }

    private func flower(_ rocket: CityTouch.Rocket, size: SIMD2<Float>, surface: Float) -> CityFireworks.Burst {
        let spread: Float = rocket.kind == .palm || rocket.kind == .crossette ? 1.15 : 1
        return CityFireworks.Burst(kind: rocket.kind, center: SIMD2(rocket.to.x * size.x, surface - rocket.to.y), radius: 47 * (0.8 + 0.2 * rocket.power) * spread,
                                   strength: 1, seed: rocket.seed, life: CityTouch.bloom, tone: rocket.tone, age: max(0, rocket.age - CityTouch.climb))
    }
}
