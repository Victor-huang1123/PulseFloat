import Foundation
import PulseFloatCore
import simd

/// 封面粒子的 CPU 狀態：平滑後的音量、鼓點推動的振膜彈簧，以及往外流動的頻譜歷史。
/// 粒子本身沒有狀態（位置是這些值的純函數），所以這裡靜止，畫面就靜止。
struct CoverMotion {
    /// 歷史每欄的取樣點（頻率 0...1 等分）；欄數乘欄距要長過絲流穿越的時間。
    static let rows = 33
    static let columns = 120
    /// 絲流從封面邊緣到視窗邊緣的時間（秒）與歷史的欄距。
    static let travel: Float = 1.75
    static let columnStep: Float = 1.0 / 60
    /// 唱片轉速（弧度／秒）；刻意比真的 33 轉慢，擺在桌面上才安靜。
    private static let spinSpeed = 1.15

    private(set) var bass: Float = 0
    private(set) var mid: Float = 0
    private(set) var treble: Float = 0
    /// 封面像喇叭振膜一樣往前推的位移；有一點過衝。
    private(set) var cone: Float = 0
    private var coneVelocity: Float = 0
    /// 環狀的頻譜歷史：x 是能量、y 是從低頻累加上來的厚度（0...1）。
    private(set) var history = [SIMD2<Float>](repeating: .zero, count: rows * columns)
    /// 目前（即時）那一欄。
    private(set) var head = 0
    /// 最新完成的一欄距今幾秒。
    private(set) var offset: Float = 0
    /// 歷史裡已經連續空了幾秒。
    private var quiet: Float = travel * 2
    /// 絲流與唱片的相位；用 Double 算完再轉 Float，播放幾小時後也不會抖。
    private(set) var flowPhase: Float = 0
    private(set) var spin: Float = 0

    var isAtRest: Bool { bass == 0 && mid == 0 && treble == 0 && cone == 0 && coneVelocity == 0 && quiet >= Self.travel * 2 }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt
        bass = approach(bass, beat.bass, dt: dt, attack: 0.03, release: 0.22)
        mid = approach(mid, beat.mid, dt: dt, attack: 0.05, release: 0.25)
        treble = approach(treble, beat.treble, dt: dt, attack: 0.02, release: 0.12)
        flowPhase = Float((beat.time / Double(Self.travel)).truncatingRemainder(dividingBy: 1))
        spin = Float((beat.time * Self.spinSpeed).truncatingRemainder(dividingBy: 2 * .pi))
        pushCone(beat.kick * amount, dt: dt)
        record(values, beat: beat)
    }

    /// 欠阻尼彈簧；分成小步積分，20 fps 也穩定。
    private mutating func pushCone(_ target: Float, dt: Float) {
        var left = dt
        while left > 0 {
            let step = min(left, 1.0 / 240)
            coneVelocity += ((target - cone) * 620 - coneVelocity * 26) * step
            cone += coneVelocity * step
            left -= step
        }
        if !cone.isFinite || !coneVelocity.isFinite || (target == 0 && abs(cone) < 6e-4 && abs(coneVelocity) < 0.02) {
            cone = 0
            coneVelocity = 0
        }
    }

    private mutating func record(_ values: [Float], beat: BeatField) {
        // 聲音停了以後加速流完，3 秒內整條歷史清空。
        offset += beat.dt * (1 + 0.8 * (1 - beat.activity))
        while offset >= Self.columnStep {
            offset -= Self.columnStep
            let next = (head + 1) % Self.columns
            var row = 0
            while row < Self.rows {
                history[next * Self.rows + row] = history[head * Self.rows + row]
                row += 1
            }
            head = next
            quiet = min(Self.travel * 2, quiet + Self.columnStep)
        }
        var total: Float = 0, loudest: Float = 0, row = 0
        while row < Self.rows {
            let position = Float(row) / Float(Self.rows - 1), step = 0.5 / Float(Self.rows - 1)
            // 相鄰取樣點平均，絲帶的邊緣才會是平滑的曲線；高頻天生較小，稍微補回來。
            let raw = 0.5 * BeatField.sample(values, at: position) + 0.25 * BeatField.sample(values, at: position - step)
                + 0.25 * BeatField.sample(values, at: position + step)
            let target = min(1, max(0, raw - 0.004) * (0.92 + 0.30 * position))
            // 起音稍微放慢，往外流的波前是斜的弧線而不是垂直的斷崖。
            let value = approach(history[head * Self.rows + row].x, target, dt: beat.dt, attack: 0.045, release: 0.09, snap: 2e-3)
            history[head * Self.rows + row] = SIMD2(value, total / Float(Self.rows - 1))
            total += value
            loudest = max(loudest, value)
            row += 1
        }
        if loudest > 0 {
            quiet = 0
        } else if quiet >= Self.travel * 1.05, quiet < Self.travel * 2 {
            row = 0
            while row < history.count { history[row] = .zero; row += 1 }
            quiet = Self.travel * 2
            offset = 0
        }
    }
}

/// 換圖的時間軸：吸氣 → 炸開成漩渦 → 螺旋歸位。只由 dt 推動，靜音時也會播完。
struct CoverChange {
    /// 全長（秒）；shader 裡每顆粒子的延遲都在這個長度內結束。
    static let duration: Float = 1.5
    /// 這之前新圖還沒露臉，可以直接換掉目的地。
    private static let retargetLimit: Float = 0.30
    private(set) var elapsed: Float = duration

    var isSettled: Bool { elapsed >= Self.duration }
    var canRetarget: Bool { elapsed < Self.retargetLimit }

    mutating func start() { elapsed = 0 }

    /// hurried：後面還有一張在等，加快收尾。回傳這一幀是否剛好完成。
    mutating func advance(_ dt: Float, hurried: Bool) -> Bool {
        guard !isSettled else { return false }
        elapsed = min(Self.duration, elapsed + max(0, dt) * (hurried ? 1.7 : 1))
        return isSettled
    }
}
