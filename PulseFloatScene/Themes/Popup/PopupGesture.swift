import Foundation
import simd

/// 主角停在鏡頭前時各自演一個紙的機關：龍轉頭噴火、氣球點火升空、鯨魚噴水、火箭噴煙。
/// 火與煙都是摺紙：風琴摺的火舌，以及一節節接起來、由緊捲著到鬆開的紙條。只由爆點的秒數決定。
enum PopupGesture {
    /// 龍頭轉向觀看者的角度（弧度）。
    static let headTurn: Float = 0.34

    static func build(_ chapter: PopupChapter, _ pose: PopupPose, age: Float, into cards: inout [PopupCard]) {
        let g = PopupDrop.gesture(age), t = age - 1
        guard g > 0.02 else { return }
        var paper = Folder(pose: pose, cards: cards)
        let accent = PopupLayout.papers(.accent, .accent, .accent), foil = PopupLayout.papers(.foil, .foil, .foil), cream = PopupLayout.papers(.cream, .cream, .cream)
        let up = SIMD3<Float>(0, 1, 0)
        var k = 0
        switch chapter {
        case .city:
            let long = 0.92 * g * (1 + 0.10 * sin(t * 47)), burner = SIMD3<Float>(0, 0.16, 0)
            k = 0
            while k < 3 {
                paper.tongue(from: burner, along: up, side: around(Float(k) / 3 * .pi + 0.3), long: long, width: 1.15)
                k += 1
            }
            // 兩條彩帶繞著球身往上捲。
            k = 0
            while k < 3 {
                let turn = Float(k) / 3 * 2 * .pi + t * 2.2
                paper.ribbon(15, width: 0.085, papers: [accent, foil, cream][k]) { u in
                    let v = u * g, y = 0.34 + 1.20 * v, swell = 0.20 + 0.50 * sin(min(1, v * 1.02) * 2.75)
                    return around(turn + v * 4.4) * swell + SIMD3(0, y, 0)
                }
                k += 1
            }
        case .forest:
            let gaze = simd_quatf(angle: headTurn * g, axis: up), neck = SIMD3<Float>(-0.80, 0.52, 0)
            let mouth = neck + gaze.act([-0.52, 0.02, 0.18]), along = simd_normalize(gaze.act([-1, 0.06, 0.05])), side = simd_normalize(simd_cross(along, up)), top = simd_cross(side, along)
            func ring(_ a: Float) -> SIMD3<Float> { side * cos(a) + top * sin(a) }
            k = 0
            while k < 3 {
                paper.tongue(from: mouth, along: along, side: ring(Float(k) / 3 * .pi + 0.5), long: 1.10 * g * (1 + 0.10 * sin(t * 41 + Float(k) * 2)), width: 0.80)
                k += 1
            }
            k = 0
            while k < 4 {
                let turn = Float(k) * .pi / 2 - t * 9
                paper.ribbon(18, width: 0.062, papers: [accent, foil, accent, cream][k]) { u in
                    let far = u * g
                    return mouth + along * (1.55 * far) + ring(turn + far * 8.0) * (0.06 + 0.46 * far)
                }
                k += 1
            }
        case .sea:
            // 水柱往上噴，散開成一圈紙條，末端捲起來。
            let blow = SIMD3<Float>(-0.46, 0.86, 0)
            k = 0
            while k < 11 {
                let a = Float(k) / 11 * 2 * .pi + 0.35, out = around(a), high = 0.92 + 0.16 * sin(Float(k) * 2.4)
                paper.curl(14, from: blow, along: simd_normalize(up + out * 0.30), toward: out - up * 0.25, long: high * (1.15 + 0.35 * t) * g, from: 0, turn: 3.5 - 0.9 * t + 3.4 * (1 - g) + 1.1 * sin(Float(k) * 1.7) + 0.25 * sin(t * 9 + Float(k)),
                           width: 0.072, papers: k % 3 == 0 ? PopupLayout.papers(.low, .low, .low) : (k % 3 == 1 ? cream : PopupLayout.papers(.pale, .pale, .pale)))
                k += 1
            }
        case .space:
            // 噴口往外翻的煙是一捲捲的紙，越噴捲得越鬆。
            k = 0
            while k < 12 {
                let a = Float(k) / 12 * 2 * .pi + 0.2, out = around(a), isLong = k % 2 == 0
                paper.curl(16, from: out * 0.08 + SIMD3(0, 0.02, 0), along: simd_normalize(out * (isLong ? 0.35 : 0.62) - up), toward: out + up * 0.35, long: (isLong ? 1.75 : 1.25) * (0.85 + 0.45 * t) * g, from: 0.1,
                           turn: 6.4 - 1.8 * t + 6 * (1 - g) + 0.3 * sin(t * 8 + Float(k) * 2), width: 0.15, papers: isLong ? cream : (k % 4 == 1 ? PopupLayout.papers(.pale, .pale, .pale) : PopupLayout.papers(.low, .low, .low)))
                k += 1
            }
        }
        cards = paper.cards
    }

    private static func around(_ a: Float) -> SIMD3<Float> { SIMD3(cos(a), 0, sin(a)) }
}

/// 把紙條與火舌摺成卡片，座標都相對於主角。
private struct Folder {
    /// 火與煙的紙比較薄，檯燈照得透，比厚卡紙亮一點。
    private static let bright: Float = 1.3
    let pose: PopupPose
    var cards: [PopupCard]

    /// 沿著 path（0...1）的一條紙帶，一段一段摺過去，末端漸窄。
    mutating func ribbon(_ count: Int, width: Float, papers: Float, path: (Float) -> SIMD3<Float>) {
        var k = 0, a = path(0), before = SIMD3<Float>.zero
        while k < count {
            let u = Float(k + 1) / Float(count), b = path(u)
            // 紙帶的寬度方向：垂直於行進方向，並且貼著彎的那一側。
            let bend = simd_cross(b - a, k == 0 ? path(min(1, u + 1 / Float(count))) - b : before)
            segment(a, b, across: bend, width: width * (1 - 0.45 * u), papers: papers)
            (before, a) = (a - b, b)
            k += 1
        }
    }

    /// 一條捲起來的紙：由 start 往 along 出發，沿路彎向 toward；turn 是末端一共轉了多少弧度，越大捲得越緊。
    mutating func curl(_ count: Int, from start: SIMD3<Float>, along: SIMD3<Float>, toward: SIMD3<Float>, long: Float, from first: Float, turn: Float, width: Float, papers: Float) {
        let side = simd_normalize(toward - along * simd_dot(toward, along)), across = simd_cross(along, side)
        var k = 0, a = start
        while k < count {
            let u = (Float(k) + 0.5) / Float(count), angle = first + turn * u * u
            let b = a + (along * cos(angle) + side * sin(angle)) * (long / Float(count))
            segment(a, b, across: across, width: width * (1 - 0.35 * u), papers: papers)
            a = b
            k += 1
        }
    }

    private mutating func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>, across: SIMD3<Float>, width: Float, papers: Float) {
        let step = b - a, long = simd_length(step), wide = simd_length(across)
        guard long > 1e-4, wide > 1e-7 else { return }
        var card = PopupCard()
        card.origin = SIMD4(pose.point(a), 0)
        card.right = SIMD4(pose.direction(across / wide), width * pose.scale)
        // 相鄰兩段疊一點點，摺角外側才不會露出縫。
        card.up = SIMD4(pose.direction(step / long), long * pose.scale * 1.05)
        card.rect = PopupAtlas.shared.cells[PopupArt.plain.rawValue].rect
        card.look = SIMD4(papers, 0, 0, 0.37)
        card.more = SIMD4(0, 0, Self.bright, 2)
        cards.append(card)
    }

    /// 風琴摺的火舌：尖端朝外，底在噴口。
    mutating func tongue(from start: SIMD3<Float>, along: SIMD3<Float>, side: SIMD3<Float>, long: Float, width: Float) {
        guard long > 0.03 else { return }
        let size = PopupAtlas.shared.size(.flame), folds: Float = 0.42
        var card = PopupCard()
        card.origin = SIMD4(pose.point(start + along * (long * cos(folds))), 0)
        card.right = SIMD4(pose.direction(side), size.x * long * width * pose.scale)
        card.up = SIMD4(pose.direction(-along), size.y * long * pose.scale)
        card.fold = SIMD4(folds, 7, 0, 0)
        card.rect = PopupAtlas.shared.cells[PopupArt.flame.rawValue].rect
        card.look = SIMD4(PopupLayout.papers(.accent, .foil, .cream), 0, 0, 0.37)
        card.more = SIMD4(0, 0, Self.bright, 2)
        cards.append(card)
    }
}
