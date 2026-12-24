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
    struct Stance { let place: SIMD3<Float>, scale, roll, yaw, closeScale, distance, lift: Float }

    /// 平常的位置，以及爆點時放大多少、離鏡頭多遠、中心的高度。
    static func stance(_ chapter: PopupChapter) -> Stance {
        switch chapter {
        case .city: Stance(place: [2.72, 1.72, -0.30], scale: 0.92, roll: 0.05, yaw: 0.2, closeScale: 1.75, distance: 9.3, lift: 0.95)
        case .forest: Stance(place: [1.45, 1.95, -0.30], scale: 0.92, roll: -0.10, yaw: 0.25, closeScale: 1.75, distance: 8.2, lift: 0.45)
        case .sea: Stance(place: [2.20, 1.95, -0.30], scale: 1.0, roll: -0.26, yaw: 0.25, closeScale: 1.75, distance: 7.6, lift: 0.45)
        case .space: Stance(place: [1.95, 1.35, -0.30], scale: 0.98, roll: -0.20, yaw: 0.3, closeScale: 1.70, distance: 8.8, lift: 1.0)
        }
    }

    /// beat 是大鼓的彈跳，phase 是慢慢擺動的角度，swing 是音樂進行的程度。
    static func build(_ chapter: PopupChapter, _ pose: PopupPose, bounce: Float, phase: Float, swing: Float, isThumbnail: Bool, into cards: inout [PopupCard]) {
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
            // 身體是一節節交疊的鱗片，沿著一條慢慢游動的曲線。
            let count = isThumbnail ? 5 : 11
            func spine(_ t: Float) -> SIMD3<Float> {
                let x = -0.62 + 1.85 * t
                return SIMD3(x * (0.35 + 0.65 * open), 0.16 * sin(t * 6.4 - phase * 2) * (0.35 + 0.65 * t) * open + 0.10 * t, 0.12 * cos(t * 6.4 - phase * 2) * open)
            }
            let flap = 0.42 * sin(phase * 3) * swing + 0.55 * bounce
            add(.dragonTail, spine(1) + [0.18, -0.12, 0], right: side, up: [0.10, 1, 0], scale: 0.86, papers: paper(.accent, .foil, .cream))
            for (k, depth) in [(0, Float(-0.10)), (1, Float(0.10))] {
                let lift = 0.35 + flap * (k == 0 ? 0.9 : 1.0), out = k == 0 ? Float(-1) : 1
                add(.dragonWing, spine(0.34) + [0.62 * open + 0.1, 0.16, depth], right: [1, 0.05, 0], up: [0, cos(lift), out * sin(lift) * 0.95], scale: 0.92 * (0.25 + 0.75 * open),
                    papers: paper(.mid, .accent, .cream), shade: k == 0 ? 0.85 : 1, bend: 0.10 * out)
            }
            for k in 0..<count {
                let t = 1 - Float(k) / Float(count - 1) * 0.97, p = spine(t), q = spine(max(0, t - 0.05)), slope = atan2(p.y - q.y, p.x - q.x)
                let size = 0.34 + 0.46 * sin(min(1, (1 - t) * 1.05 + 0.10) * 2.3)
                add(.dragonPlate, p + [0, -0.30 * size, 0.012 * Float(k)], right: [cos(slope), sin(slope), 0.22], up: [-sin(slope), cos(slope), 0], scale: size,
                    papers: k % 2 == 0 ? paper(.accent, .foil, .cream) : paper(.high, .foil, .cream), fold: 0.55 * open)
            }
            for (k, depth) in [Float(-0.05), 0.05].enumerated() {
                add(.dragonHead, spine(0) + [-0.24, -0.20, 0.16 + depth * open], right: [1, 0.10, k == 0 ? 0.20 * open : -0.20 * open], up: [-0.10, 1, 0], scale: 0.78, papers: paper(.accent, .foil, .cream), shade: k == 0 ? 0.8 : 1)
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
                add(.whale, [0, 0, Float(k) * 0.082 * open], right: side, up: up, papers: k % 2 == 0 ? paper(.high, .cream, .foil, .deep) : paper(.mid, .cream, .foil, .deep),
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
                let a = Float(k) / 3 * .pi * open + 0.2, long = 0.62 + 0.30 * bounce + 0.10 * swing * sin(phase * 9 + Float(k) * 2)
                add(.flame, [0, 0.10 - max(0.2, long), 0], right: around(a), up: up, scale: max(0.2, long), papers: paper(.accent, .foil, .cream), valley: true)
            }
            for k in 0..<planes {
                let a = Float(k) / Float(planes) * .pi * open + 0.02 * Float(k)
                add(.rocketHull, .zero, right: around(a), up: up, papers: k % 2 == 0 ? paper(.cream, .accent, .foil, .deep) : paper(.pale, .accent, .foil, .deep), valley: true)
            }
        }
    }
}
