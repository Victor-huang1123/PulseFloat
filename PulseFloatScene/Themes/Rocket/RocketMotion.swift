import PulseFloatCore
import simd

/// 平常的狀態：光柱高度、倒數（張力）與靜止。爆點的動作在 `RocketFilm`。
struct RocketMotion {
    static let beamCount = 52

    /// 每一支光柱 0...1。
    private(set) var levels = [Float](repeating: 0, count: beamCount)
    /// 0 靜止...1 音樂進行中；所有跟著時鐘走的東西都乘上它。
    private(set) var show: Float = 0
    /// 倒數 0...1，給塔臂、鏡頭與噴口的火光；爆點之後慢慢放開。
    private(set) var countdown: Float = 0
    /// 光柱熄滅的程度；爆點那一幀立刻歸零，整排光柱同時亮起。
    private(set) var blackout: Float = 0
    private(set) var energy: Float = 0
    /// 大鼓把光柱往上推的彈跳。
    private(set) var surge: Float = 0
    private(set) var isSettled = true

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt, live: Float = beat.activity > 0.02 ? 1 : 0
        show = approach(show, live, dt: dt, attack: 0.25, release: 0.42, snap: 2e-3)
        energy = approach(energy, beat.energy * live, dt: dt, attack: 0.08, release: 0.35, snap: 2e-3)
        countdown = approach(countdown, beat.tension, dt: dt, attack: 0.10, release: 0.30, snap: 2e-3)
        blackout = approach(blackout, beat.tension, dt: dt, attack: 0.08, release: 0.25, snap: 2e-3)
        if beat.dropHit != nil { blackout = 0 }
        surge = max(approach(surge, 0, dt: dt, attack: 0, release: 0.13, snap: 2e-3), beat.kickNow)
        var moving = false, i = 0
        while i < Self.beamCount {
            let target = live * BeatField.resample(frame.values, i, of: Self.beamCount)
            levels[i] = approach(levels[i], target, dt: dt, attack: 0.016, release: 0.15, snap: 2e-3)
            if levels[i] > 0 { moving = true }
            i += 1
        }
        isSettled = !moving && show == 0 && energy == 0 && countdown == 0 && blackout == 0 && surge == 0
    }

    /// 倒數時光柱由兩側往中央熄滅。position 是光柱離火箭的距離 0...1。
    func gain(at position: Float) -> Float {
        let edge = (1 - position) * 0.8
        return 1 - RocketFilm.smooth(edge, edge + 0.2, blackout)
    }

    /// 第 index 支塔臂收回的程度。
    func arm(_ index: Int) -> Float { RocketFilm.smooth(0.08 + 0.2 * Float(index), 0.42 + 0.2 * Float(index), countdown) }
}
