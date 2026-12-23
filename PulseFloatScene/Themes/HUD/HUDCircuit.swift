import PulseFloatCore
import simd

/// 儀表的版面（pt）。
struct HUDLayout: Equatable {
    var size = SIMD2<Float>(0, 0)
    /// 沒有文字、儀表與外框電路的精簡版。
    var isCompact = true
    var x0: Float = 0, x1: Float = 1, top: Float = 0, base: Float = 1
    var gauge = SIMD2<Float>(0, 0)
    var gaugeRadius: Float = 0
    var showsPeak = false, showsTitle = false

    /// 張力時外框的縮放、標題往右與整排讀數往下的位移；平常是 1、0、0。
    private(set) var frameScale = SIMD2<Float>(1, 1), titleShift: Float = 0, headerShift: Float = 0

    init() {}

    init(size: SIMD2<Float>) {
        self.size = size
        isCompact = size.x < 300 || size.y < 110
        if isCompact {
            x0 = size.x * 0.05
            x1 = size.x * 0.95
            top = size.y * 0.12
            base = size.y * 0.86
        } else {
            x0 = 30
            x1 = size.x - 30
            top = 36
            base = size.y - 29
            gaugeRadius = min(16, max(10.5, size.y * 0.072))
            gauge = SIMD2(size.x - 15 - gaugeRadius - 4, 15 + gaugeRadius)
            showsPeak = size.x >= 370
            showsTitle = size.x >= 320
        }
    }

    /// 張力 k（0...1）時的版面：主圖收窄、外框往中央鎖進來。
    func locked(_ k: Float) -> HUDLayout {
        var made = self
        let middle = (x0 + x1) / 2, half = (x1 - x0) / 2 * (1 - 0.5 * k)
        made.x0 = middle - half
        made.x1 = middle + half
        guard !isCompact else { return made }
        made.frameScale = SIMD2(1 - 0.14 * k, 1 - 0.085 * k)
        made.titleShift = (made.framed(SIMD2(23, 0)).x - 23)
        made.headerShift = 5 * k + size.y * 0.5 * 0.085 * k
        made.gauge = SIMD2(made.framed(gauge).x, gauge.y + made.headerShift)
        made.top += 6 * k
        made.base -= size.y * 0.5 * 0.06 * k
        return made
    }

    /// 外框上的點縮放之後的位置。
    func framed(_ point: SIMD2<Float>) -> SIMD2<Float> { size / 2 + (point - size / 2) * frameScale }
}

/// 外框的電路走線、節點與光包。大鼓從左下（低頻端）的樞紐送出兩個光包，沿上、下匯流排跑到儀表與右側；
/// 高頻起音從右側端點送出細小的光包往回跑。光包經過節點時把它點亮。
struct HUDCircuit {
    struct Node {
        var distance: Float
        var position: SIMD2<Float>
        /// 0...1，被光包點亮後衰減。
        var light: Float = 0
        /// 點亮時的漣漪進度（秒）；負值表示沒有。
        var ripple: Float = -1
    }

    struct Trace {
        var points: [SIMD2<Float>]
        var cumulative: [Float]
        var nodes: [Node]
        var length: Float { cumulative.last ?? 0 }
    }

    struct Packet {
        var trace: Int
        var age: Float = 0
        var duration: Float
        var strength: Float
        var isReversed: Bool
        var isKick: Bool
        var position: Float = 0
    }

    private(set) var traces: [Trace] = []
    private(set) var packets: [Packet] = []
    /// 這一幀有大鼓的光包抵達儀表。
    private(set) var arrival: Float = 0

    var isSettled: Bool { packets.isEmpty && traces.allSatisfy { $0.nodes.allSatisfy { $0.light == 0 && $0.ripple < 0 } } }

    mutating func rebuild(_ layout: HUDLayout, titleEnd: Float, readoutStart: Float) {
        packets.removeAll()
        traces.removeAll()
        guard !layout.isCompact else { return }
        let w = layout.size.x, h = layout.size.y, left: Float = 11, inner: Float = 17, right = w - 11, innerRight = w - 17
        let topY: Float = 8.5, bottomY = h - 8.5
        func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x, y) }
        var upper = [p(left, h - 15), p(left, h * 0.60), p(inner, h * 0.60 - 6), p(inner, h * 0.34), p(left, h * 0.34 - 6), p(left, 15), p(left + 6.5, topY)]
        // 標題與讀數之間往下凹一段；空間不夠就直直過去。
        if readoutStart - titleEnd > 70 {
            upper += [p(titleEnd + 14, topY), p(titleEnd + 20, topY + 6), p(readoutStart - 20, topY + 6), p(readoutStart - 14, topY)]
        }
        upper += [p(layout.gauge.x - 6, topY), p(layout.gauge.x, topY + 5)]
        let lower = [p(left, h - 15), p(left + 6.5, bottomY), p(w * 0.40, bottomY), p(w * 0.40 + 5, bottomY - 5), p(w * 0.60, bottomY - 5),
                     p(w * 0.60 + 5, bottomY), p(right - 6.5, bottomY), p(right, h - 15), p(right, h * 0.68), p(innerRight, h * 0.68 - 6), p(innerRight, h * 0.42)]
        traces = [Self.trace(upper, nodes: [0.17, 0.33, 0.56, 0.76, 1]), Self.trace(lower, nodes: [0, 0.16, 0.34, 0.51, 0.70, 0.85, 1])]
    }

    private static func trace(_ points: [SIMD2<Float>], nodes: [Float]) -> Trace {
        var cumulative: [Float] = [0], total: Float = 0
        var i = 1
        while i < points.count { total += simd_distance(points[i], points[i - 1]); cumulative.append(total); i += 1 }
        var made = Trace(points: points, cumulative: cumulative, nodes: [])
        made.nodes = nodes.map { Node(distance: $0 * total, position: point(made, $0 * total)) }
        return made
    }

    /// 走線上距離起點 distance 的位置。
    static func point(_ trace: Trace, _ distance: Float) -> SIMD2<Float> {
        var i = 1
        while i < trace.points.count {
            if distance <= trace.cumulative[i] || i == trace.points.count - 1 {
                let length = max(1e-4, trace.cumulative[i] - trace.cumulative[i - 1])
                return simd_mix(trace.points[i - 1], trace.points[i], SIMD2(repeating: min(1, max(0, (distance - trace.cumulative[i - 1]) / length))))
            }
            i += 1
        }
        return trace.points.first ?? .zero
    }

    mutating func update(_ beat: BeatField) {
        let dt = beat.dt
        arrival = 0
        var t = 0
        while t < traces.count {
            var n = 0
            while n < traces[t].nodes.count {
                traces[t].nodes[n].light = approach(traces[t].nodes[n].light, 0, dt: dt, attack: 0, release: 0.26, snap: 4e-3)
                if traces[t].nodes[n].ripple >= 0 {
                    traces[t].nodes[n].ripple += dt
                    if traces[t].nodes[n].ripple > 0.45 { traces[t].nodes[n].ripple = -1 }
                }
                n += 1
            }
            t += 1
        }
        var i = 0
        while i < packets.count {
            var packet = packets[i]
            packet.age += dt
            let length = traces[packet.trace].length, progress = min(1, packet.age / packet.duration)
            // 出發快、抵達前減速。
            let travelled = (1 - pow(1 - progress, 1.55)) * length, before = packet.position
            packet.position = travelled
            light(packet, from: before, to: travelled, length: length)
            packets[i] = packet
            if progress >= 1 {
                if packet.isKick, packet.trace == 0 { arrival = max(arrival, packet.strength) }
                packets.remove(at: i)
            } else {
                i += 1
            }
        }
        guard !traces.isEmpty else { return }
        if let hit = beat.kickHit {
            traces[1].nodes[0].light = max(traces[1].nodes[0].light, hit.strength)
            traces[1].nodes[0].ripple = 0
            packets.append(Packet(trace: 0, duration: 0.80, strength: hit.strength, isReversed: false, isKick: true))
            packets.append(Packet(trace: 1, duration: 0.95, strength: hit.strength, isReversed: false, isKick: true))
        }
        if let hit = beat.snapHit { packets.append(Packet(trace: 1, duration: 0.60, strength: hit.strength * 0.75, isReversed: true, isKick: false)) }
        while packets.count > 12 { packets.removeFirst() }
    }

    private mutating func light(_ packet: Packet, from: Float, to: Float, length: Float) {
        var n = 0
        while n < traces[packet.trace].nodes.count {
            let node = traces[packet.trace].nodes[n], at = packet.isReversed ? length - node.distance : node.distance
            if at > from - 1e-3, at <= to {
                traces[packet.trace].nodes[n].light = max(node.light, packet.strength * (packet.isKick ? 1 : 0.6))
                if packet.isKick { traces[packet.trace].nodes[n].ripple = 0 }
            }
            n += 1
        }
    }
}
