import Foundation
import simd

/// 看得到哪一段鍵盤：平常約四個八度；外面有音時很快打開，好幾秒用不到才慢慢收回來。單位是一個白鍵的寬度（`PianoLayout`，-26...26）。
struct RollView {
    /// 一側的邊緣：臨界阻尼的彈簧，不會衝過頭也不會抖。
    private struct Edge {
        var position: Float, velocity: Float = 0, goal: Float

        mutating func advance(speed: Float, dt: Float) {
            let gap = position - goal, push = (velocity + speed * gap) * dt, fade = exp(-speed * dt)
            position = goal + (gap + push) * fade
            velocity = (velocity - speed * push) * fade
            if abs(position - goal) < 2e-3, abs(velocity) < 0.02 { (position, velocity) = (goal, 0) }
        }
    }

    static let edge: Float = 26
    /// 這麼久沒響過的音不必再留位置；打開之後至少這麼久才收（秒）。
    private static let memory: Float = 5, patience: Float = 6
    /// 沒有聲音這麼久之後回到原位（秒）。
    private static let homecoming: Float = 1.1
    /// 打開時多留一點，一路往外的音才不會一格一格推。
    private static let spare: Float = 2

    private var left = Edge(position: 0, goal: 0), right = Edge(position: 0, goal: 0)
    private var base: Float = 0, width: Float = 402
    private var calm: Float = 0, silence: Float = .infinity

    var low: Float { left.position }
    var high: Float { right.position }
    /// 正要去的範圍有幾個白鍵寬；名字依它排，縮放途中才不會變來變去。
    var goalSpan: Float { right.goal - left.goal }
    var isSettled: Bool { isHome && left.position == left.goal && right.position == right.goal && left.velocity == 0 && right.velocity == 0 }
    private var isHome: Bool { SIMD2(left.goal, right.goal) == home }

    /// 這個寬度（pt）平常看得到幾個白鍵：一個白鍵 14 pt 才放得下名字，夠寬就整排 88 鍵。
    static func span(_ width: Float) -> Float { min(52, max(14, width / 14)) }

    /// 邊緣會淡出，音離邊緣至少這麼遠。
    private var margin: Float { 0.8 + RollStage.soft * goalSpan / width }

    /// 以中央 C 為中心。
    private var home: SIMD2<Float> {
        let middle = PianoLayout.keys[39].x, low = max(-Self.edge, min(Self.edge - base, middle - base * 0.5))
        return SIMD2(low, low + base)
    }

    /// 視窗有多寬（pt）。第一次、或安靜地待在原位時直接換成新的範圍，縮放視窗就不必等動畫。
    mutating func fit(_ width: Float) {
        guard width != self.width || base == 0 else { return }
        self.width = max(1, width)
        let span = Self.span(width)
        guard span != base else { return }
        let snaps = base == 0 || (isSettled && silence > Self.homecoming)
        base = span
        if snaps {
            let home = home
            (left, right) = (Edge(position: home.x, goal: home.x), Edge(position: home.y, goal: home.y))
        } else if goalSpan < base {
            let middle = (left.goal + right.goal) * 0.5
            left.goal = max(-Self.edge, min(Self.edge - base, middle - base * 0.5))
            right.goal = left.goal + base
        }
    }

    mutating func update(_ keys: [HeardKeys.Key], isPlaying: Bool, dt: Float) {
        silence = isPlaying ? 0 : silence + dt
        if silence > Self.homecoming {
            (left.goal, right.goal) = (home.x, home.y)
            left.advance(speed: 9, dt: dt)
            right.advance(speed: 9, dt: dt)
            calm = 0
            return
        }
        aim(keys, dt: dt)
        left.advance(speed: left.goal < left.position ? 15 : 2.4, dt: dt)
        right.advance(speed: right.goal > right.position ? 15 : 2.4, dt: dt)
    }

    private mutating func aim(_ keys: [HeardKeys.Key], dt: Float) {
        let margin = margin
        calm += dt
        // 正在響的一定要看得到；最近響過的決定能不能收。
        var now = SIMD2<Float>(.infinity, -.infinity), recent = now, i = 0
        while i < keys.count {
            let x = PianoLayout.keys[i].x
            if keys[i].isDown { now = SIMD2(min(now.x, x), max(now.y, x)) }
            if keys[i].idle < Self.memory { recent = SIMD2(min(recent.x, x), max(recent.y, x)) }
            i += 1
        }
        if now.x - margin < left.goal, left.goal > -Self.edge { left.goal = max(-Self.edge, now.x - margin - Self.spare); calm = 0 }
        if now.y + margin > right.goal, right.goal < Self.edge { right.goal = min(Self.edge, now.y + margin + Self.spare); calm = 0 }
        guard recent.x <= recent.y, calm > Self.patience else { return }
        let need = SIMD2(max(-Self.edge, recent.x - margin), min(Self.edge, recent.y + margin)), span = max(base, need.y - need.x)
        // 收不回平常的範圍時，差一點點就別動。
        guard goalSpan > span + (span > base ? 1.5 : 0.01) else { return }
        // 用得到的都留在裡面，移動得越少越好。
        left.goal = max(-Self.edge, min(Self.edge - span, max(need.y - span, min(need.x, left.goal))))
        right.goal = left.goal + span
    }
}
