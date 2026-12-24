import CoreGraphics
import CoreText
import Foundation
import simd

/// 把一行字的筆畫取樣成點（無人機、金粉排字用）。只在節日開始時算一次。
enum GlyphPoints {
    /// 字型的 PostScript 名稱與大小無關；找不到時由 Core Text 換成系統字型，字仍然排得出來。
    enum Face: String {
        /// 連筆的英文書寫體。
        case script = "SnellRoundhand"
        /// 圓角粗體數字。
        case digits = "ArialRoundedMTBold"
        /// 細筆畫的中文：點沿著筆畫走，不會糊成一塊。
        case chinese = "PingFangTC-Regular"
    }

    /// 剛好 count 個點（字寫不出來時為空），高度的單位是字的外框高（0 頂…1 底），x 以外框中心為 0，兩軸同一個比例。
    /// even 為 true 時用最遠點取樣，點距均勻、輪廓清楚（O(格數 × 點數)，給幾百個點用）；否則平均抽樣再加一點抖動。
    static func sample(_ text: String, face: Face, count: Int, even: Bool) -> [SIMD2<Float>] {
        let font = CTFontCreateWithName(face.rawValue as CFString, 200, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard count > 0, box.width > 1, box.height > 1, box.width.isFinite, box.height.isFinite else { return [] }
        // 先粗略畫一次量面積，再選出「格數略多於需要」的解析度。
        guard let rough = raster(line, box, scale: 0.4) else { return [] }
        let wanted = Double(count) * (even ? 7 : 2.2), scale = min(4, 0.4 * (wanted / Double(max(1, rough.cells.count))).squareRoot())
        guard let fine = raster(line, box, scale: scale), !fine.cells.isEmpty else { return [] }
        let picked = even ? spread(fine.cells, count) : (0..<count).map { fine.cells[$0 * fine.cells.count / count] }
        let height = Float(box.height * scale), half = Float(box.width * scale) / 2
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(count)
        for (index, cell) in picked.enumerated() {
            let jitter = even ? SIMD2<Float>(0, 0) : SIMD2(SnowLayout.hash(index, 3), SnowLayout.hash(index, 4)) * 0.6 - 0.3
            points.append((cell + jitter - SIMD2(half, 0)) / height)
        }
        return points
    }

    private static func raster(_ line: CTLine, _ box: CGRect, scale: Double) -> (cells: [SIMD2<Float>], width: Int)? {
        let width = Int((box.width * scale).rounded(.up)) + 2, height = Int((box.height * scale).rounded(.up)) + 2
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.scaleBy(x: scale, y: scale)
            context.textPosition = CGPoint(x: -box.minX, y: -box.minY)
            CTLineDraw(line, context)
            return true
        }
        guard drawn else { return nil }
        // 逐欄由左到右：索引的順序就是書寫的順序。
        var cells: [SIMD2<Float>] = [], x = 0
        while x < width {
            var y = 0
            while y < height {
                if bytes[y * width + x] > 110 { cells.append(SIMD2(Float(x) + 0.5, Float(y) + 0.5)) }
                y += 1
            }
            x += 1
        }
        return (cells, width)
    }

    /// 最遠點取樣：每次挑離已選的點最遠的一格。格子不夠時重複使用。
    private static func spread(_ cells: [SIMD2<Float>], _ count: Int) -> [SIMD2<Float>] {
        var picked: [SIMD2<Float>] = [cells[0]]
        picked.reserveCapacity(count)
        var distance = [Float](repeating: .infinity, count: cells.count)
        cells.withUnsafeBufferPointer { cells in
            distance.withUnsafeMutableBufferPointer { distance in
                while picked.count < count {
                    let last = picked[picked.count - 1]
                    var best = 0, far: Float = -1, i = 0
                    while i < cells.count {
                        let near = min(distance[i], simd_distance_squared(cells[i], last))
                        distance[i] = near
                        if near > far { far = near; best = i }
                        i += 1
                    }
                    picked.append(far > 0 ? cells[best] : cells[picked.count % cells.count])
                }
            }
        }
        return picked
    }
}
