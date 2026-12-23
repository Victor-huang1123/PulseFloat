import Foundation
import simd

/// ∞ 緞帶的靜態幾何：240 片鰭片的座標框、單片鰭片的網格，以及讓雕塑永遠留在視窗裡的取景計算。
enum MobiusGeometry {
    static let finCount = 240
    /// 相機距離（模型單位）；越小透視越強。
    static let cameraDistance: Float = 2.8
    /// 鰭片半長：靜止值與任何情況下的上限。取景以上限計算，所以再大聲也不會被視窗切掉。
    static let restLength: Float = 0.088
    static let maxLength: Float = 0.225
    /// 靠近／遠離觀者的最大位移。
    static let maxLift: Float = 0.11
    static let pitch: Float = 0.38
    static let yawRange: Float = 0.27
    static let pitchRange: Float = 0.05
    /// 假想地面的高度，接觸陰影落在這裡。
    static let groundY: Float = -0.60

    /// 與 MSL 的 `FinFrame` 逐位元相同。
    struct Frame: BitwiseCopyable {
        /// xyz 位置、w 沿緞帶的弧長比例 0...1。
        var position: SIMD4<Float>
        /// xyz 鰭片長軸（帶半圈扭轉）、w 頻率位置 0...1。
        var width: SIMD4<Float>
        /// xyz 鰭片短軸、w 與相鄰鰭片的間距。
        var normal: SIMD4<Float>
        /// xyz 曲率向量（指向曲率中心）。
        var curvature: SIMD4<Float>
        /// xyz 不扭轉的平面內法線：繞一圈會接回自己，位移與傾倒用它才不會在接縫跳動。
        var binormal: SIMD4<Float>
        /// xyz 不扭轉、朝向觀者的法線。
        var lift: SIMD4<Float>
    }

    /// 與 MSL 的 `FinVertex` 逐位元相同。
    struct Vertex: BitwiseCopyable {
        /// x 端點（−1、0、1）、y 端帽沿長軸的偏移、z 沿短軸的偏移、w 厚度方向 −1...1。
        var shape: SIMD4<Float>
        /// 區域法線（長軸、短軸、厚度）與倒角內縮量 0／1。
        var normal: SIMD4<Float>
    }

    struct Mesh {
        var vertices: [Vertex]
        var indices: [UInt16]
    }

    /// 畫面上的縮放與置中（NDC）。
    struct Fit: Equatable {
        /// 模型 1 單位的像素數。
        var scale: Float
        /// 投影中心（px，y 向下）。
        var center: SIMD2<Float>
    }

    /// 頻率位置：交叉點（u = 0、0.5）是中頻，u = 0.25 最低頻（左圈最外側），u = 0.75 最高頻（右圈最外側）。
    static func frequencyPosition(_ u: Float) -> Float {
        let x = u - u.rounded(.down)
        return x < 0.5 ? 0.5 - 0.5 * sin(.pi * x / 0.5) : 0.5 + 0.5 * sin(.pi * (x - 0.5) / 0.5)
    }

    static func frames() -> [Frame] {
        func curve(_ t: Double) -> SIMD3<Double> {
            let s = sin(t), c = cos(t), d = 1 + s * s
            return SIMD3(1.24 * c / d, s * c / d, 0.27 * s)
        }
        // 弧長參數化：鰭片等距，曲率大的兩端才不會擠在一起。
        let samples = 4096
        var lengths = [0.0]
        lengths.reserveCapacity(samples + 1)
        var previous = curve(.pi / 2), total = 0.0
        var i = 1
        while i <= samples {
            let p = curve(.pi / 2 + 2 * .pi * Double(i) / Double(samples))
            total += simd_length(p - previous)
            lengths.append(total)
            previous = p
            i += 1
        }
        func parameter(_ u: Double) -> Double {
            let target = (u - u.rounded(.down)) * total
            var low = 0, high = samples
            while high - low > 1 { let mid = (low + high) / 2; if lengths[mid] <= target { low = mid } else { high = mid } }
            let span = max(1e-12, lengths[high] - lengths[low])
            return .pi / 2 + 2 * .pi * (Double(low) + (target - lengths[low]) / span) / Double(samples)
        }
        func tangent(_ u: Double) -> SIMD3<Double> {
            let t = parameter(u)
            return simd_normalize(curve(t + 1e-3) - curve(t - 1e-3))
        }
        var frames: [Frame] = []
        frames.reserveCapacity(finCount)
        let step = 1 / Double(finCount)
        i = 0
        while i < finCount {
            let u = Double(i) * step
            let t = tangent(u)
            let b = simd_normalize(SIMD3(t.y, -t.x, 0)), n0 = simd_cross(b, t)
            let twist = u * .pi + 0.35 * sin(u * 4 * .pi)
            let w = b * cos(twist) + n0 * sin(twist), n = simd_cross(t, w)
            let k = (tangent(u + step) - tangent(u - step)) / (2 * step * total)
            func pack(_ v: SIMD3<Double>, _ extra: Double) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(extra)) }
            frames.append(Frame(position: pack(curve(parameter(u)), u), width: pack(w, Double(frequencyPosition(Float(u)))),
                                normal: pack(n, total * step), curvature: pack(k, 0), binormal: pack(b, 0), lift: pack(n0, 0)))
            i += 1
        }
        return frames
    }

    /// 一片鰭片：圓頭、中段略寬的薄板，四圈頂點讓倒角的法線平滑過渡（邊緣才會接住光）。
    static func finMesh() -> Mesh {
        var outline: [(end: Float, cap: Float, side: Float)] = []
        let steps = 7
        var i = 0
        while i <= steps {
            let a = -Float.pi / 2 + .pi * Float(i) / Float(steps)
            outline.append((1, cos(a), sin(a)))
            i += 1
        }
        outline.append((0, 0, 1))
        i = 0
        while i <= steps {
            let a = Float.pi / 2 + .pi * Float(i) / Float(steps)
            outline.append((-1, cos(a), sin(a)))
            i += 1
        }
        outline.append((0, 0, -1))
        let count = outline.count
        var vertices: [Vertex] = []
        for (thickness, inset, facing) in [(Float(-1), Float(1), Float(-1)), (-0.62, 0, 0), (0.62, 0, 0), (1, 1, 1)] {
            for point in outline {
                let radial = SIMD2<Float>(point.end == 0 ? 0 : point.cap, point.side)
                let n = facing == 0 ? SIMD3(radial.x, radial.y, 0) : SIMD3(0, 0, facing)
                vertices.append(Vertex(shape: SIMD4(point.end, point.cap, point.side, thickness), normal: SIMD4(n, inset)))
            }
        }
        var indices: [UInt16] = []
        func triangle(_ a: Int, _ b: Int, _ c: Int) { indices.append(UInt16(a)); indices.append(UInt16(b)); indices.append(UInt16(c)) }
        var ring = 0
        while ring < 3 {
            var j = 0
            while j < count {
                let a = ring * count + j, b = ring * count + (j + 1) % count
                triangle(a, b, b + count)
                triangle(a, b + count, a + count)
                j += 1
            }
            ring += 1
        }
        i = 1
        while i < count - 1 {
            triangle(0, i, i + 1)
            triangle(3 * count, 3 * count + i, 3 * count + i + 1)
            i += 1
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// 觀看方向的三個基底（右、上、朝向觀者）。
    static func basis(yaw: Float, pitch: Float) -> (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        return (SIMD3(cy, 0, sy), SIMD3(sy * sp, cp, -cy * sp), SIMD3(-sy * cp, sp, cy * cp))
    }

    /// 讓每片鰭片在最長、鏡頭擺到最極端時都落在 insets 內的縮放與置中。
    static func fit(_ frames: [Frame], size: SIMD2<Float>, insets: (x: Float, top: Float, bottom: Float)) -> Fit {
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for yaw in [-yawRange, 0, yawRange] {
            for tilt in [pitch - pitchRange, pitch + pitchRange] {
                let view = basis(yaw: yaw, pitch: tilt)
                var i = 0
                while i < frames.count {
                    let p = frames[i].position.xyz + frames[i].lift.xyz * maxLift * 0.6
                    for sign in [Float(-1), 1] {
                        let tip = p + frames[i].width.xyz * (sign * maxLength)
                        let w = 1 - simd_dot(tip, view.forward) / cameraDistance
                        let q = SIMD2(simd_dot(tip, view.right), -simd_dot(tip, view.up)) / max(0.2, w)
                        low = simd_min(low, q)
                        high = simd_max(high, q)
                    }
                    i += 1
                }
            }
        }
        let room = SIMD2(max(1, size.x - 2 * insets.x), max(1, size.y - insets.top - insets.bottom))
        let extent = high - low
        let scale = min(room.x / max(0.1, extent.x), room.y / max(0.1, extent.y))
        let middle = SIMD2(size.x / 2, insets.top + room.y / 2)
        return Fit(scale: scale, center: middle - (low + high) / 2 * scale)
    }
}

extension SIMD4<Float> {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
