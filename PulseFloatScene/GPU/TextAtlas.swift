import CoreGraphics
import CoreText
import Foundation
import Metal
import PulseFloatCore

/// 給 `Canvas2D` 用的文字圖集：用 Core Text 把字畫成單通道遮罩並快取，GPU 上再上色。
/// 等寬字逐字快取（跳動的數字不會塞滿圖集），其他字型整行快取。只在主執行緒使用。
@MainActor
final class TextAtlas {
    struct Glyph {
        /// 圖集裡的位置（像素；左上、右下）。
        var uv = SIMD4<Float>(0, 0, 0, 0)
        /// 相對基線起點的位置與大小（pt，y 向下）。
        var origin = SIMD2<Float>(0, 0)
        var size = SIMD2<Float>(0, 0)
        /// 前進寬度（pt）。
        var advance: Float = 0
    }

    struct Font: Hashable {
        var size: Float
        var mono: Bool
        var weight: Weight
        enum Weight: Hashable { case light, regular, bold }
    }

    private struct Key: Hashable {
        let text: String
        let font: Font
        let halo: Bool
        let scale: Float
    }

    static let side = 1024
    private let context: GPUContext
    private(set) var texture: (any MTLTexture)?
    private var glyphs: [Key: Glyph] = [:]
    private var fonts: [Font: CTFont] = [:]
    private var x = 1, y = 1, rowHeight = 0
    private var height = TextAtlas.side

    init(context: GPUContext) {
        self.context = context
        texture = makeTexture(height: height)
    }

    /// 每幀開始時呼叫。用掉四分之三就換一張新的貼圖重來，這一幀才不會畫到一半放不下；
    /// 還沒畫完的前幾幀仍握著舊貼圖，不會取樣到被覆寫的字。
    func beginFrame() {
        guard y + rowHeight > height * 3 / 4, let fresh = makeTexture(height: height) else { return }
        texture = fresh
        glyphs.removeAll(keepingCapacity: true)
        fonts.removeAll(keepingCapacity: true)
        x = 1; y = 1; rowHeight = 0
    }

    private func makeTexture(height: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.side, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        let made = context.device.makeTexture(descriptor: descriptor)
        made?.label = "text atlas"
        return made
    }

    /// 一幀的文字多到放不下：換成兩倍高的貼圖並搬過去。位置以像素記錄，這一幀已經排好的字仍然有效。
    private func grow() -> Bool {
        guard let old = texture, height < 8192, let taller = makeTexture(height: height * 2) else { return false }
        var texels = [UInt8](repeating: 0, count: Self.side * height)
        let region = MTLRegionMake2D(0, 0, Self.side, height)
        old.getBytes(&texels, bytesPerRow: Self.side, from: region, mipmapLevel: 0)
        taller.replace(region: region, mipmapLevel: 0, withBytes: texels, bytesPerRow: Self.side)
        texture = taller
        height *= 2
        return true
    }

    /// 取得（或畫出）一段文字；halo 為 true 時是加粗的外框遮罩。記憶體不足時回傳 nil。
    func glyph(_ text: String, font: Font, halo: Bool, scale: Float) -> Glyph? {
        let key = Key(text: text, font: font, halo: halo, scale: scale)
        if let hit = glyphs[key] { return hit }
        guard let made = rasterize(key) else { return nil }
        glyphs[key] = made
        return made
    }

    private func rasterize(_ key: Key) -> Glyph? {
        let ctFont = font(key.font)
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        if key.halo {
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: -18)
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = CGColor(gray: 1, alpha: 1)
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: key.text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let pad: CGFloat = key.halo ? CGFloat(key.font.size) * 0.14 + 2 : 1.5
        let widthPt = advance + pad * 2, heightPt = ascent + descent + pad * 2
        // 比圖集還寬的一行降低解析度，總比整行消失好。
        let scale = min(CGFloat(key.scale), CGFloat(Self.side - 4) / widthPt)
        let w = Int((widthPt * scale).rounded(.up)), h = Int((heightPt * scale).rounded(.up))
        var glyph = Glyph(advance: Float(advance))
        guard advance > 0, w > 0, h > 0, w < Self.side - 2, h < Self.side - 2 else { return glyph }
        if x + w + 1 > Self.side { x = 1; y += rowHeight + 1; rowHeight = 0 }
        while y + h + 1 > height {
            guard grow() else { return nil }
        }
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = bitmap.data else { return nil }
        bitmap.setShouldSmoothFonts(false)
        // 外框轉角用圓的，小字的尖角才不會長刺。
        bitmap.setLineJoin(.round)
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.textPosition = CGPoint(x: pad, y: descent + pad)
        CTLineDraw(line, bitmap)
        texture?.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: bitmap.bytesPerRow)
        glyph.uv = SIMD4(Float(x), Float(y), Float(x + w), Float(y + h))
        glyph.size = SIMD2(Float(w), Float(h)) / Float(scale)
        glyph.origin = SIMD2(Float(-pad), Float(descent + pad) - glyph.size.y)
        x += w + 1
        rowHeight = max(rowHeight, h)
        return glyph
    }

    private func font(_ key: Font) -> CTFont {
        if let hit = fonts[key] { return hit }
        let size = CGFloat(key.size)
        var font: CTFont
        if key.mono {
            font = CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) ?? CTFontCreateWithName("Menlo" as CFString, size, nil)
            if key.weight == .bold { font = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) ?? font }
        } else {
            font = CTFontCreateUIFontForLanguage(key.weight == .bold ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
            if key.weight == .light {
                let descriptor = CTFontDescriptorCreateWithAttributes([
                    kCTFontTraitsAttribute: [kCTFontWeightTrait: NSNumber(value: -0.4)],
                    kCTFontFamilyNameAttribute: CTFontCopyFamilyName(font),
                ] as CFDictionary)
                font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            }
        }
        fonts[key] = font
        return font
    }
}
