import Foundation
import simd

/// 這一幀的鏡頭：畫面與滑鼠用同一份，手指碰到的才會剛好是看到的那一片。
struct PopupLens {
    let unit, center: Float
    let right, up, back: SIMD3<Float>
    let size: SIMD2<Float>

    init(width: Float, height: Float, thump: Float, yaw: Float) {
        let span = PopupTheme.span, bottom = PopupTheme.bottom, pitch = PopupTheme.pitch
        size = SIMD2(width, height)
        unit = min(width / span.x, height / span.y)
        // 書放在視窗底部；視窗比較高的時候往中間挪一點。
        let tall = height / unit
        center = bottom - max(0, tall - span.y) * 0.42 + tall / 2 - 0.07 * thump
        right = SIMD3(cos(yaw), 0, -sin(yaw))
        back = SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        up = simd_cross(back, right)
    }

    /// 由鏡頭穿過畫面上一點（左上原點）的視線方向；起點是 `back` × 鏡頭距離。
    private func ray(_ point: SIMD2<Float>) -> SIMD3<Float> {
        let far = PopupTheme.cameraDistance, x = point.x - size.x / 2, y = size.y / 2 - point.y
        return right * (x / (unit * far)) + up * ((y + center * unit) / (unit * far)) - back
    }

    /// 視線穿過直立平面 z 的地方。
    func wall(_ point: SIMD2<Float>, z: Float) -> SIMD3<Float> {
        let eye = back * PopupTheme.cameraDistance, way = ray(point)
        return eye + way * ((z - eye.z) / min(-1e-3, way.z))
    }

    /// 視線落在書頁上的地方；看著地平線以上時是很遠的後方。
    func page(_ point: SIMD2<Float>) -> SIMD3<Float> {
        let eye = back * PopupTheme.cameraDistance, way = ray(point)
        return way.y < -1e-3 ? eye + way * ((0.12 - eye.y) / way.y) : SIMD3(eye.x + way.x * 100, 0, -100)
    }
}

/// 手指撥過立體書：紙片被推彎、放開後嘩啦啦地彈回來；按下的地方彈出一個小機關，按在右下的頁角就掀起來看下一章。
///
/// 書頁上鋪一張看不見的彈簧網（三排：前景、頻譜、後景），紙片依自己的腳站在哪裡取樣，影子用同一批紙片，自然跟著動。
struct PopupTouch {
    struct Gadget { var place: SIMD3<Float>; var height, age, seed: Float }

    static let life: Float = 1.30
    private static let columns = 44, rows = 3, reach: Float = 5.4
    private static let depths: [Float] = [0.92, 0, -0.85], heights: [Float] = [1.0, 1.7, 2.9]
    /// 掀頁角的時間：掀起來、讓人看一眼、落下。
    private static let peekLife: Float = 1.15

    /// 往右倒、往前倒（負的是往後）的弧度。
    private var lean = [TouchSpring](repeating: TouchSpring(), count: PopupTouch.columns * PopupTouch.rows)
    private var tilt = [TouchSpring](repeating: TouchSpring(), count: PopupTouch.columns * PopupTouch.rows)
    private(set) var gadgets: [Gadget] = []
    private var peekAge: Float = PopupTouch.peekLife, hover = TouchSpring()
    /// 「減少動態效果」：檯燈的光圈移向手指、燙金亮起來。
    private(set) var glow: Float = 0, flash: Float = 0, lampX: Float = -2.6

    init() { gadgets.reserveCapacity(5) }

    var isOver: Bool {
        gadgets.isEmpty && peekAge >= Self.peekLife && hover.isStill && glow == 0 && flash == 0 && lean.allSatisfy(\.isStill) && tilt.allSatisfy(\.isStill)
    }

    /// 頁角掀起多少 0...1。
    var peek: Float {
        let t = peekAge / Self.peekLife
        return max(hover.value, t < 1 ? simd_smoothstep(-0.06, 0.20, t) * (1 - simd_smoothstep(0.55, 1, t)) : 0)
    }

    // MARK: - 每一幀

    mutating func update(_ pointer: PointerField, lens: PopupLens, dt: Float, amount: Float, isBusy: Bool) {
        glow = pointer.calm && pointer.presence > 0.01 ? pointer.presence : 0
        flash = flash > 0.01 ? flash * exp(-dt / 0.18) : 0
        lampX = lens.page(pointer.position).x
        var i = 0
        while i < gadgets.count {
            gadgets[i].age += dt
            if gadgets[i].age > Self.life { gadgets.remove(at: i) } else { i += 1 }
        }
        peekAge = min(Self.peekLife, peekAge + dt)
        let at = lens.page(pointer.position), isAtCorner = Self.isCorner(at) && !isBusy && !pointer.calm
        hover.advance(dt: dt, to: isAtCorner ? 0.30 * pointer.presence : 0, frequency: 2.4, damping: 0.55, snap: 2e-3)
        if let press = pointer.press { strike(press, lens, seed: Float(pointer.pressCount % 97) / 97, isCalm: pointer.calm, isBusy: isBusy) }
        i = 0
        while i < Self.rows {
            brush(i, pointer, lens, dt: dt, amount: amount)
            i += 1
        }
    }

    private static func isCorner(_ p: SIMD3<Float>) -> Bool { p.x > 3.9 && p.x < 5.7 && p.z > 0.55 && p.z < 2.1 }

    private mutating func strike(_ point: SIMD2<Float>, _ lens: PopupLens, seed: Float, isCalm: Bool, isBusy: Bool) {
        flash = 1
        guard !isCalm else { return }
        let page = lens.page(point)
        if Self.isCorner(page), !isBusy { peekAge = 0; return }
        // 按在前面的空地上就從那裡長出來；按在高處時由前景伸上去，剛好開在手指底下。
        let isLow = page.z > 0.70, z = min(1.45, isLow ? page.z : 0.95), wall = lens.wall(point, z: z)
        let x = min(5, max(-5, wall.x))
        if gadgets.count >= 4 { gadgets.removeFirst() }
        gadgets.append(Gadget(place: SIMD3(x, PopupLayout.pageHeight(x), z), height: min(4.4, max(0.80, wall.y)), age: 0, seed: seed))
        // 兩旁的紙被彈開，一片傳一片。
        var i = 0
        while i < lean.count {
            let away = Self.place(i % Self.columns) - x, near = exp(-away * away / 0.55)
            lean[i].velocity += (away >= 0 ? 1 : -1) * near * 9
            tilt[i].velocity -= near * 7
            i += 1
        }
    }

    private static func place(_ column: Int) -> Float { (Float(column) / Float(columns - 1) * 2 - 1) * reach }

    /// 一排紙：手指劃到哪裡就推哪裡，越靠近紙的上緣推得越彎，隔壁的跟著晃。
    private mutating func brush(_ row: Int, _ pointer: PointerField, _ lens: PopupLens, dt: Float, amount: Float) {
        let depth = Self.depths[row], from = lens.wall(pointer.previous, z: depth), to = lens.wall(pointer.position, z: depth), first = row * Self.columns
        let low = min(from.x, to.x), high = max(from.x, to.x), grip = to.y / Self.heights[row]
        // 手指從紙的上空經過時也帶起一點風。
        let contact = simd_smoothstep(-0.25, 0.35, grip) * (1 - simd_smoothstep(1.0, 1.75, grip)), force = pointer.calm ? 0 : pointer.presence * amount * (0.18 + 0.82 * contact)
        let speed = pointer.velocity.x / lens.unit, push = speed / (abs(speed) + 9) * 1.45, back = 0.14 + 0.40 * pointer.pace
        let sway = pointer.sway
        var c = 0, beforeLean: Float = 0, beforeTilt: Float = 0
        while c < Self.columns {
            let i = first + c, x = Self.place(c), gap = max(0, max(low - x, x - high)), isLast = c == Self.columns - 1
            var wantLean = 0.24 * (beforeLean + (isLast ? 0 : lean[i + 1].value)), wantTilt = 0.24 * (beforeTilt + (isLast ? 0 : tilt[i + 1].value))
            if force > 0, gap < 1.0 {
                let near = (1 - gap * gap) * (1 - gap * gap) * force
                // 停著的手指把紙往兩旁撥開；劃過時順著方向推倒。
                wantLean += near * (push + 0.22 * (x - to.x) / (abs(x - to.x) + 0.25))
                wantTilt -= near * back
            }
            // 拖動視窗：整本書的紙往後倒，左右晃。
            wantLean += 0.42 * sway.x
            wantTilt += 0.30 * sway.y - 0.22 * abs(sway.x)
            if abs(wantLean) < 0.0015 { wantLean = 0 }
            if abs(wantTilt) < 0.0015 { wantTilt = 0 }
            (beforeLean, beforeTilt) = (lean[i].value, tilt[i].value)
            // 每一片的紙硬度略有不同，彈回來才會嘩啦啦地錯開。
            let own = Float((c * 7 + row * 3) % 5) * 0.32, frequency = 4.6 - 0.45 * Float(row) + own, damping = 0.16 + 0.02 * Float(row)
            lean[i].advance(dt: dt, to: wantLean, frequency: frequency, damping: damping, snap: 4e-4)
            tilt[i].advance(dt: dt, to: wantTilt, frequency: frequency * 0.86, damping: damping + 0.04, snap: 4e-4)
            c += 1
        }
    }

    // MARK: - 紙片

    /// 腳站在 (x, z) 的紙這時往旁邊、往前倒多少。
    private func sample(_ x: Float, _ z: Float) -> SIMD2<Float> {
        let at = min(Float(Self.columns - 1) - 0.001, max(0, (x / Self.reach + 1) / 2 * Float(Self.columns - 1))), c = Int(at), f = at - Float(c)
        let first = (z > 0.40 ? 0 : (z > -0.40 ? 1 : 2)) * Self.columns + c
        return SIMD2(lean[first].value + (lean[first + 1].value - lean[first].value) * f, tilt[first].value + (tilt[first + 1].value - tilt[first].value) * f)
    }

    /// 從 `first` 開始的紙片各自繞著自己的腳倒下；給 foot 時整組（主角）繞同一個地方一起倒。
    func bend(_ cards: inout [PopupCard], from first: Int, foot: SIMD3<Float>? = nil) {
        var i = first
        while i < cards.count {
            var card = cards[i]
            let x = foot?.x ?? card.origin.x, z = foot?.z ?? card.origin.z, push = sample(x, z)
            if push != .zero {
                // 很寬的背景只動一點，否則整片會掃過半本書；躺平的紙不動。
                let loose = (card.right.w > 1.6 ? 0.38 : 1) * (foot == nil ? cos(min(1.57, card.fold.x)) : 0.32)
                let side = max(-0.95, min(0.95, push.x * loose)), forward = max(-1.0, min(0.7, push.y * loose))
                let turn = simd_quatf(angle: -side * 0.74, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: forward * 0.75, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: foot == nil ? side * 0.55 : 0, axis: SIMD3(0, 1, 0))
                let root = SIMD3(x, foot?.y ?? PopupLayout.pageHeight(x), z)
                func turned(_ v: SIMD4<Float>) -> SIMD4<Float> { SIMD4(turn.act(SIMD3(v.x, v.y, v.z)), v.w) }
                card.origin = SIMD4(root + turn.act(SIMD3(card.origin.x, card.origin.y, card.origin.z) - root), card.origin.w)
                card.right = turned(card.right)
                card.up = turned(card.up)
                // 除了繞著腳倒，紙本身也彎：上緣落後。
                if foot == nil { card.fold.w += max(-0.5, min(0.4, forward * 0.45 - abs(side) * 0.12)) }
                cards[i] = card
            }
            i += 1
        }
    }
}
