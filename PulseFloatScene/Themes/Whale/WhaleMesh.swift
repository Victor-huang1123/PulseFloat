import Foundation
import Metal
import simd

/// 座頭鯨的網格：依真實比例放樣的身體、胸鰭、尾鰭與背鰭。長度以體長為單位，彎曲由頂點著色器依骨架完成。
@MainActor
final class WhaleMesh {
    /// 與 MSL 的 `WhaleVertex` 逐位元相同。
    struct Vertex: BitwiseCopyable {
        /// 身體與背鰭：x 體長位置 s（0 吻端…1 尾）、y 往背、z 往側面；鰭：x 弦向、y 厚度、z 展向。w 是部位。
        var place: SIMD4<Float>
        /// 未彎曲時的法線；w 是鰭的展向位置 0…1。
        var normal: SIMD4<Float>
        /// 身體：背、腹、側的半徑與繞身角（0 腹…1 背）；鰭：弦向位置 −1 後緣…1 前緣。
        var detail: SIMD4<Float>
    }

    enum Part: Int { case body, near, far, fluke, dorsal }

    let vertices: any MTLBuffer
    let indices: any MTLBuffer
    let indexCount: Int

    init?(device: any MTLDevice) {
        var builder = Builder()
        builder.addBody()
        builder.addPectoral(.near)
        builder.addPectoral(.far)
        builder.addFluke()
        builder.addDorsal()
        guard let vertices = device.makeBuffer(bytes: builder.vertices, length: builder.vertices.count * MemoryLayout<Vertex>.stride),
              let indices = device.makeBuffer(bytes: builder.indices, length: builder.indices.count * MemoryLayout<UInt16>.stride) else { return nil }
        vertices.label = "whale vertices"
        indices.label = "whale indices"
        self.vertices = vertices
        self.indices = indices
        indexCount = builder.indices.count
    }

    /// 體長位置、背側半徑、腹側半徑、側面半徑。
    private nonisolated static let profile: [SIMD4<Float>] = [
        SIMD4(0.000, 0.004, 0.010, 0.012), SIMD4(0.020, 0.013, 0.036, 0.034), SIMD4(0.055, 0.022, 0.060, 0.052),
        SIMD4(0.110, 0.031, 0.081, 0.068), SIMD4(0.170, 0.042, 0.094, 0.079), SIMD4(0.225, 0.056, 0.102, 0.088),
        SIMD4(0.300, 0.066, 0.106, 0.096), SIMD4(0.400, 0.077, 0.102, 0.099), SIMD4(0.500, 0.081, 0.089, 0.093),
        SIMD4(0.600, 0.077, 0.070, 0.078), SIMD4(0.700, 0.061, 0.050, 0.056), SIMD4(0.800, 0.041, 0.034, 0.034),
        SIMD4(0.880, 0.028, 0.024, 0.020), SIMD4(0.950, 0.018, 0.017, 0.012), SIMD4(1.000, 0.010, 0.010, 0.010)
    ]

    /// 半徑（x 背、y 腹、z 側）；Catmull-Rom 內插。
    nonisolated static func radii(_ s: Float) -> SIMD3<Float> {
        var i = 0
        while i < profile.count - 2, profile[i + 1].x < s { i += 1 }
        let b = profile[i], c = profile[i + 1], a = profile[max(0, i - 1)], d = profile[min(profile.count - 1, i + 2)]
        let h = c.x - b.x, t = min(1, max(0, (s - b.x) / h))
        let mb = (c - a) / max(1e-4, c.x - a.x) * h, mc = (d - b) / max(1e-4, d.x - b.x) * h
        let t2 = t * t, t3 = t2 * t
        let v = b * (2 * t3 - 3 * t2 + 1) + mb * (t3 - 2 * t2 + t) + c * (-2 * t3 + 3 * t2) + mc * (t3 - t2)
        return SIMD3(max(0.002, v.y), max(0.002, v.z), max(0.002, v.w))
    }

    /// 嘴線的高度（以體長為單位）；與 MSL 的 `mouthLine` 相同。
    private nonisolated static func mouth(_ s: Float) -> Float { 0.002 - 0.10 * s - 6.5 * max(0, s - 0.17) * max(0, s - 0.17) }

    /// 身體表面上的點（x 是 s）。angle 0 是腹部中線，π 是背脊。
    private nonisolated static func surface(_ s: Float, _ angle: Float) -> SIMD3<Float> {
        let r = radii(s), c = -cos(angle), n = sin(angle)
        // 腹部的截面比橢圓飽滿。
        let full = c < 0 ? pow(abs(n), 0.86) * (n < 0 ? -1 : 1) : n
        var p = SIMD3(s, c < 0 ? c * r.y : c * r.x, full * r.z)
        // 上顎比下顎窄，嘴線是一道肩。
        let head = 1 - min(1, max(0, (s - 0.16) / 0.09)), above = min(1, max(0, (p.y - mouth(s)) / 0.006 + 0.5))
        p.z *= 1 + head * (0.05 - 0.17 * above)
        // 背脊後段有一道稜。
        let ridge = max(0, c) * max(0, c) * max(0, c)
        p.y += ridge * 0.006 * min(1, max(0, (s - 0.62) / 0.1)) * (1 - min(1, max(0, (s - 0.9) / 0.1)))
        return p
    }

    private struct Builder {
        var vertices: [Vertex] = []
        var indices: [UInt16] = []

        mutating func grid(_ rows: Int, _ columns: Int, _ make: (Int, Int) -> Vertex) {
            let base = vertices.count
            var row = 0
            while row <= rows {
                var column = 0
                while column <= columns { vertices.append(make(row, column)); column += 1 }
                row += 1
            }
            row = 0
            while row < rows {
                var column = 0
                while column < columns {
                    let a = UInt16(base + row * (columns + 1) + column), b = a + UInt16(columns + 1)
                    indices += [a, b, a + 1, a + 1, b, b + 1]
                    column += 1
                }
                row += 1
            }
        }

        mutating func addBody() {
            grid(84, 56) { row, column in
                let x = Float(row) / 84, s = 0.35 * x + 0.65 * x * x * (3 - 2 * x)
                let angle = (Float(column) / 56 * 2 - 1) * Float.pi, e: Float = 0.01
                let p = WhaleMesh.surface(s, angle)
                let along = WhaleMesh.surface(min(1, s + e), angle) - WhaleMesh.surface(max(0, s - e), angle)
                let around = WhaleMesh.surface(s, angle + 0.05) - WhaleMesh.surface(s, angle - 0.05)
                // s 往尾巴增加，局部 x 軸往頭，所以沿著身體的分量變號。
                var normal = cross(SIMD3(-along.x, along.y, along.z), around)
                let out = SIMD3<Float>(0, p.y, p.z)
                if dot(normal, out) < 0 { normal = -normal }
                let size = simd_length(normal)
                normal = size > 1e-9 ? normal / size : SIMD3(1, 0, 0)
                if row == 0 { normal = SIMD3(1, 0, 0) }
                return Vertex(place: SIMD4(p, Float(Part.body.rawValue)), normal: SIMD4(normal, 0),
                              detail: SIMD4(WhaleMesh.radii(s), abs(angle) / .pi))
            }
        }

        /// 閉合的薄翼：around 0…1 由後緣經上面到前緣、再由下面回來。
        private mutating func wing(_ part: Part, _ rows: Int, span: (Float) -> Float, edges: (Float) -> (back: Float, front: Float, thick: Float)) {
            grid(rows, 24) { row, column in
                let t = Float(row) / Float(rows), a = Float(column) / 24 * 2 * Float.pi
                let e = edges(t), middle = (e.back + e.front) / 2, half = (e.front - e.back) / 2, x = -cos(a)
                // 前緣圓、後緣薄。
                let foil = sin(a) * pow(max(0, (x + 1) / 2), 0.55) * (1.15 - 0.15 * x)
                let normal = simd_normalize(SIMD3(x * e.thick / max(0.004, half) * 1.2 + (x > 0.8 ? (x - 0.8) * 5 : 0), sin(a) + 1e-4, 0))
                return Vertex(place: SIMD4(middle + half * x, foil * e.thick, span(t), Float(part.rawValue)),
                              normal: SIMD4(normal, t), detail: SIMD4(x, half, 0, 0))
            }
        }

        mutating func addPectoral(_ part: Part) {
            wing(part, 60, span: { 0.31 * $0 }, edges: { t in
                let taper = pow(max(0, 1 - pow(t, 2.6)), 0.62), root = 1 - 0.32 * exp(-t * 9)
                let width = 0.036 * taper * root * (1 - 0.18 * t)
                // 前緣一顆顆的瘤，越往鰭尖越小越密。
                let knobs = abs(sin(pow(t, 1.15) * 10.5 * Float.pi)), bump = 0.0052 * (knobs * knobs - 0.35) * taper * min(1, t * 6)
                let sweep = -0.052 * t * t + 0.018 * sin(t * Float.pi)
                let scallop = 0.0022 * sin(t * 26) * taper
                return (sweep - width + scallop, sweep + width * 0.9 + bump, 0.0125 * (0.25 + 0.75 * taper) * (1 - 0.6 * t))
            })
        }

        mutating func addFluke() {
            wing(.fluke, 72, span: { 0.172 * ($0 * 2 - 1) }, edges: { t in
                let u = abs(t * 2 - 1), tip = pow(max(0, 1 - pow(u, 3.2)), 0.7)
                let front = 0.020 - 0.062 * pow(u, 1.35) - 0.030 * pow(u, 4)
                // 後緣：中央的缺口、兩側圓弧、細小的鋸齒。
                let notch = 0.026 * exp(-pow(u / 0.055, 2)), wave = 0.0030 * sin(u * 34) * tip
                let back = -0.052 - 0.020 * sin(min(1, u * 1.15) * Float.pi) - 0.034 * u * u + notch + wave
                let end: Float = -0.082
                return (end + (back - end) * tip, end + (front - end) * tip, 0.0095 * (0.12 + 0.88 * pow(max(0, 1 - u), 0.8)))
            })
        }

        mutating func addDorsal() {
            grid(10, 16) { row, column in
                let t = Float(row) / 10, a = Float(column) / 16 * 2 * Float.pi, x = -cos(a)
                let front = 0.612 + 0.055 * pow(t, 0.75), back = 0.692 + 0.004 * t - 0.020 * sin(t * Float.pi)
                let s = (front + back) / 2 - (back - front) / 2 * x * (1 - pow(t, 5))
                let base = WhaleMesh.radii(s).x - 0.006
                let normal = simd_normalize(SIMD3(x * 0.5, 0.25, sin(a) + 1e-4))
                return Vertex(place: SIMD4(s, base + 0.036 * t, sin(a) * 0.0075 * (1 - 0.85 * t), Float(Part.dorsal.rawValue)),
                              normal: SIMD4(normal, t), detail: SIMD4(x, 0.02, 0, 1))
            }
        }
    }
}
