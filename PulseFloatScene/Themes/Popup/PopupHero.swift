import Foundation
import simd

/// 一張卡片，與 MSL 的 `PopupCard` 逐位元相同。
struct PopupCard: BitwiseCopyable {
    /// 底邊中央；w 是還藏在書頁下面的長度。
    var origin = SIMD4<Float>.zero
    /// 單位向量與寬、單位向量與高。
    var right = SIMD4<Float>(1, 0, 0, 1)
    var up = SIMD4<Float>(0, 1, 0, 1)
    /// x 平行摺的角度、y 段數、z 中線 V 形摺角、w 往前彎的程度。
    var fold = SIMD4<Float>(0, 1, 0, 0)
    var rect = SIMD4<Float>.zero
    /// x 紙（`PopupLayout.papers`）、y 往內縮多少（圖稿高度的比例）、z 摺扇的褶數、w 種子。
    var look = SIMD4<Float>.zero
    /// x 站在右頁上（跟著翻頁走）、y 接觸陰影、z 明暗、w ±1 左右翻轉、±2 兩面都有印刷。
    var more = SIMD4<Float>(0, 0, 1, 1)
}

/// 空間中的一個姿勢：主角所有的紙片都相對於它。
struct PopupPose {
    var origin = SIMD3<Float>.zero
    var x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
    var scale: Float = 1
    /// 立體結構打開的程度：0 壓平成一片，1 完全張開。
    var open: Float = 1

    /// 先繞自己的直立軸轉 yaw，再前後傾 pitch，最後在畫面上側傾 roll。
    init(origin: SIMD3<Float>, yaw: Float, pitch: Float = 0, roll: Float, scale: Float, open: Float) {
        self.origin = origin
        self.scale = scale
        self.open = open
        let turn = simd_quatf(angle: roll, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        x = turn.act(x)
        y = turn.act(y)
        z = turn.act(z)
    }

    func point(_ p: SIMD3<Float>) -> SIMD3<Float> { origin + (x * p.x + y * p.y + z * p.z) * scale }
    func direction(_ d: SIMD3<Float>) -> SIMD3<Float> { x * d.x + y * d.y + z * d.z }
}

/// 四章的主角，都是真的紙結構：片狀交叉的熱氣球與火箭、一節節的龍、一層層疊起來的鯨魚。
enum PopupHero {
    struct Stance { let place: SIMD3<Float>, scale, roll, yaw, closeScale, distance: Float; let middle: SIMD3<Float>, closeYaw, closePitch, closeRoll: Float; var isLooping = false; var yield: Float = 0, drift = SIMD3<Float>.zero }

    /// 平常的位置，以及爆點時放大多少、離鏡頭多遠、哪一點對準畫面中央、停在哪個角度；
    /// 演出時縮小 yield、往 drift 挪；isLooping 的主角翻一個筋斗出場（側面朝向觀看者的龍），其他的繞自己的軸轉一圈。
    static func stance(_ chapter: PopupChapter) -> Stance {
        switch chapter {
        case .city: Stance(place: [2.72, 1.64, -0.30], scale: 0.92, roll: 0.05, yaw: 0.2, closeScale: 1.75, distance: 12.2, middle: [0, 0.84, 0], closeYaw: 0.15, closePitch: 0.16, closeRoll: 0.04, yield: 0.16, drift: [0, 0.20, 0])
        case .forest: Stance(place: [1.45, 1.95, -0.30], scale: 0.92, roll: -0.10, yaw: 0.25, closeScale: 1.75, distance: 12.2, middle: [-0.02, 0.50, 0], closeYaw: 0.42, closePitch: 0.10, closeRoll: -0.06, isLooping: true, yield: 0.16, drift: [1.25, 0.10, 0])
        case .sea: Stance(place: [2.20, 1.95, -0.30], scale: 1.0, roll: -0.26, yaw: 0.25, closeScale: 1.75, distance: 8.0, middle: [-0.02, 0.52, 0], closeYaw: 0.42, closePitch: 0.12, closeRoll: -0.15, yield: 0.24, drift: [0, -0.42, 0])
        case .space: Stance(place: [1.95, 1.35, -0.30], scale: 0.98, roll: -0.20, yaw: 0.3, closeScale: 1.75, distance: 13.4, middle: [0, 0.74, 0], closeYaw: 0.2, closePitch: 0.10, closeRoll: -0.80, yield: 0.12, drift: [0.75, 0.30, 0])
        }
    }

    /// beat 是大鼓的彈跳，phase 是慢慢擺動的角度，swing 是音樂進行的程度，turn 是龍把頭轉向觀看者多少。
    static func build(_ chapter: PopupChapter, _ pose: PopupPose, bounce: Float, phase: Float, swing: Float, turn: Float = 0, isThumbnail: Bool, into cards: inout [PopupCard]) {
        func paper(_ a: PopupPaper, _ b: PopupPaper, _ c: PopupPaper, _ d: PopupPaper = .ink) -> Float { PopupLayout.papers(a, b, c, d) }
        func add(_ art: PopupArt, _ base: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, scale: Float = 1, papers: Float, inset: Float = 0, valley: Bool = false,
                 shade: Float = 1, fold: Float = 0, flip: Bool = false, bend: Float = 0, creases: Float = 1, collapse: Float = 0) {
            let size = PopupAtlas.shared.size(art) * scale * pose.scale
            var card = PopupCard()
            card.origin = SIMD4(pose.point(base), 0)
            card.right = SIMD4(simd_normalize(pose.direction(right)), size.x)
            card.up = SIMD4(simd_normalize(pose.direction(up)), size.y)
            card.fold = SIMD4(collapse, creases, fold, bend)
            card.rect = PopupAtlas.shared.cells[art.rawValue].rect
            card.look = SIMD4(papers, inset, valley ? -1 : 0, 0.37)
            card.more = SIMD4(0, 0, shade, flip ? -2 : 2)
            cards.append(card)
        }
        let up = SIMD3<Float>(0, 1, 0), side = SIMD3<Float>(1, 0, 0), open = pose.open
        func around(_ a: Float) -> SIMD3<Float> { SIMD3(cos(a), 0, sin(a)) }
        switch chapter {
        case .city:
            let planes = isThumbnail ? 3 : 8
            for k in 0..<planes {
                let a = (Float(k) / Float(planes) * .pi) * open + 0.02 * Float(k)
                add(.envelope, [0, 0.40, 0], right: around(a), up: up, papers: k % 2 == 0 ? paper(.accent, .cream, .foil, .ink) : paper(.cream, .high, .foil, .ink), valley: true)
            }
            for k in 0..<2 { add(.basket, [0, -0.10, 0], right: around(0.3 + Float(k) * .pi / 2 * open), up: up, papers: paper(.accent, .foil, .cream)) }
        case .forest:
            // 身體是一節節交疊的鱗片，沿著一條慢慢游動的曲線；頸子揚起來，尾巴甩在後面。
            let count = isThumbnail ? 6 : 15, curl = 0.35 + 0.65 * open
            func spine(_ t: Float) -> SIMD3<Float> {
                let wave = 0.19 * sin(t * 7.2 + 1.2 - phase * 2) * (0.25 + 0.75 * t), neck = 0.42 * exp(-t * 5.5)
                return SIMD3((-0.80 + 2.15 * t) * curl, (neck + wave) * open + 0.10, 0.10 * cos(t * 7.2 - phase * 2) * open)
            }
            // 翅膀像兩把摺扇，從肩膀往兩邊張開；大鼓時一拍。
            let shoulder = spine(0.30) + [0, 0.10, 0], beatWing = 0.10 * sin(phase * 3) * swing + 0.24 * bounce
            for k in 0..<2 {
                let s: Float = k == 0 ? -1 : 1, size = (k == 0 ? 0.80 : 0.92) * (0.25 + 0.75 * open), a = s * (-0.06 + beatWing), lean = (k == 0 ? -0.45 : -0.24) + beatWing * 0.6
                let right = SIMD3<Float>(cos(a), sin(a), 0), top = SIMD3<Float>(-sin(a), cos(a) * cos(lean), sin(lean))
                add(.dragonWing, shoulder + [0, 0, s * 0.09] + right * (s * 0.84 * size) - top * (0.10 * size), right: right, up: top, scale: size,
                    papers: paper(.mid, .accent, .cream), shade: k == 0 ? 0.88 : 1, flip: k == 0, bend: 0.12 * s)
            }
            add(.dragonTail, spine(1) + [0.20, -0.15, 0], right: [1, -0.15, 0], up: [0.15, 1, 0], scale: 0.80, papers: paper(.accent, .foil, .cream))
            for k in 0..<count {
                let t = 1 - Float(k) / Float(count - 1) * 0.98, p = spine(t), q = spine(max(0, t - 0.04)), slope = atan2(p.y - q.y, max(1e-3, p.x - q.x))
                let size = 0.24 + 0.36 * sin(min(1, (1 - t) * 1.1 + 0.05) * 2.2)
                add(.dragonPlate, p + SIMD3(sin(slope), -cos(slope), 0) * (0.33 * size) + [0, 0, 0.010 * Float(k)], right: [cos(slope), sin(slope), 0.25], up: [-sin(slope), cos(slope), 0],
                    scale: size, papers: k % 2 == 0 ? paper(.accent, .foil, .cream) : paper(.high, .foil, .cream), fold: 0.5 * open)
            }
            for (k, depth) in [Float(-0.05), 0.05].enumerated() {
                let gaze = simd_quatf(angle: turn, axis: up)
                add(.dragonHead, spine(0) + gaze.act([-0.26, -0.22, 0.18 + depth * open]), right: gaze.act([1, 0.12, k == 0 ? 0.20 * open : -0.20 * open]), up: gaze.act([-0.12, 1, 0]), scale: 0.80,
                    papers: paper(.accent, .foil, .cream), shade: k == 0 ? 0.8 : 1)
            }
        case .sea:
            let layers = isThumbnail ? 1 : 3
            // 尾鰭與胸鰭是橫的，從疊層之間伸出來。
            add(.fluke, [0.90, 0.54, 0], right: [0, 0, 1], up: [0.86, 0.42 + 0.30 * sin(phase * 2) * swing + 0.4 * bounce, 0], scale: 0.92 * (0.3 + 0.7 * open), papers: paper(.high, .cream, .cream, .deep))
            for s in [-1, 1] as [Float] {
                add(.whaleFin, [-0.42 + 0.10, 0.30, s * 0.24 * open], right: [0.55, 0, 0.30 * s], up: [-0.45, 0.70, -s * 0.75 * open], scale: 0.86, papers: paper(.high, .cream, .cream, .deep), flip: true)
            }
            for k in -layers...layers {
                let far = abs(Float(k))
                add(.whale, [0, 0, Float(k) * 0.082 * open], right: side, up: up, papers: k % 2 == 0 ? paper(.high, .cream, .foil, far < Float(layers) ? .high : .deep) : paper(.mid, .cream, .foil, far < Float(layers) ? .mid : .deep),
                    inset: far * far * 0.0155 * open, shade: 1 - 0.03 * far)
            }
            let blow = max(0, 0.72 + 0.5 * bounce) * open
            for k in 0..<2 { add(.spout, [-0.46, 0.84, 0], right: around(Float(k) * .pi / 2 * open + 0.2), up: up, scale: 0.80 * blow, papers: paper(.cream, .low, .cream)) }
        case .space:
            let planes = isThumbnail ? 2 : 6
            for k in 0..<4 {
                let a = (Float(k) / 4 * 2 * .pi + 0.4) * open
                add(.rocketFin, around(a) * 0.36 + [0, -0.06, 0], right: around(a), up: up, scale: 0.92, papers: paper(.accent, .foil, .cream))
            }
            for k in 0..<3 {
                let a = Float(k) / 3 * .pi * open + 0.2, long = 0.74 + 0.30 * bounce + 0.10 * swing * sin(phase * 9 + Float(k) * 2)
                add(.flame, [0, 0.10 - max(0.2, long), 0], right: around(a), up: up, scale: max(0.2, long), papers: paper(.accent, .foil, .cream), valley: true)
            }
            for k in 0..<planes {
                let a = Float(k) / Float(planes) * .pi * open + 0.02 * Float(k)
                add(.rocketHull, .zero, right: around(a), up: up, papers: k % 2 == 0 ? paper(.cream, .accent, .foil, .deep) : paper(.pale, .accent, .foil, .deep), valley: true)
            }
        }
    }
}
