import PulseFloatCore
import simd

/// 爆點的分鏡：全部是經過秒數的函數，2.36 秒時車頭、鏡頭、光軌都準時回到平常的樣子。
enum TrainDrop {
    /// 車頭穿過星環、觸到橋面、完全停妥的時刻。
    static let ringTime: Float = 1.1, end: Float = 2.36
    private static let ticks = 480
    /// 每 1/200 秒的弧長。
    private static let arcs: [Float] = makeArcs()

    static func ramp(_ a: Float, _ b: Float, _ x: Float) -> Float { simd_smoothstep(a, b, x) }

    /// 車速分成星環前後兩段，各乘一個係數，讓車頭剛好在 `ringTime` 到星環、在 `end` 停回原位。
    private static func makeArcs() -> [Float] {
        let dt: Float = 1 / 200
        func shape(_ t: Float) -> SIMD2<Float> {
            let swap = ramp(0.95, 1.35, t), launch = 0.34 + 0.66 * ramp(0.0, 0.30, t)
            let brake = pow(max(0, 1 - ramp(1.62, end, t)), 1.15)
            return SIMD2(launch * (1 - swap), swap * brake)
        }
        var a = SIMD2<Float>.zero, b = SIMD2<Float>.zero, i = 0
        while i < ticks {
            let t = (Float(i) + 0.5) * dt, v = shape(t) * dt
            if t < ringTime { a += v }
            b += v
            i += 1
        }
        let path = TrainPath.shared, det = a.x * b.y - a.y * b.x
        let gain = SIMD2((path.ringArc * b.y - a.y * path.length) / det, (a.x * path.length - path.ringArc * b.x) / det)
        var out: [Float] = [0], sum: Float = 0
        i = 0
        while i < ticks {
            sum += simd_dot(shape((Float(i) + 0.5) * dt), gain) * dt
            out.append(sum)
            i += 1
        }
        return out
    }

    /// 車頭在曲線上的弧長；結束後等於整條曲線的長度，也就是原來的位置。
    static func arc(_ age: Float) -> Float {
        guard age < end else { return TrainPath.shared.length }
        let x = max(0, age) * 200, i = min(ticks - 1, Int(x))
        return arcs[i] + (arcs[i + 1] - arcs[i]) * (x - Float(i))
    }

    /// 光軌鋪到哪裡：爆點的那一幀就已經有一段，之後跑在車頭前面。
    static func railFront(_ age: Float) -> Float { arc(age) + 15 + 40 * ramp(0, 0.22, age) }

    /// 半格快門裡車廂移動的公尺數：貼著鏡頭掠過時，一扇扇車窗要連成一條光的河。
    static func streak(_ age: Float) -> Float { age < end ? (arc(age) - arc(age - 1 / 120)) * ramp(1.1, 1.2, age) * (1 - ramp(1.5, 1.6, age)) : 0 }

    /// 列車離平常停的位置多遠：車窗照在橋面與水裡的光跟著車走。
    static func slip(_ age: Float) -> Float { arc(age) - (age < ringTime ? 0 : TrainPath.shared.length) }

    /// 鏡頭：縮放（1 是平常）、主點往下移（pt，露出更多天空）、往右移（公尺）、側傾。
    static func camera(_ age: Float) -> (zoom: Float, drop: Float, pan: Float, roll: Float) {
        let wide = ramp(0.02, 0.42, age) * (1 - ramp(1.86, end, age))
        let near = ramp(0.66, 1.08, age) * (1 - ramp(1.16, 1.62, age))
        let kick = ramp(0, 0.05, age) * (1 - ramp(0.05, 0.4, age))
        return (1 - 0.20 * wide + 0.16 * near + 0.03 * kick, 15 * wide - 9 * near, 2.2 * ramp(0, 0.3, age) * (1 - ramp(0.3, 0.95, age)),
                0.06 * near - 0.035 * wide * (1 - near))
    }

    /// 銀河亮起來：星環被撞開的那一刻到頂，落地前退回平常。
    static func ignite(_ age: Float) -> Float { ramp(1.04, 1.22, age) * (1 - ramp(1.5, 2.3, age)) }

    /// 車窗連成光帶的程度。
    static func ribbon(_ age: Float) -> Float { ramp(0.12, 0.42, age) * (1 - ramp(1.75, 2.2, age)) }

    /// 爆點那一刻所有車窗一起亮起來。
    static func blaze(_ age: Float) -> Float { max(1 - ramp(0.25, 0.75, age), ramp(0.05, 0.3, age) * (1 - ramp(1.9, end, age))) }
}
