import Foundation
import simd

/// 與 MSL 的 `RocketVertex` 逐位元相同。
struct RocketVertex: BitwiseCopyable {
    /// xyz 局部座標、w 屬於哪個零件（`RocketPart`）。
    var position: SIMD4<Float>
    /// xyz 法向量、w 材質（`RocketMaterial`）。
    var normal: SIMD4<Float>
    /// 表面座標：繞軸一圈 0...1（或盒面橫向）、沿軸高度、零件自己的亂數。
    var coord: SIMD4<Float>
}

enum RocketMaterial: Int { case hull, dark, metal, steel, building, deck, tank, fin }

/// 會各自移動的零件；其餘都在 `ground`。
enum RocketPart: Int, CaseIterable {
    case ground, booster, upper, leg0, leg1, leg2, leg3, fin0, fin1, fin2, fin3, arm0, arm1, arm2
}

/// 建立網格的工具：旋轉體、方柱與盒子。只在建立時執行一次。
struct RocketMesh {
    private(set) var vertices: [RocketVertex] = []
    private(set) var indices: [UInt32] = []
    var part = RocketPart.ground
    private var count: Float = 0

    /// 繞 y 軸的旋轉體。profile 是 (半徑, 高度)，由下往上；轉折大於 30 度的地方保持銳利。
    mutating func lathe(_ profile: [SIMD2<Float>], at center: SIMD3<Float> = .zero, segments: Int = 40, material: RocketMaterial) {
        count += 1
        for k in 0..<max(0, profile.count - 1) {
            let a = profile[k], b = profile[k + 1], flat = Self.normal(a, b)
            func joined(_ other: SIMD2<Float>) -> SIMD2<Float> { simd_dot(other, flat) > 0.86 ? simd_normalize(other + flat) : flat }
            let low = k > 0 ? joined(Self.normal(profile[k - 1], a)) : flat
            let high = k + 2 < profile.count ? joined(Self.normal(b, profile[k + 2])) : flat
            let base = UInt32(vertices.count)
            for s in 0...segments {
                let u = Float(s) / Float(segments), angle = u * 2 * .pi, c = cos(angle), d = sin(angle)
                for (p, n) in [(a, low), (b, high)] {
                    vertices.append(RocketVertex(position: SIMD4(center + SIMD3(p.x * c, p.y, p.x * d), Float(part.rawValue)),
                                                 normal: SIMD4(n.x * c, n.y, n.x * d, Float(material.rawValue)),
                                                 coord: SIMD4(u, p.y, count, 0)))
                }
            }
            for s in 0..<UInt32(segments) {
                let i = base + s * 2
                indices += [i, i + 1, i + 2, i + 2, i + 1, i + 3]
            }
        }
    }

    private static func normal(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
        let d = b - a, length = max(1e-6, simd_length(d))
        return SIMD2(d.y, -d.x) / length
    }

    /// 由 a 到 b 的方柱（桁架的一根）。
    mutating func strut(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ width: Float, depth: Float? = nil, material: RocketMaterial = .steel) {
        let axis = simd_normalize(b - a), hint: SIMD3<Float> = abs(axis.y) > 0.9 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
        let side = simd_normalize(simd_cross(axis, hint)), up = simd_cross(side, axis)
        block(center: (a + b) / 2, axes: (side * width / 2, axis * simd_length(b - a) / 2, up * (depth ?? width) / 2), material: material)
    }

    mutating func box(_ low: SIMD3<Float>, _ high: SIMD3<Float>, material: RocketMaterial) {
        let half = (high - low) / 2
        block(center: (low + high) / 2, axes: (SIMD3(half.x, 0, 0), SIMD3(0, half.y, 0), SIMD3(0, 0, half.z)), material: material)
    }

    private mutating func block(center: SIMD3<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), material: RocketMaterial) {
        count += 1
        let list = [axes.0, axes.1, axes.2]
        for k in 0..<3 {
            for sign: Float in [-1, 1] {
                let n = list[k] * sign, u = list[(k + 1) % 3], v = list[(k + 2) % 3], base = UInt32(vertices.count)
                for (x, y): (Float, Float) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] {
                    let p = center + n + u * x + v * y
                    vertices.append(RocketVertex(position: SIMD4(p, Float(part.rawValue)), normal: SIMD4(simd_normalize(n), Float(material.rawValue)),
                                                 coord: SIMD4(p.x, p.y, count, 0)))
                }
                indices += [base, base + 1, base + 2, base + 2, base + 1, base + 3]
            }
        }
    }
}
