import Foundation
import simd

/// 一頭鯨在某個瞬間的姿勢；所有角度是弧度。
struct WhalePose {
    /// 身體的支點（離吻端四成處）。
    var center = SIMD3<Float>(0, 0, 0)
    /// 抬頭為正。
    var pitch: Float = 0
    /// 頭轉向觀眾為正。
    var yaw: Float = 0
    /// 腹部翻向觀眾為正。
    var roll: Float = 0
    /// 正的是頭尾翹起，負的是弓背。
    var arch: Float = 0
    /// 尾幹相對於身體多轉的角度，讓尾鰭看得到面積。
    var twist: Float = 0.30
    /// 尾幹往遠處彎的角度，身體是一道立體的弧。
    var curl: Float = 0.62
    /// 胸鰭：0 收在身側往後斜，1 完全張開。
    var spread: Float = 0
    /// 尾鰭相對於尾幹的俯仰。
    var fluke: Float = 0

    static func mix(_ a: WhalePose, _ b: WhalePose, _ t: Float) -> WhalePose {
        WhalePose(center: a.center + (b.center - a.center) * t, pitch: a.pitch + (b.pitch - a.pitch) * t, yaw: a.yaw + (b.yaw - a.yaw) * t,
                  roll: a.roll + (b.roll - a.roll) * t, arch: a.arch + (b.arch - a.arch) * t, twist: a.twist + (b.twist - a.twist) * t, curl: a.curl + (b.curl - a.curl) * t,
                  spread: a.spread + (b.spread - a.spread) * t, fluke: a.fluke + (b.fluke - a.fluke) * t)
    }
}

/// 脊椎上一點的位置與座標軸；與 MSL 的 `WhaleNode` 逐位元相同。
struct WhaleNode: BitwiseCopyable {
    /// xyz 位置、w 不用。
    var position = SIMD4<Float>(0, 0, 0, 0)
    /// 往頭的方向。
    var forward = SIMD4<Float>(1, 0, 0, 0)
    /// 往背的方向。
    var up = SIMD4<Float>(0, 1, 0, 0)

    var side: SIMD3<Float> { cross(forward.xyz, up.xyz) }
}

/// 一片鰭的座標軸；與 MSL 的 `WhaleFin` 逐位元相同。
struct WhaleFin: BitwiseCopyable {
    /// xyz 鰭根，w 往上彎的程度。
    var root = SIMD4<Float>(0, 0, 0, 0)
    var chord = SIMD4<Float>(1, 0, 0, 0)
    var normal = SIMD4<Float>(0, 1, 0, 0)
    var span = SIMD4<Float>(0, 0, 1, 0)
}

/// 一頭鯨的骨架：脊椎節點與三片鰭（近側胸鰭、遠側胸鰭、尾鰭）。
struct WhaleSkeleton {
    static let nodeCount = 49
    static let pivot = 19

    let length: Float
    private(set) var nodes = [WhaleNode](repeating: WhaleNode(), count: WhaleSkeleton.nodeCount)
    private(set) var near = WhaleFin()
    private(set) var far = WhaleFin()
    private(set) var tail = WhaleFin()
    private var curve = [SIMD3<Float>](repeating: .zero, count: WhaleSkeleton.nodeCount)

    init(length: Float) { self.length = length }

    /// offset(s) 是游動與拍尾造成的上下位移（以體長為單位）；flap、droop 是胸鰭與尾鰭尖端落後的擺動。
    mutating func build(_ pose: WhalePose, flap: Float, droop: Float, offset: (Float) -> Float) {
        let last = Self.nodeCount - 1, ds = 1 / Float(last)
        curve[Self.pivot] = .zero
        func sideways(_ s: Float) -> Float { pose.curl * max(0, s - 0.35) * max(0, s - 0.35) / 0.42 }
        var i = Self.pivot + 1
        while i <= last {
            let angle = pose.arch * (0.4 - (Float(i) - 0.5) * ds)
            let turn = sideways((Float(i) - 0.5) * ds)
            curve[i] = curve[i - 1] - SIMD3(cos(angle) * cos(turn), sin(angle), sin(turn)) * ds
            i += 1
        }
        i = Self.pivot - 1
        while i >= 0 {
            let angle = pose.arch * (0.4 - (Float(i) + 0.5) * ds)
            curve[i] = curve[i + 1] + SIMD3(cos(angle), sin(angle), 0) * ds
            i -= 1
        }
        i = 0
        while i <= last { curve[i].y += offset(Float(i) * ds); i += 1 }
        let (sp, cp, sy, cy) = (sin(pose.pitch), cos(pose.pitch), sin(pose.yaw), cos(pose.yaw))
        func turn(_ v: SIMD3<Float>) -> SIMD3<Float> {
            let x = v.x * cp - v.y * sp, y = v.x * sp + v.y * cp
            return SIMD3(x * cy - v.z * sy, y, x * sy + v.z * cy)
        }
        i = 0
        while i <= last {
            let tangent = simd_normalize(curve[max(0, i - 1)] - curve[min(last, i + 1)])
            let s = Float(i) * ds, tailward = max(0, (s - 0.45) / 0.55)
            let roll = pose.roll + pose.twist * tailward * tailward * (3 - 2 * tailward)
            let side = simd_normalize(cross(tangent, SIMD3(-tangent.y, max(0.2, tangent.x), 0))), up = cross(side, tangent)
            nodes[i] = WhaleNode(position: SIMD4(pose.center + turn(curve[i] * length), 1),
                                 forward: SIMD4(turn(tangent), 0),
                                 up: SIMD4(turn(up * cos(roll) - side * sin(roll)), 0))
            i += 1
        }
        near = pectoral(pose, side: 1, flap: flap)
        far = pectoral(pose, side: -1, flap: flap)
        let end = nodes[last], lift = pose.fluke
        let chord = end.forward.xyz * cos(lift) + end.up.xyz * sin(lift)
        tail = WhaleFin(root: SIMD4(end.position.xyz, droop), chord: SIMD4(chord, 0),
                        normal: SIMD4(cross(end.side, chord), 0), span: SIMD4(end.side, 0))
    }

    private func pectoral(_ pose: WhalePose, side: Float, flap: Float) -> WhaleFin {
        let node = nodes[14], across = node.side * side
        let closed = side > 0 ? SIMD3<Float>(-0.66, -0.52, 0.52) : SIMD3<Float>(-0.36, -0.80, 0.42)
        let open = side > 0 ? SIMD3<Float>(-0.16, 0.10, 1.0) : SIMD3<Float>(-0.10, 0.02, 1.0)
        var d = closed + (open - closed) * pose.spread
        d.y += flap
        let span = simd_normalize(node.forward.xyz * d.x + node.up.xyz * d.y + across * d.z)
        // 弦稍微扭轉，觀眾才看得到鰭面而不是一條線。
        let lean = simd_normalize(node.forward.xyz - node.up.xyz * 0.12 + across * 0.10)
        let chord = simd_normalize(lean - span * dot(lean, span))
        let normal = side > 0 ? cross(span, chord) : cross(chord, span)
        let root = node.position.xyz + (node.up.xyz * -0.052 + across * 0.074) * length
        return WhaleFin(root: SIMD4(root, 0.10 - flap * 0.8), chord: SIMD4(chord, 0), normal: SIMD4(normal, 0), span: SIMD4(span, 0))
    }

    /// 身上 s（0 吻端…1 尾）處、離中心 offset（y 往背、z 往側面，以體長為單位）的世界座標。
    func point(_ s: Float, _ offset: SIMD2<Float> = .zero) -> SIMD3<Float> {
        let x = min(1, max(0, s)) * Float(Self.nodeCount - 1), i = min(Self.nodeCount - 2, Int(x)), t = x - Float(i)
        let a = nodes[i], b = nodes[i + 1]
        let position = simd_mix(a.position.xyz, b.position.xyz, SIMD3(repeating: t))
        return position + (a.up.xyz * offset.x + a.side * offset.y) * length
    }

    /// 鰭尖的世界座標；side 只用在尾鰭（±1）。
    func tip(of fin: WhaleFin, reach: Float, back: Float = 0) -> SIMD3<Float> {
        fin.root.xyz + (fin.span.xyz * reach - fin.chord.xyz * back + fin.normal.xyz * fin.root.w * abs(reach)) * length
    }
}
