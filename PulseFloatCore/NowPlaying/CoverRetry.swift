/// 目前這首歌的封面載入失敗後，什麼時候再試（純邏輯，可測試）。換歌時換一個新的值。
/// 有次數上限，沒有封面的歌不會一直重試。時間單位是秒（單調時鐘）。值型別，序列使用。
public struct CoverRetry: Sendable {
    public let maxAttempts: Int
    public let delay: Double
    private var failures = 0
    private var retryTime: Double?

    public init(maxAttempts: Int = 3, delay: Double = 15) {
        self.maxAttempts = maxAttempts
        self.delay = delay
    }

    public mutating func recordFailure(now: Double) {
        failures += 1
        retryTime = failures < maxAttempts ? now + delay : nil
    }

    /// 時間到了就回傳 true，並視為已開始重試：在下一次失敗之前都回傳 false，不會同時載入兩次。
    public mutating func beginRetry(now: Double) -> Bool {
        guard let retryTime, now >= retryTime else { return false }
        self.retryTime = nil
        return true
    }
}
