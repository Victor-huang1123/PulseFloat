import CoreGraphics
import Metal
import PulseFloatCore
import simd

/// 粒子要排成的圖：歌曲封面、App 圖示，或（沒有圖時）用目前配色畫的黑膠唱片。
struct CoverSource {
    enum Kind: Float { case cover = 0, icon = 1, record = 2 }

    var kind: Kind = .record
    var texture: (any MTLTexture)?
    /// 圖片裡真正有內容的範圍（uv 原點與大小）；圖示四周常有一圈透明邊。
    var crop = SIMD4<Float>(0, 0, 1, 1)
    /// 絲流用的三個代表色（低頻、中頻、高頻）；唱片改用設定的配色。
    var tints: [SIMD3<Float>] = []

    static var record: CoverSource { CoverSource() }

    @MainActor
    static func make(_ artwork: CenterArtwork?, context: GPUContext) -> CoverSource {
        guard let artwork, let texture = ArtworkTexture.upload(artwork.image, context: context) else { return record }
        let digest = Digest(artwork.image)
        return CoverSource(kind: artwork.kind == .cover ? .cover : .icon, texture: texture,
                           crop: artwork.kind == .cover ? SIMD4(0, 0, 1, 1) : digest.bounds, tints: digest.tints)
    }

    /// 換圖時算一次的摘要：內容範圍與代表色。
    private struct Digest {
        private static let side = 32
        var bounds = SIMD4<Float>(0, 0, 1, 1)
        var tints = [SIMD3<Float>](repeating: SIMD3(repeating: 0.7), count: 3)

        init(_ image: CGImage) {
            let side = Self.side
            guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: SceneMaterials.sRGB,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            bitmap.interpolationQuality = .medium
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            guard let data = bitmap.data else { return }
            let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
            // 每個通道 5 階的色彩直方圖。
            var sums = [SIMD4<Float>](repeating: .zero, count: 125)
            var low = SIMD2<Int>(side, side), high = SIMD2<Int>(-1, -1)
            var index = 0
            while index < side * side {
                let alpha = Float(bytes[index * 4 + 3]) / 255
                if alpha > 0.5 {
                    let color = simd_min(SIMD3(Float(bytes[index * 4]), Float(bytes[index * 4 + 1]), Float(bytes[index * 4 + 2])) / 255 / alpha, SIMD3(repeating: 1))
                    let bin = color * 4.99
                    sums[Int(bin.x) * 25 + Int(bin.y) * 5 + Int(bin.z)] += SIMD4(color, 1)
                    let cell = SIMD2(index % side, index / side)
                    low = SIMD2(min(low.x, cell.x), min(low.y, cell.y))
                    high = SIMD2(max(high.x, cell.x), max(high.y, cell.y))
                }
                index += 1
            }
            guard high.x >= low.x, high.y >= low.y else { return }
            let span = Float(max(high.x - low.x, high.y - low.y) + 1) / Float(side)
            let center = SIMD2(Float(low.x + high.x + 1), Float(low.y + high.y + 1)) / Float(2 * side)
            bounds = SIMD4(center.x - span / 2, center.y - span / 2, span, span)
            tints = Self.pick(sums)
        }

        /// 依「面積 × 鮮豔」挑第一色，之後再乘上與已選顏色的距離，得到三個有差異但都屬於封面的顏色。
        private static func pick(_ sums: [SIMD4<Float>]) -> [SIMD3<Float>] {
            var chosen: [SIMD3<Float>] = []
            while chosen.count < 3 {
                var best: Float = -1, winner = chosen.last ?? SIMD3(repeating: 0.7)
                var index = 0
                while index < sums.count {
                    let bin = sums[index]
                    index += 1
                    guard bin.w > 1.5 else { continue }
                    let color = SIMD3(bin.x, bin.y, bin.z) / bin.w
                    let peak = color.max(), chroma = peak - color.min()
                    var score = bin.w.squareRoot() * (0.12 + chroma) * (0.35 + peak)
                    var other = 0
                    while other < chosen.count {
                        score *= min(1, 0.04 + simd_distance(color, chosen[other]))
                        other += 1
                    }
                    if score > best { best = score; winner = color }
                }
                chosen.append(winner)
            }
            // 低頻用最飽滿的主色，高頻用最亮的，和「高音明亮」的直覺一致。
            let rest = CoverSource.luma(chosen[1]) <= CoverSource.luma(chosen[2]) ? [chosen[1], chosen[2]] : [chosen[2], chosen[1]]
            return ([chosen[0]] + rest).map(CoverSource.legible)
        }
    }

    fileprivate static func luma(_ color: SIMD3<Float>) -> Float { simd_dot(color, SIMD3(0.2126, 0.7152, 0.0722)) }

    /// 絲流是直接疊在桌布上的細線：太暗在深色桌布、太亮在淺色桌布都會消失，把亮度拉回中間並保留色相。
    static func legible(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let value = luma(color)
        if value < 0.40 {
            let scaled = color * min(2.6, 0.40 / max(0.02, value))
            let peak = scaled.max()
            let bounded = peak > 1 ? scaled / peak : scaled
            return bounded + (SIMD3(repeating: 1) - bounded) * min(1, max(0, 0.40 - luma(bounded)))
        }
        guard value > 0.70 else { return color }
        // 壓暗的同時補一點飽和度，不然奶油色會變成灰色。
        let dimmed = color * (0.70 / value), gray = SIMD3<Float>(repeating: 0.70)
        return simd_clamp(gray + (dimmed - gray) * 1.4, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }
}
