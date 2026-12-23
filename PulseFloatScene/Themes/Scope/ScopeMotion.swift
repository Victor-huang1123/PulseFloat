import Foundation
import PulseFloatCore
import simd

/// 示波器的動作：爆點的線框（彈簧張開、彎成環、轉動、再捲回）與磁場的歪斜。全部是節拍狀態的純函數，靜音後一定收斂。
struct ScopeMotion {
    /// 爆點線框這一幀的形狀。
    struct Coil {
        /// 彎曲 0（直線）...1（閉合成環）。
        var bend: Float = 0
        /// 線圈的粗細 0...1。
        var girth: Float = 0
        /// 線圈由中央往兩端張開的進度 0...1。
        var reach: Float = 0
        /// 取代波形的程度 0...1。
        var presence: Float = 0
        var spin: Float = 0, tilt: Float = 0, roll: Float = 0
        /// 打開那一刻的過曝。
        var flare: Float = 0
    }

    private(set) var coil = Coil()
    /// 平滑後的張力。
    private(set) var tension: Float = 0
    /// 爆點演到第幾秒；nil 表示沒有。
    private(set) var dropAge: Float?
    private var dropStrength: Float = 0

    var isSettled: Bool { dropAge == nil && tension == 0 }

    /// 線框從張開到捲回的全長（秒）。
    static let duration: Float = 2.3

    mutating func update(beat: BeatField, isSilent: Bool) {
        if let hit = beat.dropHit {
            dropAge = 0
            dropStrength = hit.strength
            tension = 0
        } else if let age = dropAge {
            // 中途靜音時快轉收場，留時間給餘暉。
            let next = age + beat.dt * (isSilent ? 1.8 : 1)
            dropAge = next < Self.duration ? next : nil
        }
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.08, release: 0.15, snap: 0.002)
        coil = dropAge.map { Self.coil(at: $0, strength: dropStrength) } ?? Coil()
    }

    private static func coil(at age: Float, strength: Float) -> Coil {
        // 收場：先攤直成彈簧，再收細成波形。
        let straighten = ease(age, 1.55, 2.08), thin = ease(age, 1.78, duration)
        // 粗細在第一幀就不是 0，並帶一次過衝。
        let grow = 1 - exp(-(age + 0.022) / 0.075) * cos((age + 0.022) * 15)
        return Coil(bend: ease(age, 0.09, 0.56) * (1 - straighten),
                    girth: grow * (1 - thin) * (0.85 + 0.15 * strength),
                    reach: min(1, 0.22 + age / 0.16),
                    presence: min(1, 0.35 + age / 0.10) * (1 - ease(age, 1.9, duration)),
                    spin: age * 1.7,
                    tilt: 0.04 + 0.23 * ease(age, 0.10, 0.60) - 0.52 * ease(age, 0.70, 1.85),
                    roll: 0.13 * sin(age * 3.0) * ease(age, 0.1, 0.6) * (1 - straighten),
                    flare: exp(-age / 0.07))
    }

    /// start...end 之間由 0 平滑升到 1。
    private static func ease(_ x: Float, _ start: Float, _ end: Float) -> Float {
        let t = min(1, max(0, (x - start) / (end - start)))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// 目前最明顯的兩次磁場擾動：x 水平位置 0...1、y 經過秒數、z 幅度 0...1。
    static func ripples(_ pulses: BeatPulses) -> (SIMD4<Float>, SIMD4<Float>) {
        var first = SIMD4<Float>.zero, second = SIMD4<Float>.zero, index = 0
        while index < pulses.slots.count {
            let pulse = pulses.slots[index]
            index += 1
            guard pulse.strength > 0, pulse.age < 0.6 else { continue }
            // 弱的貝斯起音幾乎不動，真正的大鼓才歪得明顯。
            let force = pulse.strength * pulse.strength * exp(-pulse.age / 0.11)
            let ripple = SIMD4(0.24 + 0.40 * pulse.seed, pulse.age, force, pulse.seed)
            if force > first.z {
                second = first
                first = ripple
            } else if force > second.z {
                second = ripple
            }
        }
        return (first, second)
    }
}
