/// 把起音分成「大鼓」與「高頻」：貝斯一直在響時，光看低頻音量會把 hi-hat 也當成大鼓，
/// 所以等約一幀，看低頻是否真的往上衝。延遲不到 20 ms，聽感上仍是同時。
struct StrikeSorter {
    struct Hit {
        /// 0 表示沒有。
        var kick: Float = 0
        var spark: Float = 0
    }

    private var pending: (strength: Float, bass: Float, treble: Float, age: Float)?

    var isIdle: Bool { pending == nil }

    /// 每幀呼叫一次；回傳這一幀確定的打擊。
    mutating func update(_ beat: BeatField) -> Hit {
        var hit = Hit()
        if var waiting = pending {
            waiting.age += beat.dt
            if waiting.age >= 0.012 {
                pending = nil
                let low = beat.bass - waiting.bass, high = beat.treble - waiting.treble
                if low > 0.010 { hit.kick = waiting.strength }
                if high > 0.045 || hit.kick == 0 { hit.spark = waiting.strength * (hit.kick > 0 ? 0.7 : 0.85) }
            } else {
                pending = waiting
            }
        }
        if let strike = beat.strike { pending = (strike.strength, beat.bass, beat.treble, 0) }
        if beat.activity == 0 { pending = nil }
        return hit
    }
}
