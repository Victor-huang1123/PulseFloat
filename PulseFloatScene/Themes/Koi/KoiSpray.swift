import Foundation
import simd

/// 飛濺的水滴：拋出、落回水面，落點再推出一小圈漣漪。亂數由種子決定，不依賴系統。
struct KoiSpray {
    private struct Drop {
        var position: SIMD2<Float>
        var velocity: SIMD2<Float>
        var height: Float
        var rise: Float
        var size: Float
        var warm: Float
    }

    static let capacity = 150
    private static let gravity: Float = 250
    private var drops: [Drop] = []
    private var state: UInt32 = 0x9E37_79B9

    init() { drops.reserveCapacity(Self.capacity) }

    var isEmpty: Bool { drops.isEmpty }

    private mutating func random() -> Float {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Float(state >> 8) / 16_777_216
    }

    mutating func reseed(_ seed: Float) { state = UInt32(max(0, min(1, seed)) * 1_000_000) &* 2_654_435_761 | 1 }

    /// 由一點往四周濺開；power 決定高度與距離，warm 是金光的比例。
    mutating func burst(at p: SIMD2<Float>, count: Int, power: Float, size: Float, warm: Float = 0, drift: SIMD2<Float> = .zero, ring: Float = 2) {
        var index = 0
        while index < count, drops.count < Self.capacity {
            let angle = (Float(index) + random()) / Float(max(1, count)) * 2 * .pi, d = SIMD2(cos(angle), sin(angle))
            let push = power * (0.45 + 0.75 * random())
            drops.append(Drop(position: p + d * ring * (0.75 + 0.5 * random()), velocity: d * push * 0.62 + drift, height: 0.5, rise: push * (0.75 + 0.5 * random()),
                              size: size * (0.35 + 0.80 * random() * random()), warm: warm * random()))
            index += 1
        }
    }

    /// 前進一幀；落水的位置交給 land（位置、大小）。
    mutating func update(dt: Float, land: (SIMD2<Float>, Float) -> Void) {
        var index = 0
        while index < drops.count {
            drops[index].rise -= Self.gravity * dt
            drops[index].height += drops[index].rise * dt
            drops[index].position += drops[index].velocity * dt
            if drops[index].height <= 0 {
                land(drops[index].position, drops[index].size)
                drops.swapAt(index, drops.count - 1)
                drops.removeLast()
            } else {
                index += 1
            }
        }
    }

    mutating func clear() { drops.removeAll(keepingCapacity: true) }
    mutating func resize(ratio: Float) {
        var index = 0
        while index < drops.count {
            drops[index].position.x *= ratio
            index += 1
        }
    }

    /// 越高看起來越大；沿著飛行方向稍微拉長。
    func marks(water: SIMD3<Float>, gold: SIMD3<Float>, alpha: Float, into marks: inout [KoiMark]) {
        var index = 0
        while index < drops.count {
            let d = drops[index], lift = SIMD2<Float>(0, -d.height * 0.40)
            let moving = d.velocity + SIMD2(0, -d.rise * 0.40), speed = simd_length(moving)
            let grow = d.size * (1 + d.height * 0.010), along = speed > 1 ? moving / speed : SIMD2(1, 0)
            marks.append(KoiMark(at: d.position + lift, facing: along, size: SIMD2(grow * (1 + min(1.6, speed / 95)), grow), kind: .droplet,
                                 alpha: alpha * min(1, d.height / 2), tone: water + (gold - water) * d.warm))
            index += 1
        }
    }
}
