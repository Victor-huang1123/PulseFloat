/// 擷取期間 tap 的取樣率改變時該怎麼做（純邏輯，可測試）。值型別，序列使用。
/// 同一個目標取樣率最多重建一次：重建後 tap 若又從舊值跳到同一個新值，就只更新分析用的取樣率，不會無限重建。
public struct TapRateGate: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case rebuild
        /// 不重建，只把新的取樣率交給分析端。
        case adopt
    }

    private var currentRate: Double?
    private var rebuildTarget: Double?

    public init() {}

    /// 擷取建立成功時，記下建立當時的取樣率。
    public mutating func didBuild(rate: Double) {
        currentRate = rate
        if rebuildTarget == rate { rebuildTarget = nil }
    }

    /// 收到 tap 格式改變的通知後，用重新讀到的取樣率決定動作。
    public mutating func evaluate(rate: Double) -> Action {
        guard rate > 0, let currentRate, rate != currentRate else { return .none }
        guard rate != rebuildTarget else {
            self.currentRate = rate
            return .adopt
        }
        rebuildTarget = rate
        return .rebuild
    }
}
