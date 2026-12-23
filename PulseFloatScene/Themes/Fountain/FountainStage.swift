import PulseFloatCore
import simd

/// 與 MSL 的 `FountainView` 逐位元相同；單位是設計點（場景高 155），x 由中央往右、y 由上往下。
struct FountainView: BitwiseCopyable {
    /// 寬、高、上方留白、每設計點的像素數。
    var frame: SIMD4<Float>
    /// 水池橢圓的半寬、半高、中心 y、石緣厚度。
    var basin: SIMD4<Float>
    /// 場景時鐘、最新一筆水速的延遲、每筆間隔、最新一筆的位置。
    var time: SIMD4<Float>
    /// 畫質、特效強度、空氣中的水氣、張力。
    var mood: SIMD4<Float>
    /// 重力、滿格水速、搖擺、池面翻騰。
    var flow: SIMD4<Float>
    /// 爆點：經過秒數、場景秒數、強度、種子。
    var drop: SIMD4<Float>
    /// 霧的漂移方向 xy、大鼓包絡、高頻包絡。
    var drift: SIMD4<Float>
    var tone0: SIMD4<Float>, tone1: SIMD4<Float>, tone2: SIMD4<Float>
    /// 水砲：x、經過秒數、強度、種子。
    var cannon0: SIMD4<Float>, cannon1: SIMD4<Float>, cannon2: SIMD4<Float>, cannon3: SIMD4<Float>, cannon4: SIMD4<Float>, cannon5: SIMD4<Float>
    /// 交叉水弧：未用、經過秒數、強度、種子。
    var arc0: SIMD4<Float>, arc1: SIMD4<Float>, arc2: SIMD4<Float>, arc3: SIMD4<Float>, arc4: SIMD4<Float>
}

/// 一支噴嘴：place 是 x、水柱粗細、水在空中最久的秒數、未用；lamp 是燈色與亮度。
struct FountainJet: BitwiseCopyable {
    var place: SIMD4<Float>
    var lamp: SIMD4<Float>
}

/// 構圖與燈光：由視窗尺寸、狀態與配色算出每幀要給 GPU 的資料。
struct FountainStage {
    static let height: Float = 155

    private(set) var jets = [FountainJet](repeating: FountainJet(place: .zero, lamp: .zero), count: FountainMotion.jetCount)
    private(set) var tones: [SIMD3<Float>]
    private(set) var neutral: Bool

    init(_ id: PaletteID) {
        let made = luminous(id, saturation: 0.72, boost: 0.4, light: 0.92)
        tones = [made.0, made.1, made.2]
        neutral = id == .mono || id == .graphite || id == .lab
    }

    func color(_ x: Float) -> SIMD3<Float> {
        let t = min(1, max(0, x * 0.5 + 0.5)) * 2
        return t < 1 ? tones[0] + (tones[1] - tones[0]) * t : tones[1] + (tones[2] - tones[1]) * (t - 1)
    }

    mutating func light(_ motion: FountainMotion, beat: BeatField, radius: Float, amount: Float) {
        var i = 0
        while i < jets.count {
            let x = FountainMotion.place(i), level = motion.levels[i]
            var power = 0.75 + 1.0 * level
            // 水追不上耳朵：打下去的那一幀先亮的是燈。
            var k = 0
            while k < motion.cannons.count {
                let shot = motion.cannons[k]
                if shot.strength > 0 {
                    let d = x - shot.x
                    power += shot.strength * shot.strength * exp(-shot.age / 0.16) * amount * (1.9 * exp(-d * d / 0.006) + 0.65 * exp(-d * d / 0.12))
                }
                k += 1
            }
            power *= max(0.03, FountainMotion.sink(x * 0.96, motion.tension))
            if i == jets.count / 2 || i == jets.count / 2 - 1 { power = max(power, 1.1 * motion.tension) }
            if beat.drop.strength > 0 {
                let t = beat.drop.age + 0.03 - 0.19 * abs(x)
                let lit: Float = t < 0 ? 0 : FountainMotion.smooth(0, 0.01 + 0.09 * abs(x), t) * (1.6 * exp(-t / 0.22) + 1.15 * (1 - FountainMotion.smooth(1.25, 2.1, beat.drop.age)))
                power = power * FountainMotion.smooth(-0.02, 0.05, t) + lit * beat.drop.strength
            }
            // 低音的水柱粗而慢，高音的細。
            let thick = 1.55 - 0.85 * (x * 0.5 + 0.5)
            jets[i] = FountainJet(place: SIMD4(x * radius * 0.90, thick, 0.86, 0), lamp: SIMD4(color(x), power))
            i += 1
        }
    }
}
