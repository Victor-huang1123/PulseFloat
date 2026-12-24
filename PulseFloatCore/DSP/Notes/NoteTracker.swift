import Foundation

/// 把網路每一格的分數變成「哪些鍵在響」與「剛剛按下了哪些鍵」；同一個鍵還在響時再按一次也算一下。
struct NoteTracker: Sendable {
    struct Tuning: Sendable {
        /// 「剛被按下」的機率到這裡就算一下；鍵還在響時改看 again。
        var strike: Float = 0.55
        var again: Float = 0.35
        /// 到 sure 立刻算；不到的再等一格，還是夠高才算。
        var sure: Float = 0.85
        /// 掉到這裡以下才準備好算下一下。
        var rearm: Float = 0.1
        /// 同一個鍵兩下至少隔幾格。
        var gap = 8
        /// 這個音至少要變大幾分貝才算按下（`NoteSpectrum.rise`）；網路有時會照著節奏猜下一下。
        var rise: Float = 1
        /// 「正在響」的機率低於 stop 連續 patience 格就算放開；剛按下的前 settle 格不看。
        var stop: Float = 0.35
        var patience = 4
        var settle = 10
        /// 沒有明顯起音的聲音（弦樂、管樂）：機率高於 swell 連續這麼多格才算按下。
        var swell: Float = 0.98
        var swellTime = 30
    }

    private struct Key: Sendable {
        var isOn = false, isArmed = true
        /// 上一格就已經夠高。
        var isLikely = false
        /// 上一下之後幾格、連續幾格像是放開了、連續幾格像是慢慢響起來。
        var age = 1_000, quiet = 0, rising = 0
    }

    var tuning = Tuning()
    private var keys = [Key](repeating: Key(), count: NoteBank.keyCount)

    mutating func reset() {
        var i = 0
        while i < keys.count { keys[i] = Key(); i += 1 }
    }

    /// scores：`NoteNet.result`；spectrum：同一格的頻譜，沒有時不檢查音有沒有變大；notes：每個鍵目前的強度，0 是沒有在響；strikes：累積到宿主拿走為止的新敲擊。
    mutating func update(_ scores: [Float], spectrum: NoteSpectrum?, notes: inout [Float], strikes: inout [Float]) {
        var i = 0
        while i < keys.count {
            var key = keys[i]
            let onset = Self.sigmoid(scores[i]), sounding = Self.sigmoid(scores[keys.count + i])
            let strength = min(1, max(0.08, Self.sigmoid(scores[2 * keys.count + i])))
            key.age = min(key.age + 1, 1_000)
            if onset < tuning.rearm { key.isArmed = true }
            key.rising = sounding > tuning.swell ? key.rising + 1 : 0
            let isLikely = onset >= (key.isOn ? tuning.again : tuning.strike)
            let isStruck = isLikely && (key.isLikely || onset >= tuning.sure) && key.isArmed && key.age >= tuning.gap
                && (spectrum.map { $0.rise(of: i) >= tuning.rise } ?? true)
            key.isLikely = isLikely
            if isStruck || (!key.isOn && key.rising >= tuning.swellTime) {
                key.isOn = true
                key.isArmed = false
                key.age = 0
                key.quiet = 0
                strikes[i] = max(strikes[i], strength)
            }
            if key.isOn {
                key.quiet = sounding < tuning.stop ? key.quiet + 1 : 0
                if key.quiet >= tuning.patience && key.age > tuning.settle { key.isOn = false; key.rising = 0 }
            }
            notes[i] = key.isOn ? strength : 0
            keys[i] = key
            i += 1
        }
    }

    private static func sigmoid(_ x: Float) -> Float { 1 / (1 + expf(-x)) }
}
