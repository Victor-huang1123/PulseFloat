import Foundation

/// 從聲音樣本聽出彈了哪些音：鋼琴 88 鍵（A0...C8）各一個 0...1 的值，0 表示沒有在響。
///
/// 三個步驟：`NoteSpectrum` 把聲音變成對數頻率的頻譜，`NoteNet` 這個小型神經網路看泛音的排列與起音，
/// 給每個鍵「剛被按下」「正在響」的分數，`NoteTracker` 再決定哪一刻算一下。從琴槌敲下到回報約 50 毫秒。
///
/// 值型別，初始化後不配置記憶體；序列使用。同一段音訊不論怎麼切塊、不論音量大小，結果都相同。
public struct NoteBank: Sendable {
    /// 琴鍵數（A0...C8）。
    public static let keyCount = 88

    private var spectrum: NoteSpectrum
    private var net: NoteNet?
    private(set) var ear: PianoEar?
    private var tracker = NoteTracker()
    /// 連續幾格完全沒有聲音；夠久之後網路的答案不會再變，就不必再算。
    private var silence = NoteNet.memory
    /// 每個琴鍵 0...1：0 沒有在響，否則是相對於目前最大聲的音的強度。
    public private(set) var notes = [Float](repeating: 0, count: keyCount)
    /// 上次 `clearStrikes()` 之後剛被按下的鍵：0 沒有，否則是 0...1 的力度；還在響的鍵再按一次也算。
    public private(set) var strikes = [Float](repeating: 0, count: keyCount)
    /// 有多確定現在是鋼琴或電鋼琴自己在彈 0...1；從頭開始聽的前半秒是 0。
    public var piano: Float { ear?.certainty ?? 0 }

    /// 用 App 內附的權重；讀不到權重檔時聽不到任何音，也認不出鋼琴。
    public init(sampleRate: Double = 48_000) { self.init(sampleRate: sampleRate, net: NoteWeights.bundled?.net, ear: NoteWeights.bundled?.ear) }

    /// 換一組權重或門檻：訓練工具與測試用。net 是 nil 時聽不到任何音，ear 是 nil 時認不出鋼琴。
    init(sampleRate: Double, net: NoteNet?, ear: PianoEar? = nil, tuning: NoteTracker.Tuning = NoteTracker.Tuning()) {
        self.net = net
        self.ear = ear
        tracker.tuning = tuning
        spectrum = NoteSpectrum(sampleRate: 48_000)
        setSampleRate(sampleRate)
    }

    /// 取樣率（Hz）改變時重新計算濾波器並清空狀態；非正或非有限值忽略。
    public mutating func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        spectrum.setSampleRate(rate)
        reset()
    }

    /// 回到剛開始聽的狀態。
    public mutating func reset() {
        spectrum.reset()
        tracker.reset()
        net?.reset()
        ear?.reset()
        silence = NoteNet.memory
        clear()
        clearStrikes()
    }

    private mutating func clear() {
        var key = 0
        while key < Self.keyCount { notes[key] = 0; key += 1 }
    }

    /// 宿主拿走 `strikes` 之後呼叫，下一段重新開始收集。
    public mutating func clearStrikes() {
        var key = 0
        while key < Self.keyCount { strikes[key] = 0; key += 1 }
    }

    /// 接著處理新的單聲道樣本；`notes` 會更新到這段樣本的結尾。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) {
        guard net != nil else { return }
        var index = 0
        while spectrum.advance(samples, &index) {
            silence = spectrum.isSilent ? min(silence + 1, NoteNet.memory + 1) : 0
            if silence > NoteNet.memory {
                tracker.reset()
                ear?.reset()
                clear()
                continue
            }
            net?.step(spectrum.frame)
            guard let net else { continue }
            tracker.update(net.result, spectrum: spectrum, notes: &notes, strikes: &strikes)
            ear?.listen(net, spectrum)
        }
    }
}
