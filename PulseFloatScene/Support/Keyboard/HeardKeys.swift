import Foundation
import PulseFloatCore

/// 琴鍵類主題共用的輸入：哪些鍵按著、哪些在這一幀剛被彈下、各由哪一隻手彈。
struct HeardKeys {
    struct Key: Equatable {
        /// 正在響的強度 0...1；0 是沒有按著。
        var level: Float = 0
        /// 這一幀剛彈下的力度；0 是沒有。按著時又彈一次也會有值。
        var strike: Float = 0
        /// 彈下時落在左手的範圍；下一次彈之前不變。
        var isLeft = false
        /// 距離上一次在響幾秒。
        var idle: Float = .infinity
        var isDown: Bool { level > 0 }
    }

    static let count = 88
    private(set) var keys = [Key](repeating: Key(), count: count)
    private(set) var split = HandSplit()
    /// 有任何一個鍵按著。
    private(set) var isSounding = false

    /// 沒有聲音時所有鍵放開。
    mutating func update(beat: BeatField, frame: SpectrumFrame) {
        let isPlaying = beat.activity > 0
        isSounding = false
        var i = 0
        while i < Self.count {
            let level = isPlaying ? BeatField.sample(frame.notes, i) : 0
            var strike = isPlaying ? BeatField.sample(frame.strikes, i) : 0
            // 沒有收到起音卻已經在響（剛切換到這個主題）：從這一幀開始算。
            if strike == 0, level > 0, !keys[i].isDown { strike = level }
            keys[i].strike = strike
            // 一幀之內彈下又停的極短音，也算按了這一幀。
            keys[i].level = max(level, strike > 0 ? 0.05 : 0)
            keys[i].idle = keys[i].isDown ? 0 : keys[i].idle + beat.dt
            if keys[i].isDown { isSounding = true }
            i += 1
        }
        split.update(keys, isPlaying: isPlaying, dt: beat.dt)
        i = 0
        while i < Self.count {
            if keys[i].strike > 0 { keys[i].isLeft = split.isLeft(i, was: keys[i].isLeft) }
            i += 1
        }
    }
}

/// 左右手的分界：在中央 C 附近，落在最近響過的音之間最寬的空隙；移動得很慢，差不多寬的空隙不會來回換。
struct HandSplit {
    /// 中央 C 與它左邊那個鍵之間。
    static let home: Float = 38.5
    private static let reach: Float = 9
    /// 停多久的音還算在這隻手的位置上（秒）。
    private static let memory: Float = 1.6

    /// 分界的位置，單位是鍵的索引；比它小的是左手。
    private(set) var position = home
    private var goal = home

    /// 貼著分界的鍵維持上一次的手，連彈時顏色才不會跳。
    func isLeft(_ key: Int, was: Bool) -> Bool {
        abs(Float(key) - position) < 0.6 ? was : Float(key) < position
    }

    mutating func update(_ keys: [HeardKeys.Key], isPlaying: Bool, dt: Float) {
        guard isPlaying else { self = HandSplit(); return }
        var best = -Float.infinity, widest = goal, current = -Float.infinity, last = -1, i = 0
        while i < keys.count {
            if keys[i].idle < Self.memory {
                if last >= 0 {
                    let middle = Float(last + i) * 0.5, score = Float(i - last) - 0.3 * abs(middle - Self.home)
                    if abs(middle - Self.home) <= Self.reach, score > best { (best, widest) = (score, middle) }
                    if goal > Float(last), goal < Float(i) { current = score }
                }
                last = i
            }
            i += 1
        }
        if best > current + 1.5 { goal = widest }
        position = approach(position, goal, dt: dt, attack: 0.9, release: 0.9, snap: 0.01)
    }
}

/// 一個琴鍵的機械動作：按下很快，放開是有阻尼的彈簧，按著時又彈一次會先抬起來再下去。
struct KeyAction {
    /// 按下 0...1，放開時會略微彈過頭。
    private(set) var press: Float = 0
    private var velocity: Float = 0
    var isStill: Bool { press == 0 && velocity == 0 }

    /// 同一個鍵再彈一次：手指得先離開。
    mutating func lift() {
        press = min(press, 0.12)
        velocity = 0
    }

    mutating func advance(to target: Float, dt: Float) {
        if target > press {
            press = approach(press, target, dt: dt, attack: 0.018, release: 0.03, snap: 1e-3)
            velocity = 0
            return
        }
        // 分成固定的小步，dt 再大也穩定。
        var step = 0
        while step < 4 {
            let h = dt / 4
            velocity += ((target - press) * 900 - velocity * 34) * h
            press += velocity * h
            step += 1
        }
        if target == 0, abs(press) < 2e-3, abs(velocity) < 0.05 { (press, velocity) = (0, 0) }
    }
}
