import CoreGraphics
import CoreText
import Foundation
import Metal

/// 只在尺寸改變時重做的底：和紙紋理（GPU 算）與直書的畫題「聲浪」（Core Text 畫一次）。
@MainActor
final class UkiyoBake {
    private let context: GPUContext
    /// r 紙的明暗（纖維與厚薄）、g 木紋的著墨濃淡、b 紙的形狀、a 影子。
    private(set) var paper: (any MTLTexture)?
    /// 兩個字上下排的單通道遮罩，含 mipmap。
    private(set) var title: (any MTLTexture)?

    init(context: GPUContext) { self.context = context }

    func prepare(_ pass: GPUPass, view: UkiyoView) {
        if title == nil { title = makeTitle(pass) }
        guard paper?.width != pass.width || paper?.height != pass.height else { return }
        paper = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "ukiyo washi")
        pass.fullscreen(context.renderPipeline(UkiyoShaders.source, fragment: "ukiyo_washi_fragment", format: .rgba8Unorm), to: paper, label: "ukiyo washi") {
            $0.setUniforms(view, index: 0)
        }
    }

    private func makeTitle(_ pass: GPUPass) -> (any MTLTexture)? {
        let side = 96, height = side * 2
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: side, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        guard let texture = context.device.makeTexture(descriptor: descriptor),
              let bitmap = CGContext(data: nil, width: side, height: height, bitsPerComponent: 8, bytesPerRow: side,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = bitmap.data else { return nil }
        texture.label = "ukiyo title"
        let font = CTFontCreateWithName("HiraMinProN-W6" as CFString, CGFloat(side) * 0.94, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        for (row, character) in ["聲", "浪"].enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: character, attributes: attributes))
            let box = CTLineGetImageBounds(line, bitmap)
            bitmap.textPosition = CGPoint(x: CGFloat(side) / 2 - box.midX, y: CGFloat(side) * (row == 0 ? 1.5 : 0.5) - box.midY)
            CTLineDraw(line, bitmap)
            bitmap.textPosition = .zero
        }
        texture.replace(region: MTLRegionMake2D(0, 0, side, height), mipmapLevel: 0, withBytes: data, bytesPerRow: side)
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        return texture
    }
}
