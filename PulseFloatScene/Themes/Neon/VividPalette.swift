import PulseFloatCore
import simd

/// 圓環、霓虹、點陣共用的發光配色：同一組顏色在深色與淺色桌布上都看得清楚，又保留每種配色的個性。
/// 淺色桌布看不見的是「太亮」的顏色，不是「不夠鮮豔」的：只有亮度超過上限的才去白、壓暗，其他原封不動。
struct VividPalette: Sendable {
    /// 低音到高音五個等距的顏色（sRGB、alpha 1）。
    let stops: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// 單色、石墨、米白：沒有色相可以撐出對比，只能靠明暗。
    let neutral: Bool

    init(_ id: PaletteID) {
        let colors = Palette(id).simd
        neutral = id == .mono || id == .graphite || id == .lab
        // 低音端可以淡一點，冰川、櫻花、抹茶由淺到深的漸層才留得住。
        let low = Self.ink(colors.0, ceiling: 0.73, neutral: neutral), mid = Self.ink(colors.1, ceiling: 0.65, neutral: neutral)
        let high = Self.ink(colors.2, ceiling: 0.62, neutral: neutral)
        stops = (SIMD4(low, 1), SIMD4(Self.blend(low, mid), 1), SIMD4(mid, 1), SIMD4(Self.blend(mid, high), 1), SIMD4(high, 1))
    }

    /// 位置 0...1 的顏色。
    func color(at position: Float) -> SIMD3<Float> {
        let x = BeatField.unit(position) * 4, index = min(3, Int(x))
        let (a, b) = switch index {
        case 0: (stops.0, stops.1)
        case 1: (stops.1, stops.2)
        case 2: (stops.2, stops.3)
        default: (stops.3, stops.4)
        }
        let mixed = a + (b - a) * (x - Float(index))
        return SIMD3(mixed.x, mixed.y, mixed.z)
    }

    /// 更純、最亮的通道不變（同 shader 的 vivid_pure）。
    static func pure(_ color: SIMD3<Float>, _ power: Float) -> SIMD3<Float> {
        let high = max(1e-4, color.max())
        return SIMD3(pow(color.x / high, power), pow(color.y / high, power), pow(color.z / high, power)) * high
    }

    private static func luma(_ color: SIMD3<Float>) -> Float { simd_dot(color, SIMD3(0.2126, 0.7152, 0.0722)) }

    private static func chroma(_ color: SIMD3<Float>) -> Float { color.max() > 1e-3 ? 1 - color.min() / color.max() : 0 }

    /// 亮度超過 ceiling 時先去掉白，還是太亮才稍微壓暗；太暗的提亮到看得見。中性色沒有色相可留，只壓暗。
    private static func ink(_ color: SIMD3<Float>, ceiling: Float, neutral: Bool) -> SIMD3<Float> {
        let base = brightened(color, floor: 0.55), high = base.max(), limit = min(0.98, ceiling / high)
        var pure = base / high
        if !neutral, luma(pure) > limit {
            // 黃綠色本身就亮，去再多白也暗不下來，只會變成螢光色。
            let hue = saturated(pure, floor: 1), most: Float = luma(hue) > 0.75 ? 0.55 : 0.72
            let white = min((luma(pure) - limit) / (1 - limit), max(0, 1 - chroma(pure) / most))
            pure = (pure - white) / (1 - white)
        }
        return pure * high * min(1, max(neutral ? 0.72 : 0.9, limit / luma(pure)))
    }

    /// 兩色的中點。互補色（新東京的青與洋紅）直接內插會變成灰色，補回飽和度與亮度。
    private static func blend(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        let middle = (a + b) / 2
        return brightened(saturated(middle, floor: 0.85 * min(chroma(a), chroma(b))), floor: (a.max() + b.max()) / 2)
    }

    /// 給主題 shader 用的工具；接在各自的原始碼前面。
    static let msl = """
    // 五段配色在 0…1 的顏色。
    inline float3 vivid(constant float4 *c, float t) {
        t = saturate(t) * 4;
        int i = min(int(t), 3);
        return mix(c[i].rgb, c[i + 1].rgb, t - i);
    }
    // 色相夠不夠明顯 0…1；單色、石墨、米白接近 0。
    inline float vivid_hue(float3 c) {
        float high = max(c.r, max(c.g, c.b));
        return smoothstep(0.1, 0.3, high > 1e-3 ? 1 - min(c.r, min(c.g, c.b)) / high : 0.0);
    }
    // 更純、最亮的通道不變：光暈與邊緣用這個，淺色桌布上才看得出是有色的光。
    inline float3 vivid_pure(float3 c, float power) {
        float high = max(1e-4, max(c.r, max(c.g, c.b)));
        return high * pow(c / high, power);
    }
    // 發熱的芯：往白色推 heat 0…1，但始終帶色——全白的芯在淺色桌布上等於挖空。
    // 深藍、紫、紅本來就暗，可以推多一點；淺色只推一點點。藍色直接加白會偏向薰衣草紫，所以推向冰藍的白。
    inline float3 vivid_hot(float3 c, float heat) {
        float3 white = float3(1) - saturate(c.b - max(c.r, c.g)) * float3(0.6, 0.1, 0);
        return mix(c, white, saturate(heat) * mix(1.0, mix(0.8, 0.42, vivid_hue(c)), smoothstep(0.35, 0.75, luma(c))));
    }
    // 只壓縮亮度、不動色相。各通道分開壓縮會一起衝到 1，變成淺色桌布上的白霧。w 是壓縮後的強度。
    inline float4 vivid_light(float3 c, float gain) {
        float strong = max(1e-4, max(c.r, max(c.g, c.b))), level = 1 - exp(-strong * gain);
        return float4(c * (level / strong), level);
    }

    """
}
