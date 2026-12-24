import Foundation
import simd

/// 滑鼠的反應：視角跟著傾斜、按下時丟進一顆恆星、拖動視窗讓吸積盤進動。
struct BlackHoleTouch: Equatable {
    /// 丟進去的恆星：起點方向、行進方向（單位向量）、起點半徑、經過秒數（-1 是空的）。
    struct Star: Equatable {
        var start = SIMD3<Float>(1, 0, 0), ahead = SIMD3<Float>(0, 0, 1)
        var radius: Float = 10
        var age: Float = -1
        /// 「減少動態效果」時只有光子環亮一下。
        var isQuiet = false

        static let life: Float = 1.9
        static let turns: Float = 2.05

        /// 尾、頭、亮度、星體大小。
        var strand: SIMD4<Float> {
            guard age >= 0, !isQuiet else { return .zero }
            let head = 0.02 + 1.02 * pow(min(1, age / 1.0), 1.25), tail = 1.02 * pow(min(1, max(0, age - 0.06) / 1.5), 1.7)
            return SIMD4(tail, max(head, tail + 0.01), 1.9 * (1 - BlackHoleFilm.ramp(1.4, 1.62, age)), 0.62 * exp(-age * 2.2) * (1 - BlackHoleFilm.ramp(0.7, 1.2, age)))
        }

        /// 落到視界邊緣的閃光。
        var flash: Float {
            guard age >= 0 else { return 0 }
            let since = isQuiet ? age : age - 0.98
            return since < 0 ? 0 : 1.7 * exp(-since * 4.5) * (1 - BlackHoleFilm.ramp(1.5, Self.life, age))
        }
    }

    private(set) var stars = [Star(), Star()]
    /// 仰角與側傾的增量（弧度）、滑鼠帶來的光、盤面法線的傾斜（x 左右、y 前後）。
    private var pitch = TouchSpring(), roll = TouchSpring(), light = TouchSpring(), tip = TouchSpring(), nod = TouchSpring()

    var elevation: Float { pitch.value }
    var lean: Float { roll.value }
    var glow: Float { light.value }
    var tilt: SIMD2<Float> { SIMD2(tip.value, nod.value) }
    var flash: Float { stars[0].flash + stars[1].flash }

    var isStill: Bool {
        pitch.isStill && roll.isStill && light.isStill && nod.isStill && tip.isStill && stars[0].age < 0 && stars[1].age < 0
    }

    /// locate 把 pt 換成黑洞中心座標（史瓦西半徑、畫面的右與上），axes 是畫面的右、上、朝向鏡頭。
    mutating func update(_ pointer: PointerField, dt: Float, isFilm: Bool, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), pole: SIMD3<Float>,
                         locate: (SIMD2<Float>) -> SIMD2<Float>) {
        guard !pointer.isIdle || !isStill else { return }
        let calmness: Float = isFilm ? 0.3 : 1, hold = pointer.calm ? 0 : pointer.presence * calmness
        let place = pointer.position / simd_max(pointer.size, SIMD2(repeating: 1)) * 2 - 1
        // 滑鼠往上，視線就抬高、從更上面看盤；左右讓整個系統側傾。
        pitch.advance(dt: dt, to: hold * (place.y < 0 ? -place.y * 0.24 : -place.y * 0.10), frequency: 1.6, damping: 0.62, snap: 5e-5)
        roll.advance(dt: dt, to: hold * place.x * -0.13, frequency: 1.6, damping: 0.62, snap: 5e-5)
        light.advance(dt: dt, to: pointer.presence * 0.22 * calmness, frequency: 2.6, damping: 0.9, snap: 5e-4)
        let sway = pointer.sway * calmness
        tip.advance(dt: dt, to: sway.x * 0.30, frequency: 5, damping: 0.8, snap: 5e-5)
        // 前後的點頭落後左右四分之一圈，合起來就是進動。
        nod.advance(dt: dt, to: sway.y * 0.26 + sway.x * 0.10, frequency: 1.5, damping: 0.5, snap: 5e-5)
        var i = 0
        while i < stars.count {
            if stars[i].age >= 0 { stars[i].age += dt }
            if stars[i].age >= Star.life { stars[i] = Star() }
            i += 1
        }
        if let press = pointer.press {
            let slot = stars[0].age < 0 ? 0 : (stars[1].age < 0 || stars[1].age > stars[0].age ? 1 : 0)
            stars[slot] = Self.thrown(at: locate(press), axes: axes, pole: pole, isQuiet: pointer.calm)
        }
    }

    private static func thrown(at place: SIMD2<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), pole: SIMD3<Float>, isQuiet: Bool) -> Star {
        // 光線彎曲讓影像比實際的半徑往外約半個史瓦西半徑。
        let seen = simd_length(place), radius = min(17, max(4.4, seen - 0.5))
        let flat = seen > 0.05 ? place / seen : SIMD2(1, 0)
        let start = axes.0 * flat.x + axes.1 * flat.y
        // 跟著盤面的方向繞，軌道略朝鏡頭打開，光絲才看得出是一圈。
        var ahead = simd_cross(pole, start) + axes.2 * (flat.x > 0.2 ? -0.35 : 0.35) + axes.1 * 0.34
        ahead -= start * simd_dot(ahead, start)
        let length = simd_length(ahead)
        return Star(start: start, ahead: length > 1e-3 ? ahead / length : axes.2, radius: radius, age: 0, isQuiet: isQuiet)
    }
}
