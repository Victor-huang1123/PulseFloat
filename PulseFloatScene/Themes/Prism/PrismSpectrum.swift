import PulseFloatCore
import simd

/// 扇形裡每一道光的狀態：平滑後的音量，以及音符起音時沿光線飛出去的亮點。
struct PrismSpectrum {
    static let rayCount = 32

    /// 給 shader 的一道光：data 是音量、亮點離稜鏡的距離、亮點強度；color 是線性色彩。
    struct Ray: BitwiseCopyable, Equatable {
        var data = SIMD4<Float>()
        var color = SIMD4<Float>(1, 1, 1, 1)
    }

    /// 亮點的飛行速度（每秒幾個視窗高）與壽命。
    private static let knotSpeed: Float = 2.4
    private static let knotLife: Float = 0.75

    private(set) var rays = [Ray](repeating: Ray(), count: PrismSpectrum.rayCount)
    private var ages = [Float](repeating: 1, count: PrismSpectrum.rayCount)
    private var strengths = [Float](repeating: 0, count: PrismSpectrum.rayCount)
    /// 慢速平均：現在的音量比它高出一截才算新的音符。
    private var averages = [Float](repeating: 0, count: PrismSpectrum.rayCount)
    private(set) var isSettled = true
    /// 目前最響的一道光的音量。
    private(set) var loudest: Float = 0

    mutating func setColors(_ color: (Float) -> SIMD3<Float>) {
        var i = 0
        while i < rays.count {
            rays[i].color = SIMD4(color(Float(i) / Float(rays.count - 1)), 1)
            i += 1
        }
    }

    mutating func update(values: [Float], active: Bool, amount: Float, dt: Float) {
        var settled = true, most: Float = 0
        var i = 0
        while i < rays.count {
            // 鄰近兩格各混進一點，扇形的輪廓才是連續的光譜。
            let target = active ? 0.7 * BeatField.resample(values, i, of: rays.count)
                + 0.15 * (BeatField.resample(values, max(0, i - 1), of: rays.count) + BeatField.resample(values, min(rays.count - 1, i + 1), of: rays.count)) : 0
            let level = approach(rays[i].data.x, target, dt: dt, attack: 0.018, release: 0.16)
            let rise = level - averages[i]
            averages[i] = approach(averages[i], target, dt: dt, attack: 0.16, release: 0.10)
            ages[i] += dt
            if ages[i] >= Self.knotLife { strengths[i] = 0 }
            // 只有比兩旁都響的那一道會射出亮點，才不會整片一起亮。
            let peak = level >= rays[max(0, i - 1)].data.x && target >= BeatField.resample(values, min(rays.count - 1, i + 1), of: rays.count)
            if rise > 0.11, peak, ages[i] > 0.24 {
                ages[i] = 0
                strengths[i] = min(1, 0.25 + rise * 1.8) * min(1.2, amount)
            }
            let left = max(0, 1 - ages[i] / Self.knotLife)
            rays[i].data = SIMD4(level, ages[i] * Self.knotSpeed, strengths[i] * left, 0)
            if strengths[i] == 0 { rays[i].data.y = 0; ages[i] = Self.knotLife }
            most = max(most, level)
            if level != 0 || averages[i] != 0 || strengths[i] != 0 { settled = false }
            i += 1
        }
        isSettled = settled
        loudest = most
    }
}
