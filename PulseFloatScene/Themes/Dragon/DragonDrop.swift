import simd

/// 爆點的一段影片：每個量都是經過秒數的函數，2.3 秒落回平常的姿勢。
enum DragonDrop {
    /// 迎面衝到最近的時刻、咬住龍珠的時刻、游回原位的時刻。
    static let roarTime: Float = 0.46, catchTime: Float = 1.36, landing: Float = 2.3

    /// 由正面衝刺到繞著視窗一圈的航線，接在起始姿勢之後、游動姿勢之前。第 `rushMark` 個是離鏡頭最近的點。
    static let flight: [SIMD3<Float>] = [
        SIMD3(0.00, 0.00, 1.05), SIMD3(-0.02, -0.02, 1.90), SIMD3(-0.02, -0.02, 2.46), SIMD3(0.50, -0.26, 2.30), SIMD3(1.22, -0.50, 1.35),
        SIMD3(1.86, -0.48, 0.40), SIMD3(2.12, 0.02, 0.05), SIMD3(1.80, 0.52, 0), SIMD3(1.05, 0.66, -0.05), SIMD3(0.05, 0.62, -0.10),
        SIMD3(-0.95, 0.68, -0.05), SIMD3(-1.62, 0.68, 0.05), SIMD3(-1.95, 0.58, 0)
    ]
    static let rushMark = 2

    static func step(_ a: Float, _ b: Float, _ t: Float) -> Float { simd_smoothstep(a, b, t) }

    /// 頭在軌道上的長度：rush 是最近的點、bite 是咬住龍珠的地方、end 是游動姿勢的位置。
    static func head(_ t: Float, start: Float, rush: Float, bite: Float, end: Float) -> Float {
        let run = rush - start, hunt = bite - rush
        return track(t, [(0, start + run * 0.36), (0.10, start + run * 0.72), (0.26, start + run * 0.95), (roarTime, rush),
                         (0.66, rush + hunt * 0.13), (1.0, rush + hunt * 0.56), (catchTime, bite), (1.56, bite + (end - bite) * 0.24), (1.92, bite + (end - bite) * 0.78), (landing, end)])
    }

    /// 龍珠永遠在前面一段，差距越來越小，最後在嘴裡。
    static func pearl(_ t: Float, rush: Float, bite: Float, mouth: Float) -> Float {
        let hunt = bite - rush
        return track(t, [(0, rush + hunt * 0.10), (0.35, rush + hunt * 0.34), (0.8, rush + hunt * 0.70), (1.15, rush + hunt * 0.93), (catchTime, bite + mouth)])
    }

    /// 下顎：一開始就張開，吼完闔上，再張嘴咬住龍珠。
    static func jaw(_ t: Float) -> Float {
        let roar = (0.45 + 0.55 * step(0, 0.14, t)) * (1 - step(0.50, 0.72, t))
        return roar + 0.62 * step(1.02, 1.28, t) * (1 - step(catchTime - 0.01, catchTime + 0.05, t))
    }
    static func roar(_ t: Float) -> Float { (0.5 + 0.5 * step(0, 0.10, t)) * (1 - step(0.46, 0.70, t)) }
    /// 雲海被震開的程度。
    static func burst(_ t: Float) -> Float { (0.42 + 0.58 * step(0, 0.30, t)) * (1 - step(1.15, 2.2, t)) }
    static func ring(_ t: Float) -> SIMD2<Float> { SIMD2(0.50 + 3.6 * (1 - exp(-t * 2.4)), exp(-t * 1.9) * (1 - step(0.55, 1.05, t))) }
    /// 咬住龍珠時的第二圈光。
    static func halo(_ t: Float) -> SIMD2<Float> {
        let u = max(0, t - catchTime)
        return t < catchTime ? .zero : SIMD2(0.16 + 2.6 * (1 - exp(-u * 3.4)), exp(-u * 3.6) * (1 - step(0.45, 0.8, u)))
    }
    static func gold(_ t: Float) -> Float { t < catchTime ? 0 : exp(-(t - catchTime) / 0.24) * (1 - step(1.9, 2.25, t)) }
    /// 新的龍珠在原位亮起來。
    static func rekindle(_ t: Float) -> Float { step(1.88, 2.32, t) }
    /// 頭的方向由軌道交還給平常姿勢的程度。
    static func homing(_ t: Float) -> Float { step(1.75, 2.28, t) }
    static func facing(_ t: Float) -> Float { step(-0.05, 0.10, t) * (1 - step(0.44, 0.62, t)) }

    /// 單調的三次內插：經過每個關鍵影格，速度連續，兩端停住；不會衝過頭。
    static func track(_ t: Float, _ keys: [(time: Float, value: Float)]) -> Float {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        var i = 0
        while i < keys.count - 2 && keys[i + 1].time <= t { i += 1 }
        func rate(_ k: Int) -> Float { (keys[k + 1].value - keys[k].value) / (keys[k + 1].time - keys[k].time) }
        func slope(_ k: Int) -> Float {
            if k == 0 { return rate(0) }
            if k == keys.count - 1 { return 0 }
            let a = rate(k - 1), b = rate(k)
            return a * b <= 0 ? 0 : 2 * a * b / (a + b)
        }
        let a = keys[i], b = keys[i + 1], span = b.time - a.time, x = (t - a.time) / span, x2 = x * x, x3 = x2 * x
        return a.value * (2 * x3 - 3 * x2 + 1) + b.value * (3 * x2 - 2 * x3) + (slope(i) * (x3 - 2 * x2 + x) + slope(i + 1) * (x3 - x2)) * span
    }
}
