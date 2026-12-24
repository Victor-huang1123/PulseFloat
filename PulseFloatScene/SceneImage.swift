import CoreGraphics
import Foundation
import PulseFloatCore

/// 每幀耗時（毫秒）。CPU 與 GPU 分開量：CPU 是主執行緒上的 update + SceneKit encode，
/// GPU 是 command buffer 的 gpuEndTime − gpuStartTime（即時畫面會落後 1–2 幀回報）。
public struct SceneTiming: Sendable, Equatable {
    public var cpuUpdateMs: Double = 0
    public var cpuEncodeMs: Double = 0
    public var gpuMs: Double = 0
    public var renderedFrames = 0
    public var skippedFrames = 0
    public var cpuMs: Double { cpuUpdateMs + cpuEncodeMs }
}

/// 離屏渲染的結果：BGRA8、premultiplied alpha（光暈可能是 alpha 0 的加法光）。
public struct SceneImage: Sendable {
    public let width: Int
    public let height: Int
    /// 每列 width × 4 bytes，B G R A。
    public let pixels: [UInt8]
    public let timing: SceneTiming

    /// 疊在純色或上下漸層背景上（premultiplied over：out = src + bg × (1 − α)），回傳不透明的 CGImage。
    public func composited(top: RGB, bottom: RGB) -> CGImage? {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        var y = 0
        while y < height {
            let t = height > 1 ? Double(y) / Double(height - 1) : 0
            let bg = SculptureStyleColors.mix(top, bottom, t)
            var x = 0
            while x < width {
                let i = (y * width + x) * 4
                let a = Double(pixels[i + 3]) / 255
                out[i] = UInt8(min(255, Double(pixels[i]) + Double(bg.blue) * (1 - a)))
                out[i + 1] = UInt8(min(255, Double(pixels[i + 1]) + Double(bg.green) * (1 - a)))
                out[i + 2] = UInt8(min(255, Double(pixels[i + 2]) + Double(bg.red) * (1 - a)))
                out[i + 3] = 255
                x += 1
            }
            y += 1
        }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: SceneMaterials.sRGB, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 不透明（alpha > 0）或發光（RGB > 0）像素的比例。
    public var visibleRatio: Double {
        var count = 0
        var i = 0
        while i < pixels.count {
            if pixels[i + 3] > 0 || pixels[i] > 4 || pixels[i + 1] > 4 || pixels[i + 2] > 4 { count += 1 }
            i += 4
        }
        return pixels.isEmpty ? 0 : Double(count) / Double(pixels.count / 4)
    }
}
