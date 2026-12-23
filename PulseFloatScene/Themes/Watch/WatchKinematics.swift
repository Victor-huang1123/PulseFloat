import Foundation

/// 錶芯的運動學：每根軸的位置由節圓半徑決定，角度由齒數比與嚙合相位解出，齒一定落在對面的齒槽裡。
/// 座標：x 向右、y 向上，視窗高度約 10 單位。
enum WatchKinematics {
    /// 一個漸開線齒輪。
    struct Gear: Equatable {
        let teeth: Int
        let module: Double
        var pitchRadius: Double { Double(teeth) * module / 2 }
        var tipRadius: Double { pitchRadius + module * 0.92 }
        var rootRadius: Double { pitchRadius - module * 1.18 }
    }

    /// driver（軸 from）推動 driven（軸 to）；direction 是由 from 指向 to 的角度。
    struct Mesh {
        let from: Arbor, to: Arbor
        let driver: Gear, driven: Gear
        let direction: Double
        var distance: Double { driver.pitchRadius + driven.pitchRadius }

        /// 主動輪轉到 angle 時從動輪的角度：連心線上，一邊是齒、另一邊必須是齒槽。
        func drivenAngle(_ angle: Double) -> Double {
            direction + .pi - .pi / Double(driven.teeth) + (direction - angle) * Double(driver.teeth) / Double(driven.teeth)
        }

        /// `drivenAngle` 的反函數。
        func driverAngle(_ angle: Double) -> Double {
            direction + (direction + .pi - .pi / Double(driven.teeth) - angle) * Double(driven.teeth) / Double(driver.teeth)
        }
    }

    enum Arbor: Int, CaseIterable {
        case barrel, center, third, fourth, escape, minute, seconds, ratchet, crown, pallet, balance
    }

    // 每一根軸上的大輪（主動）與小齒輪（從動）；同一次嚙合的模數相同。
    static let barrelWheel = Gear(teeth: 76, module: 0.09)
    static let centerPinion = Gear(teeth: 33, module: 0.09), centerWheel = Gear(teeth: 68, module: 0.0795)
    static let thirdPinion = Gear(teeth: 31, module: 0.0795), thirdWheel = Gear(teeth: 64, module: 0.0735)
    static let fourthPinion = Gear(teeth: 28, module: 0.0735), fourthWheel = Gear(teeth: 58, module: 0.069)
    static let escapePinion = Gear(teeth: 23, module: 0.069)
    static let minuteWheel = Gear(teeth: 28, module: 0.0795), secondsWheel = Gear(teeth: 28, module: 0.069)
    static let ratchetWheel = Gear(teeth: 32, module: 0.084), crownWheel = Gear(teeth: 21, module: 0.084)

    static let escapeTeeth = 15
    static let escapeRadius = 1.36
    static let balanceRadius = 2.72

    /// 由發條盒到擒縱輪的走時輪系。
    static let train: [Mesh] = [
        Mesh(from: .barrel, to: .center, driver: barrelWheel, driven: centerPinion, direction: -0.245),
        Mesh(from: .center, to: .third, driver: centerWheel, driven: thirdPinion, direction: 0.49),
        Mesh(from: .third, to: .fourth, driver: thirdWheel, driven: fourthPinion, direction: -0.47),
        Mesh(from: .fourth, to: .escape, driver: fourthWheel, driven: escapePinion, direction: 0.56)
    ]
    /// 由輪系帶動的側輪。
    static let branches: [Mesh] = [
        Mesh(from: .center, to: .minute, driver: centerWheel, driven: minuteWheel, direction: 1.37),
        Mesh(from: .fourth, to: .seconds, driver: fourthWheel, driven: secondsWheel, direction: -0.70)
    ]
    /// 上鏈用的棘輪與小鋼輪：只有發條上緊時才轉。
    static let winding = Mesh(from: .ratchet, to: .crown, driver: ratchetWheel, driven: crownWheel, direction: 1.08)

    static let barrelCenter = SIMD2(-8.1, 0.30)
    static let balanceCenter = SIMD2(9.02, 0.18)

    /// 每根軸的位置（依 `Arbor.rawValue`）。
    static let centers: [SIMD2<Double>] = {
        var at = [SIMD2<Double>](repeating: barrelCenter, count: Arbor.allCases.count)
        for mesh in train + branches + [winding] {
            at[mesh.to.rawValue] = at[mesh.from.rawValue] + SIMD2(cos(mesh.direction), sin(mesh.direction)) * mesh.distance
        }
        at[Arbor.pallet.rawValue] = at[Arbor.escape.rawValue] + SIMD2(cos(escapeLine), sin(escapeLine)) * palletDistance
        at[Arbor.balance.rawValue] = balanceCenter
        return at
    }()

    static func center(_ arbor: Arbor) -> SIMD2<Double> { centers[arbor.rawValue] }

    /// 擒縱輪軸指向擺輪軸的角度；擒縱叉的軸也在這條線上。
    static let escapeLine: Double = {
        var p = barrelCenter
        for mesh in train { p += SIMD2(cos(mesh.direction), sin(mesh.direction)) * mesh.distance }
        let d = balanceCenter - p
        return atan2(d.y, d.x)
    }()
    /// 叉瓦跨 2.5 齒，夾角 60°：叉軸離擒縱輪 R / cos 30°。
    static let palletDistance = escapeRadius / cos(.pi / 6) * 1.02

    /// 擒縱走了 steps 齒（一次放開是半齒）時，每根軸的角度寫進 angles；winding 是棘輪上緊的弧度。
    static func solve(steps: Double, winding wound: Double, balance: Double, into angles: inout [Double]) {
        let escape = escapeLine + .pi / 6 - steps * 2 * .pi / Double(escapeTeeth)
        angles[Arbor.escape.rawValue] = escape
        var angle = escape, i = train.count - 1
        while i >= 0 {
            angle = train[i].driverAngle(angle)
            angles[train[i].from.rawValue] = angle
            i -= 1
        }
        i = 0
        while i < branches.count {
            angles[branches[i].to.rawValue] = branches[i].drivenAngle(angles[branches[i].from.rawValue])
            i += 1
        }
        angles[Arbor.ratchet.rawValue] = -wound
        angles[Arbor.crown.rawValue] = winding.drivenAngle(-wound)
        angles[Arbor.pallet.rawValue] = escapeLine + forkSwing(steps)
        angles[Arbor.balance.rawValue] = balance
    }

    /// 擒縱叉每半齒換一邊：整齒時進瓦鎖住、半齒時出瓦鎖住。
    static func forkSwing(_ steps: Double) -> Double { 0.13 * tanh(3.2 * cos(2 * .pi * steps)) }
}
