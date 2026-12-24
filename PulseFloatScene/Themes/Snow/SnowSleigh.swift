import Foundation
import simd

/// 聖誕老人的航線與隊形：螢幕上的控制點還原成有景深的 3D 曲線，九隻馴鹿與雪橇沿著同一條弧長排成一列，
/// 每一隻的位置、朝向、傾斜與大小都由透視投影得到。建好之後不再改變。
struct SnowSleigh {
    /// 與 MSL 的 `SleighBody` 逐位元相同。
    struct Body: BitwiseCopyable {
        /// 中心 x、y（設計點）；身體朝前一個單位在畫面上的向量。繩段是兩個端點。
        var place: SIMD4<Float>
        /// 朝上一個單位在畫面上的向量；種類 0 馴鹿、1 雪橇、2 繩、3 領頭的馴鹿；步伐 0...1（雪橇是揮手的相位）。
        var pose: SIMD4<Float>
        /// 遠近的比例、剪影的程度、不透明度、遠側的那一隻為 1。
        var look: SIMD4<Float>
    }

    /// 一隻馴鹿的身長（設計點，比例 1 時）。
    private static let size: Float = 33
    private static let focal: Float = 230
    private static let samples = 160
    /// 領頭之後每一排退後多少身長；最後是雪橇。
    private static let rows: [Float] = [0, 1.02, 2.0, 2.98, 3.96, 5.55]

    let duration: Float
    private let isMoonPass: Bool
    private let scale: Float
    private let centre: SIMD2<Float>
    private var points: [SIMD3<Float>] = []
    private var lengths: [Float] = [0]

    /// 爆點：由左邊的遠處飛來，在前景側身轉一個大彎，再爬升到月亮裡。
    static func flight(width: Float) -> SnowSleigh {
        SnowSleigh(width: width, duration: 2.9, moon: false, knots: [
            SIMD3(-0.02, 80, 0.10), SIMD3(0.055, 66, 0.15), SIMD3(0.12, 54, 0.28), SIMD3(0.23, 60, 0.74), SIMD3(0.45, 77, 1.34),
            SIMD3(0.70, 68, 0.80), SIMD3(0.815, 51, 0.25), SIMD3(0.835, 49.5, 0.085), SIMD3(0.836, 49.5, 0.03), SIMD3(0.836, 49.5, 0.012)])
    }

    /// 平常偶爾出現的剪影：從聖誕樹後面出來，慢慢橫過月亮。
    static func moonPass(width: Float) -> SnowSleigh {
        SnowSleigh(width: width, duration: 5, moon: true, knots: [
            SIMD3(0.52, 72, 0.165), SIMD3(0.60, 66, 0.165), SIMD3(0.70, 59, 0.165), SIMD3(0.835, 50, 0.165), SIMD3(0.95, 40, 0.155),
            SIMD3(1.05, 28, 0.145), SIMD3(1.15, 15, 0.135)])
    }

    /// knots：畫面 x（寬度的比例）、y（設計點）、大小的比例。
    private init(width: Float, duration: Float, moon: Bool, knots: [SIMD3<Float>]) {
        self.duration = duration
        isMoonPass = moon
        scale = min(1.1, max(0.5, width / 402))
        centre = SIMD2(width / 2, 74)
        points.reserveCapacity(Self.samples + 1)
        var i = 0
        while i <= Self.samples {
            let u = Float(i) / Float(Self.samples) * Float(knots.count - 3) + 1, k = min(knots.count - 3, Int(u)), t = u - Float(k)
            // 位置與大小的對數一起內插，由遠到近才是等速逼近的感覺。
            func knot(_ i: Int) -> SIMD3<Float> { SIMD3(knots[i].x * width, knots[i].y, log(knots[i].z)) }
            let a = knot(k - 1), b = knot(k), c = knot(k + 1), d = knot(k + 2)
            let linear = (c - a) * t, square = (2 * a - 5 * b + 4 * c - d) * (t * t), cube = (3 * b - a - 3 * c + d) * (t * t * t)
            let p = b + 0.5 * (linear + square + cube)
            let depth = 1 / exp(p.z)
            points.append(SIMD3((p.x - centre.x) * depth, (p.y - centre.y) * depth, Self.focal * depth))
            if i > 0 { lengths.append(lengths[i - 1] + simd_distance(points[i], points[i - 1])) }
            i += 1
        }
    }

    /// 雪橇在 age 秒時的位置與大小（金粉由這裡抖落）。
    func sleigh(at age: Float) -> SIMD3<Float> {
        let p = point(lead(age) - (Self.rows.last ?? 0) * Self.size * scale), s = Self.focal / p.z
        return SIMD3(centre.x + p.x * s, centre.y + p.y * s, s * scale)
    }

    /// 這一刻的所有物件，由遠到近。
    func bodies(at age: Float, into list: inout [Body]) {
        list.removeAll(keepingCapacity: true)
        guard age >= 0, age < duration else { return }
        let front = lead(age), unit = Self.size * scale
        let fade = isMoonPass ? min(1, age / 0.5) * min(1, (duration - age) / 0.7) : min(1, age / 0.12) * min(1, (duration - age) / 0.25)
        var collars: [[SIMD3<Float>]] = [[], []]
        var row = Self.rows.count - 1
        while row >= 0 {
            let isSleigh = row == Self.rows.count - 1, isLead = row == 0
            var side: Float = isSleigh || isLead ? 0 : -1
            while side <= 1 {
                // 同一排的兩隻前後錯開一點，步伐也不同拍。
                let s = front - (Self.rows[row] + 0.07 * side) * unit
                let bob = isSleigh ? 0.05 * sin(age * 5.2) : 0.045 * sin(age * 14 + Float(row) * 1.7 + side)
                let (p, along, up, across) = frame(at: s)
                let at = p + across * (0.31 * side * unit) + up * (bob * unit), screen = project(at)
                var ex = (project(at + along * unit * 0.5) - project(at - along * unit * 0.5)).xy
                let ey = (project(at + up * unit * 0.5) - project(at - up * unit * 0.5)).xy
                // 迎面飛來時側面會縮成一條線：保留四分之三側面的樣子。
                let least = 0.62 * simd_length(ey), long = simd_length(ex)
                if long < least { ex = long > 1e-3 ? ex * (least / long) : SIMD2(least, 0) }
                let phase = age * 2.35 + Float(row) * 0.19 + side * 0.09
                let kind: Float = isSleigh ? 1 : isLead ? 3 : 0
                list.append(Body(place: SIMD4(screen.x, screen.y, ex.x, ex.y), pose: SIMD4(ey.x, ey.y, kind, phase - phase.rounded(.down)),
                                 look: SIMD4(screen.z, isMoonPass ? 1 : 0, fade, side < 0 ? 1 : 0)))
                func local(_ x: Float, _ y: Float) -> SIMD3<Float> { SIMD3(screen.xy + ex * x + ey * y, screen.z) }
                if isSleigh {
                    collars[0].append(local(0.72, 0.30)); collars[1].append(local(0.68, 0.24))
                } else {
                    if side <= 0 { collars[0].append(local(0.30, 0.10)) }
                    if side >= 0 { collars[1].append(local(0.30, 0.10)) }
                }
                side += 2
                if isSleigh || isLead { break }
            }
            row -= 1
        }
        for side in collars { harness(side, fade: fade, into: &list) }
        list.sort { $0.look.x < $1.look.x }
    }

    /// 挽繩：由雪橇經過每一排的胸帶到領頭的馴鹿，每一段微微下垂。
    private func harness(_ points: [SIMD3<Float>], fade: Float, into list: inout [Body]) {
        var i = 1
        while i < points.count {
            let a = points[i - 1], b = points[i], sag = SIMD3(0, 0.07 * simd_distance(a.xy, b.xy), 0)
            var last = a, k = 1
            while k <= 3 {
                let t = Float(k) / 3, next = a + (b - a) * t + sag * (4 * t * (1 - t))
                list.append(Body(place: SIMD4(last.x, last.y, next.x, next.y), pose: SIMD4(0, 0, 2, 0),
                                 look: SIMD4((last.z + next.z) / 2, isMoonPass ? 1 : 0, fade, 0)))
                last = next
                k += 1
            }
            i += 1
        }
    }

    // MARK: - 曲線

    /// 領頭在 age 秒時的弧長。
    private func lead(_ age: Float) -> Float {
        let t = age / duration
        // 前景那一段稍微放慢，看得清楚；月亮前面是等速。
        let u = isMoonPass ? 0.08 + 0.80 * t : 0.045 + 0.955 * t + 0.050 * sin(t * 2 * .pi)
        let x = min(1, max(0, u)) * Float(Self.samples), i = min(Self.samples - 1, Int(x))
        return lengths[i] + (lengths[i + 1] - lengths[i]) * (x - Float(i))
    }

    private func point(_ s: Float) -> SIMD3<Float> {
        guard s > 0 else { return points[0] + simd_normalize(points[1] - points[0]) * s }
        var low = 0, high = Self.samples
        while high - low > 1 {
            let middle = (low + high) / 2
            if lengths[middle] <= s { low = middle } else { high = middle }
        }
        let t = min(1, (s - lengths[low]) / max(1e-3, lengths[high] - lengths[low]))
        return points[low] + (points[high] - points[low]) * t
    }

    /// 弧長 s 的位置、前進方向、朝上（轉彎時往內側傾）、朝向觀眾那一側的橫向。
    private func frame(at s: Float) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let step = 0.4 * Self.size * scale
        let p = point(s), before = point(s - step), after = point(s + step)
        let along = simd_normalize(after - before), turn = simd_normalize(after - p) - simd_normalize(p - before)
        let level = simd_normalize(simd_cross(along, SIMD3(0, 1, 0)))
        let bank = isMoonPass ? 0.16 : min(0.62, max(-0.1, 0.30 + 2.2 * simd_dot(turn, level) * -1))
        let up = simd_normalize(simd_cross(level, along)) * -1
        // 橫向永遠指向觀眾：近側的那一隻在下方。
        let toward: Float = level.z < 0 ? 1 : -1, across = level * toward
        return (p, along, up * cos(bank) + across * sin(bank) * 0.4, across * cos(bank) - up * sin(bank))
    }

    private func project(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let s = Self.focal / max(20, p.z)
        return SIMD3(centre.x + p.x * s, centre.y + p.y * s, s)
    }
}

extension SIMD3<Float> {
    fileprivate var xy: SIMD2<Float> { SIMD2(x, y) }
}
