import Foundation


/// 頻段 → 地形欄的空間核：低頻寬（寬廣的山）、高頻窄（細緻的稜線）。只在欄數或頻段數改變時重建。
///
/// 核是高斯差（DoG）：(1 + k)·G(σ) − k·G(3σ)。寬的負瓣把整片高原壓低、讓頻譜上的峰（音高、共振）站出來，
/// 所以地形有山也有谷，而不是一整片毯子。
struct TerrainKernel {
    let columns: Int
    let bands: Int
    /// 每欄最多幾個權重。
    let taps: Int
    /// 每欄第一個頻段。
    let start: [Int]
    /// 每欄實際的權重數。
    let count: [Int]
    /// columns × taps 個權重（每欄總和為 1，可能有負值）。
    let weights: [Float]

    /// 峰值強調量 k。
    static let emphasis = 0.55

    /// 第 j 欄（對數頻率位置 u = j/(columns−1)）的高斯寬度（以頻段為單位，64 頻段時低頻 2.6、高頻 0.45）。
    static func sigma(u: Double, bands: Int) -> Double {
        let scale = Double(max(bands, 1)) / 64
        return max(0.35, scale * (2.6 + (0.45 - 2.6) * pow(min(1, max(0, u)), 0.75)))
    }

    init(columns: Int, bands: Int) {
        self.columns = max(1, columns)
        self.bands = max(0, bands)
        let maxSigma = Self.sigma(u: 0, bands: self.bands)
        taps = max(1, min(self.bands, 2 * Int((maxSigma * 7.5).rounded(.up)) + 1))
        var start = [Int](repeating: 0, count: self.columns)
        var count = [Int](repeating: 0, count: self.columns)
        var weights = [Float](repeating: 0, count: self.columns * taps)
        var narrow = [Double](repeating: 0, count: taps)
        var wide = [Double](repeating: 0, count: taps)
        let k = Self.emphasis
        var j = 0
        while j < self.columns, self.bands > 0 {
            let u = self.columns > 1 ? Double(j) / Double(self.columns - 1) : 0
            let center = u * Double(self.bands - 1)
            let sigma = Self.sigma(u: u, bands: self.bands)
            let reach = Int((sigma * 7.5).rounded(.up))
            let mid = Int(center.rounded())
            let first = max(0, min(self.bands - 1, mid - reach))
            let last = min(self.bands - 1, max(first, mid + reach))
            let n = min(taps, last - first + 1)
            var narrowTotal = 0.0, wideTotal = 0.0
            var t = 0
            while t < n {
                let d = Double(first + t) - center
                narrow[t] = exp(-0.5 * (d / sigma) * (d / sigma))
                wide[t] = exp(-0.5 * (d / (3 * sigma)) * (d / (3 * sigma)))
                narrowTotal += narrow[t]
                wideTotal += wide[t]
                t += 1
            }
            t = 0
            while t < n, narrowTotal > 0, wideTotal > 0 {
                weights[j * taps + t] = Float((1 + k) * narrow[t] / narrowTotal - k * wide[t] / wideTotal)
                t += 1
            }
            start[j] = first
            count[j] = n
            j += 1
        }
        self.start = start
        self.count = count
        self.weights = weights
    }
}
