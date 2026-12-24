import Foundation
import simd

/// 按下的地方彈出的小機關：風琴摺的紙條把一疊紙往上送，紙瓣繞著中央的鉸鏈一片接一片展開，最後照原路收回去。
enum PopupGadget {
    private struct Design { let petal: PopupArt, heart: PopupArt; let count: Int; let long, wide, core: Float; let papers: [Float]; let center: Float }

    private static let designs: [Design] = PopupChapter.allCases.map { chapter in
        func paper(_ a: PopupPaper, _ b: PopupPaper, _ c: PopupPaper) -> Float { PopupLayout.papers(a, b, c) }
        return switch chapter {
        case .city: Design(petal: .envelope, heart: .bird, count: 8, long: 0.92, wide: 1.25, core: 0.66, papers: [paper(.accent, .cream, .foil), paper(.cream, .accent, .foil)], center: paper(.cream, .accent, .foil))
        case .forest: Design(petal: .poplar, heart: .rosette, count: 9, long: 0.95, wide: 2.3, core: 0.52, papers: [paper(.foil, .accent, .cream), paper(.pale, .foil, .accent)], center: paper(.accent, .cream, .foil))
        case .sea: Design(petal: .flame, heart: .fish, count: 9, long: 0.92, wide: 1.6, core: 0.66, papers: [paper(.accent, .cream, .foil), paper(.pale, .cream, .foil)], center: paper(.cream, .accent, .foil))
        case .space: Design(petal: .flame, heart: .star, count: 10, long: 0.92, wide: 1.5, core: 0.72, papers: [paper(.accent, .foil, .cream), paper(.foil, .cream, .accent)], center: paper(.cream, .foil, .accent))
        }
    }

    /// 彈出去、晃一下、停住，最後收回 0。
    private static func spring(_ t: Float, _ start: Float, _ end: Float, rate: Float = 11, ring: Float = 19) -> Float {
        let u = t - start
        guard u > 0 else { return 0 }
        return (1 - exp(-u * rate) * cos(u * ring)) * (1 - PopupDrop.smooth(end, end + 0.20, t))
    }

    static func build(_ gadgets: [PopupTouch.Gadget], _ chapter: PopupChapter, into cards: inout [PopupCard]) {
        let design = designs[chapter.rawValue], atlas = PopupAtlas.shared
        var i = 0
        while i < gadgets.count {
            let g = gadgets[i], t = g.age + 0.03
            i += 1
            let rise = spring(t, 0, 1.06, rate: 16, ring: 20)
            guard rise > 0.02 else { continue }
            let wobble = 0.16 * sin(t * 19) * exp(-t * 4.2) * (g.seed > 0.5 ? 1 : -1), up = SIMD3(sin(wobble), cos(wobble), 0), right = SIMD3(cos(wobble), -sin(wobble), 0)
            let tall = g.height * rise, center = g.place + up * tall
            strip(g, tall, up, right, into: &cards)
            let petal = atlas.size(design.petal), scale = design.long / petal.y
            var k = 0
            while k < design.count {
                // 由正上方往兩側輪流展開，一格一格的，像翻開一把扇子。
                let side: Float = k % 2 == 0 ? 1 : -1, order = Float((k + 1) / 2)
                let open = spring(t, 0.05 + 0.040 * order, 0.80 + 0.030 * (Float(design.count) / 2 - order), rate: 12, ring: 16)
                let angle = side * order * (2 * .pi / Float(design.count)) * open + wobble * 1.4, way = SIMD3(sin(angle), cos(angle), 0)
                let grown = min(1, 0.35 + 0.65 * rise), size = petal * scale * grown
                var card = PopupCard()
                card.up = SIMD4(simd_normalize(way + SIMD3(0, 0, 0.24)), size.y)
                card.right = SIMD4(cos(angle), -sin(angle), 0, size.x * design.wide)
                card.origin = SIMD4(center + way * 0.10 + SIMD3(0, 0, 0.02 + 0.012 * Float(design.count - k)), 0)
                card.fold = SIMD4(0, 1, 0.26, 0.10)
                card.rect = atlas.cells[design.petal.rawValue].rect
                card.look = SIMD4(design.papers[k % design.papers.count], 0, 0, g.seed)
                card.more = SIMD4(0, 0, 1, side > 0 ? 2 : -2)
                cards.append(card)
                k += 1
            }
            let heart = atlas.size(design.heart), core = heart * (design.core / max(heart.x, heart.y)) * spring(t, 0.10, 0.94)
            guard core.y > 0.02 else { continue }
            let spin = wobble * 2.4 + 0.5 * exp(-t * 5), top = SIMD3(sin(spin), cos(spin), 0)
            var card = PopupCard()
            card.up = SIMD4(top, core.y)
            card.right = SIMD4(cos(spin), -sin(spin), 0, core.x)
            card.origin = SIMD4(center - top * core.y / 2 + SIMD3(0, 0, 0.24), 0)
            card.rect = atlas.cells[design.heart.rawValue].rect
            card.look = SIMD4(design.center, 0, design.heart == .rosette ? 40 : 0, g.seed)
            card.more = SIMD4(0, 0, 1, g.seed > 0.5 ? -2 : 2)
            cards.append(card)
        }
    }

    /// 送它上去的風琴摺紙條。
    private static func strip(_ g: PopupTouch.Gadget, _ tall: Float, _ up: SIMD3<Float>, _ right: SIMD3<Float>, into cards: inout [PopupCard]) {
        let folds: Float = g.height > 2 ? 12 : 8, full = g.height * 1.12
        var card = PopupCard()
        card.origin = SIMD4(g.place, 0)
        card.right = SIMD4(right, 0.13)
        card.up = SIMD4(up, full)
        card.fold = SIMD4(acos(min(0.98, max(0.02, tall / full))), folds, 0, 0)
        card.rect = PopupAtlas.shared.cells[PopupArt.plain.rawValue].rect
        card.look = SIMD4(PopupLayout.papers(.cream, .cream, .cream), 0, 0, 0)
        card.more = SIMD4(0, 0.6, 1, 2)
        cards.append(card)
    }
}
