import simd

/// 爆點的一段影片：每個量都是經過秒數的函數，2.3 秒落回平常的姿勢。
enum DragonDrop {
    /// 迎面衝到最近的時刻、咬住龍珠的時刻、游回原位的時刻。
    static let roarTime: Float = 0.46, catchTime: Float = 1.36, landing: Float = 2.3

    /// 航線上的一點：頭經過時在 `lead`，之後在 start...end 之間移到 `trail`。
    struct Waypoint {
        let lead, trail: SIMD3<Float>
        let start, end: Float
        func place(_ t: Float) -> SIMD3<Float> { simd_mix(lead, trail, SIMD3(repeating: step(start, end, t))) }
    }

    /// 由正面衝刺到繞著視窗一圈的航線，接在起始姿勢之後、游動姿勢之前。第 `rushMark` 個是離鏡頭最近的點。
    /// 轉彎都朝鏡頭這一側繞，臉一直看得到；頭走在內圈，身體隨後才往窗框靠過去。
    static let flight: [Waypoint] = [
        Waypoint(lead: SIMD3(0.00, 0.00, 1.05), trail: SIMD3(-0.95, -0.40, 0.00), start: 0.44, end: 0.90),
        Waypoint(lead: SIMD3(-0.02, -0.02, 1.90), trail: SIMD3(-0.45, -0.55, 0.20), start: 0.44, end: 0.84),
        Waypoint(lead: SIMD3(-0.02, -0.02, 2.46), trail: SIMD3(0.20, -0.58, 0.25), start: 0.44, end: 0.80),
        Waypoint(lead: SIMD3(0.50, -0.12, 2.36), trail: SIMD3(0.90, -0.34, 0.20), start: 0.44, end: 0.84),
        Waypoint(lead: SIMD3(1.00, -0.04, 0.72), trail: SIMD3(1.62, -0.44, 0.05), start: 0.72, end: 1.10),
        Waypoint(lead: SIMD3(1.34, 0.02, 0.28), trail: SIMD3(2.06, -0.20, 0.00), start: 0.78, end: 1.15),
        Waypoint(lead: SIMD3(1.60, 0.12, 0.42), trail: SIMD3(2.20, 0.16, 0.10), start: 0.84, end: 1.22),
        Waypoint(lead: SIMD3(1.45, 0.25, 0.72), trail: SIMD3(1.92, 0.52, 0.12), start: 0.90, end: 1.28),
        Waypoint(lead: SIMD3(0.90, 0.30, 0.66), trail: SIMD3(1.20, 0.64, 0.00), start: 0.95, end: 1.36),
        Waypoint(lead: SIMD3(0.10, 0.32, 0.42), trail: SIMD3(0.25, 0.66, -0.10), start: 0.98, end: 1.34),
        Waypoint(lead: SIMD3(-0.80, 0.34, 0.15), trail: SIMD3(-0.80, 0.68, -0.10), start: 1.04, end: 1.34),
        Waypoint(lead: SIMD3(-1.26, 0.33, 0.08), trail: SIMD3(-1.50, 0.66, -0.05), start: 1.12, end: 1.42),
        Waypoint(lead: SIMD3(-1.56, 0.26, 0.18), trail: SIMD3(-1.95, 0.58, 0), start: 1.22, end: 1.80)
    ]
    /// 頭在左邊轉彎時，游動姿勢最前面的幾點先讓到這裡，尾巴經過後才回到原位。
    static let turn: [SIMD3<Float>] = [SIMD3(-1.70, 0.12, 0.36), SIMD3(-1.66, -0.02, 0.54), SIMD3(-1.50, -0.07, 0.61), SIMD3(-1.36, 0.00, 0.58), SIMD3(-1.20, 0.10, 0.52),
                                       SIMD3(-0.82, 0.15, 0.38)]
    static func turning(_ t: Float) -> Float { 1 - step(1.60, 2.20, t) }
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

    /// 下顎：一開始就張開，吼完闔上，追著龍珠時半張，最後張嘴咬住。
    static func jaw(_ t: Float) -> Float {
        let roar = (0.45 + 0.55 * step(0, 0.14, t)) * (1 - step(0.50, 0.72, t))
        return roar + (0.34 * step(0.66, 0.88, t) + 0.28 * step(1.02, 1.28, t)) * (1 - step(catchTime - 0.01, catchTime + 0.05, t))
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
    /// 臉轉向鏡頭的份量：往遠處飛的兩段（吼完掉頭、咬住龍珠之後）最多。
    static func glance(_ t: Float) -> Float {
        0.28 + 0.60 * step(0.46, 0.62, t) * (1 - step(0.76, 0.94, t)) + 0.70 * step(1.34, 1.46, t) * (1 - step(1.66, 1.90, t))
    }
    static func facing(_ t: Float) -> Float { step(-0.20, 0.06, t) * (1 - step(0.44, 0.62, t)) }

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
