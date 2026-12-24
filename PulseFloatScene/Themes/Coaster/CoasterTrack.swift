import Foundation
import simd

/// 雲霄飛車的軌道：一條封閉的 3D 曲線，依弧長均勻取樣，每一點帶著傾斜好的座標架。
///
/// 路線（單位約 1.3 公尺，y = 0 是水面）：右側車站 → 往左的鏈條坡 → 俯衝 → 谷底 → 垂直迴圈 → 繞到摩天輪背後 → 旋轉穿過無軸摩天輪的中心 →
/// 越過前排棧橋 → 貼著水面大迴轉 → 由左邊爬上棧橋 → 橫貫整個視窗回到車站。
struct CoasterTrack: Sendable {
    struct Frame: Sendable {
        var position: SIMD3<Float>
        var forward: SIMD3<Float>
        var up: SIMD3<Float>
        var right: SIMD3<Float> { simd_normalize(simd_cross(forward, up)) }
    }

    /// 路線上的地標（弧長）。
    struct Marks: Sendable {
        var foot: Float = 0, crest: Float = 0, valley: Float = 0, loopEnd: Float = 0
        var hub: Float = 0, water: Float = 0, turnEnd: Float = 0, trestle: Float = 0
    }

    static let shared = CoasterTrack()
    static let count = 1024

    /// 無軸摩天輪：中心、半徑、中央圓孔的半徑，以及輪面朝右轉的角度。
    static let wheelCenter = SIMD3<Float>(-8.15, 4.15, -2.2)
    static let wheelRadius: Float = 3.45
    static let hubRadius: Float = 1.06
    static let wheelYaw: Float = 0.50
    static var wheelNormal: SIMD3<Float> { SIMD3(sin(wheelYaw), 0, cos(wheelYaw)) }
    static var wheelRight: SIMD3<Float> { SIMD3(cos(wheelYaw), 0, -sin(wheelYaw)) }

    /// 前排棧橋的高度與深度：頻譜燈柱就是它的支架。
    static let trestleDepth: Float = 1.0
    static func trestleHeight(_ x: Float) -> Float { 3.42 + 0.20 * sin(x * 0.62 + 0.9) - 0.022 * x }

    let frames: [Frame]
    let length: Float
    let marks: Marks

    /// 控制點；`up` 只有迴圈才指定，其餘依彎道自動傾斜。
    private struct Node {
        var point: SIMD3<Float>
        var up: SIMD3<Float>?
        var mark: WritableKeyPath<Marks, Float>?
    }

    init() {
        let nodes = Self.nodes()
        var points: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], free: [Float] = [], parameters: [Float] = []
        let steps = 24
        for i in nodes.indices {
            for k in 0..<steps {
                let t = Float(k) / Float(steps), w = Self.basis(t)
                var p = SIMD3<Float>.zero, u = SIMD3<Float>.zero, f: Float = 0
                for j in 0..<4 {
                    let node = nodes[(i + j + nodes.count - 1) % nodes.count]
                    p += node.point * w[j]
                    u += (node.up ?? SIMD3(0, 1, 0)) * w[j]
                    f += (node.up == nil ? 1 : 0) * w[j]
                }
                points.append(p)
                ups.append(u)
                free.append(f)
                parameters.append(Float(i) + t)
            }
        }
        var arc: [Float] = [0]
        for i in 1...points.count { arc.append(arc[i - 1] + simd_distance(points[i - 1], points[i % points.count])) }
        let total = arc[points.count]
        func locate(_ s: Float) -> (Int, Float) {
            var low = 0, high = points.count
            while high - low > 1 {
                let middle = (low + high) / 2
                if arc[middle] <= s { low = middle } else { high = middle }
            }
            return (low, (s - arc[low]) / max(1e-6, arc[high] - arc[low]))
        }
        var made: [Frame] = [], automatic: [Float] = []
        let gap = total / Float(Self.count)
        for i in 0..<Self.count {
            let (k, t) = locate(Float(i) * gap), next = (k + 1) % points.count
            made.append(Frame(position: simd_mix(points[k], points[next], SIMD3(repeating: t)), forward: .zero,
                              up: simd_mix(ups[k], ups[next], SIMD3(repeating: t))))
            automatic.append(free[k] + (free[next] - free[k]) * t)
        }
        func wrap(_ i: Int) -> Int { (i + Self.count) % Self.count }
        for i in made.indices { made[i].forward = simd_normalize(made[wrap(i + 1)].position - made[wrap(i - 1)].position) }
        // 彎道傾斜：水平曲率指向彎內，取前後一小段的平均才不會抖。
        var lean = [SIMD3<Float>](repeating: .zero, count: Self.count)
        for i in made.indices {
            let turn = (made[wrap(i + 4)].forward - made[wrap(i - 4)].forward) / (8 * gap)
            lean[i] = SIMD3(turn.x, 0, turn.z) * automatic[i] * 1.15
        }
        for i in made.indices {
            var sum = SIMD3<Float>.zero
            for k in -7...7 { sum += lean[wrap(i + k)] }
            let up = made[i].up + sum / 15
            made[i].up = simd_normalize(up - made[i].forward * simd_dot(up, made[i].forward))
        }
        var marks = Marks()
        for (i, node) in nodes.enumerated() {
            if let mark = node.mark { marks[keyPath: mark] = arc[i * steps] }
        }
        // 穿過摩天輪時繞著車身（不是軌道）轉一整圈。
        let heart: Float = 0.30, start = marks.hub - 4.6, end = marks.hub + 3.6
        for i in made.indices {
            let s = Float(i) * gap
            guard s > start, s < end else { continue }
            let u = (s - start) / (end - start), roll = 2 * Float.pi * u * u * (3 - 2 * u)
            let turned = simd_quatf(angle: roll, axis: made[i].forward).act(made[i].up)
            made[i].position += (made[i].up - turned) * heart
            made[i].up = turned
        }
        for i in made.indices {
            let tangent = simd_normalize(made[wrap(i + 1)].position - made[wrap(i - 1)].position)
            made[i].forward = tangent
            made[i].up = simd_normalize(made[i].up - tangent * simd_dot(made[i].up, tangent))
        }
        frames = made
        length = total
        self.marks = marks
    }

    /// 均勻三次 B-spline：曲率連續，坐在車上才不會一頓一頓。
    private static func basis(_ t: Float) -> SIMD4<Float> {
        let a = 1 - t
        return SIMD4(a * a * a, 3 * t * t * t - 6 * t * t + 4, -3 * t * t * t + 3 * t * t + 3 * t + 1, t * t * t) / 6
    }

    func wrapped(_ s: Float) -> Float {
        let r = s.truncatingRemainder(dividingBy: length)
        return r < 0 ? r + length : r
    }

    func at(_ s: Float) -> Frame {
        let x = wrapped(s) / length * Float(Self.count), i = min(Self.count - 1, Int(x)), t = x - Float(i)
        let a = frames[i], b = frames[(i + 1) % Self.count]
        let forward = simd_normalize(a.forward + (b.forward - a.forward) * t), up = a.up + (b.up - a.up) * t
        return Frame(position: a.position + (b.position - a.position) * t, forward: forward,
                     up: simd_normalize(up - forward * simd_dot(up, forward)))
    }

    private static func nodes() -> [Node] {
        var list: [Node] = []
        func add(_ x: Float, _ y: Float, _ z: Float, _ mark: WritableKeyPath<Marks, Float>? = nil) {
            list.append(Node(point: SIMD3(x, y, z), up: nil, mark: mark))
        }
        var x: Float = -13
        while x <= 13.01 {
            add(x, trestleHeight(x), trestleDepth, x < -12.9 ? \.trestle : nil)
            x += 1.625
        }
        // 右邊繞回車站，再由鏈條坡往左爬。
        add(14.6, 2.35, 0.5); add(15.7, 1.5, -1.0); add(15.2, 1.28, -2.8); add(13.7, 1.28, -3.5)
        add(12.3, 1.30, -3.5); add(11.2, 1.32, -3.5, \.foot); add(10.2, 1.75, -3.5); add(9.2, 2.65, -3.5)
        add(8.2, 3.65, -3.5); add(7.2, 4.65, -3.5); add(6.2, 5.65, -3.5); add(5.35, 6.5, -3.5)
        add(4.6, 7.10, -3.5); add(3.85, 7.12, -3.5, \.crest); add(3.2, 6.35, -3.5); add(2.7, 5.1, -3.5)
        add(2.25, 3.75, -3.5); add(1.75, 2.4, -3.5); add(1.05, 1.35, -3.5); add(0.05, 0.92, -3.5, \.valley)
        let turns = 12, radius: Float = 2.0, shrink = (2 + cos(2 * Float.pi / Float(turns))) / 3
        for k in 0...turns {
            let u = Float(k) / Float(turns), phi = u * 2 * .pi, r = radius / shrink
            let center = SIMD3<Float>(-1.15, 0.92 + radius * 1.16, -3.5 - 1.0 * u)
            let p = center + SIMD3(-r * sin(phi), -r * 1.16 * cos(phi), 0)
            list.append(Node(point: p, up: SIMD3(sin(phi), cos(phi), 0), mark: k == turns ? \.loopEnd : nil))
        }
        add(-2.4, 0.95, -4.6); add(-3.8, 1.2, -5.2); add(-5.4, 1.75, -6.3); add(-7.1, 2.5, -7.6)
        add(-9.0, 3.25, -8.5); add(-10.7, 3.85, -8.4)
        let hub = wheelCenter - SIMD3(0, 0.30, 0), n = wheelNormal
        for k in [Float(-4), -3, -2, -1, 0, 1, 2] {
            let p = hub + n * k * 1.3
            add(p.x, p.y + (k > 0 ? 0.08 * k : 0), p.z, k == 0 ? \.hub : nil)
        }
        add(-5.9, 3.95, 1.45); add(-5.2, 3.0, 2.7); add(-4.45, 1.75, 3.9); add(-3.5, 0.85, 5.0, \.water)
        add(-2.2, 0.52, 5.75); add(-0.75, 0.48, 5.8); add(0.45, 0.48, 5.05); add(0.85, 0.48, 3.85, \.turnEnd)
        add(0.35, 0.48, 2.75); add(-0.9, 0.48, 2.25); add(-2.6, 0.48, 2.2); add(-4.6, 0.50, 2.2); add(-6.8, 0.58, 2.2)
        add(-9.0, 0.85, 2.3); add(-11.2, 1.45, 2.5); add(-13.2, 2.25, 2.7); add(-14.9, 2.95, 2.6); add(-15.8, 3.4, 1.8)
        add(-15.3, 3.6, 1.1); add(-14.3, 3.62, 0.98)
        return list
    }
}
