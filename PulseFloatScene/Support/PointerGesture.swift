import Foundation
import simd

/// 固定的滑鼠手勢：擷取工具、實機檢查與測試共用。時間的單位是秒，0 是事情發生的那一刻。
public enum PointerGesture: String, CaseIterable, Sendable {
    /// 0 秒碰到左緣，在六成高的地方帶一點起伏劃到右邊，0.9 秒離開。
    case sweep
    /// 0 秒從左邊進來，繞著中央一圈半，往右邊離開。
    case circle
    /// 從右下角過來，0 秒在寬 36%、高 45% 的地方按下，停 0.6 秒後往右上離開。
    case press
    /// 0 秒進來走到中央就停著不動，看 2.5 秒後的放手。
    case hold
    /// 視窗在 0.6 秒內被往右拖 160 pt 再拖回來；滑鼠不碰畫面，只看慣性。
    case shake
    /// 不斷重複的編排：劃過、繞圈、在不同的地方按下，中間留一點空檔。影片用。
    case demo

    /// 最後一個動作在第幾秒；之後畫面應該在 3 秒內回到靜止（`hold` 要先等滑鼠停滿 2.5 秒）。
    public var end: Double {
        switch self {
        case .sweep: 0.9
        case .circle: Self.circleStart + Self.circleTime + 0.3
        case .press: 0.95
        case .hold: 0.35
        case .shake: 0.6
        case .demo: .infinity
        }
    }

    /// `time` 秒時滑鼠的位置（pt）；nil 表示不在畫面上。剛離開時可能是畫面外一點點的地方。
    public func position(at time: Double, in size: SIMD2<Float>) -> SIMD2<Float>? {
        let place: SIMD2<Double>?
        switch self {
        case .sweep: place = Self.sweep(time)
        case .circle: place = Self.circle(time)
        case .press: place = Self.press(time)
        case .hold: place = time < 0 ? nil : Self.glide(from: SIMD2(0, 0.62), to: SIMD2(0.5, 0.5), 1 - pow(1 - min(1, time / 0.35), 2))
        case .shake: place = nil
        case .demo: place = PointerDemo.position(at: time)
        }
        return place.map { SIMD2(Float($0.x), Float($0.y)) * size }
    }

    /// `start` 之後、到 `end` 為止（含）按下的時刻。
    public func presses(after start: Double, through end: Double) -> [Double] {
        switch self {
        case .press: start < 0 && end >= 0 ? [0] : []
        case .demo: PointerDemo.presses(after: start, through: end)
        default: []
        }
    }

    /// 視窗離開原位多遠（pt，y 向下）。
    public func windowOffset(at time: Double) -> SIMD2<Float> {
        guard self == .shake, time > 0, time < 0.6 else { return .zero }
        return SIMD2(80 * (1 - cos(2 * .pi * Float(time) / 0.6)), 0)
    }

    private static let circleStart = 0.3, circleTime = 1.5

    private static func glide(from a: SIMD2<Double>, to b: SIMD2<Double>, _ t: Double) -> SIMD2<Double> { a + (b - a) * t }

    private static func sweep(_ time: Double) -> SIMD2<Double>? {
        guard time >= 0, time <= 0.9 else { return nil }
        let t = time / 0.9
        return SIMD2(t * 0.7 + t * t * (3 - 2 * t) * 0.3, 0.6 + 0.06 * sin(t * 2.5 * .pi))
    }

    private static func circle(_ time: Double) -> SIMD2<Double>? {
        guard time >= 0, time <= PointerGesture.circle.end else { return nil }
        let angle = Double.pi * (1 + 3 * min(1, max(0, (time - circleStart) / circleTime)))
        var place = SIMD2(0.5 + 0.17 * cos(angle), 0.5 + 0.31 * sin(angle))
        let coming = max(0, 1 - time / circleStart), leaving = max(0, (time - circleStart - circleTime) / 0.3)
        place.x += -0.33 * coming * coming + 0.36 * leaving * leaving
        place.y += 0.2 * leaving
        return place
    }

    private static func press(_ time: Double) -> SIMD2<Double>? {
        let target = SIMD2(0.36, 0.45)
        if time < -0.35 || time > 0.96 { return nil }
        if time < 0 { return glide(from: SIMD2(0.8, 1), to: target, 1 - pow(-time / 0.35, 2)) }
        return glide(from: target, to: SIMD2(0.72, -0.04), pow(max(0, time - 0.6) / 0.35, 2))
    }
}

/// `demo` 的編排：一輪 13 秒的關鍵點，雙數輪左右相反，高度也換一點。
private enum PointerDemo {
    struct Key {
        var time: Double, x: Double, y: Double
        /// 在這裡停下來並按下；`stops` 只停不按。
        var presses = false, stops = false
    }

    static let period = 13.0
    static let keys: [Key] = [
        Key(time: 0, x: -0.03, y: 0.66), Key(time: 0.35, x: 0.30, y: 0.56), Key(time: 0.7, x: 0.68, y: 0.63), Key(time: 1.05, x: 1.04, y: 0.52),
        Key(time: 2.3, x: 1.04, y: 0.12), Key(time: 3.0, x: 0.66, y: 0.42, presses: true), Key(time: 3.4, x: 0.655, y: 0.425, stops: true),
        Key(time: 4.3, x: 0.27, y: 0.55, presses: true), Key(time: 4.65, x: 0.272, y: 0.55, stops: true),
        Key(time: 5.1, x: 0.36, y: 0.30), Key(time: 5.45, x: 0.54, y: 0.24), Key(time: 5.8, x: 0.66, y: 0.50), Key(time: 6.15, x: 0.52, y: 0.78),
        Key(time: 6.5, x: 0.35, y: 0.58), Key(time: 6.8, x: 0.42, y: 0.30), Key(time: 7.1, x: 0.75, y: 0.35), Key(time: 7.35, x: 1.05, y: 0.55),
        Key(time: 8.6, x: 1.05, y: 0.40), Key(time: 8.85, x: 0.62, y: 0.55), Key(time: 9.1, x: 0.20, y: 0.50), Key(time: 9.25, x: -0.05, y: 0.44),
        Key(time: 10.3, x: -0.05, y: 0.85), Key(time: 10.95, x: 0.20, y: 0.46, presses: true), Key(time: 11.3, x: 0.20, y: 0.46, presses: true),
        Key(time: 11.55, x: 0.21, y: 0.45, stops: true), Key(time: 12.1, x: 0.34, y: -0.06), Key(time: 13, x: -0.03, y: -0.06),
    ]

    static func position(at time: Double) -> SIMD2<Double>? {
        guard time >= 0 else { return nil }
        let round = (time / period).rounded(.down), local = time - round * period
        var i = 0
        while i + 2 < keys.count, keys[i + 1].time <= local { i += 1 }
        let a = keys[i], b = keys[i + 1], span = b.time - a.time
        let t = min(1, max(0, (local - a.time) / span)), u = 1 - t
        // Hermite 曲線：經過每個點時不減速，只有按下的地方才停下來。
        let from = SIMD2(a.x, a.y), to = SIMD2(b.x, b.y), out = slope(i) * span, into = slope(i + 1) * span
        let first = from * ((1 + 2 * t) * u * u) + out * (t * u * u)
        var place = first + to * (t * t * (3 - 2 * t)) - into * (t * t * u)
        if round.truncatingRemainder(dividingBy: 2) == 1 { place.x = 1 - place.x }
        place.y += 0.07 * sin(round * 2.4)
        return place
    }

    static func presses(after start: Double, through end: Double) -> [Double] {
        guard end >= 0, end > start else { return [] }
        var found: [Double] = [], round = max(0, (start / period).rounded(.down))
        while round * period <= end {
            for key in keys where key.presses {
                let time = round * period + key.time
                if time > start, time <= end { found.append(time) }
            }
            round += 1
        }
        return found
    }

    private static func slope(_ i: Int) -> SIMD2<Double> {
        guard i > 0, i + 1 < keys.count, !keys[i].presses, !keys[i].stops else { return .zero }
        let a = keys[i - 1], b = keys[i + 1]
        return SIMD2(b.x - a.x, b.y - a.y) / (b.time - a.time)
    }
}

/// 把手勢演給 `SceneRenderer`，和真的滑鼠走同一個入口。每一幀畫之前呼叫一次 `advance`。
@MainActor
public struct PointerPlayer {
    public let gesture: PointerGesture
    /// 手勢走到第幾秒；想先看碰到之前的畫面時從負的開始。
    public private(set) var time: Double
    /// 游標的位置（pt）；不在畫面上時為 nil。
    public private(set) var cursor: SIMD2<Float>?
    /// 最近一次按下是多久以前（秒）；還沒按過是無限大。
    public private(set) var sincePress = Double.infinity
    private var window = SIMD2<Float>.zero

    public init(_ gesture: PointerGesture, startingAt time: Double = 0) { (self.gesture, self.time) = (gesture, time) }

    /// 把這一幀（`time`）的事件交給 `renderer`，再前進 `dt` 秒。`size` 是畫面的 pt 尺寸。
    public mutating func advance(dt: Double, size: SIMD2<Float>, on renderer: SceneRenderer) {
        // 時間是累加的，留一點誤差才不會把剛好在這一幀的按下推到下一幀。
        let now = time + 1e-6
        sincePress += dt
        for press in gesture.presses(after: now - dt, through: now) {
            guard let place = gesture.position(at: press, in: size) else { continue }
            renderer.pointerPressed(at: place)
            sincePress = 0
        }
        let place = gesture.position(at: now, in: size)
        if let place { renderer.pointerMoved(to: place) } else if cursor != nil { renderer.pointerExited() }
        cursor = place
        let offset = gesture.windowOffset(at: now)
        if offset != window { renderer.windowMoved(by: offset - window) }
        window = offset
        time += dt
    }
}
