import Foundation
import PulseFloatCore

/// 由大鼓的時刻推算速度（BPM）：把最近幾秒的鼓點繞在每一種週期上，越整齊地落在同一個相位就越像。
/// 不夠整齊時是 nil，儀表就不顯示。
struct HUDTempo {
    private(set) var beatsPerMinute: Int?
    /// 每一下的時刻（秒，自己的時鐘）與力道。
    private var hits: [(time: Double, weight: Double)] = []
    private var clock = 0.0
    private var smooth = 0.0
    /// 最近幾次估計連續同意（正）或不同意（負）目前的速度幾次。
    private var streak = 0

    private static let span = 9.0, slowest = 72.0, fastest = 176.0

    mutating func update(_ beat: BeatField) {
        guard beat.activity > 0 else {
            if clock != 0 { self = HUDTempo() }
            return
        }
        clock += Double(beat.dt)
        guard let hit = beat.kickHit, hit.strength > 0.3 else {
            if let last = hits.last, clock - last.time > 3 { self = HUDTempo() }
            return
        }
        hits.append((clock, Double(hit.strength * hit.strength)))
        while let first = hits.first, clock - first.time > Self.span { hits.removeFirst() }
        estimate()
    }

    private mutating func estimate() {
        guard hits.count >= 6, let first = hits.first, clock - first.time > 3 else { return }
        var total = 0.0
        for hit in hits { total += hit.weight }
        var best = 0.0, found = 0.0, bpm = Self.slowest
        while bpm <= Self.fastest {
            let turn = 2 * Double.pi * bpm / 60
            var x = 0.0, y = 0.0, i = 0
            while i < hits.count {
                let angle = (hits[i].time - first.time) * turn
                x += hits[i].weight * cos(angle)
                y += hits[i].weight * sin(angle)
                i += 1
            }
            // 兩倍與一半都很整齊時偏向 125 左右，和人數拍子的習慣一樣。
            let score = (x * x + y * y).squareRoot() / total * (1 - 0.10 * abs(log2(bpm / 125)))
            if score > best { (best, found) = (score, bpm) }
            bpm += 0.5
        }
        // 切分的貝斯會拉低整齊度，但真正的速度每次算出來都一樣：連續六下都同意才顯示，連續六下不同意才收回。
        let agrees = best > 0.34 && abs(found - smooth) < 2.5
        streak = agrees ? min(6, max(0, streak) + 1) : max(-6, min(0, streak) - 1)
        smooth = agrees ? smooth + (found - smooth) * 0.25 : streak <= -2 || beatsPerMinute == nil ? found : smooth
        if streak == -6 { beatsPerMinute = nil }
        // 四捨五入的邊界上來回跳的數字很煩：差到 0.8 才換。
        if streak == 6, abs(smooth - Double(beatsPerMinute ?? -10)) > 0.8 { beatsPerMinute = Int(smooth.rounded()) }
    }
}
