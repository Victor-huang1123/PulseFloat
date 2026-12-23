import CoreGraphics
import Metal
import PulseFloatCore

/// 正在播放的封面在 GPU 上的貼圖，附換圖時的交叉淡入進度。只在主執行緒使用。
@MainActor
public final class ArtworkTexture {
    /// 目前的圖（nil 表示沒有）。
    public private(set) var current: (any MTLTexture)?
    /// 正在淡出的上一張。
    public private(set) var previous: (any MTLTexture)?
    /// 目前圖片的種類（封面裁圓、App 圖示保留形狀）。
    public private(set) var kind: CenterArtwork.Kind = .cover
    public private(set) var previousKind: CenterArtwork.Kind = .cover
    /// 換圖進度 0（剛換）...1（完成）。
    public private(set) var progress: Float = 1
    /// 圖片（id 或種類）改變的次數。
    public private(set) var generation = 0
    private var artwork: CenterArtwork?
    private let context: GPUContext

    public init(context: GPUContext) { self.context = context }

    public var isSettled: Bool { progress >= 1 }

    /// 換圖；同一個 id 不重新上傳。回傳是否真的換了。
    @discardableResult
    public func set(_ next: CenterArtwork?) -> Bool {
        guard next != artwork else { return false }
        artwork = next
        previous = current
        previousKind = kind
        current = next.flatMap { Self.upload($0.image, context: context) }
        kind = next?.kind ?? kind
        progress = 0
        generation += 1
        return true
    }

    /// 前進淡入（duration 秒完成）。
    public func update(dt: Double, duration: Float) {
        guard progress < 1 else { return }
        let step = dt.isFinite ? Float(min(0.05, max(0, dt))) : 0
        progress = duration > 0 ? min(1, progress + step / duration) : 1
        if progress >= 1 { previous = nil }
    }

    /// 上傳成含 mipmap 的 sRGB 編碼、premultiplied 貼圖（第一列在上）。
    public static func upload(_ image: CGImage, context: GPUContext) -> (any MTLTexture)? {
        let width = min(1024, image.width), height = min(1024, image.height)
        guard width > 0, height > 0,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: SceneMaterials.sRGB,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let data = bitmap.data, let texture = context.device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: bitmap.bytesPerRow)
        if texture.mipmapLevelCount > 1, let commandBuffer = context.queue.makeCommandBuffer(), let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commandBuffer.commit()
        }
        texture.label = "artwork"
        return texture
    }
}
