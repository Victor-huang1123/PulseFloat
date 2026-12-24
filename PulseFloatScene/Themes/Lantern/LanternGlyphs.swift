import CoreGraphics
import CoreText
import Foundation
import Metal
import PulseFloatCore

/// 燈上的毛筆字：開始時用 Core Text 畫一次，4×3 格、每格一個字。
@MainActor
enum LanternGlyphs {
    static let characters = ["福", "安", "樂", "願", "夢", "光", "春", "和", "喜", "平", "康", "緣"]
    private static let cell = 256, columns = 4, rows = 3

    /// 由最像毛筆的開始找；沒有安裝時系統會換成別的字型，要比對名稱。最後一定有系統字型可用。
    private static let candidates = ["WeibeiTC-Bold", "STXingkaiTC-Bold", "STKaitiTC-Black", "BiauKaiTC-Regular", "STKaiti", "STSongti-TC-Black"]

    private static func font(_ size: CGFloat) -> CTFont {
        let text = Array(characters.joined().utf16)
        var glyphs = [CGGlyph](repeating: 0, count: text.count)
        for name in candidates {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            if CTFontCopyPostScriptName(font) as String == name, CTFontGetGlyphsForCharacters(font, text, &glyphs, text.count) { return font }
        }
        return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, "zh-Hant" as CFString) ?? CTFontCreateWithName("PingFangTC-Semibold" as CFString, size, nil)
    }

    /// 單通道、含 mipmap 的圖集；縮小的層由 GPU 產生。
    static func atlas(_ pass: GPUPass) -> (any MTLTexture)? {
        let width = cell * columns, height = cell * rows
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = bitmap.data else { return nil }
        let font = font(CGFloat(cell) * 0.90), side = CGFloat(cell)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        for (index, character) in characters.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: character, attributes: attributes))
            // 以筆畫的實際範圍置中，字才不會偏一邊。
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let x = CGFloat(index % columns) * side, y = CGFloat(rows - 1 - index / columns) * side
            bitmap.textPosition = CGPoint(x: x + (side - ink.width) / 2 - ink.minX, y: y + (side - ink.height) / 2 - ink.minY)
            CTLineDraw(line, bitmap)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = pass.context.uploadStorageMode
        guard let made = pass.context.device.makeTexture(descriptor: descriptor) else { return nil }
        made.label = "lantern glyphs"
        made.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: bitmap.bytesPerRow)
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: made)
            blit.endEncoding()
        }
        return made
    }
}
