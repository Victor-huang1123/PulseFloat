import PulseFloatCore
import simd

/// 一個克拉德尼圖形：兩、三個特徵頻率相近的自由邊模態 cos(mπx/a)·cos(nπy/b) 的疊加（x、y、z 是 m、n、振幅）。
struct CymaticsFigure: Equatable {
    var modes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)

    init(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float> = .zero) { modes = (a, b, c) }

    static func == (a: Self, b: Self) -> Bool { a.modes == b.modes }

    /// 依特徵頻率 m²/a² + n²/b² 由低到高（a/b ≈ 2.2）；全部左右或上下對稱，節線夠多又不會糊成一片。
    static let catalogue: [CymaticsFigure] = [
        CymaticsFigure([2, 3, 1], [6, 1, -1]),
        CymaticsFigure([3, 3, 1], [6, 1, 1]),
        CymaticsFigure([0, 4, 1], [2, 4, 1], [8, 2, 1]),
        CymaticsFigure([2, 4, 1], [8, 1, 1]),
        CymaticsFigure([4, 4, 1], [8, 2, 1]),
        CymaticsFigure([4, 4, 1], [8, 2, -1]),
        CymaticsFigure([4, 4, 1], [6, 4, 1], [8, 2, 1]),
        CymaticsFigure([4, 4, 1], [6, 4, -1], [10, 0, 0.6]),
        CymaticsFigure([4, 4, 1], [6, 4, -1], [8, 2, 0.6]),
        CymaticsFigure([4, 4, 1], [8, 2, -1], [10, 0, 0.6]),
        CymaticsFigure([6, 4, 1], [10, 2, -1]),
        CymaticsFigure([6, 4, 1], [10, 2, 1]),
        CymaticsFigure([2, 5, 1], [10, 1, -1]),
        CymaticsFigure([4, 5, 1], [10, 2, -1]),
        CymaticsFigure([8, 4, 1], [10, 2, 1]),
        CymaticsFigure([8, 4, 1], [10, 2, -1], [12, 0, 0.6]),
        CymaticsFigure([6, 5, 1], [10, 3, 1]),
        CymaticsFigure([6, 5, 1], [10, 3, -1]),
        CymaticsFigure([4, 6, 1], [6, 6, 1], [10, 4, 1]),
        CymaticsFigure([4, 6, 1], [6, 6, 1], [12, 4, 1]),
        CymaticsFigure([6, 6, 1], [8, 6, 1], [12, 4, 1]),
        CymaticsFigure([6, 6, 1], [8, 6, -1], [12, 4, 0.6]),
    ]
}

/// 由頻譜決定現在該是哪個圖形：最突出的頻率越高，圖形的特徵頻率越高。
struct CymaticsConductor {
    /// 新圖形至少維持這麼久（秒），沙子才來得及排好。
    static let hold: Float = 1.2
    private static let regions = 24

    private(set) var index = 14
    /// 換圖之後經過的秒數。
    private(set) var age: Float = 100
    /// 每個頻率區的慢速平均：低頻永遠最大聲，要和自己平常的音量比才知道哪裡突出。
    private var usual = [Float](repeating: 0, count: regions)
    private var tone: Float = 0.5
    private var toneAtChange: Float = 0.5
    private var recent = [14, -1, -1, -1, -1]
    private var changes = 0

    /// 前進一幀；換成新圖形的那一幀回傳 true。
    mutating func update(beat: BeatField, values: [Float]) -> Bool {
        guard beat.activity > 0 else { return false }
        age = min(100, age + beat.dt)
        var peak: Float = 0, second: Float = 0, peakAt: Float = 0.5, secondAt: Float = 0.5
        var i = 0
        while i < Self.regions {
            let value = BeatField.resample(values, i, of: Self.regions)
            let score = value * value / (usual[i] + 0.12)
            let place = (Float(i) + 0.5) / Float(Self.regions)
            if score > peak { (second, secondAt, peak, peakAt) = (peak, peakAt, score, place) } else if score > second { (second, secondAt) = (score, place) }
            usual[i] = approach(usual[i], value, dt: beat.dt, attack: 2.5, release: 2.5)
            i += 1
        }
        if peak > 0 {
            let place = (peakAt * peak + secondAt * second) / (peak + second)
            tone = approach(tone, place, dt: beat.dt, attack: 0.35, release: 0.35)
        }
        // 節奏回來時音色本來就會大變，不算換段落；否則沙子剛落成新圖形，下一拍又被打散。
        if beat.drop.strength > 0 { toneAtChange = tone }
        // 爆點一定換成新的圖形。
        guard beat.dropHit != nil || (age >= Self.hold && isDue(beat)) else { return false }
        choose(seed: beat.kickHit?.seed ?? beat.snapHit?.seed ?? 0)
        return true
    }

    private func isDue(_ beat: BeatField) -> Bool {
        // 爆點的立體駐波還在空中：等沙子落下再說。
        if beat.drop.strength > 0 { return false }
        let hit = beat.kickNow
        if hit > 0.7 && age > 3.4 { return true }
        // 音色明顯變了（段落、換和弦）：不必等，但仍落在拍子上。
        if hit > 0.4 && age > 1.6 && abs(tone - toneAtChange) > 0.2 { return true }
        return age > 6.5 && (hit > 0 || beat.snapNow > 0.3 || beat.onset > 0.5)
    }

    private mutating func choose(seed: Float) {
        let count = CymaticsFigure.catalogue.count
        // 音色大多落在 0.2…0.8，展開到整份目錄。
        let target = min(1, max(0, (tone - 0.10) / 0.55)) * Float(count - 1)
        var best = index, least = Float.infinity, i = 0
        while i < count {
            var cost = abs(Float(i) - target)
            // 種子讓相同的音色也不會每次都選到同一張。
            cost += 5 * abs((Float(i) * 0.381_966 + seed).truncatingRemainder(dividingBy: 1))
            if recent.contains(i) { cost += 100 }
            if cost < least { (least, best) = (cost, i) }
            i += 1
        }
        index = best
        recent[changes % recent.count] = best
        changes &+= 1
        toneAtChange = tone
        age = 0
    }
}
