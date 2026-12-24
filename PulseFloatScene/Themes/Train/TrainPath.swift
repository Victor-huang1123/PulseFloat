import Foundation
import simd

/// 場景的尺寸：公尺，x 沿軌道往右（列車前進方向）、y 往上、z 朝觀看者；鋼軌頂面在 y = 0。
enum TrainWorld {
    /// 鏡頭在右前方看回去，機車在近處、車廂往左後方退遠。
    static let yaw: Float = 0.5585
    static let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw)), back = SIMD3<Float>(sin(yaw), 0, cos(yaw))
    static let distance: Float = 60, eyeHeight: Float = -1.5
    /// 停在橋上時車頭最前端的 x。
    static let nose: Float = 17
    static let water: Float = -4.3
    static let bay: Float = 5.2, bays = 20
    /// 里程每 840 個橋拱歸零一次；所有車輪的周長都整除它，歸零時輪子、噪聲與橋墩都不會跳。
    static let lap: Double = 5.2 * 840
    static let driverTurns = 732.0, bogieTurns = 1448.0, carTurns = 1511.0
    static let driver = Float(lap / (2 * .pi * driverTurns)), bogie = Float(lap / (2 * .pi * bogieTurns)), car = Float(lap / (2 * .pi * carTurns))

    static let cars = 5, windowsPerCar = 10, windows = 50
    static let tenderFront: Float = -10.65, carFront: Float = -15.5, carPitch: Float = 8.5
}

/// 列車走的 3D 曲線，以弧長為參數：s = 0 是平常車頭的位置，s < 0 是橋上的直線，s = `length` 又回到同一個位置。
struct TrainPath {
    struct Sample: BitwiseCopyable { var place, along, up: SIMD4<Float> }

    static let shared = TrainPath()
    static let step: Float = 0.5, lead: Float = 64
    private(set) var samples: [Sample] = []
    private(set) var length: Float = 0
    /// 穿過星環的弧長與位置。
    private(set) var ringArc: Float = 0

    /// 鏡頭座標（右、上、朝鏡頭）的控制點，原點在鏡頭正前方 60 m。
    static let ring = SIMD3<Float>(0.5, -1.0, 31)
    private static let sky: [SIMD3<Float>] = [
        // 右側一個直立的迴圈，翻過頂端往左後方飛去
        SIMD3(21.5, 3.4, 11.5), SIMD3(23.5, 10.0, 5.0), SIMD3(17.5, 15.5, -4.0), SIMD3(9.0, 13.0, -13.0),
        SIMD3(1.5, 6.0, -18.0), SIMD3(-6.0, 4.0, -17.0), SIMD3(-14.0, 7.0, -14.0),
        // 遠處水平繞一個彎，正面朝鏡頭衝過來
        SIMD3(-22.5, 10.5, -17.0), SIMD3(-28.0, 10.5, -27.0), SIMD3(-24.0, 7.5, -37.0), SIMD3(-14.0, 4.6, -36.0), SIMD3(-6.5, 2.6, -23.0),
        SIMD3(-2.5, 1.2, -6.0), SIMD3(-0.5, -0.3, 13.0), ring, SIMD3(3.2, -2.5, 40.5),
        // 貼著鏡頭由右往左橫掃過整個畫面，再從左上方遠遠地俯衝下去
        SIMD3(3.0, -3.4, 46.8), SIMD3(-4.0, -3.3, 49.4), SIMD3(-12.0, -1.6, 47), SIMD3(-16.5, 1.4, 39), SIMD3(-15.5, 4.4, 27),
        SIMD3(-13.0, 6.4, 13), SIMD3(-14.0, 6.9, -1), SIMD3(-20.0, 6.0, -14), SIMD3(-30.5, 3.9, -24.5), SIMD3(-42.0, 1.8, -32),
    ]

    private init() {
        func world(_ p: SIMD3<Float>) -> SIMD3<Float> { TrainWorld.right * p.x + SIMD3(0, p.y, 0) + TrainWorld.back * p.z }
        var points = [SIMD3<Float>(5, 0, 0), SIMD3(11, 0, 0), SIMD3(TrainWorld.nose, 0, 0), SIMD3(TrainWorld.nose + 6, 0.35, 0)]
        points += Self.sky.map(world)
        // 回到橋上：先貼著軌道方向，再一路直線到原來的位置。
        var x: Float = TrainWorld.nose - 66
        points.append(SIMD3(x - 6, 0.5, 0))
        while x < TrainWorld.nose + 13 { points.append(SIMD3(x, 0, 0)); x += 6 }

        // 均勻三次 B-spline：曲率連續，車廂的傾斜不會突然改變。
        var dense: [SIMD3<Float>] = [], segment = 1
        while segment + 3 < points.count {
            let p0 = points[segment], p1 = points[segment + 1], p2 = points[segment + 2], p3 = points[segment + 3]
            var k = 0
            while k < 96 {
                let t = Float(k) / 96, t2 = t * t, t3 = t2 * t
                let a = (1 - 3 * t + 3 * t2 - t3), b = 4 - 6 * t2 + 3 * t3, c = 1 + 3 * t + 3 * t2 - 3 * t3
                dense.append((p0 * a + p1 * b + p2 * c + p3 * t3) / 6)
                k += 1
            }
            segment += 1
        }
        var arcs: [Float] = [0], i = 1
        while i < dense.count { arcs.append(arcs[i - 1] + simd_distance(dense[i], dense[i - 1])); i += 1 }
        // 曲線的尾端多留了幾公尺；真正的終點是車頭回到原位的地方。
        var end = dense.count - 1
        while end > 0, dense[end].x > TrainWorld.nose || abs(dense[end].y) > 1e-4 { end -= 1 }
        let next = min(dense.count - 1, end + 1), gap = max(1e-5, dense[next].x - dense[end].x)
        length = arcs[end] + (arcs[next] - arcs[end]) * (TrainWorld.nose - dense[end].x) / gap

        let ring = world(Self.ring)
        var best = Float.infinity
        i = 0
        while i < dense.count {
            let d = simd_distance(dense[i], ring)
            if d < best { best = d; ringArc = arcs[i] }
            i += 1
        }

        let count = Int((length + 2 * Self.lead) / Self.step) + 2
        var places: [SIMD3<Float>] = [], cursor = 0
        i = 0
        while i < count {
            let s = Float(i) * Self.step - Self.lead
            if s <= 0 {
                places.append(SIMD3(TrainWorld.nose + s, 0, 0))
            } else if s >= length {
                places.append(SIMD3(TrainWorld.nose + s - length, 0, 0))
            } else {
                while cursor + 2 < arcs.count, arcs[cursor + 1] < s { cursor += 1 }
                let u = (s - arcs[cursor]) / max(1e-6, arcs[cursor + 1] - arcs[cursor])
                places.append(simd_mix(dense[cursor], dense[cursor + 1], SIMD3(repeating: u)))
            }
            i += 1
        }
        solveFrames(places)
    }

    /// 傾斜跟著向心力：轉得越急車頂越朝彎的內側；前後各取幾公尺平均，直線上完全直立。
    private mutating func solveFrames(_ places: [SIMD3<Float>]) {
        let count = places.count
        func at(_ i: Int) -> SIMD3<Float> { places[min(count - 1, max(0, i))] }
        var lean: [SIMD3<Float>] = [], i = 0
        while i < count {
            let bend = (at(i + 4) - 2 * at(i) + at(i - 4)) / (16 * Self.step * Self.step)
            let s = Float(i) * Self.step - Self.lead
            let flat = min(simd_smoothstep(8, 20, s), 1 - simd_smoothstep(length - 80, length - 68, s))
            // 貼著鏡頭掠過的那一段少傾一點，看到的才是一整排車窗，而不是車底。
            let near = simd_smoothstep(ringArc, ringArc + 12, s) * (1 - simd_smoothstep(ringArc + 34, ringArc + 50, s))
            lean.append(bend * flat * (1 - 0.80 * near))
            i += 1
        }
        i = 0
        while i < count {
            var sum = SIMD3<Float>.zero, k = -14
            while k <= 14 { sum += lean[min(count - 1, max(0, i + k))]; k += 1 }
            let along = simd_normalize(at(i + 1) - at(i - 1))
            var up = SIMD3<Float>(0, 0.075, 0) + sum / 29
            up = simd_normalize(up - along * simd_dot(up, along))
            samples.append(Sample(place: SIMD4(places[i], 1), along: SIMD4(along, 0), up: SIMD4(up, 0)))
            i += 1
        }
    }

    func sample(_ s: Float) -> (place: SIMD3<Float>, along: SIMD3<Float>, up: SIMD3<Float>) {
        let x = min(Float(samples.count - 2), max(0, (s + Self.lead) / Self.step)), i = Int(x), u = SIMD4<Float>(repeating: x - Float(i))
        let a = samples[i], b = samples[i + 1]
        func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }
        return (xyz(simd_mix(a.place, b.place, u)), xyz(simd_mix(a.along, b.along, u)), xyz(simd_mix(a.up, b.up, u)))
    }

    /// 車頭位於 s、前後支點在車頭後方 front、rear（負值）的一節車；直線上就是單純的平移。
    func pose(_ s: Float, front: Float, rear: Float) -> TrainPose {
        let a = sample(s + front), b = sample(s + rear)
        let x = simd_normalize(a.place - b.place), lean = a.up + b.up
        let y = simd_normalize(lean - x * simd_dot(lean, x))
        return TrainPose(x: x, y: y, z: simd_cross(x, y), origin: a.place - x * front)
    }
}

/// 剛體的位置與方向。
struct TrainPose {
    var x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1), origin = SIMD3<Float>.zero

    func point(_ p: SIMD3<Float>) -> SIMD3<Float> { origin + x * p.x + y * p.y + z * p.z }

    /// 掛在這節車上的零件：平移 offset，再繞 z 軸轉 angle（逆時針）。
    func part(_ offset: SIMD3<Float>, angle: Float) -> TrainPose {
        let c = cos(angle), s = sin(angle)
        return TrainPose(x: x * c + y * s, y: y * c - x * s, z: z, origin: point(offset))
    }

    func instance(_ info: SIMD4<Float>) -> TrainInstance {
        TrainInstance(row0: SIMD4(x.x, y.x, z.x, origin.x), row1: SIMD4(x.y, y.y, z.y, origin.y), row2: SIMD4(x.z, y.z, z.z, origin.z), info: info)
    }
}

/// 與 MSL 的 `TrainInstance` 逐位元相同。info：x 車窗的第一個編號、y 物件自己的光、z 亂數、w 在橋上的程度。
struct TrainInstance: BitwiseCopyable {
    var row0, row1, row2, info: SIMD4<Float>
}
