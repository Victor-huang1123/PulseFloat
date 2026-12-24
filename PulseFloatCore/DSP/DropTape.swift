import Foundation

/// `DropDetector` 最近兩三分鐘聽到的：每 5 毫秒的四個音量，以及它對每一下大鼓的判斷。
///
/// 只有音量的起伏，沒有聲音，聽不出是什麼歌；但足夠把當時的判斷原樣重做一次（`DropDetector.replay`），
/// 用來找出為什麼漏了爆點或誤報，並確認調整之後真的改好了。
public struct DropTape: Sendable, Equatable {
    /// 對一下大鼓的判斷。
    public struct Verdict: Sendable, Equatable, Codable {
        /// 不可能是爆點的一下（太輕、剛開始聽、才剛爆過）的門檻。
        public static let unreachable: Float = 99
        /// 分數高過門檻才是爆點。
        public var score: Float = -9, bar: Float = Self.unreachable
        /// 爆點的強度 0...1；0 表示不是。
        public var drop: Float = 0
    }

    /// 一下大鼓；kick 是 0 表示聲音中斷過，從這裡重新聽起。
    public struct Event: Sendable, Equatable, Codable {
        /// 之前有幾格。
        public var block: Int
        /// 大鼓的力度。
        public var kick: Float
        /// 當時還沒滿的那一格，以及它收了幾個樣本。
        var part: SIMD4<Float>
        var filled: Int
        public var verdict: Verdict
    }

    /// 每格幾秒。
    public static let blockSeconds = 0.005
    /// 滿三分鐘就丟掉最舊的一分鐘。
    static let capacity = 36_000, chunk = 12_000, eventLimit = 2_000

    public private(set) var sampleRate: Double
    /// 75 Hz 與 120 Hz 以下的峰值、高頻與整體的 RMS；舊到新。
    private(set) var blocks: [SIMD4<Float>] = []
    /// 舊到新。
    public private(set) var events: [Event] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        blocks.reserveCapacity(Self.capacity)
        events.reserveCapacity(Self.eventLimit)
    }

    /// 錄了幾秒。
    public var seconds: Double { Double(blocks.count) * Self.blockSeconds }

    mutating func add(_ levels: SIMD4<Float>) {
        if blocks.count >= Self.capacity { forgetOldest() }
        blocks.append(levels)
    }

    mutating func mark(kick: Float, part: SIMD4<Float>, filled: Int, verdict: Verdict) {
        guard events.count < Self.eventLimit else { return }
        events.append(Event(block: blocks.count, kick: kick, part: part, filled: filled, verdict: verdict))
    }

    /// 從這裡重新聽起；沒有聲音的時候會一直呼叫，只記第一次。
    mutating func restart() {
        guard let last = blocks.indices.last, events.last.map({ $0.kick > 0 || $0.block <= last }) ?? true else { return }
        mark(kick: 0, part: .zero, filled: 0, verdict: Verdict())
    }

    private mutating func forgetOldest() {
        blocks.removeFirst(Self.chunk)
        var kept = 0, index = 0
        while index < events.count {
            if events[index].block >= Self.chunk {
                events[kept] = events[index]
                events[kept].block -= Self.chunk
                kept += 1
            }
            index += 1
        }
        events.removeLast(events.count - kept)
    }
}

/// 存檔時音量以 0.01 dB 為單位記成 16 位元整數：三分鐘不到 300 KB，重做判斷的分數差不到 0.01。
extension DropTape: Codable {
    private enum CodingKeys: String, CodingKey { case sampleRate, levels, events }

    public func encode(to encoder: any Encoder) throws {
        var levels: [Int16] = []
        levels.reserveCapacity(blocks.count * 4)
        for block in blocks {
            for lane in 0..<4 { levels.append(Int16((2_000 * log10f(max(1e-8, min(1_000, block[lane])))).rounded())) }
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sampleRate, forKey: .sampleRate)
        try container.encode(levels.withUnsafeBytes { Data($0) }, forKey: .levels)
        try container.encode(events, forKey: .events)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sampleRate: try container.decode(Double.self, forKey: .sampleRate))
        let data = try container.decode(Data.self, forKey: .levels)
        let levels = [Int16](unsafeUninitializedCapacity: data.count / 2) { buffer, count in
            count = data.copyBytes(to: buffer) / 2
        }
        for start in stride(from: 0, to: levels.count - 3, by: 4) {
            blocks.append(SIMD4<Float>(levels[start], levels[start + 1], levels[start + 2], levels[start + 3]))
        }
        events = try container.decode([Event].self, forKey: .events).filter { (0...blocks.count).contains($0.block) }
    }
}

private extension SIMD4<Float> {
    init(_ x: Int16, _ y: Int16, _ z: Int16, _ w: Int16) {
        func amplitude(_ level: Int16) -> Float { powf(10, Float(level) / 2_000) }
        self.init(amplitude(x), amplitude(y), amplitude(z), amplitude(w))
    }
}

/// 使用者按下的一筆「爆點筆記」。
public struct DropNote: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 音樂爆了，畫面沒有。
        case missed
        /// 畫面爆了，音樂沒有。
        case wrong
    }

    public var kind: Kind
    public var date: Date
    /// App 的版本：判斷的方式會隨版本改變。
    public var version: String
    /// 正在播什麼（「Spotify — 歌名 · 歌手」）；不知道時沒有。
    public var song: String?
    public var tape: DropTape

    public init(kind: Kind, date: Date, version: String, song: String?, tape: DropTape) {
        self.kind = kind
        self.date = date
        self.version = version
        self.song = song
        self.tape = tape
    }
}
