import Foundation
import simd

/// 稜鏡的幾何與光路（CPU）。座標以視窗高度為 1、原點在稜鏡中心、y 向上、z 朝向觀看者；光束都在 z = 0 的平面上。
///
/// 光路是真的算出來的：每個波長從左面折射進玻璃、走到右面再折射出去（`trace`），所以稜鏡轉動時光譜跟著偏轉。
/// 折射率的範圍（`indices`）比真的玻璃寬得多，出射角再乘上 `spread`，扇形才填得滿右半邊。
struct PrismOptics {
    /// 三角形外接圓半徑、沿軸的半深、鏡頭距離。
    static let radius: Float = 0.47
    static let halfDepth: Float = 0.25
    static let eye: Float = 4.2
    static let planeCount = 14
    /// 光譜兩端（低頻、高頻）的折射率。
    static let indices = SIMD2<Float>(1.34, 1.62)

    /// 一個波長的光路投影到螢幕平面的結果。
    struct Path: Equatable {
        var exit = SIMD2<Float>()
        /// 玻璃內與離開後的方向角（弧度，逆時針為正）。
        var inside: Float = 0
        var outside: Float = 0
    }

    /// 凸多面體的平面（世界座標；xyz 法線、w 距離）：右、左、底、兩端，再來是 3 條長稜與 6 條端面稜的倒角。
    private(set) var planes = [SIMD4<Float>](repeating: .zero, count: PrismOptics.planeCount)
    /// 白光射入左面的位置與方向。
    private(set) var entry = SIMD2<Float>()
    private(set) var beam = SIMD2<Float>(1, 0)
    /// 玻璃裡的扇形張角（低頻端、高頻端）。
    private(set) var inside = SIMD2<Float>()
    /// 扇形的虛焦點與兩端角度：離開玻璃的每一道光都像從 `focus` 射出。
    private(set) var focus = SIMD2<Float>()
    private(set) var angles = SIMD2<Float>(0.1, -0.1)
    /// 看得見的稜角投影到畫面上的位置（星芒的落點）。
    private(set) var corners = [SIMD2<Float>](repeating: .zero, count: 5)
    /// 右面的朝向（弧度）。
    var bearing: Float { atan2(planes[0].y, planes[0].x) }
    /// 沒有轉動時底部在畫面上的高度。
    private(set) var floor: Float = -0.25

    /// - Parameters:
    ///   - yaw: 繞垂直軸的轉角（弧度）。
    ///   - spread: 色散的誇張倍率。
    ///   - roll: 繞稜鏡自己的軸的轉角（弧度）；只有張力與爆點不是 0。白光的位置不動，入射點沿著它滑到轉過來的那一面。
    mutating func update(yaw: Float, spread: Float, roll: Float = 0) {
        let pitch: Float = 0.17
        let still = simd_float3x3(simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        let turn = roll == 0 ? still : still * simd_float3x3(simd_quatf(angle: roll, axis: SIMD3(0, 0, 1)))
        let inner = Self.radius / 2, side: Float = 0.866_025_4, half = Float(0.5).squareRoot()
        func set(_ index: Int, _ normal: SIMD3<Float>, _ distance: Float) { planes[index] = SIMD4(turn * normal, distance) }
        func face(_ index: Int) -> SIMD3<Float> {
            index == 0 ? SIMD3(side, 0.5, 0) : index == 1 ? SIMD3(-side, 0.5, 0) : SIMD3(0, -1, 0)
        }
        set(3, SIMD3(0, 0, 1), Self.halfDepth)
        set(4, SIMD3(0, 0, -1), Self.halfDepth)
        var i = 0
        while i < 3 {
            let normal = face(i)
            set(i, normal, inner)
            // 三角形的頂點正好在對面那一面的反方向。
            set(5 + i, -normal, Self.radius - 0.014)
            set(8 + 2 * i, (normal + SIMD3(0, 0, 1)) * half, (inner + Self.halfDepth) * half - 0.0065)
            set(9 + 2 * i, (normal - SIMD3(0, 0, 1)) * half, (inner + Self.halfDepth) * half - 0.0065)
            i += 1
        }
        func project(_ x: Float, _ y: Float, _ z: Float) -> SIMD2<Float> {
            let point = turn * SIMD3(x, y, z)
            return SIMD2(point.x, point.y) * (Self.eye / (Self.eye - point.z))
        }
        let edge = Self.radius * 0.97, depth = Self.halfDepth * 0.98
        corners[0] = project(0, edge, depth)
        corners[1] = project(side * edge, -edge / 2, depth)
        corners[2] = project(0, edge, -depth)
        corners[3] = project(side * edge, -edge / 2, -depth)
        corners[4] = project(-side * edge, -edge / 2, depth)
        let foot = still * SIMD3(0, -inner, Self.halfDepth)
        floor = foot.y * (Self.eye / (Self.eye - foot.z))

        let elevation: Float = 0.53
        beam = SIMD2(cos(elevation), sin(elevation))
        let left = planes[1], height: Float = 0.085
        entry = SIMD2((left.w - left.y * height) / min(-0.1, left.x), height)
        if roll != 0 {
            // 靜止時的入射點決定白光所在的直線，再找它碰到的第一面。
            let rest = still * face(1)
            let start = SIMD2((inner - rest.y * height) / min(-0.1, rest.x), height)
            var reach = -Float.infinity
            i = 0
            while i < 3 {
                let slope = planes[i].x * beam.x + planes[i].y * beam.y
                if slope < -1e-4 { reach = max(reach, (planes[i].w - planes[i].x * start.x - planes[i].y * start.y) / slope) }
                i += 1
            }
            entry = start + beam * (reach.isFinite ? reach : 0)
        }
        let low = trace(index: Self.indices.x), high = trace(index: Self.indices.y)
        inside = SIMD2(low.inside, high.inside)
        let middle = (low.outside + high.outside) / 2, opening = (low.outside - high.outside) / 2 * spread
        angles = SIMD2(middle + opening, middle - opening)
        focus = Self.crossing(low.exit, angles.x, high.exit, angles.y)
    }

    /// 折射率為 index 的光從入射點穿過稜鏡的路徑。
    func trace(index: Float) -> Path {
        let start = SIMD3(entry, 0)
        let glass = Self.refract(SIMD3(beam, 0), Self.normal(planes[1]), 1 / index)
        let right = planes[0], facing = max(0.05, simd_dot(glass, Self.normal(right)))
        let exit = start + glass * ((right.w - simd_dot(start, Self.normal(right))) / facing)
        let out = Self.refract(glass, -Self.normal(right), index)
        return Path(exit: SIMD2(exit.x, exit.y), inside: atan2(glass.y, glass.x), outside: atan2(out.y, out.x))
    }

    /// Snell 定律；normal 指向入射的那一側，ratio 是兩側折射率之比。超過臨界角時沿表面掠射（不讓光憑空消失）。
    static func refract(_ direction: SIMD3<Float>, _ normal: SIMD3<Float>, _ ratio: Float) -> SIMD3<Float> {
        let cosine = -simd_dot(direction, normal)
        let k = max(0, 1 - ratio * ratio * (1 - cosine * cosine))
        return simd_normalize(ratio * direction + (ratio * cosine - k.squareRoot()) * normal)
    }

    private static func normal(_ plane: SIMD4<Float>) -> SIMD3<Float> { SIMD3(plane.x, plane.y, plane.z) }

    /// 兩條直線（點、角度）的交點；幾乎平行時退到第一點後方。
    private static func crossing(_ p: SIMD2<Float>, _ a: Float, _ q: SIMD2<Float>, _ b: Float) -> SIMD2<Float> {
        let u = SIMD2(cos(a), sin(a)), v = SIMD2(cos(b), sin(b))
        let area = u.x * v.y - u.y * v.x
        guard abs(area) > 1e-3 else { return p - u * 0.1 }
        let d = q - p
        return p + u * min(-0.02, max(-0.4, (d.x * v.y - d.y * v.x) / area))
    }
}
