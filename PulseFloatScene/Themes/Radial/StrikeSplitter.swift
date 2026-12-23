import Foundation
import PulseFloatCore
import simd

/// 把這一幀的起音分成「低頻的鼓」與「高頻的鈸／響弦」。圓環、霓虹、點陣三個主題共用。
///
/// `BeatPulse.lowness` 看的是起音當下的低頻音量；貝斯持續時，單獨一下 hi-hat 也會得到 0.9 以上。
/// 這裡改看各頻段相對自己最近低點的「上升量」，所以鼓與鈸同時響也能各自觸發。
struct StrikeSplitter: Sendable {
    /// 這一幀剛打下的鼓的強度 0...1；0 表示沒有。
    private(set) var kick: Float = 0
    /// 這一幀剛打下的鈸／響弦的強度 0...1；0 表示沒有。
    private(set) var snap: Float = 0
    private var low = Follower(rise: 0.035, hold: 0.17)
    private var high = Follower(rise: 0.05, hold: 0.085)

    private struct Follower: Sendable {
        let rise: Float
        let hold: Float
        var floor: Float = 0
        var cooldown: Float = 0

        init(rise: Float, hold: Float) {
            self.rise = rise
            self.hold = hold
        }

        /// 回傳相對最近低點的上升量；沒有觸發時為 0。
        mutating func step(_ value: Float, dt: Float) -> Float {
            cooldown = max(0, cooldown - dt)
            let delta = value - floor
            guard delta > 0 else {
                floor = value
                return 0
            }
            if delta > rise && cooldown == 0 {
                floor = value
                cooldown = hold
                return delta
            }
            floor += delta * (1 - exp(-dt / 0.12))
            return 0
        }
    }

    mutating func update(values: [Float], beat: BeatField) {
        kick = 0
        snap = 0
        guard beat.activity > 0, beat.dt > 0 else { return }
        let lowRise = low.step(Self.mean(values, 0, 0.15), dt: beat.dt)
        let highRise = high.step(Self.mean(values, 0.65, 1), dt: beat.dt)
        if lowRise > 0 { kick = min(1, max(0.35, 0.3 + 0.7 * beat.onset) * (0.75 + 2.5 * lowRise)) }
        if highRise > 0 { snap = min(1, 0.3 + 0.35 * beat.onset + 2.2 * highRise) }
    }

    /// 頻率位置 from...to（0...1）之間的平均高度。
    static func mean(_ values: [Float], _ from: Float, _ to: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        let count = values.count
        let first = min(count - 1, Int(Float(count) * from)), end = min(count, max(first + 1, Int((Float(count) * to).rounded(.up))))
        var sum: Float = 0
        var index = first
        while index < end {
            sum += BeatField.unit(values[index])
            index += 1
        }
        return sum / Float(end - first)
    }

    /// 把任意頻段數重新取樣成 count 格中的第 index 格：頻段比格子多時取最大值，否則線性內插。
    static func resample(_ values: [Float], _ index: Int, of count: Int) -> Float {
        guard !values.isEmpty, count > 0 else { return 0 }
        if values.count <= count { return BeatField.sample(values, at: (Float(index) + 0.5) / Float(count)) }
        let first = index * values.count / count, end = max(first + 1, (index + 1) * values.count / count)
        var best: Float = 0
        var i = first
        while i < end {
            best = max(best, BeatField.sample(values, i))
            i += 1
        }
        return best
    }
}

/// 配色的低／中／高三色，整理成適合發光的版本：飽和度至少 floor（冰川、櫻花、抹茶的淡色端在淺色桌布上才看得出色相），
/// 本來就鮮豔的再依 boost 推得更純（白熱的光芯會沖淡顏色），太暗的提亮到 light。單色、石墨、實驗室米白本來就是中性色，不加色。
func luminous(_ id: PaletteID, saturation floor: Float, boost: Float, light: Float) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
    let neutral = id == .mono || id == .graphite || id == .lab
    let colors = Palette(id).simd
    func tone(_ color: SIMD3<Float>) -> SIMD3<Float> {
        guard !neutral else { return brightened(color, floor: light) }
        let now = color.max() > 1e-3 ? 1 - color.min() / color.max() : 0
        let strong = min(1, max(0, (now - 0.35) / 0.35))
        return brightened(saturated(color, floor: max(floor, now + (1 - now) * boost * strong)), floor: light)
    }
    return (tone(colors.0), tone(colors.1), tone(colors.2))
}

/// 飽和度低於 floor 時去掉一部分的白，亮度（最大通道）與色相不變；中性灰不變。
func saturated(_ color: SIMD3<Float>, floor: Float) -> SIMD3<Float> {
    let high = color.max(), range = high - color.min()
    guard range > 1e-3, range < high * floor else { return color }
    let white = high - range / floor
    return (color - white) / (high - white) * high
}

/// 太暗的顏色（石墨、抹茶的高頻端）提亮到最亮通道至少為 floor，色相不變。
func brightened(_ color: SIMD3<Float>, floor: Float) -> SIMD3<Float> {
    let high = color.max()
    return high >= floor ? color : (high > 1e-3 ? color * (floor / high) : SIMD3(repeating: floor))
}

/// 給自訂 shader 接在前面的 MSL：往視窗邊緣（14 pt 圓角）柔和淡出，光暈就不會被切成矩形。
let edgeMaskSource = """
// p、size、inset 都是 pt；回傳 0（邊緣）…1（內部）。
inline float edge_mask(float2 p, float2 size, float inset) {
    float soft = max(0.5, min(inset, size.y * 0.13));
    float inside = -sdBox(p - size * 0.5, size * 0.5, min(14.0, min(size.x, size.y) * 0.5));
    return smoothstep(0.0, soft, inside);
}

"""
