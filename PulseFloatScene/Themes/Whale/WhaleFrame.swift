import Foundation
import Metal
import PulseFloatCore
import simd

/// 雲面上的一圈波；與 MSL 的 `WhaleRing` 逐位元相同。
struct WhaleRing: BitwiseCopyable {
    /// x、z、半徑、高度。
    var shape = SIMD4<Float>(0, 0, 0, 0)
    /// 寬度、亮度、顏色 0...1、橫向拉長。
    var look = SIMD4<Float>(1, 0, 0, 1)
}

/// 每幀的 uniform；與 MSL 的 `WhaleFrame` 逐位元相同，欄位說明在 `WhaleShaders`。
struct WhaleFrame: BitwiseCopyable {
    var view, eye, camera, low, mid, high, deep, mist, moon, drop, stage, drift, light: SIMD4<Float>
    var fins: (WhaleFin, WhaleFin, WhaleFin, WhaleFin, WhaleFin, WhaleFin)
    var rings = InlineRings()
    var lamps = InlineLamps()
    var levels = InlineLevels()

    /// 固定長度的 C 陣列。
    struct InlineRings: BitwiseCopyable {
        var storage = (WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing(), WhaleRing())
    }
    struct InlineLamps: BitwiseCopyable {
        typealias V = SIMD4<Float>
        var storage = (V.zero, V.zero, V.zero, V.zero, V.zero, V.zero)
    }
    struct InlineLevels: BitwiseCopyable {
        typealias V = SIMD4<Float>
        var storage = (V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero, V.zero)
    }

    /// 構圖以 2.6:1 為準；更窄的視窗以寬度縮放。
    private static let aspect: Float = 2.6

    @MainActor
    init(_ pass: GPUPass, beat: BeatField, motion: WhaleMotion, tones: WhaleTones, settings: SceneSettings) {
        let width = Float(pass.width), height = Float(pass.height), dropping = beat.drop.strength > 0
        let age: Float? = dropping ? beat.drop.age : nil, amount = settings.amount, dive = motion.dive
        view = SIMD4(width, height, max(1, min(height / 2, width / (2 * Self.aspect))), pass.scale)
        let detail: Float = pass.isThumbnail || settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        eye = SIMD4(0, -0.24, 4.6, detail)
        camera = SIMD4(WhaleScript.camera(age: age, punch: beat.dropPunch, tension: dive), motion.live)
        low = SIMD4(tones.low, tones.isNeutral ? 1 : 0)
        mid = SIMD4(tones.mid, amount)
        high = SIMD4(tones.high, 0)
        // 張力時夜空慢慢暗下來，爆點當下亮回來。
        let dim = 1 - 0.62 * WhaleScript.smooth(0.1, 1, dive)
        deep = SIMD4(tones.deep, 0.93)
        mist = SIMD4(tones.mist, dim)
        moon = SIMD4(tones.moon, 1 - 0.45 * dive)
        drop = SIMD4(age ?? 10, beat.drop.strength, dive, beat.drop.seed)
        let blaze = age.map(WhaleScript.blaze) ?? 0
        // 落水以後她的光在雲底下亮著，雲面微微隆起，跟著她游回原位。
        let below = age.map { WhaleScript.smooth(1.42, 1.66, $0) * (1 - WhaleScript.smooth(1.92, 2.22, $0)) } ?? 0
        let under = age.map { exp(-$0 / 0.30) * 0.42 + 1.1 * below } ?? WhaleScript.smooth(0.30, 1, dive) * 1.5
        let bulge = age.map { 0.12 * exp(-$0 / 0.10) + 0.13 * below } ?? WhaleScript.smooth(0.55, 1, dive) * 0.17
        stage = SIMD4(age.map(WhaleScript.galaxy) ?? 0, blaze, under, bulge)
        let turn = Float(1 / (2 * Double.pi))
        drift = SIMD4(Float(beat.angle(0.055)) * turn, Float(beat.angle(0.045)) * turn, Float(beat.angle(0.9)), beat.snap)
        light = SIMD4(0.42 + 0.58 * motion.live, dive, beat.kick, WhaleScript.burst.x + (motion.mother.nodes[WhaleSkeleton.pivot].position.x - WhaleScript.burst.x) * below)
        fins = (motion.mother.near, motion.mother.far, motion.mother.tail, motion.calf.near, motion.calf.far, motion.calf.tail)
        fillRings(beat, motion, amount)
        fillLamps(motion, blaze: blaze)
        withUnsafeMutableBytes(of: &levels) { raw in
            let values = raw.bindMemory(to: Float.self)
            var i = 0
            while i < min(values.count, motion.levels.count) { values[i] = motion.levels[i]; i += 1 }
        }
    }

    private mutating func fillRings(_ beat: BeatField, _ motion: WhaleMotion, _ amount: Float) {
        var made = [WhaleRing](repeating: WhaleRing(), count: 9), i = 0
        while i < 6 {
            let spray = motion.kickSprays[i], age = spray.info.x, power = spray.info.y
            if power > 0 {
                let fade = exp(-age / 0.55) * max(0, 1 - age / WhaleMotion.sprayLife.x), x = (spray.a.x + spray.b.x) / 2
                made[i] = WhaleRing(shape: SIMD4(x, -0.75, 0.22 + 3.3 * (1 - exp(-age / 0.85)), 0.13 * power * power * fade * amount),
                                    look: SIMD4(0.085 + 0.10 * age, 0.60 * power * power * fade * amount, 0.10 + 0.55 * min(1, age), 1.25))
            }
            i += 1
        }
        if beat.drop.strength > 0 {
            let age = beat.drop.age
            // 破雲：雲穹裂成一圈往外的雲浪；落下：一道橫貫視窗的浪。
            if age < 1.6 {
                let fade = exp(-age / 0.45) * (1 - WhaleScript.smooth(1.1, 1.6, age))
                made[6] = WhaleRing(shape: SIMD4(WhaleScript.burst.x, WhaleScript.burst.y, 0.42 + 2.4 * (1 - exp(-age / 0.7)), 0.26 * fade * (0.35 + 0.65 * WhaleScript.smooth(0, 0.22, age))),
                                    look: SIMD4(0.20 + 0.16 * age, 0.16 * fade, 0.55, 1.3))
            }
            let t = age - WhaleScript.splashTime
            if t > 0 {
                let fade = WhaleScript.smooth(0, 0.14, t) * exp(-t / 0.62) * (1 - WhaleScript.smooth(0.75, 1.08, t))
                made[7] = WhaleRing(shape: SIMD4(WhaleScript.splash.x, WhaleScript.splash.y, 0.20 + 3.3 * t, 0.50 * fade),
                                    look: SIMD4(0.22 + 0.10 * t, 0.26 * fade, 0.75, 1.55))
                made[8] = WhaleRing(shape: SIMD4(WhaleScript.splash.x, WhaleScript.splash.y, 0.05 + 1.5 * t, 0.20 * fade),
                                    look: SIMD4(0.16, 0.20 * fade, 0.4, 1.55))
            }
        }
        withUnsafeMutableBytes(of: &rings) { raw in made.withUnsafeBytes { raw.copyMemory(from: $0) } }
    }

    private mutating func fillLamps(_ motion: WhaleMotion, blaze: Float) {
        withUnsafeMutableBytes(of: &lamps) { raw in
            let values = raw.bindMemory(to: SIMD4<Float>.self)
            var i = 0
            while i < min(6, values.count) {
                let t = Float(i) / 5, s = 0.88 - 0.78 * t
                let level = BeatField.sample(motion.levels, at: t), dark = motion.dive * 1.45
                let on = motion.dive > 0 ? WhaleScript.smooth(dark - 0.25, dark, 1 - s) : 1
                values[i] = SIMD4(motion.mother.point(s, SIMD2(-0.05, 0)), on * (0.10 + 0.8 * level * level + 0.35 * blaze))
                i += 1
            }
        }
    }
}

/// 躍身時從身上灑落的雲：每一團離開身體的位置與時刻，第一次用到時算好。
enum WhaleTrail {
    static let count = 150

    static func buffer(device: any MTLDevice) -> (any MTLBuffer)? {
        var born = [SIMD4<Float>](repeating: .zero, count: count), skeleton = WhaleSkeleton(length: WhaleScript.motherLength), i = 0
        while i < count {
            let a = Float(i) * 0.618_034, b = Float(i) * 0.754_878, c = Float(i) * 0.569_840
            let (u, v, w) = (a - a.rounded(.down), b - b.rounded(.down), c - c.rounded(.down)), time = 0.02 + 0.95 * Float(i) / Float(count)
            skeleton.build(WhaleScript.motherLeap(time), flap: 0, droop: 0) { _ in 0 }
            // 一部分從胸鰭後緣、其餘從身體下側離開。
            let p = i % 4 == 0 ? skeleton.tip(of: skeleton.near, reach: 0.05 + 0.25 * u, back: 0.04) : skeleton.point(0.05 + 0.9 * u, SIMD2(-0.075 + 0.05 * v, (w - 0.3) * 0.11))
            born[i] = SIMD4(p, time)
            i += 1
        }
        let made = device.makeBuffer(bytes: born, length: born.count * MemoryLayout<SIMD4<Float>>.stride)
        made?.label = "whale trail"
        return made
    }
}
