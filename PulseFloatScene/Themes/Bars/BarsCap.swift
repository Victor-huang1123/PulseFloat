import simd

/// 一個峰值帽。高度跟著頻譜的峰值走（峰值停留與重力是使用者的設定），另外加上被柱頂拋起的小跳與放手瞬間的閃光。
/// 單位：1 是最高的柱高。
struct BarsCap {
    /// 高於峰值的小跳。
    private(set) var hop: Float = 0
    /// 放手瞬間的亮度 0...1。
    private(set) var flare: Float = 0
    private var peak: Float = 0
    private var hopVelocity: Float = 0
    /// 正在往上推的速度，以及這一次被推高了多少。
    private var push: Float = 0
    private var rise: Float = 0
    private var falling = false

    var isAtRest: Bool { hop == 0 && hopVelocity == 0 && flare == 0 && peak == 0 && push == 0 }

    /// 前進一幀；帽子從這次被推起的最高點放手時回傳推力 0...1，否則為 nil。
    mutating func update(peak target: Float, dt: Float) -> Float? {
        guard dt > 0 else { return nil }
        flare *= exp(-dt / 0.13)
        if flare < 0.004 { flare = 0 }
        let delta = target - peak
        peak = target
        var released: Float?
        if delta > 1e-4 {
            rise = (falling ? 0 : rise * exp(-dt / 0.2)) + delta
            falling = false
            push = max(push * 0.6, delta / dt)
        } else {
            // 柱頂停下來了，帽子帶著剛才的速度繼續往上飛一小段。
            if push > 0 {
                hopVelocity = max(hopVelocity, min(0.8, push * 0.11))
                push = 0
            }
            if delta < -1e-4, !falling {
                falling = true
                if rise > 0.06 { released = min(1, rise * 2.2) }
                rise = 0
            }
        }
        if let released { flare = max(flare, released) }
        hopVelocity -= 7 * dt
        hop += hopVelocity * dt
        if hop <= 0 {
            hop = 0
            // 落回原位時彈一下；太小就停住。
            hopVelocity = hopVelocity < -0.3 ? -0.32 * hopVelocity : 0
        }
        return released
    }
}
