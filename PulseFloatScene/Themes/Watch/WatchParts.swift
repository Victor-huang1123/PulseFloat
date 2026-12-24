import Foundation
import simd

/// 錶芯的零件表：每個零件指向一段共用網格，加上位置、爆炸圖的層次與跟著哪一根軸轉。
/// 網格與零件表是常數，整個行程只建立一次。
struct WatchParts {
    typealias Point = SIMD2<Float>
    typealias Arbor = WatchKinematics.Arbor

    struct Range { var first = 0, count = 0 }

    enum Role: Equatable { case still, turning(Arbor), mainspring, hairspring, tooth(Int) }

    struct Part {
        var mesh: Int
        var position: SIMD3<Float>
        /// 爆炸圖的層：0 最底（主夾板）…8 最上（螺絲）。
        var layer: Int
        var role: Role
        /// 安裝時的固定角度。
        var phase: Float = 0
        var scale: Float = 1
    }

    static let toothCount = 56
    static let layerCount = 9
    static let shared = WatchParts()

    private(set) var mesh = WatchMesh()
    private(set) var ranges: [Range] = []
    /// 依網格排序，同一段網格的零件相鄰，可以一次畫完。
    private(set) var parts: [Part] = []
    /// 有貫穿全部層次的軸線的位置。
    private(set) var axes: [Point] = []
    /// 最後鎖緊的那顆藍螺絲在 `parts` 裡的位置。
    private(set) var lastScrew = 0
    /// 擺輪與發條盒的索引（景深的焦點在這兩個零件之間移動）。
    private(set) var balance = 0, barrel = 0

    private init() {
        plates()
        train()
        escapement()
        bearings()
        screws()
        comb()
    }

    private static func at(_ arbor: Arbor) -> Point { Point(WatchKinematics.center(arbor)) }

    private mutating func add(_ build: (inout WatchMesh) -> Void) -> Int {
        let first = mesh.indices.count
        build(&mesh)
        ranges.append(Range(first: first, count: mesh.indices.count - first))
        return ranges.count - 1
    }

    private mutating func place(_ mesh: Int, _ at: Point, z: Float = 0, layer: Int, _ role: Role = .still, phase: Float = 0, scale: Float = 1) {
        parts.append(Part(mesh: mesh, position: SIMD3(at, z), layer: layer, role: role, phase: phase, scale: scale))
    }

    // MARK: 夾板

    private mutating func plates() {
        let main = add { $0.plate(WatchOutline.mainPlate, cell: 0.20, top: 0, bottom: -0.42, bevel: 0.10, .plate) }
        place(main, .zero, layer: 0)
        let bridges: [(WatchOutline.Shape, Float, Int)] = [
            (WatchOutline.barrelBridge, 1.52, 5), (WatchOutline.trainBridge, 1.52, 5), (WatchOutline.secondsBridge, 1.46, 5), (WatchOutline.balanceCock, 2.32, 7)]
        for (shape, top, layer) in bridges {
            let made = add { $0.plate(shape, cell: 0.115, top: top, bottom: top - 0.34, bevel: 0.10, .bridge) }
            place(made, .zero, layer: layer)
        }
    }

    // MARK: 輪系

    private mutating func train() {
        typealias K = WatchKinematics
        let low: Float = 0.46, high: Float = 0.98
        // 發條盒：齒圈、鼓壁與盒底。
        let barrel = add { m in
            m.ring(outer: WatchMesh.toothOutline(K.barrelWheel), inner: 2.86, top: low, bottom: 0.16, bevel: 0.03, .gilt)
            m.lathe([(0.50, 0.20, 0), (2.10, 0.20, 0), (2.90, low - 0.05, 0)], segments: 72, .drum)
        }
        place(barrel, Self.at(.barrel), layer: 1, .turning(.barrel))
        let spring = add { $0.spiral(segments: 330) }
        place(spring, Self.at(.barrel), z: 0.20, layer: 2, .mainspring)
        let arbor = add { $0.lathe([(0, 0.60, 0), (0.46, 0.60, 1), (0.54, 0.52, 2), (0.54, 0.2, 2)], segments: 36, .steel) }
        place(arbor, Self.at(.barrel), layer: 2, .turning(.ratchet))

        func wheel(_ parts: inout WatchParts, _ gear: K.Gear, _ arbor: Arbor, top: Float, spokes: Int, rim: Float, bend: Float, hub: Float, layer: Int) {
            let made = parts.add { $0.gear(gear, top: top, thickness: 0.22, rimWidth: rim, spokes: spokes, bend: bend, hub: hub, bevel: 0.028, .gilt) }
            parts.place(made, Self.at(arbor), layer: layer, .turning(arbor))
        }
        func pinion(_ parts: inout WatchParts, _ gear: K.Gear, _ arbor: Arbor, top: Float, layer: Int) {
            let made = parts.add { m in
                m.gear(gear, top: top, thickness: 0.30, rimWidth: 0, spokes: 0, bend: 0, hub: Float(gear.rootRadius) * 0.62, bevel: 0.025, .steel)
                m.lathe([(0.12, top - 0.10, 0), (Float(gear.rootRadius) * 0.64, top - 0.10, 0)], segments: 32, .steel)
                m.lathe([(0.0, 1.30, 0), (0.12, 1.30, 1), (0.17, 1.24, 2), (0.17, 0, 2)], segments: 16, .steel)
            }
            parts.place(made, Self.at(arbor), layer: layer, .turning(arbor))
        }
        wheel(&self, K.centerWheel, .center, top: high, spokes: 5, rim: 0.32, bend: 0.62, hub: 0.62, layer: 4)
        pinion(&self, K.centerPinion, .center, top: low + 0.03, layer: 4)
        wheel(&self, K.thirdWheel, .third, top: low, spokes: 5, rim: 0.29, bend: -0.62, hub: 0.56, layer: 1)
        pinion(&self, K.thirdPinion, .third, top: high + 0.03, layer: 1)
        wheel(&self, K.fourthWheel, .fourth, top: high, spokes: 4, rim: 0.26, bend: 0.70, hub: 0.50, layer: 4)
        pinion(&self, K.fourthPinion, .fourth, top: low + 0.03, layer: 4)
        wheel(&self, K.minuteWheel, .minute, top: high, spokes: 4, rim: 0.17, bend: 0.5, hub: 0.34, layer: 4)
        wheel(&self, K.secondsWheel, .seconds, top: high, spokes: 4, rim: 0.15, bend: -0.5, hub: 0.30, layer: 4)
        pinion(&self, K.escapePinion, .escape, top: high + 0.03, layer: 3)
        let ratchet = add { m in
            m.ring(outer: WatchMesh.toothOutline(K.ratchetWheel), inner: 0, top: 1.80, bottom: 1.52, bevel: 0.035, .steel)
        }
        place(ratchet, Self.at(.ratchet), layer: 6, .turning(.ratchet))
        let crown = add { m in
            m.ring(outer: WatchMesh.toothOutline(K.crownWheel), inner: 0, top: 1.80, bottom: 1.52, bevel: 0.035, .steel)
        }
        place(crown, Self.at(.crown), layer: 6, .turning(.crown))
    }

    // MARK: 擒縱與擺輪

    private mutating func escapement() {
        typealias K = WatchKinematics
        let escape = add { m in
            let outer = WatchMesh.escapeOutline()
            m.ring(outer: outer, inner: 0.72, top: 0.50, bottom: 0.30, bevel: 0.035, .gold)
            m.ring(outer: WatchMesh.circle(0.34, 32), inner: 0.12, top: 0.50, bottom: 0.30, bevel: 0.035, .gold)
            var s = 0
            while s < 4 {
                let a = Float(s) * .pi / 2, d = Point(cos(a), sin(a))
                m.bar([d * 0.28, d * 0.52, d * 0.78], halfWidth: [0.09, 0.07, 0.10], top: 0.49, bottom: 0.31, bevel: 0.03, .gold)
                s += 1
            }
        }
        place(escape, Self.at(.escape), layer: 3, .turning(.escape))

        // 擒縱叉：兩臂各夾一塊紅寶石叉瓦，長桿伸向擺輪。局部座標的 +x 指向擺輪。
        let reach = Float(K.palletDistance), radius = Float(K.escapeRadius), out = simd_length(Point(K.center(.balance) - K.center(.pallet)))
        let stone = Point(radius * cos(.pi / 6) - reach, radius * sin(.pi / 6))
        let fork = add { m in
            for side in [Float(1), -1] {
                let tip = Point(stone.x, stone.y * side)
                m.bar([Point(0.05, 0), Point(-0.10, 0.34 * side), Point(-0.16, 0.62 * side), tip + Point(0.14, 0.18 * side)],
                      halfWidth: [0.15, 0.12, 0.11, 0.13], top: 0.80, bottom: 0.55, bevel: 0.035, .steel)
                m.bar([tip + Point(0.16, 0.10 * side), tip + Point(-0.05, 0.02 * side)], halfWidth: [0.10, 0.10], top: 0.70, bottom: 0.28, bevel: 0.03, .ruby)
                m.bar([Point(out - 0.62, 0.02 * side), Point(out - 0.50, 0.13 * side), Point(out - 0.33, 0.13 * side)],
                      halfWidth: [0.06, 0.055, 0.04], top: 0.80, bottom: 0.62, bevel: 0.02, .steel)
            }
            m.bar([Point(0, 0), Point(out * 0.4, 0), Point(out - 0.58, 0)], halfWidth: [0.17, 0.08, 0.10], top: 0.80, bottom: 0.60, bevel: 0.03, .steel)
            m.lathe([(0, 0.90, 0), (0.13, 0.90, 1), (0.19, 0.84, 2), (0.19, 0.5, 2)], segments: 20, .steel)
        }
        place(fork, Self.at(.pallet), layer: 3, .turning(.pallet))

        // 擺輪：平滑的圈、兩根輪輻、圈外的調校螺絲。
        let rimRadius = Float(K.balanceRadius)
        let balance = add { m in
            m.lathe([(rimRadius - 0.36, 1.30, 2), (rimRadius - 0.36, 1.68, 1), (rimRadius - 0.31, 1.74, 0), (rimRadius - 0.13, 1.74, 1),
                     (rimRadius - 0.08, 1.68, 2), (rimRadius - 0.08, 1.30, 2)], segments: 108, .gold)
            for s in 0..<3 {
                let a = Float(s) * 2 * .pi / 3, d = Point(cos(a), sin(a))
                m.bar([d * 0.2, d * 0.8, d * 1.6, d * (rimRadius - 0.30)], halfWidth: [0.20, 0.12, 0.10, 0.20], top: 1.68, bottom: 1.46, bevel: 0.035, .gold)
            }
            m.lathe([(0.1, 1.80, 0), (0.24, 1.80, 1), (0.30, 1.74, 2), (0.30, 1.4, 2)], segments: 28, .steel)
        }
        place(balance, Self.at(.balance), layer: 6, .turning(.balance))
        let weight = add { $0.lathe([(0, 0.23, 0), (0.085, 0.23, 1), (0.115, 0.20, 2), (0.115, 0.0, 2)], segments: 12, .gold) }
        // 擺輪圈上的 18 顆砝碼螺絲，跟著擺輪轉（phase 是它在圈上的角度）。
        for s in 0..<18 { place(weight, Self.at(.balance), z: 1.60, layer: 6, .turning(.balance), phase: (Float(s) + 0.5) / 18 * 2 * .pi, scale: 1) }
        weightMesh = weight
        let hairspring = add { $0.spiral(segments: 300) }
        place(hairspring, Self.at(.balance), z: 1.84, layer: 6, .hairspring)
    }

    /// 砝碼螺絲的網格編號：它們繞著擺輪軸排在圈上。
    private(set) var weightMesh = 0

    // MARK: 寶石與螺絲

    private mutating func bearings() {
        // 沉孔、金套筒與圓頂紅寶石；軸尖從中間的油杯露出來。
        let jewel = add { m in
            m.lathe([(0.40, -0.03, 1), (0.47, 0.004, 1)], segments: 28, .bridge)
            m.lathe([(0.27, 0.0, 2), (0.27, 0.035, 1), (0.30, 0.065, 0), (0.375, 0.065, 1), (0.41, 0.03, 2), (0.41, -0.02, 2)], segments: 32, .gold)
            m.lathe([(0.06, 0.05, 1), (0.095, 0.12, 1), (0.16, 0.125, 1), (0.23, 0.085, 1), (0.275, 0.02, 1)], segments: 28, .ruby)
            m.lathe([(0.0, 0.125, 1), (0.05, 0.11, 1), (0.075, 0.075, 1)], segments: 16, .steel)
        }
        let list: [(Arbor, Float, Float, Int)] = [(.center, 1.52, 1.20, 7), (.third, 1.52, 1.10, 7), (.fourth, 1.52, 1.0, 7), (.escape, 1.52, 0.78, 7),
                                                  (.seconds, 1.46, 0.74, 7), (.minute, 1.52, 0.70, 7), (.balance, 2.32, 1.18, 7)]
        for (arbor, z, scale, layer) in list { place(jewel, Self.at(arbor), z: z, layer: layer, scale: scale) }
        axes = [.barrel, .center, .third, .fourth, .escape, .seconds, .minute, .balance].map(Self.at)
    }

    private mutating func screws() {
        // z = 0 是夾板表面；螺絲頭略高出沉孔。
        let screw = add { m in
            m.lathe([(0.235, -0.03, 1), (0.29, 0.004, 1)], segments: 24, .bridge)
            m.lathe([(0, 0.075, 0), (0.175, 0.075, 1), (0.215, 0.035, 2), (0.215, -0.05, 2)], segments: 24, .blued)
            m.lathe([(0.10, -0.05, 2), (0.10, -0.95, 2)], segments: 10, .blued)
        }
        let list: [(Point, Float, Float, Float)] = [
            (Self.at(.ratchet), 1.80, 1.7, 0.5), (Self.at(.crown), 1.80, 1.25, 2.1),
            (Point(-10.75, -1.35), 1.52, 1.05, 0.9), (Point(-6.55, -2.85), 1.52, 1.05, 2.6), (Point(-5.0, 3.38), 1.52, 1.05, 1.7),
            (Point(-3.95, -3.02), 1.52, 1.05, 0.3), (Point(2.55, -3.02), 1.52, 1.0, 1.2), (Point(1.55, 3.30), 1.52, 1.05, 2.9), (Point(5.05, 3.25), 1.52, 1.0, 0.6),
            (Point(7.15, -2.95), 1.46, 0.95, 2.2), (Point(-10.9, -4.62), 1.36, 0.95, 0.4), (Point(-3.6, -4.62), 1.36, 0.95, 1.5), (Point(3.7, -4.62), 1.36, 0.9, 2.7),
            (Point(11.05, -4.62), 1.36, 0.85, 0.8), (Point(8.72, 3.30), 2.32, 1.0, 1.1)]
        for (p, z, scale, angle) in list { place(screw, p, z: z, layer: 8, phase: angle, scale: scale) }
        // 最大的一顆在擺輪夾板上：爆點最後鎖緊的就是它。
        place(screw, Point(10.55, 2.98), z: 2.32, layer: 8, phase: 0.75, scale: 1.45)
        lastScrew = parts.count - 1
        self.balance = parts.firstIndex { $0.role == .turning(.balance) } ?? 0
        self.barrel = parts.firstIndex { $0.role == .turning(.barrel) } ?? 0
    }

    // MARK: 音梳

    private mutating func comb() {
        let base = add { m in
            m.bar([Point(-11.35, -4.62), Point(-4, -4.62), Point(4, -4.62), Point(11.5, -4.62)], halfWidth: [0.34, 0.32, 0.30, 0.26], top: 1.36, bottom: 0.9, bevel: 0.08, .bridge)
        }
        place(base, .zero, layer: 3)
        let tooth = add { $0.combTooth(segments: 9) }
        for i in 0..<Self.toothCount { place(tooth, Point(Self.toothX(i), -4.36), z: 1.12, layer: 3, .tooth(i)) }
    }

    static func toothX(_ i: Int) -> Float { -11.05 + 22.2 * (Float(i) + 0.5) / Float(toothCount) }
}
