import Foundation
import PulseFloatCore
import simd

/// 列車的狀態：里程（車輪、橋、水面都由它推動）、每扇窗的燈、張力。靜音後 3 秒內完全停住。
struct TrainMotion {
    /// 走過的公尺數 0..<`TrainWorld.lap`。
    private(set) var travel = 0.0
    private(set) var speed: Float = 0
    /// 大鼓給的推力，還沒變成速度的部分。
    private var thrust: Float = 0
    /// 燈亮的程度，由左到右 50 扇。
    private(set) var lights = [Float](repeating: 0, count: TrainWorld.windows)
    private var raw = [Float](repeating: 0, count: TrainWorld.windows)
    private var levels = [Float](repeating: 0, count: TrainWorld.windows)
    /// 靜止的程度：1 是停在橋上的夜車。
    private(set) var calm: Float = 1
    /// 張力（爆點之後很快放開）與鏡頭為了讓出光柱而平移的量。
    private(set) var hush: Float = 0, lean: Float = 0
    private(set) var glow: Float = 0
    private var isStill = true

    init() { settleLights(BeatField(), amount: 1) }

    var isSettled: Bool { isStill }

    /// 停車時還亮著的幾扇窗。
    static func resting(_ i: Int) -> Float {
        let pattern: [Float] = [0.05, 0.50, 0.44, 0.05, 0.05, 0.62, 0.05, 0.40, 0.05, 0.05, 0.56, 0.05, 0.05]
        return pattern[(i * 5 + i / 7) % pattern.count]
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt, drop = beat.drop.strength > 0
        var moved = false
        func follow(_ value: inout Float, _ target: Float, _ attack: Float, _ release: Float) {
            let next = approach(value, target, dt: dt, attack: attack, release: release)
            if next != value { moved = true; value = next }
        }
        follow(&calm, frame.isVisuallySilent || beat.activity < 0.12 ? 1 : 0, 0.26, 0.30)
        follow(&hush, drop ? 0 : beat.tension, 0.06, drop ? 0.05 : 0.30)
        follow(&lean, drop ? 0 : beat.tension * beat.tension * (3 - 2 * beat.tension), 0.28, frame.isVisuallySilent ? 0.30 : 0.55)
        // 平時的速度跟著能量，大鼓推一把：打下的那一幀由燈與蒸汽反應，車與橋在幾幀內順順地加速，不會一格跳出去。
        let cruise = (1 - calm) * (2.0 + 3.2 * beat.energy) * (1 - 0.80 * hush)
        if let hit = beat.kickHit { thrust = max(thrust, 9 * hit.strength * hit.strength * (0.55 + 0.45 * amount)) }
        let push = thrust < 0.01 ? thrust : thrust * (1 - exp(-dt / 0.045))
        thrust -= push
        follow(&speed, cruise, 0.10, 0.20)
        speed += push
        let step = Double(speed * dt)
        if step != 0 {
            travel = (travel + step).truncatingRemainder(dividingBy: TrainWorld.lap)
            moved = true
        }
        sharpen(frame.values)
        var i = 0
        while i < TrainWorld.windows {
            follow(&levels[i], raw[i], 0.010, 0.13)
            i += 1
        }
        settleLights(beat, amount: amount)
        isStill = !moved && thrust == 0 && frame.isVisuallySilent
    }

    /// 每扇窗和左右幾扇的平均相比再拉開差距：滿檔的音樂裡，一排光柱仍然看得出頻譜的起伏。
    private mutating func sharpen(_ values: [Float]) {
        let count = TrainWorld.windows
        var i = 0
        while i < count {
            var sum: Float = 0, k = -5
            while k <= 5 { sum += BeatField.resample(values, min(count - 1, max(0, i + k)), of: count); k += 1 }
            let v = BeatField.resample(values, i, of: count)
            // 餘音降到看不見時當成 0，極小的變化才不會讓靜止的主題醒來。
            let level = pow(min(1, max(0, v * 0.92 + 1.9 * (v - sum / 11))), 2.4)
            raw[i] = level < 1e-3 ? 0 : level
            i += 1
        }
    }

    private mutating func settleLights(_ beat: BeatField, amount: Float) {
        let drop = beat.drop.strength > 0, blaze = drop ? TrainDrop.blaze(beat.drop.age) : 0
        // 大鼓的衝擊傳到哪一節車，那一節的燈就跳亮一下：拍子由右往左跑過整排窗與水裡的光柱。
        var wave = SIMD8<Float>.zero, k = 0
        while k < beat.kicks.slots.count {
            let hit = beat.kicks.slots[k]
            var car = 0
            while car < TrainWorld.cars {
                let t = hit.age - 0.040 * Float(TrainWorld.cars - 1 - car)
                if hit.strength > 0, t >= 0 { wave[car] = max(wave[car], 0.55 * min(1.3, amount) * hit.strength * hit.strength * exp(-t / 0.13)) }
                car += 1
            }
            k += 1
        }
        var sum: Float = 0, i = 0
        while i < TrainWorld.windows {
            var light = max(levels[i], Self.resting(i) * calm)
            light = min(1, light + wave[i / TrainWorld.windowsPerCar] * (0.25 + 0.75 * light))
            // 張力：由車尾往車頭一扇一扇熄燈。
            light *= 1 - simd_smoothstep(0, 1, (hush * 1.25 - 0.06) * 17 - Float(i) * 0.32)
            light = max(light, blaze * (0.80 + 0.20 * levels[i]))
            lights[i] = light
            sum += light
            i += 1
        }
        glow = sum / Float(TrainWorld.windows)
    }

    /// 曲柄角（弧度）：車輪在軌上滾動，往右走是順時針。
    var crankAngle: Float { Float(-(travel / TrainWorld.lap * TrainWorld.driverTurns).truncatingRemainder(dividingBy: 1) * 2 * .pi) }
    var bogieAngle: Float { Float(-(travel / TrainWorld.lap * TrainWorld.bogieTurns).truncatingRemainder(dividingBy: 1) * 2 * .pi) }
    var carAngle: Float { Float(-(travel / TrainWorld.lap * TrainWorld.carTurns).truncatingRemainder(dividingBy: 1) * 2 * .pi) }

    /// 大鼓的衝擊沿著車鉤往後傳：第 vehicle 節車往前的位移（公尺）。
    static func shunt(_ beat: BeatField, vehicle: Int, amount: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i], t = hit.age - 0.034 * Float(vehicle)
            if hit.strength > 0, t >= 0 {
                // 0.06 秒頂到最前面，再順順地滑回來，不來回抖。
                let x = t / 0.06
                sum += hit.strength * hit.strength * x * exp(1 - x) * (1 - 0.06 * Float(vehicle))
            }
            i += 1
        }
        return min(0.30, sum * 0.17 * amount)
    }
}
