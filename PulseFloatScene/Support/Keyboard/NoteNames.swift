import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

/// 88 個鍵的音名（A0...C8，黑鍵用升記號）與它們的排字。
enum NoteNames {
    /// 字形在 `NoteGlyphs` 裡的順序：前面 17 個給音名，其餘只有和弦名用到。
    static let glyphs: [String] = ["C", "D", "E", "F", "G", "A", "B", "♯", "0", "1", "2", "3", "4", "5", "6", "7", "8",
                                   "9", "♭", "/", "m", "a", "j", "s", "u", "d", "i", "g"]
    private static let scale: [(letter: Int, isSharp: Bool)] = [(0, false), (0, true), (1, false), (1, true), (2, false), (3, false), (3, true), (4, false), (4, true), (5, false), (5, true), (6, false)]

    /// 一個鍵的字形：字母、升記號（沒有時是 -1）、八度。
    static let parts: [SIMD3<Int>] = (0..<88).map { key in
        let step = scale[(key + 9) % 12]
        return SIMD3(step.letter, step.isSharp ? 7 : -1, 8 + (key + 9) / 12)
    }

    static func text(_ key: Int) -> String {
        let part = parts[key]
        return glyphs[part.x] + (part.y >= 0 ? glyphs[part.y] : "") + glyphs[part.z]
    }

    /// 升記號與八度比字母小一點：字母最先被看到，黑鍵的名字也比較窄。
    static let sharpScale: Float = 0.80, octaveScale: Float = 0.82
}

/// 一個字的一份資料，與 MSL 的 `NoteGlyph` 逐位元相同。
struct NoteGlyph: BitwiseCopyable {
    /// 字格中心 x、y（px）、字級（px）、字形。
    var place: SIMD4<Float>
    /// 字的顏色（sRGB、直 alpha）。
    var ink: SIMD4<Float>
    /// 外框的顏色（直 alpha）。
    var rim: SIMD4<Float>
}

/// 音名與和弦名用的距離場字形：一張小貼圖畫得出任何大小、帶外框的清楚小字。字形整個行程只烘焙一次。
struct NoteGlyphs {
    /// 排好的一行字：每個字的字形、大小（字級的倍數）與抬高多少；最多 16 個字。
    struct Line: Equatable {
        private(set) var glyphs = SIMD16<Int8>(repeating: 0), scales = SIMD16<Float>(repeating: 0), raises = SIMD16<Float>(repeating: 0)
        private(set) var count = 0
        /// 整行有多寬（字級的倍數）。
        private(set) var width: Float = 0

        mutating func add(_ glyph: Int, scale: Float, raise: Float) {
            guard count < 16 else { return }
            (glyphs[count], scales[count], raises[count]) = (Int8(glyph), scale, raise)
            width += atlas.advances[glyph] * scale
            count += 1
        }
    }

    /// 每個字格的像素、字級、距離場涵蓋的距離（px）。
    private static let cell = 64, em: Float = 42, reach: Float = 11
    private struct Atlas {
        var texels: [UInt8]
        /// 每個字形的前進寬度（字級的倍數）。
        var advances: [Float]
    }
    private static let atlas = bake()
    let texture: (any MTLTexture)?

    @MainActor
    init(context: GPUContext) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.cell * NoteNames.glyphs.count, height: Self.cell, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        texture = context.device.makeTexture(descriptor: descriptor)
        texture?.label = "note glyphs"
        texture?.replace(region: MTLRegionMake2D(0, 0, descriptor.width, descriptor.height), mipmapLevel: 0, withBytes: Self.atlas.texels, bytesPerRow: descriptor.width)
    }

    /// 每個鍵的名字有多寬（字級的倍數）。
    static let widths: [Float] = NoteNames.parts.map { part in
        atlas.advances[part.x] + (part.y >= 0 ? atlas.advances[part.y] * NoteNames.sharpScale : 0) + atlas.advances[part.z] * NoteNames.octaveScale
    }

    /// 加上一個音名；center 是大寫字母的正中央（px），size 是字級（px）。
    static func append(_ key: Int, to glyphs: inout [NoteGlyph], center: SIMD2<Float>, size: Float, ink: SIMD4<Float>, rim: SIMD4<Float>) {
        let part = NoteNames.parts[key]
        var x = center.x - widths[key] * size * 0.5
        func add(_ glyph: Int, _ scale: Float, raise: Float) {
            let wide = atlas.advances[glyph] * size * scale
            glyphs.append(NoteGlyph(place: SIMD4(x + wide * 0.5, center.y - raise * size, size * scale, Float(glyph)), ink: ink, rim: rim))
            x += wide
        }
        add(part.x, 1, raise: 0)
        if part.y >= 0 { add(part.y, NoteNames.sharpScale, raise: 0.05) }
        // 八度與字母同一條基線。
        add(part.z, NoteNames.octaveScale, raise: -0.35 * (1 - NoteNames.octaveScale))
    }

    /// 和弦名的一行字：根音最大，種類與斜線後面的低音小一點，同一條基線；升降記號靠上。
    static func line(_ chord: Chord) -> Line {
        var line = Line(), scale: Float = 1
        for (index, letter) in chord.name.enumerated() {
            guard let glyph = NoteNames.glyphs.firstIndex(of: String(letter)) else { continue }
            if index > 0, scale == 1, letter != "♯", letter != "♭" { scale = 0.66 }
            let isRaised = (letter == "♯" || letter == "♭") && scale == 1
            line.add(glyph, scale: isRaised ? 0.74 : scale, raise: isRaised ? 0.13 : -0.35 * (1 - scale))
        }
        return line
    }

    /// 從 start（第一個字的左緣、大寫字母的中線，px）往右排一行字。
    static func append(_ line: Line, to glyphs: inout [NoteGlyph], start: SIMD2<Float>, size: Float, ink: SIMD4<Float>, rim: SIMD4<Float>) {
        var x = start.x, i = 0
        while i < line.count {
            let glyph = Int(line.glyphs[i]), scale = line.scales[i], wide = atlas.advances[glyph] * size * scale
            glyphs.append(NoteGlyph(place: SIMD4(x + wide * 0.5, start.y - line.raises[i] * size, size * scale, Float(glyph)), ink: ink, rim: rim))
            x += wide
            i += 1
        }
    }

    // MARK: - 烘焙

    private static func bake() -> Atlas {
        let width = cell * NoteNames.glyphs.count
        var atlas = Atlas(texels: [UInt8](repeating: 0, count: width * cell), advances: [])
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, CGFloat(em), nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(em), nil)
        let middle = CTFontGetCapHeight(font) * 0.5
        for (index, glyph) in NoteNames.glyphs.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: glyph, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]))
            let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
            atlas.advances.append(Float(advance) / em)
            guard let bitmap = CGContext(data: nil, width: cell, height: cell, bitsPerComponent: 8, bytesPerRow: cell, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = bitmap.data else { continue }
            bitmap.setShouldSmoothFonts(false)
            bitmap.textPosition = CGPoint(x: (CGFloat(cell) - advance) * 0.5, y: CGFloat(cell) * 0.5 - middle)
            CTLineDraw(line, bitmap)
            let coverage = data.assumingMemoryBound(to: UInt8.self), rowBytes = bitmap.bytesPerRow
            var outside = [Float](repeating: 0, count: cell * cell), inside = outside, i = 0
            while i < cell * cell {
                let a = Float(coverage[i / cell * rowBytes + i % cell]) / 255
                outside[i] = a >= 1 ? 0 : (a <= 0 ? 1e6 : pow(max(0, 0.5 - a), 2))
                inside[i] = a <= 0 ? 0 : (a >= 1 ? 1e6 : pow(max(0, a - 0.5), 2))
                i += 1
            }
            spread(&outside)
            spread(&inside)
            i = 0
            while i < cell * cell {
                let distance = inside[i].squareRoot() - outside[i].squareRoot()
                atlas.texels[i / cell * width + index * cell + i % cell] = UInt8(min(255, max(0, (distance / reach * 0.5 + 0.5) * 255)))
                i += 1
            }
        }
        return atlas
    }

    /// 平方距離的二維轉換：先沿著欄、再沿著列各做一次一維的下包絡線。
    private static func spread(_ grid: inout [Float]) {
        var line = [Float](repeating: 0, count: cell), hull = [Int](repeating: 0, count: cell), edge = [Float](repeating: 0, count: cell + 1)
        for (stride, step) in [(1, cell), (cell, 1)] {
            var row = 0
            while row < cell {
                var q = 0
                while q < cell { line[q] = grid[row * stride + q * step]; q += 1 }
                var k = 0
                (hull[0], edge[0], edge[1]) = (0, -.infinity, .infinity)
                q = 1
                while q < cell {
                    func cross() -> Float { (line[q] + Float(q * q) - line[hull[k]] - Float(hull[k] * hull[k])) / Float(2 * (q - hull[k])) }
                    var s = cross()
                    while k > 0, s <= edge[k] { k -= 1; s = cross() }
                    k += 1
                    (hull[k], edge[k], edge[k + 1]) = (q, s, .infinity)
                    q += 1
                }
                (k, q) = (0, 0)
                while q < cell {
                    while edge[k + 1] < Float(q) { k += 1 }
                    grid[row * stride + q * step] = Float((q - hull[k]) * (q - hull[k])) + line[hull[k]]
                    q += 1
                }
                row += 1
            }
        }
    }

    /// 接在主題的 MSL 前面；主題自己宣告 vertex 與 fragment（函式名稱不能重複）。
    static let shader = """
    struct NoteGlyph {
        float4 place;  // 字格中心（px）、字級（px）、字形
        float4 ink;    // 字的顏色（直 alpha）
        float4 rim;    // 外框的顏色（直 alpha）
    };
    struct NoteGlyphOut {
        float4 position [[position]];
        float2 uv;
        float size [[flat]];
        float4 ink [[flat]];
        float4 rim [[flat]];
    };
    constant float note_cell = \(Float(cell) / em), note_reach = \(reach / em), note_count = \(Float(NoteNames.glyphs.count));

    // view 是畫面的寬高（px）。
    inline NoteGlyphOut note_glyph_place(uint vid, NoteGlyph g, float2 view) {
        float2 q = float2(vid & 1, vid >> 1);
        float2 at = g.place.xy + (q - 0.5) * note_cell * g.place.z;
        NoteGlyphOut out;
        out.position = float4(at.x / view.x * 2 - 1, 1 - at.y / view.y * 2, 0, 1);
        out.uv = float2((g.place.w + q.x) / note_count, q.y);
        out.size = g.place.z;
        out.ink = g.ink;
        out.rim = g.rim;
        return out;
    }
    // 直的字加上一圈外框；外框外緣柔和，疊在任何桌布上都讀得出來。
    inline float4 note_glyph_ink(NoteGlyphOut in, texture2d<float> atlas) {
        float edge = (atlas.sample(linearClamp, in.uv).r - 0.5) * 2 * note_reach * in.size;   // 離字緣幾個像素，字裡是正的
        float fill = saturate(edge + 0.5) * in.ink.a, width = 0.115 * in.size;
        float rim = smoothstep(-width - 1.3, -width * 0.55, edge) * in.rim.a;
        float4 c = float4(in.rim.rgb, 1) * rim;
        return c * (1 - fill) + float4(in.ink.rgb, 1) * fill;
    }

    """
}
