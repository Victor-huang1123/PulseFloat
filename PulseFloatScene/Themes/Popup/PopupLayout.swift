import Foundation
import simd

/// 四章；每次爆點翻到下一章。
enum PopupChapter: Int, CaseIterable {
    case city, forest, sea, space
    var next: PopupChapter { PopupChapter(rawValue: (rawValue + 1) % 4) ?? .city }
}

/// 立在書頁上的一張剪紙：在哪裡、怎麼摺、屬於哪一層。
struct PopupPiece {
    enum Role { case fixed, strip(Int), cloud(Float), rosette, tram, planet, ring }

    var art: PopupArt
    var x, z: Float
    /// 離頁面多高（掛在細紙條上的東西）。
    var y: Float = 0
    var scale: Float = 1
    /// 平行摺的段數。
    var creases: Float = 2
    /// 中線的 V 形摺角（弧度）。
    var fold: Float = 0
    /// 0 最前面…7 最後面。
    var layer = 3
    var papers: Float = 0
    var isFlipped = false
    var role = Role.fixed
    var seed: Float = 0
}

enum PopupLayout {
    static let pageLength: Float = 5.25, layers = 8
    /// 頻譜的紙片數；縮圖用一半，每片寬一倍。
    static let strips = 44, thumbnailStrips = 22
    static let chapters: [[PopupPiece]] = PopupChapter.allCases.map { pieces($0, strips: strips) }
    static let thumbnails: [[PopupPiece]] = PopupChapter.allCases.map { pieces($0, strips: thumbnailStrips) }

    /// 書頁的弧度，與 MSL 的 `page_height` 相同。
    static func pageHeight(_ x: Float) -> Float {
        let a = abs(x) / pageLength
        return 0.17 * (1 - exp(-a * 15)) * (1 - 0.62 * a * a)
    }

    /// 底紙、第一層、第二層印刷、墨線，壓成一個數字。
    static func papers(_ base: PopupPaper, _ first: PopupPaper, _ second: PopupPaper, _ line: PopupPaper = .ink) -> Float {
        Float(base.rawValue + first.rawValue * 10 + second.rawValue * 100 + line.rawValue * 1000)
    }

    private static func noise(_ i: Int, _ salt: Float) -> Float {
        let v = sin(Float(i) * 12.9898 + salt * 78.233) * 43758.547
        return v - v.rounded(.down)
    }

    /// 安靜時每一片露出多高：有高有低的一排，中間稍微低一點，後面的主景才看得到。
    static func restHeight(_ x: Float, _ seed: Float) -> Float {
        let side = abs(x) / 4.8
        return 0.40 + 0.34 * seed + 0.22 * side * side
    }

    private static func pieces(_ chapter: PopupChapter, strips count: Int) -> [PopupPiece] {
        var list = scenery(chapter)
        let kinds: [PopupArt], tones: [Float]
        switch chapter {
        case .city:
            kinds = [.gable, .stepped, .waterTank, .mansard]
            tones = [papers(.cream, .accent, .foil), papers(.mid, .cream, .foil), papers(.pale, .high, .deep), papers(.high, .deep, .foil), papers(.low, .high, .deep), papers(.accent, .deep, .cream), papers(.cream, .mid, .deep)]
        case .forest:
            kinds = [.fir, .birch, .spruce, .poplar, .fir, .spruce]
            tones = [papers(.shade, .mid, .foil), papers(.cream, .accent, .foil), papers(.deep, .shade, .foil), papers(.high, .mid, .foil, .deep), papers(.mid, .low, .foil), papers(.high, .mid, .foil)]
        case .sea:
            kinds = [.crest, .coral, .kelp, .crest, .sponge, .kelp]
            tones = [papers(.mid, .cream, .pale), papers(.accent, .cream, .foil), papers(.shade, .mid, .low), papers(.high, .cream, .mid), papers(.low, .deep, .high, .shade), papers(.deep, .shade, .high)]
        case .space:
            kinds = [.lattice, .habitat, .probe, .dish]
            tones = [papers(.accent, .cream, .foil), papers(.cream, .low, .foil), papers(.cream, .accent, .high, .shade), papers(.pale, .foil, .accent), papers(.mid, .cream, .foil), papers(.low, .high, .foil), papers(.foil, .accent, .cream)]
        }
        let pitch = 9.6 / Float(count)
        for i in 0..<count {
            let kind = (i + (noise(i, 3) > 0.62 ? 1 : 0)) % kinds.count, x = -4.8 + (Float(i) + 0.5) * pitch
            let tone = chapter == .forest || chapter == .sea ? kind : (i * 3 + (noise(i, 5) > 0.5 ? 1 : 0)) % tones.count
            let isBack = i % 2 == 1
            list.append(PopupPiece(art: kinds[kind], x: x, z: isBack ? -0.16 : 0.13, scale: count == Self.strips ? 1.10 : 1.5, creases: 4,
                                   layer: isBack ? 4 : 3, papers: tones[tone], isFlipped: noise(i, 9) > 0.5, role: .strip(i), seed: noise(i, 1)))
        }
        return list
    }

    private static func scenery(_ chapter: PopupChapter) -> [PopupPiece] {
        switch chapter {
        case .city:
            let hedge = papers(.shade, .mid, .foil), lamp = papers(.deep, .deep, .foil)
            return [
                PopupPiece(art: .rosette, x: 0.95, z: -1.38, y: 0.10, scale: 1.34, creases: 2, layer: 7, papers: papers(.foil, .accent, .cream), role: .rosette),
                PopupPiece(art: .skyline, x: -2.46, z: -1.12, scale: 1.04, creases: 2, layer: 6, papers: papers(.low, .pale, .foil), seed: 0.2),
                PopupPiece(art: .skyline, x: 2.48, z: -1.06, scale: 1.01, creases: 2, layer: 6, papers: papers(.low, .pale, .foil), isFlipped: true, seed: 0.7),
                PopupPiece(art: .clockTower, x: -2.05, z: -0.62, scale: 1.12, creases: 4, layer: 5, papers: papers(.cream, .high, .deep, .cream), seed: 0.4),
                PopupPiece(art: .clockTower, x: 3.95, z: -0.72, scale: 0.86, creases: 4, layer: 5, papers: papers(.mid, .accent, .cream), seed: 0.8),
                PopupPiece(art: .longCloud, x: -3.75, z: -0.86, y: 2.35, scale: 0.92, creases: 1, layer: 6, papers: papers(.low, .cream, .cream), role: .cloud(0.9)),
                PopupPiece(art: .cloud, x: -0.55, z: -0.58, y: 2.35, scale: 0.78, creases: 1, layer: 5, papers: papers(.low, .cream, .cream), role: .cloud(-0.7)),
                PopupPiece(art: .streetlamp, x: -1.1, z: 0.58, scale: 0.86, creases: 2, layer: 2, papers: lamp),
                PopupPiece(art: .streetlamp, x: 1.55, z: 0.58, scale: 0.86, creases: 2, layer: 2, papers: lamp, seed: 0.5),
                PopupPiece(art: .streetlamp, x: 4.35, z: 0.58, scale: 0.86, creases: 2, layer: 2, papers: lamp, seed: 0.9),
                PopupPiece(art: .streetlamp, x: -4.0, z: 0.58, scale: 0.86, creases: 2, layer: 2, papers: lamp, seed: 0.3),
                PopupPiece(art: .tram, x: 0, z: 0.88, scale: 0.98, creases: 2, layer: 1, papers: papers(.cream, .accent, .deep), role: .tram),
                PopupPiece(art: .hedge, x: -3.35, z: 1.20, scale: 0.86, creases: 1, layer: 0, papers: hedge),
                PopupPiece(art: .hedge, x: 3.30, z: 1.20, scale: 0.80, creases: 1, layer: 0, papers: hedge, isFlipped: true, seed: 0.6),
            ]
        case .forest:
            let fern = papers(.shade, .mid, .foil)
            return [
                PopupPiece(art: .rosette, x: 2.95, z: -1.38, y: 0.25, scale: 1.25, creases: 2, layer: 7, papers: papers(.cream, .foil, .pale), role: .rosette),
                PopupPiece(art: .hills, x: -2.46, z: -1.14, scale: 1.04, creases: 2, layer: 6, papers: papers(.low, .pale, .foil), seed: 0.2),
                PopupPiece(art: .hills, x: 2.48, z: -1.08, scale: 1.01, creases: 2, layer: 6, papers: papers(.mid, .low, .foil), isFlipped: true, seed: 0.7),
                PopupPiece(art: .castle, x: -1.75, z: -0.66, scale: 1.14, creases: 4, layer: 5, papers: papers(.cream, .accent, .deep, .shade), seed: 0.4),
                PopupPiece(art: .bigFir, x: 4.35, z: -0.50, scale: 1.14, creases: 3, layer: 5, papers: papers(.deep, .shade, .foil), seed: 0.5),
                PopupPiece(art: .bigFir, x: -4.55, z: -0.52, scale: 1.22, creases: 3, layer: 5, papers: papers(.deep, .shade, .foil), seed: 0.1),
                PopupPiece(art: .longCloud, x: -3.4, z: -0.92, y: 2.45, scale: 0.90, creases: 1, layer: 6, papers: papers(.low, .cream, .cream), role: .cloud(0.8)),
                PopupPiece(art: .mushroom, x: -3.05, z: 0.78, scale: 1.05, creases: 2, layer: 1, papers: papers(.cream, .accent, .cream)),
                PopupPiece(art: .mushroom, x: -2.62, z: 0.95, scale: 0.72, creases: 2, layer: 1, papers: papers(.cream, .accent, .cream), isFlipped: true, seed: 0.5),
                PopupPiece(art: .mushroom, x: 3.95, z: 0.86, scale: 0.86, creases: 2, layer: 1, papers: papers(.cream, .foil, .cream), seed: 0.8),
                PopupPiece(art: .deer, x: 1.35, z: 0.74, scale: 1.10, creases: 2, layer: 1, papers: papers(.accent, .cream, .cream), seed: 0.4),
                PopupPiece(art: .fern, x: -0.9, z: 1.12, scale: 0.72, creases: 1, layer: 0, papers: fern, seed: 0.3),
                PopupPiece(art: .fern, x: 3.10, z: 1.18, scale: 0.80, creases: 1, layer: 0, papers: fern, isFlipped: true, seed: 0.6),
                PopupPiece(art: .fern, x: -3.9, z: 1.16, scale: 0.80, creases: 1, layer: 0, papers: fern, seed: 0.9),
            ]
        case .sea:
            let surf = papers(.mid, .cream, .foil)
            return [
                PopupPiece(art: .rosette, x: -0.55, z: -1.38, y: 0.10, scale: 1.32, creases: 2, layer: 7, papers: papers(.foil, .accent, .cream), role: .rosette),
                PopupPiece(art: .bigWave, x: -2.46, z: -1.12, scale: 1.04, creases: 2, layer: 6, papers: papers(.low, .cream, .pale), seed: 0.2),
                PopupPiece(art: .bigWave, x: 2.48, z: -1.04, scale: 1.01, creases: 2, layer: 6, papers: papers(.mid, .cream, .low), seed: 0.7),
                PopupPiece(art: .lighthouse, x: -3.05, z: -0.62, scale: 1.16, creases: 4, layer: 5, papers: papers(.cream, .accent, .foil), seed: 0.4),
                PopupPiece(art: .longCloud, x: 3.95, z: -0.86, y: 2.40, scale: 0.88, creases: 1, layer: 6, papers: papers(.low, .cream, .cream), role: .cloud(-0.8)),
                PopupPiece(art: .cloud, x: -1.45, z: -0.58, y: 2.45, scale: 0.72, creases: 1, layer: 5, papers: papers(.low, .cream, .cream), role: .cloud(0.7)),
                PopupPiece(art: .boat, x: 0, z: 0.74, scale: 1.02, creases: 2, layer: 1, papers: papers(.cream, .accent, .deep), role: .tram),
                PopupPiece(art: .surf, x: -3.45, z: 1.18, scale: 0.88, creases: 1, layer: 0, papers: surf, seed: 0.3),
                PopupPiece(art: .surf, x: 0.05, z: 1.24, scale: 0.80, creases: 1, layer: 0, papers: surf, seed: 0.6),
                PopupPiece(art: .surf, x: 3.40, z: 1.18, scale: 0.88, creases: 1, layer: 0, papers: surf, seed: 0.9),
            ]
        case .space:
            let rock = papers(.shade, .mid, .deep)
            return [
                PopupPiece(art: .planet, x: -2.15, z: -1.20, y: 1.05, scale: 1.18, creases: 2, layer: 7, papers: papers(.mid, .pale, .high), role: .planet),
                PopupPiece(art: .ring, x: -2.15, z: -1.20, y: 1.05, scale: 0.98, creases: 1, layer: 7, papers: papers(.foil, .accent, .cream), role: .ring),
                PopupPiece(art: .rosette, x: 4.05, z: -1.38, y: 1.15, scale: 0.72, creases: 2, layer: 7, papers: papers(.foil, .cream, .accent), role: .rosette),
                PopupPiece(art: .ridge, x: -2.46, z: -1.06, scale: 1.04, creases: 2, layer: 6, papers: papers(.high, .mid, .shade), seed: 0.2),
                PopupPiece(art: .ridge, x: 2.48, z: -1.00, scale: 1.01, creases: 2, layer: 6, papers: papers(.shade, .mid, .deep), isFlipped: true, seed: 0.7),
                PopupPiece(art: .star, x: 0.55, z: -0.90, y: 2.35, scale: 0.72, creases: 1, layer: 6, papers: papers(.foil, .cream, .cream), role: .cloud(0.3), seed: 0.1),
                PopupPiece(art: .star, x: -4.35, z: -0.80, y: 2.30, scale: 0.92, creases: 1, layer: 6, papers: papers(.foil, .cream, .cream), role: .cloud(-0.4), seed: 0.6),
                PopupPiece(art: .star, x: -0.35, z: -0.70, y: 1.90, scale: 0.50, creases: 1, layer: 5, papers: papers(.foil, .cream, .cream), role: .cloud(0.5), seed: 0.4),
                PopupPiece(art: .dome, x: -3.65, z: 0.66, scale: 0.92, creases: 2, layer: 1, papers: papers(.cream, .low, .foil), seed: 0.4),
                PopupPiece(art: .dome, x: 3.55, z: 0.70, scale: 0.74, creases: 2, layer: 1, papers: papers(.cream, .accent, .foil), isFlipped: true, seed: 0.8),
                PopupPiece(art: .rover, x: 0, z: 0.88, scale: 0.92, creases: 2, layer: 1, papers: papers(.cream, .accent, .foil), role: .tram),
                PopupPiece(art: .ridge, x: 0.0, z: 1.24, scale: 0.34, creases: 1, layer: 0, papers: rock, seed: 0.9),
                PopupPiece(art: .ridge, x: 4.0, z: 1.20, scale: 0.30, creases: 1, layer: 0, papers: rock, isFlipped: true, seed: 0.5),
                PopupPiece(art: .ridge, x: -4.1, z: 1.20, scale: 0.30, creases: 1, layer: 0, papers: rock, seed: 0.3),
            ]
        }
    }
}
