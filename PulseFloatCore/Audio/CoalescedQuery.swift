/// 背景查詢的排程規則（純邏輯，可測試）：同時只有一個查詢在跑；進行中再要求就記下來，完成後補跑一次，
/// 不會漏掉「剛開始播放」的通知。`invalidate()` 之前開始的查詢，結果一律作廢。值型別，序列使用。
public struct CoalescedQuery: Sendable {
    public struct Completion: Sendable {
        /// 結果仍然有效，可以套用。
        public let isCurrent: Bool
        /// 進行中又有人要求：要再查一次。
        public let runAgain: Bool
    }

    private var generation = 0
    private var isInFlight = false
    private var isPending = false

    public init() {}

    /// 要求查詢。回傳這次查詢的世代編號（交給 `finish`）；已有查詢在跑時回傳 nil，完成後會補跑。
    public mutating func begin() -> Int? {
        guard !isInFlight else {
            isPending = true
            return nil
        }
        isInFlight = true
        return generation
    }

    public mutating func finish(_ queryGeneration: Int) -> Completion {
        let completion = Completion(isCurrent: queryGeneration == generation, runAgain: isPending)
        isInFlight = false
        isPending = false
        return completion
    }

    /// 停止或重建時呼叫：進行中的查詢作廢，也不補跑先前的要求。
    public mutating func invalidate() {
        generation += 1
        isPending = false
    }
}
