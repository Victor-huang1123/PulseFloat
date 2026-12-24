import PulseFloatCore
import simd

/// 觸控面板：手指下的燈被按進去、亮起來，留下慢慢熄掉的軌跡；
/// 按一下，方形的漣漪一顆一顆往外走，碰到邊緣彈回來。
struct LedTouch {
    private struct Ripple { var cell: SIMD2<Float>, age: Float = 0, moves: Bool }

    private var trail: [Float] = [], ripples: [Ripple] = []
    private var press: Float = 0, calm = false
    private(set) var sway = SIMD2<Float>.zero
    private var columns = 0, active = false

    private static let life: Float = 1.5, speed: Float = 34

    var isStill: Bool { !active && ripples.isEmpty && sway == .zero }

    mutating func update(_ pointer: PointerField, layout: LedLayout, scale: Float, dt: Float) {
        let count = layout.columns * layout.rows
        if trail.count != count { (trail, columns) = ([Float](repeating: 0, count: count), layout.columns) }
        (sway, calm) = (pointer.sway, pointer.calm)
        var i = 0
        while i < ripples.count {
            ripples[i].age += dt
            if ripples[i].age >= Self.life { ripples.remove(at: i) } else { i += 1 }
        }
        if let point = pointer.press {
            if ripples.count >= 4 { ripples.removeFirst() }
            let cell = layout.cell(at: point * scale), limit = SIMD2(Float(layout.columns - 1), Float(layout.rows - 1))
            ripples.append(Ripple(cell: simd_clamp(SIMD2(cell.x.rounded(), cell.y.rounded()), .zero, limit), moves: !pointer.calm))
        }
        let fade = exp(-dt / 0.42), radius: Float = max(15, 1.75 * layout.pitch / scale)
        active = false
        i = 0
        while i < count {
            var value = trail[i] * fade
            if pointer.presence > 0 {
                let at = (layout.origin + SIMD2(Float(i % layout.columns) + 0.5, Float(layout.rows - i / layout.columns) - 0.5) * layout.pitch) / scale
                value = max(value, pointer.influence(at: at, radius: radius * 1.5))
            }
            if value < 0.006 { value = 0 } else { active = true }
            trail[i] = value
            i += 1
        }
    }

    /// 疊到這一幀的燈上；strength 在爆點時變小。
    func paint(_ panel: inout LedPanel, strength: Float) {
        guard active || !ripples.isEmpty, trail.count == panel.lamps.count else { return }
        let columns = panel.columns, rows = panel.rows
        panel.adjust { column, row, lamp in
            let mark = trail[row * columns + column] * strength
            if mark > 0 {
                lamp.light.x = max(lamp.light.x, min(1, mark * 1.25)) + 0.25 * mark
                lamp.light.y = max(lamp.light.y, 0.75 * mark * mark)
                // 剛碰到是暖的，熄掉時退回配色最深的一端。
                lamp.light.z += (0.05 + 0.9 * (1 - mark) - lamp.light.z) * min(1, mark * 2.2)
                if !calm { lamp.lean.x -= 0.55 * mark }
            }
            var i = 0
            while i < ripples.count {
                let ripple = ripples[i]
                i += 1
                let light = Self.light(ripple, SIMD2(Float(column), Float(row)), columns: Float(columns), rows: Float(rows)) * strength
                guard light > 0.01 else { continue }
                lamp.light.x = max(lamp.light.x, 1.15 * light)
                lamp.light.y = max(lamp.light.y, 0.85 * light * light)
                lamp.light.z += (0.1 - lamp.light.z) * min(1, light * 1.4)
                if ripple.moves { lamp.lean.x += 1.1 * light }
            }
        }
    }

    /// 方形漣漪此刻在這一格多亮：整圈同時跳到下一格；彈回來的那幾圈是牆外鏡像的波源。
    private static func light(_ ripple: Ripple, _ cell: SIMD2<Float>, columns: Float, rows: Float) -> Float {
        let front = (ripple.age * speed * (1 - 0.16 * ripple.age)).rounded(.down)
        var best: Float = 0, mx = -1
        while mx <= 1 {
            var my = -1
            while my <= 1 {
                let source = SIMD2(mx == 0 ? ripple.cell.x : (mx < 0 ? -1 : 2 * columns - 1) - ripple.cell.x, my == 0 ? ripple.cell.y : (my < 0 ? -1 : 2 * rows - 1) - ripple.cell.y)
                let away = abs(cell - source), behind = front - max(away.x, away.y)
                if behind >= 0, behind < 5 { best = max(best, exp(-behind * 0.95) * (mx == 0 && my == 0 ? 1 : 0.62)) }
                my += 1
            }
            mx += 1
        }
        let rest = 1 - ripple.age / life
        return best * rest * (0.4 + 0.6 * rest)
    }
}
