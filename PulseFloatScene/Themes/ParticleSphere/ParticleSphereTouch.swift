import PulseFloatCore
import simd

/// 手撥過粒子：最近一秒走過的路（畫得再快也連得起來）、按下的衝擊波、拖動視窗時的傾斜。
/// 沒有人碰、也都平復之後整個丟掉。
struct ParticleSphereTouch {
    private struct Print {
        var at: SIMD2<Float>
        var age: Float
        var power: Float
        /// 位移的份量；「減少動態效果」時只有光。
        var push: Float
    }

    private struct Wave {
        var at: SIMD2<Float>
        var age: Float
        var strength: Float
    }

    static let trailCount = 12
    static let waveCount = 3
    private static let memory: Float = 1.1, waveLife: Float = 1.1

    private var prints: [Print] = []
    private var waves: [Wave] = []
    private var head = Print(at: .zero, age: 0, power: 0, push: 1)
    private var sideways = TouchSpring(), upward = TouchSpring()
    private(set) var isLive = true

    init() {
        prints.reserveCapacity(Self.trailCount)
        waves.reserveCapacity(Self.waveCount)
    }

    /// 晃動的位移 -1...1（往右、往下為正）。
    var sway: SIMD2<Float> { SIMD2(sideways.value, upward.value) }

    mutating func update(_ pointer: PointerField, dt: Float) {
        var i = 0
        while i < prints.count { prints[i].age += dt; i += 1 }
        while let last = prints.last, last.age >= Self.memory { prints.removeLast() }
        i = 0
        while i < waves.count { waves[i].age += dt; i += 1 }
        while let last = waves.last, last.age >= Self.waveLife { waves.removeLast() }

        let push: Float = pointer.calm ? 0 : 1
        if pointer.presence > 0 {
            if head.power == 0 { head.at = pointer.previous; head.push = push }
            // 離上一個腳印夠遠才留下新的；腳印是手指離開之後慢慢合攏的那條路。
            let gap = simd_distance(pointer.position, prints.first?.at ?? pointer.previous), room = max(9, pointer.size.x / 34)
            if gap > room || (prints.isEmpty && gap > 1) {
                if prints.count >= Self.trailCount - 1 { prints.removeLast() }
                prints.insert(Print(at: pointer.previous, age: 0, power: pointer.presence, push: push), at: 0)
            }
            head.at = pointer.position
        }
        head.power = pointer.presence
        head.push = approach(head.push, push, dt: dt, attack: 0.12, release: 0.12)
        if let press = pointer.press {
            if waves.count >= Self.waveCount { waves.removeLast() }
            waves.insert(Wave(at: press, age: 0, strength: pointer.calm ? 0.35 : 1), at: 0)
        }
        sideways.advance(dt: dt, to: pointer.sway.x, frequency: 1.7, damping: 0.42, snap: 4e-4)
        upward.advance(dt: dt, to: pointer.sway.y, frequency: 1.7, damping: 0.42, snap: 4e-4)
        isLive = !pointer.isIdle || head.power > 0 || !prints.isEmpty || !waves.isEmpty || !sideways.isStill || !upward.isStill
    }

    /// 手在 `point`（pt）附近的份量 0...1：那裡的粒子被撥開時，核心的光也跟著暗下去。
    func cover(_ point: SIMD2<Float>) -> Float {
        var most: Float = 0
        func weigh(_ print: Print, _ power: Float) { most = max(most, power * print.push * exp(-simd_distance_squared(print.at, point) / 1_300)) }
        weigh(head, head.power)
        for print in prints { weigh(print, print.power * max(0, 1 - print.age / Self.memory)) }
        return min(1, most * 1.6)
    }

    /// 寫進 uniform。`scale` 是每 pt 的像素數，`weight` 在爆點短片裡小於 1。
    func fill(_ uniforms: inout ParticleSphereUniforms, scale: Float, weight: Float) {
        var count = 0
        func put(_ print: Print, _ power: Float) {
            uniforms.trail[count] = SIMD4(print.at.x * scale, print.at.y * scale, power * weight, print.push)
            count += 1
        }
        if head.power > 0 { put(head, head.power) }
        var i = 0
        while i < prints.count && count < Self.trailCount {
            let left = max(0, 1 - prints[i].age / Self.memory)
            put(prints[i], prints[i].power * left * left * (3 - 2 * left))
            i += 1
        }
        i = 0
        while i < waves.count {
            let left = max(0, 1 - waves[i].age / Self.waveLife)
            uniforms.press[i] = SIMD4(waves[i].at.x * scale, waves[i].at.y * scale, waves[i].age, waves[i].strength * left * weight)
            i += 1
        }
        uniforms.touch = SIMD4(Float(count), Float(waves.count), sway.x * weight, sway.y * weight)
    }
}
