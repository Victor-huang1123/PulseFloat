import Foundation
import simd

/// 主題每一幀拿到的滑鼠，當成一根碰得到畫面的手指。座標和 `Canvas2D`、`GPUPass` 相同：pt、原點左上、y 向下。
///
/// 沒有人碰的時候 `isIdle` 是 true，畫面必須和沒有這個功能時逐像素相同。滑鼠離開後 `position` 停在最後的地方、
/// `presence` 淡到 0：反應一律乘上 `presence`（或由它推動彈簧），就會原地平復，不會跳走。
public struct PointerField: Equatable, Sendable {
    /// 這一幀的位置，一定在畫面裡；沒有人碰時是最後碰到的地方。
    public var position = SIMD2<Float>.zero
    /// 上一幀的位置。筆觸由這裡連到 `position`，劃得再快也不會斷；剛碰到的第一幀從碰到的那一點開始（兩者相同，可能離上次很遠）。
    public var previous = SIMD2<Float>.zero
    /// 速度（pt/s），約 50 ms 的平滑，長度不超過 `topSpeed`；停下來就回到 0。慢慢移動約 100，隨手劃過約 600。
    public var velocity = SIMD2<Float>.zero
    /// 存在感 0...1：碰到或開始移動時約 0.12 秒升到 1，離開或停住 2.5 秒之後約 0.5 秒降到 0。
    public var presence: Float = 0
    /// 按下的位置，只在按下的那一幀有值。同一幀按了兩下時，第二下排到下一幀，不會漏掉。
    public var press: SIMD2<Float>?
    /// 這個主題出現（或視窗重新露出）之後總共按了幾下；每一下的編號都不同，可以當成那一下的亂數種子。
    public var pressCount = 0
    /// 視窗被拖動時鬆的東西往哪裡晃，每軸 -1...1：視窗往右加速時是負的（東西落在左邊），停下時往右衝過頭，約 1.5 秒內晃回 0。
    public var sway = SIMD2<Float>.zero
    /// 畫面的尺寸（pt）。`update` 裡沒有 `GPUPass`，用它把位置換算成主題自己的座標。沒有人碰之後不再更新，畫的時候用 `pass.size`。
    public var size = SIMD2<Float>(402, 155)
    /// 「減少動態效果」：只改變光與顏色，不位移、不噴東西（`sway` 這時一直是 0）。隨時可能切換：已經在動的東西仍然要推進到停下來。
    public var calm = false

    /// `velocity` 的上限（pt/s）。
    public static let topSpeed: Float = 4000

    public init() {}

    /// 沒有人碰、沒有按下、視窗也沒有在晃。
    public var isIdle: Bool { presence == 0 && press == nil && velocity == .zero && sway == .zero }

    /// 移動的速率（pt/s）。
    public var speed: Float { simd_length(velocity) }

    /// 移動的快慢 0...1，再快也不會突然頂到上限：停著 0，慢慢移動約 0.15，隨手劃過約 0.55，用力甩過約 0.8。
    public var pace: Float {
        let speed = speed
        return speed / (speed + 500)
    }

    /// `point` 離這一幀劃過的線段（`previous` → `position`）多遠（pt）。劃得快時一幀就跳過好幾十 pt，只看 `position` 會漏掉中間的東西。
    public func distance(to point: SIMD2<Float>) -> Float {
        let path = position - previous, length = simd_length_squared(path)
        let along = length > 0 ? min(1, max(0, simd_dot(point - previous, path) / length)) : 1
        return simd_distance(point, previous + path * along)
    }

    /// `point` 受到的影響 0...1（已乘上 `presence`）：這一幀劃過的地方最強，到 `radius` pt 平滑歸零。
    public func influence(at point: SIMD2<Float>, radius: Float) -> Float {
        guard presence > 0, radius > 0 else { return 0 }
        let distance = distance(to: point), near = max(0, 1 - distance * distance / (radius * radius))
        return presence * near * near
    }
}

/// 把滑鼠與視窗的原始事件整理成每幀一份 `PointerField`。
///
/// 事件可以是任何數字（NaN、無限大、視窗外），一幀來好幾次或完全不來都可以；不再有事件之後一定會停在 `isIdle`。
public struct PointerTracker: Sendable {
    /// 最近一次 `advance` 的結果。
    public private(set) var field = PointerField()

    /// 停住多久就當成使用者只是把滑鼠放在那裡（秒）。
    static let patience: Float = 2.5
    /// 走超過這個距離才算移動（pt）：放在桌上的滑鼠會有一點抖動。
    private static let jitter: Float = 1.5
    /// 重新進來的地方離上次這麼遠時是新的一次觸碰，舊的反應不跟著跳過去（pt）。
    private static let reach: Float = 24
    /// 視窗速度的變化（pt/s）換成晃動的力道。
    private static let inertia: Float = 0.0145
    /// 存在感的時間常數（秒）；終點放在目標再過去一點，才會準時、真的走到 0 與 1。
    private static let rise: Float = 0.037, fall: Float = 0.16, overshoot: Float = 0.04

    private var isInside = false
    /// 這一幀剛碰到的第一個位置。
    private var entry: SIMD2<Float>?
    private var latest = SIMD2<Float>.zero
    /// `latest` 還沒有畫過；接著就離開時，這最後一段也要劃完。
    private var hasMoved = false
    private var place = SIMD2<Float>.zero
    private var velocity = SIMD2<Float>.zero
    private var knowsVelocity = false
    /// 還沒算進速度的位移（dt 為 0 的幀留給下一幀）。
    private var travelled = SIMD2<Float>.zero
    private var anchor = SIMD2<Float>.zero
    private var still: Float = 0
    private var presence: Float = 0
    private var waiting: [SIMD2<Float>] = []
    private var dragged = SIMD2<Float>.zero
    private var windowVelocity = SIMD2<Float>.zero
    private var swingX = TouchSpring(), swingY = TouchSpring()

    public init() {}

    /// 沒有等著處理的事件，狀態也是中性的：這一幀不必 `advance`。
    public var isDormant: Bool {
        field.isIdle && entry == nil && waiting.isEmpty && (isInside || !hasMoved) && dragged == .zero && windowVelocity == .zero && swingX.isStill && swingY.isStill
            && (!isInside || (still >= Self.patience && simd_distance(latest, anchor) <= Self.jitter))
    }

    // MARK: - 事件

    /// 滑鼠移動到 `point`（pt，左上原點）。走到畫面外時停在邊緣，並且算是離開了。
    public mutating func move(to point: SIMD2<Float>) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if !isInside { (isInside, entry) = (true, entry ?? point) }
        (latest, hasMoved) = (point, true)
    }

    /// 滑鼠離開畫面（或視窗不再接受滑鼠）。反應會原地淡出。
    public mutating func exit() { isInside = false }

    /// 在 `point` 按下；一定會有一幀的 `press` 是它（畫面外的不算）。
    public mutating func press(at point: SIMD2<Float>) {
        guard point.x.isFinite, point.y.isFinite, waiting.count < 8 else { return }
        move(to: point)
        waiting.append(point)
    }

    /// 使用者把視窗拖動了 `delta`（pt，y 向下）。只有拖動才算，App 自己移動或縮放視窗時不要呼叫。
    public mutating func moveWindow(by delta: SIMD2<Float>) {
        guard delta.x.isFinite, delta.y.isFinite else { return }
        dragged = simd_clamp(dragged + delta, SIMD2(repeating: -400), SIMD2(repeating: 400))
    }

    /// 立刻回到中性狀態，連同還沒處理的事件（換主題、視窗隱藏）。
    public mutating func reset() { self = PointerTracker() }

    // MARK: - 每一幀

    /// 前進一幀。`size` 是畫面的 pt 尺寸；`calm` 是「減少動態效果」。
    public mutating func advance(dt rawDT: Double, size: SIMD2<Float>, calm: Bool = false) {
        let dt = rawDT.isFinite && rawDT > 1e-4 ? Float(min(0.05, rawDT)) : 0
        field.size = SIMD2(size.x.isFinite ? max(1, size.x) : 1, size.y.isFinite ? max(1, size.y) : 1)
        field.calm = calm
        takePress()
        follow(dt)
        lean(dt, calm: calm)
        (field.position, field.velocity, field.presence) = (place, velocity, presence)
        field.sway = SIMD2(swingX.value, swingY.value)
    }

    private func inside(_ point: SIMD2<Float>) -> SIMD2<Float> { simd_clamp(point, .zero, field.size) }

    /// 從手指現在的地方往 `point` 走，走到畫面邊緣為止。
    private func reachable(_ point: SIMD2<Float>) -> SIMD2<Float> {
        let edge = inside(point), path = point - place
        guard edge != point else { return point }
        let share = SIMD2(path.x == 0 ? 1 : (edge.x - place.x) / path.x, path.y == 0 ? 1 : (edge.y - place.y) / path.y)
        return inside(place + path * min(1, max(0, share.min())))
    }

    private mutating func takePress() {
        field.press = nil
        while field.press == nil, !waiting.isEmpty {
            let point = waiting.removeFirst()
            guard inside(point) == point else { continue }
            (field.press, field.pressCount, still) = (point, field.pressCount &+ 1, 0)
        }
    }

    private mutating func follow(_ dt: Float) {
        var isTouched = isInside || hasMoved
        hasMoved = false
        if let entry {
            let start = inside(entry)
            self.entry = nil
            if start != entry, inside(latest) != latest {
                // 只是從畫面外經過。
                (isInside, isTouched) = (false, false)
            } else {
                isTouched = true
                if presence == 0 || simd_distance(start, place) > Self.reach { (presence, velocity, travelled) = (0, .zero, .zero) }
                (place, anchor, still, knowsVelocity) = (start, start, 0, false)
            }
        }
        field.previous = place
        if isTouched {
            let next = reachable(latest)
            // 已經放手之後，手邊的抖動不算移動，速度才會真的是 0。
            if still < Self.patience || simd_distance(next, anchor) > Self.jitter { place = next }
            if next != latest { isInside = false }
        }
        travelled += place - field.previous
        guard dt > 0 else { return }
        measure(dt)
        if simd_distance(place, anchor) > Self.jitter { (anchor, still) = (place, 0) } else { still = min(60, still + dt) }
        let isAwake = isTouched && still < Self.patience, end = isAwake ? 1 + Self.overshoot : -Self.overshoot
        presence = min(1, max(0, end + (presence - end) * exp(-dt / (isAwake ? Self.rise : Self.fall))))
    }

    private mutating func measure(_ dt: Float) {
        let now = travelled / dt
        travelled = .zero
        // 剛碰到時沒有前一刻的速度可以平均，直接採用第一次量到的。
        velocity += (now - velocity) * (knowsVelocity || now == .zero ? 1 - exp(-dt / 0.05) : 1)
        if now != .zero { knowsVelocity = true }
        let speed = simd_length(velocity)
        if speed > PointerField.topSpeed { velocity *= PointerField.topSpeed / speed }
        if now == .zero, speed < 3 { velocity = .zero }
    }

    /// 視窗加速多少，鬆的東西就往反方向落後多少，然後像單擺一樣晃回來。
    private mutating func lean(_ dt: Float, calm: Bool) {
        if calm { (dragged, windowVelocity, swingX, swingY) = (.zero, .zero, TouchSpring(), TouchSpring()) }
        guard dt > 0, dragged != .zero || windowVelocity != .zero || !swingX.isStill || !swingY.isStill else { return }
        let next = windowVelocity + (dragged / dt - windowVelocity) * (1 - exp(-dt / 0.03))
        let push = (next - windowVelocity) * Self.inertia
        windowVelocity = dragged == .zero && simd_length(next) < 2 ? .zero : next
        dragged = .zero
        Self.swing(&swingX, push: push.x, dt: dt)
        Self.swing(&swingY, push: push.y, dt: dt)
    }

    private static func swing(_ spring: inout TouchSpring, push: Float, dt: Float) {
        spring.velocity -= push
        spring.advance(dt: dt, frequency: 1.7, damping: 0.38, snap: 0.004)
        // 振幅封頂在 1：來回用力甩也不會越晃越大，停下後都在 1.5 秒內靜止。
        let swing = simd_length(SIMD2(spring.value, spring.velocity / (2 * .pi * 1.7)))
        if swing > 1 { (spring.value, spring.velocity) = (spring.value / swing, spring.velocity / swing) }
    }
}
