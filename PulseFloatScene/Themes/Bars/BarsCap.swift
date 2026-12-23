import simd

/// 一個峰值帽。高度跟著頻譜的峰值走（峰值停留與重力是使用者的設定），另外加上被柱頂或波峰拋起的小跳，
/// 以及放手瞬間的閃光。單位：1 是最高的柱高。
struct BarsCap {
    private static let gravity: Float = 7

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

    /// 往上拋。velocity 是由原位拋起的速度；帽子已經在空中時只補足剩下的能量，
    /// 所以鼓點再密，最高也只到 velocity² / 2g，不會越疊越高、全部黏在視窗上緣。
    mutating func toss(_ velocity: Float) {
        let energy = velocity * velocity - 2 * Self.gravity * hop
        if energy > 0 { hopVelocity = max(hopVelocity, energy.squareRoot()) }
    }

    mutating func update(peak target: Float, dt: Float) {
        guard dt > 0 else { return }
        flare *= exp(-dt / 0.12)
        if flare < 0.004 { flare = 0 }
        let delta = target - peak
        peak = target
        if delta > 1e-4 {
            rise = (falling ? 0 : rise * exp(-dt / 0.2)) + delta
            falling = false
            push = max(push * 0.6, delta / dt)
        } else {
            // 柱頂停下來了，帽子帶著剛才的速度繼續往上飛一小段。
            if push > 0 {
                toss(min(0.8, push * 0.11))
                push = 0
            }
            if delta < -1e-4, !falling {
                falling = true
                // 被推高得夠多才閃一下，音樂密集時不會每頂都在閃。
                flare = max(flare, min(0.8, max(0, rise - 0.12) * 2.4))
                rise = 0
            }
        }
        // 停在原位的帽子不受重力：dt 較大時一步的重力就超過回彈的門檻，會原地彈個不停、永遠不靜止。
        guard hop > 0 || hopVelocity > 0 else { return }
        hopVelocity -= Self.gravity * dt
        hop += hopVelocity * dt
        if hop <= 0 {
            hop = 0
            // 落回原位時彈一下；太小就停住。
            hopVelocity = hopVelocity < -0.3 ? -0.32 * hopVelocity : 0
        }
    }
}
