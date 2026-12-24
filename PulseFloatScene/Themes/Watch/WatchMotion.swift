import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `WatchInstance` 逐位元相同；欄位依零件種類解讀，見 `WatchShaders`。
struct WatchInstance: BitwiseCopyable {
    var place = SIMD4<Float>(repeating: 0)
    var pose = SIMD4<Float>(0, 0, 1, 0)
    var extra = SIMD4<Float>(repeating: 0)
}

/// 錶芯的時間狀態：擒縱走了幾齒、發條的鬆緊、擺輪的振幅、音梳的彎曲。靜音後 3 秒內全部收斂。
struct WatchMotion {
    typealias Kinematics = WatchKinematics

    /// 擒縱輪走過的齒數（一直累加）；大鼓的回彈另外由脈衝的年齡算出。
    private(set) var steps = 0.0
    /// 棘輪上緊的弧度。
    private(set) var wound = 0.0
    /// 發條的鬆緊 0...1，跟著張力。
    private(set) var tight: Float = 0
    /// 燈光收到擺輪的程度 0...1。
    private(set) var focus: Float = 0
    /// 擺輪的振幅與鏡頭漂移的幅度 0...1。
    private(set) var swing: Float = 0
    private(set) var levels = [Float](repeating: 0, count: WatchParts.toothCount)
    /// 每根齒的彎角（弧度），含撥動後的振動。
    private(set) var bends = [Float](repeating: restBend, count: WatchParts.toothCount)
    private static let restBend: Float = 0.05
    private var angles = [Double](repeating: 0, count: Kinematics.Arbor.allCases.count)

    var isSettled: Bool {
        guard tight == 0, focus == 0, swing == 0, steps * 2 == (steps * 2).rounded() else { return false }
        var i = 0
        while i < levels.count {
            if levels[i] != 0 { return false }
            i += 1
        }
        return true
    }

    /// 反光由發條盒跑到擺輪的時間。
    static let glintTime: Float = 0.36

    /// 一下大鼓放開的齒數：重的兩齒、中等的一齒，輕的半齒（擒縱叉只換一邊）；大輪才跳得夠遠，看得出來。
    static func stride(_ strength: Float) -> Double { strength > 0.7 ? 2 : (strength > 0.42 ? 1 : 0.5) }

    /// 放開之後還沒走完的比例：約 30 ms 到位、衝過頭四分之一、130 ms 內停穩。
    static func recoil(_ age: Float) -> Float {
        let a = age + 0.012
        return a > 0.6 ? 0 : exp(-a / 0.042) * cos(48 * a)
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt, playing = beat.activity > 0.02, tension = beat.tension > 0.002 ? beat.tension : 0
        tight = approach(tight, tension, dt: dt, attack: 0.10, release: 0.09)
        // 爆點時燈一下全開；沒有爆點就退掉的張力慢慢亮回來。
        focus = approach(focus, tension, dt: dt, attack: 0.10, release: beat.drop.strength > 0 ? 0.05 : 0.22)
        swing = approach(swing, playing ? 1 : 0, dt: dt, attack: 0.25, release: 0.30, snap: 2e-3)
        wound += Double(tension * dt) * 2.6
        if let hit = beat.kickHit { steps += Self.stride(hit.strength) }
        if playing {
            steps += Double(dt * 0.05 * beat.activity * (1 - 0.9 * tight))
        } else {
            // 停在擒縱鎖住的位置，齒與叉瓦才真的靠在一起。
            let goal = (steps * 2).rounded() / 2
            steps += (goal - steps) * Double(1 - exp(-dt / 0.22))
            if abs(goal - steps) < 5e-4 { steps = goal }
        }
        let count = levels.count, aside = beat.drop.strength > 0 ? min(1, WatchDrop.gap(beat.drop.age, seat: 1.9)) : 0
        var i = 0
        while i < count {
            let raw = BeatField.resample(frame.values, i, of: count), target = raw > 1e-4 ? raw : 0
            levels[i] = approach(levels[i], target, dt: dt, attack: 0.012, release: 0.11, snap: 2e-3)
            let u = Float(i) / Float(count - 1)
            // 爆炸圖展開時音梳壓低一些，讓出後面的零件。
            bends[i] = Self.restBend + 1.36 * pow(levels[i], 1.45) * (1 - 0.45 * aside) + pluck(u, beat) * amount
            i += 1
        }
    }

    /// 撥動後的餘振：大鼓撥低音那一側，高頻打擊撥右半邊的一小段。
    private func pluck(_ u: Float, _ beat: BeatField) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0, hit.age < 0.8 {
                let near = u / 0.30
                sum += 0.30 * hit.strength * exp(-near * near - hit.age / 0.13) * cos(94 * hit.age + u * 9)
            }
            i += 1
        }
        i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0, hit.age < 0.6 {
                let near = (u - Self.pluckedPosition(hit.seed)) / 0.09
                sum += 0.26 * hit.strength * exp(-near * near - hit.age / 0.10) * cos(140 * hit.age)
            }
            i += 1
        }
        return sum
    }

    /// 高頻打擊撥動的位置（音梳上 0...1）。
    static func pluckedPosition(_ seed: Float) -> Float { 0.42 + 0.54 * seed }

    /// 畫面上看到的擒縱位置：扣掉還沒走完的步伐。
    private func shownSteps(_ beat: BeatField, amount: Float) -> Double {
        var shown = steps, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0 {
                let left = Self.recoil(hit.age)
                shown -= Self.stride(hit.strength) * Double(left < 0 ? left * min(1.3, 0.5 + 0.5 * amount) : left)
            }
            i += 1
        }
        // 發條上緊時輪系被繃住，細細地顫。
        if focus > 0 { shown += Double(focus * focus * 0.05 * beat.wave(2 * .pi * 11)) }
        return shown
    }

    // MARK: - 零件的姿態

    /// 把每個零件這一幀的姿態寫進 out（容量固定，與 `WatchParts.parts` 同順序）。
    mutating func pose(_ parts: WatchParts, beat: BeatField, amount: Float, into out: inout [WatchInstance]) {
        let balance = Double(swing * 2.1 * beat.wave(2 * .pi * 1.25))
        Kinematics.solve(steps: shownSteps(beat, amount: amount), winding: wound, balance: balance, into: &angles)
        let bursting = beat.drop.strength > 0, age = beat.drop.age, reach = (0.80 + 0.20 * min(1.4, amount)) * (0.75 + 0.25 * beat.drop.strength)
        let lifts = bursting ? WatchDrop.lifts(age, reach: reach) : []
        let list = parts.parts
        var i = 0
        while i < list.count {
            let part = list[i], seed = Self.hash(i)
            var made = WatchInstance(place: SIMD4(part.position, part.phase), pose: SIMD4(0, 0, part.scale, seed), extra: .zero)
            switch part.role {
            case .still: break
            case .turning(let arbor):
                let angle = Self.wrapped(angles[arbor.rawValue])
                if part.mesh == parts.weightMesh {
                    let a = angle + part.phase, r = Float(Kinematics.balanceRadius) - 0.02
                    made.place = SIMD4(part.position.x + cos(a) * r, part.position.y + sin(a) * r, part.position.z, a)
                } else {
                    made.place.w = angle + part.phase
                }
            case .mainspring:
                // 外端跟著發條盒、內端跟著棘輪軸；上緊時圈往軸心收。
                made.place.w = Self.wrapped(angles[Kinematics.Arbor.barrel.rawValue])
                made.pose = SIMD4(-tight * 4.5, 0.21, 0.034, seed)
                made.extra = SIMD4(0.58, 2.82, 9 + 2.5 * tight, 0.92 + 1.5 * tight)
            case .hairspring:
                made.pose = SIMD4(Float(balance), 0.10, 0.017, seed)
                made.extra = SIMD4(0.30, 1.42, 10, 1)
            case .tooth(let index):
                let u = Float(index) / Float(WatchParts.toothCount - 1)
                made.pose = SIMD4(0, 0, 1, levels[index])
                made.extra = SIMD4(bends[index], 3.25 - 0.75 * u, 0.30 - 0.05 * u, 0.080 - 0.035 * u)
            }
            if bursting { explode(&made, part, seed: seed, age: age, lift: lifts[part.layer], last: i == parts.lastScrew) }
            out[i] = made
            i += 1
        }
    }

    private func explode(_ made: inout WatchInstance, _ part: WatchParts.Part, seed: Float, age: Float, lift: Float, last: Bool) {
        let seat = last ? WatchDrop.screwSeat : WatchDrop.seat(part.layer)
        let gap = WatchDrop.gap(age, seat: seat)
        made.place.z += lift
        // 最後一顆螺絲多等一會，自己慢慢旋進去。
        if last { made.place.z += 1.7 * gap }
        made.place.x *= 1 + 0.05 * gap
        made.place.y *= 1 + 0.07 * gap
        switch part.role {
        case .still where part.layer == 8:
            // 螺絲各自飛得高低不同，旋轉著回來。
            made.place.z += (seed - 0.5) * 2.4 * gap
            made.place.w -= 2 * .pi * (last ? 6 : 3) * WatchDrop.spin(age, seat: seat)
        case .still, .mainspring, .hairspring, .tooth: break
        case .turning(let arbor):
            if arbor != .pallet, arbor != .balance {
                let turns: Float = arbor.rawValue % 2 == 0 ? 1 : -1
                made.place.w += 2 * .pi * turns * WatchDrop.spin(age, seat: seat)
            }
        }
    }

    private static func wrapped(_ angle: Double) -> Float { Float(angle.truncatingRemainder(dividingBy: 2 * .pi)) }

    static func hash(_ i: Int) -> Float {
        let v = Double(i) * 0.754_877_666 + 0.31
        return Float(v - v.rounded(.down))
    }

    /// 音梳第 index 根齒尖端的位置（與頂點著色器同一條彎曲線）。
    func toothTip(_ index: Int) -> SIMD3<Float> {
        let u = Float(index) / Float(WatchParts.toothCount - 1), length = 3.25 - 0.75 * u, bend = bends[index]
        var y: Float = 0, z: Float = 0, k = 0
        while k < 8 {
            let s = (Float(k) + 0.5) / 8, a = bend * (2 * s - s * s)
            y += sin(a)
            z += cos(a)
            k += 1
        }
        return SIMD3(WatchParts.toothX(index), -4.36 + y * length / 8, 1.12 + z * length / 8)
    }
}
