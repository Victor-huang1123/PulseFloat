import PulseFloatCore
import simd

/// 流體的爆點：張力把顏料捲進畫面中央兩個互相繞行的漩渦，其餘的水漸漸清空；
/// 爆點那一幀兩個漩渦撞在一起，往左右射出一對蕈狀的渦偶極，捲著絲鋪滿整個寬度，再散成平常的流動。
///
/// 全部交給原本的解算器：這裡只決定力與墨的位置，都是 `tension` 與 `drop.age` 的函數，演完自然歸零。
struct FluidDrop {
    /// 平滑後的張力；爆點那一幀歸零。
    private(set) var tension: Float = 0
    private var age: Float = 0, strength: Float = 0, seed: Float = 0

    var isSettled: Bool { tension == 0 && strength == 0 }

    mutating func update(beat: BeatField) {
        (age, strength, seed) = (beat.drop.age, beat.drop.strength, beat.drop.seed)
        if beat.dropHit != nil { tension = 0 }
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.35, release: 0.45, snap: 2e-3)
    }

    var gather: Float { Self.smooth(tension) }
    /// 大場面佔據畫面的程度：光帶讓到下面、墨可以沉到它底下。平常是 0。
    var stage: Float { strength > 0 ? Self.ramp(age, -0.05, 0.10) * (1 - Self.ramp(age, 1.1, 2.2)) : 0 }
    /// 光帶下沉比較慢，跟著它的絲才不會被扯碎。
    var sink: Float { strength > 0 ? Self.ramp(age, 0, 0.55) * (1 - Self.ramp(age, 1.1, 2.3)) : 0 }
    /// 平常的墨柱在大場面裡只剩多少力道。
    var plumes: Float { (1 - 0.7 * gather) * (strength > 0 ? 0.25 + 0.75 * Self.ramp(age, 1.0, 1.7) : 1) }

    /// 寫進 uniform；沒有張力也沒有爆點時全部是 0，shader 整段跳過。
    func write(_ uniforms: inout FluidUniforms, beat: BeatField, aspect: Float, amount: Float) {
        guard !isSettled else { return }
        let gather = gather
        uniforms.stage = SIMD4(gather, stage, seed, 0)
        if gather > 0 {
            // 兩個同向的漩渦互相繞行，張力越高繞得越近、越快。
            let turn = Float(beat.angle(1.5)), reach = 0.25 - 0.10 * gather
            uniforms.orbit = SIMD4(cos(turn) * reach * 1.35, sin(turn) * reach * 0.72, 0.062 + 0.024 * gather,
                                   (0.55 + 0.50 * gather) * (0.85 + 0.25 * beat.energy))
            uniforms.vortexInk = SIMD4(gather * (1.5 + 2.2 * beat.energy + 1.6 * beat.kick), gather * (0.35 + 1.6 * beat.kick + 0.7 * beat.bass), 0.10, 0.90)
        }
        guard strength > 0 else { return }
        let power = (0.72 + 0.28 * strength) * (0.88 + 0.12 * amount)
        // 射出去的距離跟著寬高比；很寬的視窗也到得了兩端。
        let far = max(0.10, 0.5 * aspect - 0.40) * min(1.06, power), tilt = (seed - 0.5) * 0.26
        (uniforms.jet0, uniforms.jetInk0) = jet(from: 0, far: far, size: 0.150, tilt: tilt, power: power)
        // 慢半拍的第二對留在內側，填滿中央；傾斜相反，兩對才不會疊在同一條線上。
        (uniforms.jet1, uniforms.jetInk1) = jet(from: 0.16, far: far * 0.46, size: 0.105, tilt: -tilt - 0.10, power: power * 0.8)
    }

    /// 一對渦偶極：start 秒射出，飛 far 遠、頭部長到 size。
    private func jet(from start: Float, far: Float, size: Float, tilt: Float, power: Float) -> (SIMD4<Float>, SIMD4<Float>) {
        let t = age - start
        guard t >= 0, t < 1.0 else { return (.zero, .zero) }
        let left = exp(-t / 0.31)
        return (SIMD4(far * (1 - left), tilt, size * (0.52 + 0.48 * (1 - exp(-t / 0.20))), 34 * Self.ramp(1.0 - t, 0, 0.6)),
                SIMD4(far / 0.31 * left, 38 * power * (1 - Self.ramp(t, 0.42, 0.85)), (16 + 26 * exp(-t / 0.06)) * power * (1 - Self.ramp(t, 0.35, 0.80)), 0))
    }

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    private static func ramp(_ x: Float, _ from: Float, _ to: Float) -> Float { smooth((x - from) / (to - from)) }
}
