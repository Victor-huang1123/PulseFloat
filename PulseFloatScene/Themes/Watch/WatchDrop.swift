import Foundation
import PulseFloatCore
import simd

/// 爆點的爆炸圖：每一層的位置、旋轉與鏡頭都是爆點經過秒數的函數，2.4 秒準時回到原位。
enum WatchDrop {
    static let end = BeatField.dropLifetime
    /// 最後一顆藍螺絲鎖緊的時間。
    static let screwSeat: Float = 2.10

    /// 第 layer 層扣回去的時間；由下往上一層一層（主夾板是第 0 層，不動）。
    static func seat(_ layer: Int) -> Float { 1.20 + Float(layer) * 0.088 }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 爆開的程度：第一幀就跳開，之後慢慢漂。
    static func burst(_ age: Float) -> Float { (1 - exp(-(age + 0.02) * 6.5)) * (1 + 0.09 * min(age, 1.4)) }

    /// 某一層離開原位的比例；seat 時硬生生停住，再輕輕彈一下。
    static func gap(_ age: Float, seat: Float) -> Float {
        let travel: Float = 0.24
        if age < seat {
            let u = max(0, (age - (seat - travel)) / travel)
            return burst(age) * (1 - u * u * u)
        }
        let x = age - seat, bounce = sin(.pi * x / 0.07)
        return 0.030 * bounce * bounce * exp(-x / 0.05) * (1 - smooth(end - 0.15, end, age))
    }

    /// 0...1 的轉動進度：一開始最快，落座時剛好停住。
    static func spin(_ age: Float, seat: Float) -> Float {
        let u = min(1, max(0, (age + 0.016) / seat))
        return 1 - (1 - u) * (1 - u) * (1 - 0.35 * u)
    }

    /// 相鄰兩層完全拉開時的距離。
    static let spacing: Float = 2.05

    /// 每一層在軸線上的 z 位移：第 k 層落座時，上面整疊跟著下降，層與層永遠不會穿過彼此。
    static func lifts(_ age: Float, reach: Float) -> [Float] {
        var out = [Float](repeating: 0, count: WatchParts.layerCount), sum: Float = 0, k = 1
        while k < out.count {
            sum += gap(age, seat: seat(k)) * spacing * reach
            out[k] = sum
            k += 1
        }
        k = 0
        while k < out.count { out[k] -= sum * 0.45; k += 1 }
        return out
    }

    /// 鏡頭：yaw、pitch 的增加量、縮放與靠近的程度（透視變強，前後的層次才拉得開）。
    static func camera(_ age: Float) -> (yaw: Float, pitch: Float, zoom: Float, close: Float) {
        let swing = smooth(-0.05, 0.62, age) * (1 - smooth(1.18, 2.16, age))
        let orbit = 0.62 + 0.20 * smooth(0.3, 1.5, age)
        return (swing * orbit, swing * 0.06, 1 - 0.25 * swing, swing)
    }

    /// 結尾掃過整只機芯的反光（x 位置, 強度）；還沒開始時強度為 0。
    static func finale(_ age: Float) -> (x: Float, strength: Float) {
        let u = (age - screwSeat + 0.02) / 0.30
        return u > 0 && u < 1 ? (-12 + 27 * u, 1.3) : (0, 0)
    }
}
