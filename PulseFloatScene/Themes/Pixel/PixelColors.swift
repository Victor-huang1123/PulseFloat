import Foundation
import PulseFloatCore
import simd

/// 關卡：每次爆點換下一關。
enum PixelStage: Int, CaseIterable, Sendable {
    case meadow, desert, snow, castle
    var next: PixelStage { PixelStage(rawValue: (rawValue + 1) % 4) ?? .meadow }
}

/// 由配色建立每一關的 32 色表。明度照手工訂的階調走（輪廓在任何配色都一樣清楚），
/// 天空直接取配色，其餘的自然色往配色靠攏；暗部偏冷、亮部偏暖。
enum PixelColors {
    /// 4 關 × 32 色（sRGB、alpha 1）。
    static func tables(_ palette: Palette) -> [SIMD4<Float>] {
        PixelStage.allCases.flatMap { table($0, Tint(palette)) }
    }

    /// 配色的摘要（OKLab 的 a、b）。
    private struct Tint {
        /// 由暗到亮三個顏色的色度向量。
        var chroma: [SIMD2<Float>]
        var mean: SIMD2<Float>
        /// 低彩度配色（單色、石墨、紙）整張圖都收斂成近灰階。
        var vividness: Float
        /// 圍巾用離配色最遠的一種：珊瑚紅或青綠。
        var accent: Float
        /// 冰天雪地裡的大王：冷色的天空配赤褐的長毛，暖色的天空配冰藍的。
        var fur: Float { accent < 100 ? 38 : 255 }

        init(_ palette: Palette) {
            let colors = [palette.simd(at: 0), palette.simd(at: 0.5), palette.simd(at: 1)].map(PixelColors.oklab).sorted { $0.x < $1.x }
            chroma = colors.map { SIMD2($0.y, $0.z) }
            mean = (chroma[0] + chroma[1] + chroma[2]) / 3
            let strongest = chroma.map { simd_length($0) }.max() ?? 0
            vividness = min(1, max(0.16, (strongest - 0.02) / 0.09))
            let hue = atan2(mean.y, mean.x) * 180 / .pi
            func distance(_ h: Float) -> Float { abs(remainder(hue - h, 360)) }
            accent = distance(24) >= distance(190) ? 24 : 190
        }

        func sky(_ t: Float) -> SIMD2<Float> {
            let x = t * 2, i = min(1, Int(x))
            return simd_mix(chroma[i], chroma[i + 1], SIMD2(repeating: x - Float(i)))
        }
    }

    private struct Recipe {
        var line: Float
        var sky: [Float]
        /// 每一段：明度、彩度、色相（度）、由暗到亮的色相偏移、往配色靠攏的比例。
        var far, mid, ground, cover, foe: Ramp
    }

    private struct Ramp {
        var light: [Float]
        var chroma: Float, hue: Float, shift: Float, pull: Float
    }

    private static func recipe(_ stage: PixelStage, _ tint: Tint) -> Recipe {
        switch stage {
        case .meadow:
            Recipe(line: 0.21, sky: [0.47, 0.57, 0.68, 0.79, 0.90],
                   far: Ramp(light: [0.60, 0.70], chroma: 0.07, hue: 230, shift: -20, pull: 0.6),
                   mid: Ramp(light: [0.38, 0.49, 0.61], chroma: 0.09, hue: 165, shift: -30, pull: 0.3),
                   ground: Ramp(light: [0.30, 0.41, 0.53, 0.66], chroma: 0.07, hue: 35, shift: 35, pull: 0.12),
                   cover: Ramp(light: [0.47, 0.66, 0.86], chroma: 0.15, hue: 158, shift: -40, pull: 0.12),
                   foe: Ramp(light: [0.40, 0.56, 0.74], chroma: 0.10, hue: 285, shift: 35, pull: 0.1))
        case .desert:
            Recipe(line: 0.19, sky: [0.33, 0.44, 0.57, 0.71, 0.86],
                   far: Ramp(light: [0.43, 0.54], chroma: 0.09, hue: 350, shift: 30, pull: 0.5),
                   mid: Ramp(light: [0.28, 0.38, 0.50], chroma: 0.08, hue: 10, shift: 40, pull: 0.25),
                   ground: Ramp(light: [0.33, 0.46, 0.59, 0.72], chroma: 0.095, hue: 35, shift: 35, pull: 0.1),
                   cover: Ramp(light: [0.62, 0.77, 0.92], chroma: 0.10, hue: 62, shift: 30, pull: 0.1),
                   foe: Ramp(light: [0.36, 0.52, 0.70], chroma: 0.14, hue: 350, shift: 45, pull: 0.08))
        case .snow:
            Recipe(line: 0.22, sky: [0.52, 0.62, 0.72, 0.82, 0.92],
                   far: Ramp(light: [0.60, 0.84], chroma: 0.05, hue: 255, shift: -30, pull: 0.5),
                   mid: Ramp(light: [0.33, 0.45, 0.93], chroma: 0.05, hue: 205, shift: 10, pull: 0.35),
                   ground: Ramp(light: [0.33, 0.44, 0.56, 0.69], chroma: 0.055, hue: 275, shift: -30, pull: 0.25),
                   cover: Ramp(light: [0.72, 0.87, 0.98], chroma: 0.035, hue: 250, shift: -30, pull: 0.3),
                   foe: Ramp(light: [0.33, 0.49, 0.68], chroma: 0.115, hue: tint.fur, shift: 24, pull: 0.05))
        case .castle:
            Recipe(line: 0.12, sky: [0.17, 0.22, 0.29, 0.37, 0.47],
                   far: Ramp(light: [0.25, 0.32], chroma: 0.06, hue: 280, shift: -10, pull: 0.6),
                   mid: Ramp(light: [0.17, 0.25, 0.35], chroma: 0.05, hue: 285, shift: -15, pull: 0.4),
                   ground: Ramp(light: [0.24, 0.34, 0.45, 0.58], chroma: 0.045, hue: 290, shift: -30, pull: 0.3),
                   cover: Ramp(light: [0.36, 0.50, 0.66], chroma: 0.07, hue: 180, shift: -30, pull: 0.25),
                   foe: Ramp(light: [0.42, 0.59, 0.76], chroma: 0.17, hue: 18, shift: 45, pull: 0.05))
        }
    }

    private static func table(_ stage: PixelStage, _ tint: Tint) -> [SIMD4<Float>] {
        let recipe = recipe(stage, tint)
        var out = [SIMD4<Float>](repeating: .zero, count: 32)
        func set(_ index: UInt8, _ light: Float, _ chroma: SIMD2<Float>) {
            out[Int(index)] = SIMD4(srgb(SIMD3(light, chroma.x, chroma.y)), 1)
        }
        func ramp(_ start: UInt8, _ r: Ramp) {
            let direction = simd_length(tint.mean) > 1e-3 ? simd_normalize(tint.mean) : .zero
            for (i, light) in r.light.enumerated() {
                let t = r.light.count > 1 ? Float(i) / Float(r.light.count - 1) : 0
                let hue = (r.hue + r.shift * t) * .pi / 180
                let natural = SIMD2(cos(hue), sin(hue)) * r.chroma
                let mixed = simd_mix(natural, direction * r.chroma, SIMD2(repeating: r.pull))
                set(start + UInt8(i), light, mixed * tint.vividness)
            }
        }
        set(Ink.line, recipe.line, tint.sky(0) * 0.35 + SIMD2(0.004, -0.02) * tint.vividness)
        for (i, light) in recipe.sky.enumerated() {
            var chroma = tint.sky(Float(i) / 4)
            // 天頂留住配色的彩度，地平線帶一點暖；太亮的顏色裝不下高彩度。
            let limit: Float = light > 0.85 ? 0.07 : 0.14
            let length = simd_length(chroma)
            if length > limit { chroma *= limit / length }
            set(Ink.sky + UInt8(i), light, chroma)
        }
        ramp(Ink.far, recipe.far)
        ramp(Ink.mid, recipe.mid)
        ramp(Ink.ground, recipe.ground)
        ramp(Ink.cover, recipe.cover)
        ramp(Ink.foe, recipe.foe)
        // 主角、金幣與紙白在每一關都相同。
        ramp(Ink.cloth, Ramp(light: [0.42, 0.62, 0.78], chroma: 0.17, hue: tint.accent - 12, shift: 24, pull: 0))
        ramp(Ink.skin, Ramp(light: [0.70, 0.86], chroma: 0.075, hue: 40, shift: 25, pull: 0.05))
        ramp(Ink.grey, Ramp(light: [0.76, 0.975], chroma: 0.02, hue: 265, shift: -170, pull: 0.4))
        ramp(Ink.gold, Ramp(light: [0.55, 0.78, 0.94], chroma: 0.14, hue: 55, shift: 45, pull: 0))
        return out
    }

    private static func oklab(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = linear(c.x), g = linear(c.y), b = linear(c.z)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func srgb(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let l = pow(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z, 3)
        let m = pow(lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z, 3)
        let s = pow(lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z, 3)
        func encode(_ v: Float) -> Float {
            let c = min(1, max(0, v))
            return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        return SIMD3(encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                     encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                     encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }
}
