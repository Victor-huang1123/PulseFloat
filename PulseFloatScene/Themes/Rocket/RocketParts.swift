import Foundation
import simd

/// 火箭、發射塔與發射場的造型（自己設計，沒有真實型號）。x 0 是火箭的軸線，火箭局部座標的 y 0 是噴口。
enum RocketParts {
    static let mesh = build()

    static let radius: Float = 0.30
    static let deck: Float = 0.38
    /// 塔的中心、頂端與塔臂的高度。
    static let towerX: Float = -1.42
    static let towerTop: Float = 6.5
    static let armHeights: [Float] = [1.75, 4.05, 5.35]
    static let hinge = SIMD3<Float>(-1.08, 0, 0.12)
    /// 兩支避雷桿：位置與高度。
    static let masts: [SIMD2<Float>] = [SIMD2(-4.9, 5.7), SIMD2(3.7, 6.2)]
    static let legHinge = SIMD2<Float>(0.31, 0.42)
    static let finHinge = SIMD2<Float>(0.315, 3.50)

    private static func build() -> RocketMesh {
        var mesh = RocketMesh()
        booster(&mesh)
        upper(&mesh)
        tower(&mesh)
        pad(&mesh)
        coast(&mesh)
        return mesh
    }

    private static func bell(_ mesh: inout RocketMesh, at center: SIMD3<Float>, scale: Float) {
        let outline: [SIMD2<Float>] = [SIMD2(0.105, 0), SIMD2(0.096, 0.06), SIMD2(0.080, 0.13), SIMD2(0.055, 0.20), SIMD2(0.040, 0.25), SIMD2(0.055, 0.30)]
        // 內壁先畫：從下面看得到噴口裡面。
        mesh.lathe(outline.reversed().map { SIMD2($0.x * 0.9, $0.y) * scale }, at: center, segments: 16, material: .metal)
        mesh.lathe(outline.map { $0 * scale }, at: center, segments: 16, material: .metal)
    }

    private static func booster(_ mesh: inout RocketMesh) {
        let r = radius
        mesh.part = .booster
        for k in 0..<7 {
            let angle = Float(k) / 6 * 2 * .pi + 0.26
            bell(&mesh, at: k == 6 ? .zero : SIMD3(cos(angle) * 0.2, 0, sin(angle) * 0.2), scale: 0.86)
        }
        mesh.lathe([SIMD2(0.02, 0.24), SIMD2(r + 0.02, 0.24), SIMD2(r + 0.025, 0.30), SIMD2(r + 0.025, 0.46), SIMD2(r, 0.52)], material: .dark)
        mesh.lathe([SIMD2(r, 0.52), SIMD2(r, 3.32)], material: .hull)
        mesh.lathe([SIMD2(r, 3.32), SIMD2(r + 0.012, 3.34), SIMD2(r + 0.012, 3.72), SIMD2(r, 3.74), SIMD2(r - 0.06, 3.74), SIMD2(r - 0.06, 3.45), SIMD2(0, 3.45)], material: .dark)
        // 兩側的管線整流罩。
        for side: Float in [-1, 1] { mesh.strut(SIMD3(side * 0.12, 0.5, 0.285), SIMD3(side * 0.12, 3.3, 0.285), 0.045, depth: 0.05, material: .hull) }
        for k in 0..<4 {
            guard let leg = RocketPart(rawValue: RocketPart.leg0.rawValue + k), let fin = RocketPart(rawValue: RocketPart.fin0.rawValue + k) else { continue }
            // 收起時貼著箭身往上；局部原點在鉸鏈，+x 朝外。
            mesh.part = leg
            mesh.strut(SIMD3(0.015, 0, 0), SIMD3(0.015, 1.22, 0), 0.05, depth: 0.15, material: .dark)
            mesh.strut(SIMD3(0.045, 0.06, 0), SIMD3(0.045, 0.98, 0), 0.03, depth: 0.05, material: .metal)
            mesh.box(SIMD3(-0.03, 1.18, -0.09), SIMD3(0.05, 1.27, 0.09), material: .metal)
            mesh.part = fin
            for j in 0...4 {
                let u = Float(j) / 4
                mesh.strut(SIMD3(0.02, 0.04 + 0.36 * u, -0.15), SIMD3(0.02, 0.04 + 0.36 * u, 0.15), 0.016, depth: 0.05, material: .fin)
                mesh.strut(SIMD3(0.02, 0.04, -0.15 + 0.3 * u), SIMD3(0.02, 0.40, -0.15 + 0.3 * u), 0.05, depth: 0.016, material: .fin)
            }
        }
    }

    private static func upper(_ mesh: inout RocketMesh) {
        let r = radius
        mesh.part = .upper
        bell(&mesh, at: SIMD3(0, 3.42, 0), scale: 1.25)
        mesh.lathe([SIMD2(0, 3.76), SIMD2(r - 0.02, 3.76), SIMD2(r, 3.78), SIMD2(r, 4.50)], material: .hull)
        mesh.lathe([SIMD2(r, 4.50), SIMD2(r + 0.012, 4.51), SIMD2(r + 0.012, 4.55), SIMD2(r, 4.56)], material: .dark)
        // 整流罩：略寬的圓筒接上弧形的尖端。
        var fairing: [SIMD2<Float>] = [SIMD2(r, 4.56), SIMD2(0.372, 4.70), SIMD2(0.378, 4.74), SIMD2(0.378, 5.14)]
        for k in 1...12 {
            let u = Float(k) / 12
            fairing.append(SIMD2(0.378 * pow(max(0, 1 - pow(u, 1.9)), 0.72), 5.14 + 0.68 * u))
        }
        mesh.lathe(fairing, material: .hull)
    }

    // MARK: - 發射塔

    /// 方形截面的桁架：四根主柱、每層橫桿與斜撐。
    private static func truss(_ mesh: inout RocketMesh, x: Float, z: Float, from low: Float, to high: Float, half: Float, levels: Int, turn: Float,
                              post: Float, brace: Float, taper: Float = 1) {
        func corner(_ k: Int, _ level: Int) -> SIMD3<Float> {
            let u = Float(level) / Float(levels), size = half * (1 + (taper - 1) * u) * 1.4142, angle = Float(k) * .pi / 2 + .pi / 4 + turn
            return SIMD3(x + cos(angle) * size, low + (high - low) * u, z + sin(angle) * size)
        }
        for k in 0..<4 {
            mesh.strut(corner(k, 0), corner(k, levels), post)
            for level in 0..<levels {
                mesh.strut(corner(k, level + 1), corner(k + 1, level + 1), brace)
                mesh.strut(corner(k + (level + k) % 2, level), corner(k + (level + k + 1) % 2, level + 1), brace * 0.8)
            }
        }
    }

    private static func tower(_ mesh: inout RocketMesh) {
        mesh.part = .ground
        truss(&mesh, x: towerX, z: 0, from: deck, to: towerTop, half: 0.28, levels: 13, turn: 0.32, post: 0.052, brace: 0.027)
        // 每兩層一個平台，中央是電梯井。
        for k in 1...6 {
            let y = deck + (towerTop - deck) * Float(k * 2) / 13
            mesh.box(SIMD3(towerX - 0.33, y - 0.012, -0.33), SIMD3(towerX + 0.33, y + 0.012, 0.33), material: .steel)
        }
        mesh.strut(SIMD3(towerX, deck, -0.05), SIMD3(towerX, towerTop + 0.05, -0.05), 0.15, material: .building)
        mesh.box(SIMD3(towerX - 0.26, towerTop, -0.26), SIMD3(towerX + 0.30, towerTop + 0.07, 0.26), material: .steel)
        mesh.strut(SIMD3(towerX - 0.42, towerTop + 0.16, 0), SIMD3(towerX + 0.78, towerTop + 0.16, 0), 0.045)
        mesh.strut(SIMD3(towerX, towerTop + 0.05, 0), SIMD3(towerX, towerTop + 0.42, 0), 0.03)
        mesh.strut(SIMD3(towerX, towerTop + 0.36, 0), SIMD3(towerX + 0.74, towerTop + 0.17, 0), 0.012)
        mesh.strut(SIMD3(towerX, towerTop + 0.36, 0), SIMD3(towerX - 0.4, towerTop + 0.17, 0), 0.012)

        // 塔臂的局部原點在鉸鏈，收起前沿 +x 伸到箭身。
        for (k, name) in [RocketPart.arm0, .arm1, .arm2].enumerated() {
            mesh.part = name
            let reach: Float = k == 2 ? 0.70 : 0.76, tall: Float = 0.15
            for z: Float in [-0.075, 0.075] {
                mesh.strut(SIMD3(0, 0, z), SIMD3(reach, 0, z), 0.026)
                mesh.strut(SIMD3(0, tall, z), SIMD3(reach * 0.9, tall, z), 0.022)
                for j in 0..<4 {
                    let a = Float(j) / 4 * reach * 0.9, b = Float(j + 1) / 4 * reach * 0.9
                    mesh.strut(SIMD3(a, j % 2 == 0 ? 0 : tall, z), SIMD3(b, j % 2 == 0 ? tall : 0, z), 0.015)
                }
            }
            mesh.box(SIMD3(reach - 0.05, -0.05, -0.10), SIMD3(reach, tall + 0.02, 0.10), material: .dark)
            // 下垂的臍帶管線。
            var last = SIMD3<Float>(0, -0.02, 0.05)
            for j in 1...6 {
                let u = Float(j) / 6, next = SIMD3(reach * u, -0.02 - 0.72 * u * (1 - u), 0.05)
                mesh.strut(last, next, 0.022, material: .dark)
                last = next
            }
        }
    }

    private static func pad(_ mesh: inout RocketMesh) {
        mesh.part = .ground
        // 台面，兩側開口是導焰槽的出口。
        mesh.box(SIMD3(-2.3, deck - 0.09, -0.8), SIMD3(1.75, deck, 0.8), material: .deck)
        mesh.box(SIMD3(-0.95, 0, -0.7), SIMD3(0.95, deck - 0.09, 0.7), material: .deck)
        for x: Float in [-2.22, -1.72, 1.32, 1.66] { mesh.strut(SIMD3(x, 0, 0.7), SIMD3(x, deck - 0.05, 0.7), 0.07, material: .deck) }
        // 固定火箭的四根支座。
        for k in 0..<4 {
            let angle = Float(k) * .pi / 2 + 0.6, c = cos(angle), s = sin(angle)
            mesh.strut(SIMD3(c * 0.52, deck, s * 0.52), SIMD3(c * 0.335, standing + 0.42, s * 0.335), 0.055)
        }
        for mast in masts {
            truss(&mesh, x: mast.x, z: -1.2, from: 0, to: mast.y * 0.93, half: 0.13, levels: 17, turn: 0.4, post: 0.024, brace: 0.013, taper: 0.25)
            mesh.strut(SIMD3(mast.x, mast.y * 0.93, -1.2), SIMD3(mast.x, mast.y, -1.2), 0.018)
        }
    }

    private static let standing = RocketFilm.standing

    /// 海岸線上的低矮建築與儲槽，都是暗的剪影。
    private static func coast(_ mesh: inout RocketMesh) {
        func sphere(_ x: Float, _ r: Float, _ y: Float) {
            mesh.lathe((0...14).map { k in
                let a = (Float(k) / 14 - 0.5) * .pi
                return SIMD2(cos(a) * r, sin(a) * r)
            }, at: SIMD3(x, y, -1), segments: 28, material: .tank)
            for k in 0..<5 {
                let a = Float(k) / 5 * 2 * .pi + 0.4
                mesh.strut(SIMD3(x + cos(a) * r * 0.8, 0, -1 + sin(a) * r * 0.8), SIMD3(x + cos(a) * r * 0.86, y, -1 + sin(a) * r * 0.86), 0.035)
            }
        }
        sphere(2.55, 0.34, 0.62)
        sphere(-3.45, 0.27, 0.50)
        // 臥式儲槽與水塔。
        mesh.lathe([SIMD2(0, 0.05), SIMD2(0.16, 0.08), SIMD2(0.19, 0.16), SIMD2(0.19, 0.86), SIMD2(0.14, 0.95), SIMD2(0, 0.98)], at: SIMD3(3.12, 0, -1), segments: 24, material: .tank)
        mesh.lathe([SIMD2(0.05, 0), SIMD2(0.05, 1.45), SIMD2(0.24, 1.62), SIMD2(0.26, 1.78), SIMD2(0.16, 1.93), SIMD2(0, 1.96)], at: SIMD3(-6.4, 0, -2), segments: 24, material: .tank)
        // 組裝廠房、控制中心與遠處的棚子。
        mesh.box(SIMD3(6.2, 0, -3), SIMD3(8.3, 1.28, -2), material: .building)
        mesh.box(SIMD3(6.4, 1.28, -3), SIMD3(8.1, 1.36, -2), material: .building)
        mesh.box(SIMD3(8.3, 0, -3), SIMD3(9.9, 0.62, -2), material: .building)
        mesh.box(SIMD3(-9.3, 0, -3), SIMD3(-7.5, 0.55, -2), material: .building)
        mesh.box(SIMD3(-8.9, 0.55, -3), SIMD3(-8.1, 0.84, -2), material: .building)
        mesh.box(SIMD3(11.6, 0, -3), SIMD3(13.1, 0.4, -2), material: .building)
        mesh.box(SIMD3(-5.9, 0, -2.4), SIMD3(-5.0, 0.32, -2), material: .building)
        mesh.box(SIMD3(4.4, 0, -2.4), SIMD3(5.5, 0.38, -2), material: .building)
        // 整條海岸的矮堤。
        mesh.box(SIMD3(-40, 0, -3.4), SIMD3(40, 0.09, -2.6), material: .deck)
    }
}
