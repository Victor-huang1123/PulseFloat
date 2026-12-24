import PulseFloatCore
import simd

/// 每幀交給 shader 的場景描述，與 MSL 的 `OutrunScene` 逐位元相同。長度單位是公尺，畫面單位 U 是設計框的高度。
struct OutrunScene: BitwiseCopyable {
    var camera: SIMD4<Float>
    var right: SIMD4<Float>, up: SIMD4<Float>, forward: SIMD4<Float>
    var screen: SIMD4<Float>
    var frame: SIMD4<Float>
    var sun: SIMD4<Float>
    var road: SIMD4<Float>
    var car: SIMD4<Float>
    var body: SIMD4<Float>
    var mood: SIMD4<Float>
    var drop: SIMD4<Float>
    var lights0: SIMD4<Float>, lights1: SIMD4<Float>, lights2: SIMD4<Float>
    var color0: SIMD4<Float>, color1: SIMD4<Float>, color2: SIMD4<Float>, color3: SIMD4<Float>, color4: SIMD4<Float>
    var color5: SIMD4<Float>, color6: SIMD4<Float>, color7: SIMD4<Float>, color8: SIMD4<Float>, color9: SIMD4<Float>
}

extension OutrunScene {
    private static let carX: Float = -1.05
    static let vanishing = SIMD2<Float>(0.53, 0.55)

    /// width、height 是場景貼圖的像素尺寸；爆點的鏡頭、夕陽與迴圈全部是 `drop.age` 的函數，2.4 秒時剛好回到平常的值。
    @MainActor
    init(width: Float, height: Float, motion: OutrunMotion, beat: BeatField, tones: OutrunTones, amount: Float, detail: Float) {
        let smooth = OutrunMotion.smooth
        let age = beat.drop.age, live: Float = beat.drop.strength > 0 ? 1 : 0
        let release = live * motion.held * (1 - smooth(0, 0.26, age))
        let tense = max(motion.tension, release), close = tense * tense * (3 - 2 * tense)
        // 鏡頭退後、放寬、抬頭；車回到地面時再追上去。
        let wide = live * smooth(0.0, 0.42, age) * (1 - smooth(1.52, 2.22, age))
        let punch = live * exp(-age / 0.10) * (1 - smooth(0.3, 0.5, age)) + 0.10 * motion.lamp * min(1.3, amount)

        let unit = min(height, width / 1.8), aspect = width / unit
        var eye = SIMD3<Float>(0, 1.42, 0)
        eye += SIMD3(-0.42, -0.30, 1.05) * close + SIMD3(0, 1.0, -3.0) * wide
        // 車在圈上往哪一邊，鏡頭就往哪一邊移、跟著側傾：近的迴圈在遠的夕陽前面滑動，看得出深度。
        let chase = live * smooth(0.34, 0.62, age) * (1 - smooth(1.30, 1.75, age)), lean = sin(min(1, max(0, (age - 0.36) / 1.26)) * 2 * .pi)
        eye.x += 1.7 * lean * chase
        let focal = 1.3 - 0.27 * wide + 0.02 * punch + 0.035 * wide * motion.lamp * min(1.3, amount)
        let pitch = 0.165 * wide, spin = live * (smooth(0.25, 0.9, age) - smooth(0.9, 1.9, age))
        let tilt = 0.045 * spin + 0.060 * lean * chase + 0.004 * motion.life * beat.wave(0.21) * (1 - wide)
        let forward = SIMD3<Float>(0, sin(pitch), cos(pitch)), flat = SIMD3<Float>(1, 0, 0), over = cross(forward, flat)
        let right = flat * cos(tilt) + over * sin(tilt), up = over * cos(tilt) - flat * sin(tilt)

        let surge = live * smooth(0.06, 0.50, age) * (1 - smooth(1.55, 2.30, age))
        let sink = 0.115 * (1 - motion.life) + 0.36 * close
        let radius = 0.325 * (1 + 0.012 * motion.lamp * min(1.3, amount)) * (1 + 0.42 * surge)
        let rise = 0.105 + 0.205 * surge - sink * (1 - surge)
        // 張力把格線由遠而近一排排熄掉；爆點的波前再由近而遠點亮。
        let gate = live > 0 ? max(motion.held > 0 ? 3 + 260 * pow(min(1, (age + 0.017) / 0.42), 1.5) : 400, 400 * smooth(0.40, 0.46, age)) : 400 * pow(0.0088, close * 1.02)
        let curl = live * smooth(0.02, 0.33, age) * (1 - smooth(1.62, 2.12, age))
        let bar = 0.34 + 0.42 * motion.life + 1.7 * motion.lamp * (0.45 + 0.55 * min(1.5, amount)) + 1.5 * close + live * 1.8 * (1 - smooth(0.2, 2.2, age))

        camera = SIMD4(eye, focal)
        self.right = SIMD4(right, 0)
        self.up = SIMD4(up, 0)
        self.forward = SIMD4(forward, 0)
        screen = SIMD4(width * Self.vanishing.x, (height - unit) / 2 + unit * Self.vanishing.y, unit, 1 / unit)
        frame = SIMD4(aspect, (height - unit) / 2, detail, height)
        sun = SIMD4(0, rise, radius, motion.travel / OutrunMotion.lap)
        road = SIMD4(motion.travel, motion.speed, 1 - 0.45 * motion.life, gate)
        car = SIMD4(Self.carX + motion.sway, motion.yaw, motion.pitch.value, motion.roll.value)
        body = SIMD4(motion.heave.value, bar, max(close * close, live * (1 - smooth(0.25, 0.7, age))), motion.lamp)
        mood = SIMD4(tense, amount, motion.life, motion.energy)
        drop = SIMD4(age, live, curl, live * (1 - smooth(1.70, 2.25, age)))
        let l = motion.lights
        lights0 = SIMD4(l[0], l[1], l[2], l[3])
        lights1 = SIMD4(l[4], l[5], l[6], l[7])
        lights2 = SIMD4(l[8], l[9], l[10], l[11])
        let c = tones.colors
        (color0, color1, color2, color3, color4) = (c[0], c[1], c[2], c[3], c[4])
        (color5, color6, color7, color8, color9) = (c[5], c[6], c[7], c[8], c[9])
    }
}
