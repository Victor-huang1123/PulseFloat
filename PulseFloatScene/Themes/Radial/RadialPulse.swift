import Foundation
import PulseFloatCore
import simd

/// 圓環的 CPU 狀態：打鼓時的彈簧脈動、帶著當下頻譜形狀往外飛的波環，以及往外流動的光線歷史。
/// 值型別、只靠 `frame` 與 dt 前進；靜音後全部收斂到精確的 0。角度位置 0（低音，正上）...1（高音，正下），左右對稱。
struct RadialPulse: Sendable {
    /// 波環與光線在半圈內的取樣數。
    static let angles = 48
    /// 光線歷史的列數與每列的秒數；整段就是光從圓環走到視窗兩端的時間。
    static let historyRows = 60
    static let historyStep: Float = 1.0 / 60
    static let waveLifetime: Float = 1.5
    static let maxWaves = 4
    /// 這個強度以上才送出整圈波環（大鼓多半接近 1，貝斯的起音多半在 0.5 以下）。
    static let ringStrength: Float = 0.5

    struct Wave: Sendable {
        var age: Float = 0
        var strength: Float
        /// 走到全程的幾成 0...1。真正的大鼓才是帶著頻譜的整圈波環；輕的貝斯只是圓環邊上一道很快散掉的細紋。
        var reach: Float
        var profile: [Float]
        /// 0 剛出發 → 1 消失。後面有新的大鼓時走得更快，畫面上永遠只有一圈主角。
        var progress: Float = 0

        var isRing: Bool { reach >= 1 }
        /// 0...1 的行進距離：打下去衝得最快，之後慢慢散開。
        var travel: Float { reach * (1 - exp(-2.3 * age)) / (1 - exp(-2.3 * RadialPulse.waveLifetime)) }

        /// 半圈位置 0...1 的頻譜高度。
        func height(at position: Float) -> Float { BeatField.sample(profile, at: position) }
    }

    /// 打鼓的脈動，約 0...1，會略微回彈到負值。
    private(set) var spring: Float = 0
    private var velocity: Float = 0
    private(set) var waves: [Wave] = []
    /// 由新到舊、historyRows × angles 的光線強度。
    private(set) var history = [Float](repeating: 0, count: historyRows * angles)
    /// 最新一列之後又過了幾分之幾列 0...1（讓流動平順，不受更新率影響）。
    private(set) var phase: Float = 0
    private var latest = [Float](repeating: 0, count: angles)
    /// 給 shader 的波環輪廓：maxWaves × angles，順序同 `waves`。
    private(set) var profiles = [Float](repeating: 0, count: maxWaves * angles)
    private(set) var isSettled = true

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt
        guard dt > 0 else { return }
        if let hit = beat.kickHit {
            velocity += 30 * hit.strength
            launch(frame: frame, hit: hit.strength, amount: amount)
        }
        // 欠阻尼彈簧：衝出去、回彈一點、停住。
        let half = dt / 2
        var step = 0
        while step < 2 {
            velocity += (-420 * spring - 24 * velocity) * half
            spring += velocity * half
            step += 1
        }
        if abs(spring) < 0.002 && abs(velocity) < 0.05 {
            spring = 0
            velocity = 0
        }
        var index = waves.count - 1, crowded = false
        while index >= 0 {
            waves[index].age += dt
            waves[index].progress += dt / Self.waveLifetime * (waves[index].isRing ? (crowded ? 1.9 : 1) : 2.6)
            if waves[index].isRing { crowded = true }
            if waves[index].progress >= 1 {
                waves.remove(at: index)
                writeProfiles()
            }
            index -= 1
        }

        var brightest: Float = 0
        index = 0
        while index < Self.angles {
            // 左右各平均一格、上升也有時間常數：往外流的光才有柔和的前緣，不會看到一塊一塊的扇形。
            let value = (BeatField.resample(frame.values, max(0, index - 1), of: Self.angles)
                + 2 * BeatField.resample(frame.values, index, of: Self.angles)
                + BeatField.resample(frame.values, min(Self.angles - 1, index + 1), of: Self.angles)) / 4
            // 平方讓安靜的頻段不發光；起音時光最強，所以光是一陣一陣往外走的。
            let target = value * value * (0.3 + 0.9 * beat.onset)
            latest[index] = approach(latest[index], target < 0.002 ? 0 : target, dt: dt, attack: 0.055, release: 0.09, snap: 0.002)
            brightest = max(brightest, latest[index])
            index += 1
        }
        phase += dt / Self.historyStep
        while phase >= 1 {
            phase -= 1
            history.removeLast(Self.angles)
            history.insert(contentsOf: latest, at: 0)
        }
        index = 0
        while index < history.count {
            brightest = max(brightest, history[index])
            index += 1
        }
        if brightest == 0 { phase = 0 }
        isSettled = brightest == 0 && waves.isEmpty && spring == 0 && velocity == 0
    }

    private mutating func launch(frame: SpectrumFrame, hit: Float, amount: Float) {
        if waves.count >= Self.maxWaves {
            // 讓位的是最不顯眼的一道，重拍的波環不會被密集的貝斯擠掉。
            var faintest = 0, index = 1
            while index < waves.count {
                if waves[index].strength * (1 - waves[index].progress) < waves[faintest].strength * (1 - waves[faintest].progress) { faintest = index }
                index += 1
            }
            waves.remove(at: faintest)
        }
        var profile = [Float](repeating: 0, count: Self.angles)
        var index = 0
        while index < Self.angles {
            profile[index] = BeatField.resample(frame.values, index, of: Self.angles)
            index += 1
        }
        waves.append(Wave(strength: min(1.15, hit * (0.25 + 0.75 * amount)), reach: hit >= Self.ringStrength ? 1 : 0.12 + 0.4 * hit, profile: profile))
        writeProfiles()
    }

    private mutating func writeProfiles() {
        var index = 0
        while index < profiles.count {
            let wave = index / Self.angles
            profiles[index] = wave < waves.count ? waves[wave].profile[index % Self.angles] : 0
            index += 1
        }
    }
}
