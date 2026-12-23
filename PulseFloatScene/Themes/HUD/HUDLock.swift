import PulseFloatCore
import simd

/// 張力：儀表像在瞄準。主圖收窄，兩側的弧形刻度往中央合攏，刻度與箭號越跑越快。
struct HUDLock {
    /// 低通過的張力 0...1；爆點那一幀歸零。
    private(set) var amount: Float = 0
    /// 刻度跑了幾格（0..<60）。
    private var run: Float = 0

    mutating func update(_ beat: BeatField) {
        amount = beat.dropHit == nil ? approach(amount, beat.tension, dt: beat.dt, attack: 0.28, release: 0.4, snap: 3e-3) : 0
        guard amount > 0 else { return run = 0 }
        run += beat.dt * (0.8 + 8 * amount * amount)
        if run >= 60 { run -= 60 }
    }

    @MainActor
    func draw(on canvas: Canvas2D, layout: HUDLayout, line: SIMD3<Float>, glass: SIMD3<Float>, hot: SIMD3<Float>, cool: SIMD3<Float>) {
        let k = amount, shown = min(1, k * 2.2), half = (layout.x1 - layout.x0) / 2
        let center = SIMD2((layout.x0 + layout.x1) / 2, (layout.top + layout.base) / 2 + 2)
        let reach = min(0.62, asin(min(0.95, (layout.base - layout.top) * 0.52 / max(1, half + 12)))), radius = half + 13 + 26 * (1 - k)
        let ink = simd_mix(line, hot, SIMD3(repeating: k))
        var side: Float = -1
        while side <= 1 {
            let axis: Float = side < 0 ? .pi : 0
            canvas.arc(center: center, radius: radius, width: 1.4 + 0.6 * k, start: axis - reach, end: axis + reach, color: SIMD4(ink, 0.9 * shown), glow: 0.5 * k)
            // 弧上的刻度由兩端往正中央跑，越靠近中央越亮。
            let count = 7
            var i = 0
            while i < count {
                let at = (Float(i) + run - run.rounded(.down)) / Float(count), light = at * at
                var half: Float = -1
                while half <= 1 {
                    let angle = axis + half * reach * (1 - at), way = SIMD2(cos(angle), sin(angle))
                    canvas.line(from: center + way * (radius + 3.5), to: center + way * (radius + 6.5 + 3 * light), width: 1.1,
                                color: SIMD4(simd_mix(line, hot, SIMD3(repeating: light)), shown * (0.35 + 0.65 * light) * min(1, at * 6)), glow: 0.5 * k * light)
                    half += 2
                }
                i += 1
            }
            // 往中央指的箭號，一個接一個亮。
            let space = layout.size.x / 2 * layout.frameScale.x - 22 - radius, step = min(9, max(0, space - 14) / 3)
            i = 0
            while i < 3 && step > 5 {
                let phase = run * 0.5 + Float(i) / 3, wave = phase - phase.rounded(.down), light = (1 - wave) * (1 - wave)
                let x = center.x + side * (radius + 17 + Float(i) * step), arm: Float = 3.4
                let color = SIMD4(simd_mix(line, cool, SIMD3(repeating: light)), shown * (0.3 + 0.7 * light))
                canvas.line(from: SIMD2(x + side * arm, center.y - arm * 1.5), to: SIMD2(x, center.y), width: 1.5, color: color, glow: 0.8 * k * light)
                canvas.line(from: SIMD2(x, center.y), to: SIMD2(x + side * arm, center.y + arm * 1.5), width: 1.5, color: color, glow: 0.8 * k * light)
                i += 1
            }
            side += 2
        }
    }
}
