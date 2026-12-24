import PulseFloatCore
import simd

/// 所有網格與每一幀的擺放：機車、連桿、車廂、橋。同一種網格的實例相鄰，一次畫完。
@MainActor
struct TrainRig {
    enum Part: Int, CaseIterable { case bay, signal, body, driver, bogie, coupling, connecting, piston, tender, axle, bellows, carriage }
    struct Range { var first = 0, count = 0 }

    static let shared = TrainRig()
    let mesh: TrainMesh
    let ranges: [Range]

    private init() {
        var all = TrainMesh(), ranges: [Range] = []
        for part in Part.allCases {
            let made: TrainMesh = switch part {
            case .bay: TrainStock.bay()
            case .signal: TrainStock.signal()
            case .body: TrainEngine.body()
            case .driver: TrainEngine.wheel(radius: TrainWorld.driver, spokes: 14, weighted: true)
            case .bogie: TrainStock.axle(radius: TrainWorld.bogie, paint: .red)
            case .coupling: TrainEngine.link([0, 2, 4], half: 0.075, depth: 0.04)
            case .connecting: TrainEngine.link([0, TrainEngine.rod], half: 0.085, depth: 0.035)
            case .piston: TrainEngine.piston()
            case .tender: TrainStock.tender()
            case .axle: TrainStock.axle(radius: TrainWorld.car, paint: .iron)
            case .bellows: TrainStock.bellows()
            case .carriage: TrainStock.carriage()
            }
            ranges.append(Range(first: all.indices.count, count: made.indices.count))
            all.append(made)
        }
        mesh = all
        self.ranges = ranges
    }

    /// 這一幀的列車：車頭弧長與各節車的姿勢。
    struct Consist {
        var head: Float = 0
        var engine = TrainPose()
        var tender = TrainPose()
        var cars = [TrainPose](repeating: TrainPose(), count: TrainWorld.cars)
        var presence = [Float](repeating: 1, count: TrainWorld.cars)

        /// 飛行中的車不照亮橋與水面。
        static func presence(_ p: TrainPose) -> Float { exp(-(p.origin.y * p.origin.y + p.origin.z * p.origin.z) / 5) * max(0, p.y.y) }

        mutating func place(_ beat: BeatField, amount: Float) {
            let path = TrainPath.shared
            head = beat.drop.strength > 0 ? TrainDrop.arc(beat.drop.age) : 0
            func shunt(_ k: Int) -> Float { TrainMotion.shunt(beat, vehicle: k, amount: amount) }
            engine = path.pose(head + shunt(0), front: TrainEngine.bogies[0], rear: TrainEngine.drivers[2])
            let t = TrainWorld.tenderFront + shunt(1) + head
            tender = path.pose(t, front: TrainStock.tenderAxles[0], rear: TrainStock.tenderAxles[2])
            var j = 0
            while j < TrainWorld.cars {
                let s = head + TrainWorld.carFront - TrainWorld.carPitch * Float(j) + shunt(j + 2)
                cars[j] = path.pose(s, front: TrainStock.carAxles[0] - 0.6, rear: TrainStock.carAxles[3] + 0.6)
                presence[TrainWorld.cars - 1 - j] = Self.presence(cars[j])
                j += 1
            }
        }
    }

    func fill(_ out: inout [TrainInstance], starts: inout [Range], consist: Consist, motion: TrainMotion) {
        out.removeAll(keepingCapacity: true)
        var part = 0
        while part < Part.allCases.count {
            let first = out.count
            append(Part.allCases[part], to: &out, consist: consist, motion: motion)
            // 風擋的每一個實例後面還跟著它另一端的車。
            starts[part] = Range(first: first, count: (out.count - first) / (Part.allCases[part] == .bellows ? 2 : 1))
            part += 1
        }
    }

    private func append(_ part: Part, to out: inout [TrainInstance], consist: Consist, motion: TrainMotion) {
        typealias E = TrainEngine
        let r = TrainWorld.driver, angle = motion.crankAngle, engine = consist.engine, here = TrainRig.Consist.presence(engine)
        let bay = Double(TrainWorld.bay), first = (motion.travel / bay).rounded(.down), slide = Float(motion.travel - first * bay)
        /// 左右兩側的動輪組：右側的曲柄領先 90 度。
        func sides(_ place: (TrainPose, Float) -> TrainPose) {
            out.append(place(engine, angle).instance(SIMD4(0, 0, 0, here)))
            let turned = TrainPose(x: -engine.x, y: engine.y, z: -engine.z, origin: engine.origin)
            out.append(place(turned, .pi / 2 - angle).instance(SIMD4(0, 0, 0, here)))
        }
        /// 轉向後的 x 相反。
        func flip(_ pose: TrainPose, _ x: Float) -> Float { simd_dot(pose.x, engine.x) > 0 ? x : -x }
        switch part {
        case .bay:
            var k = 0
            while k < TrainWorld.bays {
                let number = (Int(first) + k) % 840, seed = Float((number * 137) % 840) / 840
                out.append(TrainInstance(row0: SIMD4(1, 0, 0, -68 + Float(k) * TrainWorld.bay - slide), row1: SIMD4(0, 1, 0, 0), row2: SIMD4(0, 0, 1, 0), info: SIMD4(0, 0, seed, 1)))
                k += 1
            }
        case .signal:
            var k = 0
            while k < TrainWorld.bays {
                if (Int(first) + k) % 4 == 0 {
                    out.append(TrainInstance(row0: SIMD4(1, 0, 0, -68 + Float(k) * TrainWorld.bay - slide), row1: SIMD4(0, 1, 0, 0), row2: SIMD4(0, 0, 1, 2.12), info: SIMD4(0, 1, 0, 1)))
                }
                k += 1
            }
        case .body: out.append(engine.instance(SIMD4(0, 0, 0, here)))
        case .driver:
            var k = 0
            while k < E.drivers.count { sides { $0.part(SIMD3(flip($0, E.drivers[k]), r, 0.76), angle: $1) }; k += 1 }
        case .bogie:
            for x in E.bogies { out.append(engine.part(SIMD3(x, TrainWorld.bogie, 0), angle: motion.bogieAngle).instance(SIMD4(0, 0, 0, here))) }
        case .coupling:
            // 右側翻轉後，最前面的動輪在它的左端。
            sides { pose, a in
                let left = simd_dot(pose.x, engine.x) > 0 ? E.drivers[2] : -E.drivers[0]
                return pose.part(SIMD3(left + E.crank * cos(a), r + E.crank * sin(a), 1.00), angle: 0)
            }
        case .connecting:
            sides { pose, a in
                let near = simd_dot(pose.x, engine.x) > 0, pin = SIMD3(flip(pose, E.drivers[1]) + E.crank * cos(a), r + E.crank * sin(a), 1.12)
                let rise = asin(E.crank * sin(a) / E.rod)
                return pose.part(pin, angle: near ? -rise : .pi + rise)
            }
        case .piston:
            sides { pose, a in
                let near = simd_dot(pose.x, engine.x) > 0
                // 翻轉的一側角度也鏡射，兩側都用同一個曲柄滑塊公式。
                let x = E.crosshead(near ? a : .pi - a)
                return pose.part(SIMD3(flip(pose, x), r, 1.10), angle: near ? 0 : .pi)
            }
        case .tender: out.append(consist.tender.instance(SIMD4(0, 0, 0, here)))
        case .axle:
            for x in TrainStock.tenderAxles { out.append(consist.tender.part(SIMD3(x, TrainWorld.car, 0), angle: motion.carAngle).instance(SIMD4(0, 0, 0, here))) }
            var j = 0
            while j < TrainWorld.cars {
                for x in TrainStock.carAxles { out.append(consist.cars[j].part(SIMD3(x, TrainWorld.car, 0), angle: motion.carAngle).instance(SIMD4(0, 0, 0, 1))) }
                j += 1
            }
        case .bellows:
            // 前半是前一節車、後半是後一節車；頂點著色器把風擋撐在兩個端面之間。
            let gaps = TrainWorld.cars - 1
            var k = 0
            while k < gaps * 2 {
                out.append(consist.cars[k < gaps ? k : k - gaps + 1].instance(SIMD4(Float(gaps), 0, 0, 1)))
                k += 1
            }
        case .carriage:
            var j = 0
            while j < TrainWorld.cars {
                let order = TrainWorld.cars - 1 - j
                out.append(consist.cars[j].instance(SIMD4(Float(order * TrainWorld.windowsPerCar), 0, Float(j) * 0.19, consist.presence[order])))
                j += 1
            }
        }
    }
}
