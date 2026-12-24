/// 可跨執行緒傳遞的單幀頻譜值；有效資料應維持 values.count == peaks.count == bandCount，且數值在 0...1。
/// 原樣保存輸入，renderer 須容忍不等長陣列。
public struct SpectrumFrame: Sendable, Equatable {
    /// 各頻帶的正規化高度（0...1），依低頻到高頻排列。
    public var values: [Float]
    /// 各頻帶的峰值帽位置（0...1），長度須與 values 相同。
    public var peaks: [Float]
    /// 平滑後的低頻能量（0...1），供脈動效果使用。
    public var bass: Float
    /// 同一幀的音訊特徵；沒有即時音訊的來源為 `.silent`。
    public var features: AudioFeatures
    /// 最近的立體聲波形（x 左、y 右，舊到新，約 43 毫秒）；沒有聲音或來源不提供波形時是空陣列。給示波器這類直接畫聲音的主題。
    public var wave: [SIMD2<Float>]
    /// 正在響的音：88 個值對應鋼琴鍵 A0...C8（索引 0 是 A0），0 表示沒有在響，否則是 0...1 的強度，起音時跳起、隨聲音變弱而降低。
    /// 由 `NoteBank` 分析；沒有聲音、來源不提供音高，或主題不需要（`ThemeID.showsNotes`）時是空陣列。
    public var notes: [Float]
    /// 這一幀剛被按下的鍵：88 個值，0 表示沒有，否則是 0...1 的力度。同一個鍵連彈時 `notes` 可能一直大於 0，這裡仍然每彈一次給一次。
    /// 什麼時候是空陣列和 `notes` 相同。
    public var strikes: [Float]
    /// 有多確定現在是鋼琴或電鋼琴自己在彈 0...1；和 `notes` 一起分析，沒有在聽時是 0。
    public var piano: Float = 0

    /// 有波形時 `wave` 的長度。
    public static let waveLength = 2048

    /// 原樣建立頻譜，不檢查或修正輸入；有效資料應為等長陣列且數值在 0...1，可於任意執行緒呼叫。
    public init(values: [Float], peaks: [Float], bass: Float, features: AudioFeatures = .silent, wave: [SIMD2<Float>] = [],
                notes: [Float] = [], strikes: [Float] = []) {
        self.values = values
        self.peaks = peaks
        self.bass = bass
        self.features = features
        self.wave = wave
        self.notes = notes
        self.strikes = strikes
    }

    /// 頻帶數量（可為 0），以 values 的長度為準；有效資料的 peaks 應具有相同長度。
    public var bandCount: Int { values.count }

    /// 音訊活動、頻帶高度與峰值皆已降到不可見；保留尚在下降的峰值與低頻尾音。
    public var isVisuallySilent: Bool {
        let floor: Float = 0.00001
        return features.isSilent && bass <= floor
            && values.allSatisfy { $0 <= floor } && peaks.allSatisfy { $0 <= floor }
    }

    /// 建立指定頻帶數的全零頻譜，負數視為 0；可於任意執行緒呼叫。
    public static func silent(bandCount: Int) -> SpectrumFrame {
        let count = max(0, bandCount)
        return SpectrumFrame(
            values: [Float](repeating: 0, count: count),
            peaks: [Float](repeating: 0, count: count),
            bass: 0
        )
    }
}
