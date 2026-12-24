import Foundation
import simd

/// 滑鼠碰到的像素世界：主角認得它（回頭、跑過去、跳起來搆），地面的方塊像琴鍵一樣被按動，按下的地方蹦出金幣。
///
/// 位置和 `PixelGame` 相同：主角前方幾格、畫布底部往上幾格。遊戲本身完全不知道有這回事，全部平復之後整個丟掉。
struct PixelTouch {
    struct Coin { var x, y, speedX, speedY: Float; var age: Float = 0; var taken: Float = -1 }
    struct Ring { var x, y, age: Float }
    /// 被點到的小怪（或木箱）：以編號記住，畫的時候略過（或往上頂）。
    struct Struck { var seed: Int; var age: Float; var isCrate: Bool }

    static let cell = 5
    private static let gravity: Float = 330, coinLife: Float = 1.15
    /// 靜音時：睜開眼睛、坐起來、站起來招手；放手後站一下、坐下、打瞌睡。
    static let rises: Float = 0.14, sits: Float = 0.55, dozes: Float = 1.0, snores: Float = 1.3

    private(set) var coins: [Coin] = []
    private(set) var rings: [Ring] = []
    private(set) var struck: [Struck] = []
    private(set) var events: [PixelGame.Event] = []
    private var keys: [TouchSpring] = []
    /// 主角離開平常位置幾格，以及腳下的地面差幾格。
    private var stroll = TouchSpring()
    private(set) var footing: Float = 0
    private(set) var travel: Float = 0
    private(set) var leapAge: Float = 9, leapHeight: Float = 0, leapTime: Float = 0.4
    /// 醒了多久、累了多久（靜音時的營火）。
    private(set) var awake: Float = 0, tired: Float = 0
    /// 看的方向：滑鼠在主角的前方幾格、上方幾格。
    private(set) var gaze = SIMD2<Float>(20, 0)
    private(set) var isWatching = false
    private(set) var glow: Float = 0, flash: Float = 0, blaze: Float = 0
    private(set) var hand = SIMD2<Float>.zero
    private(set) var reward: Float = 0
    /// 這一幀新撿到的金幣。
    private(set) var earned = 0
    private var columns = 0
    private var serial = 0

    init() {
        coins.reserveCapacity(10); rings.reserveCapacity(10); struck.reserveCapacity(12); events.reserveCapacity(16)
    }

    var offset: Float { stroll.value }
    var isMoving: Bool { abs(stroll.velocity) > 14 }
    /// 往回走（或站著看後面）時整個人轉過去。
    var facesBack: Bool { isMoving ? stroll.velocity < 0 : gaze.x < -2 }
    var altitude: Float {
        guard leapAge < leapTime else { return 0 }
        let p = leapAge / leapTime
        return 4 * leapHeight * p * (1 - p)
    }
    var isRising: Bool { leapAge < leapTime * 0.55 }

    /// 音樂進行中不必等主角睡著。
    func isOver(resting: Bool) -> Bool {
        !isWatching && coins.isEmpty && rings.isEmpty && struck.isEmpty && events.isEmpty && stroll.isStill && footing == 0 && leapAge >= leapTime
            && glow == 0 && flash == 0 && blaze == 0 && reward == 0 && keys.allSatisfy(\.isStill) && (!resting || awake == 0 || tired >= Self.snores)
    }

    // MARK: - 每一幀

    mutating func update(_ pointer: PointerField, game: PixelGame, painter: PixelPainter, dt: Float, inDrop: Bool) {
        let size = SIMD2(Float(painter.width), Float(painter.height)), place = pointer.position / pointer.size
        hand = SIMD2(place.x * size.x, (1 - place.y) * size.y)
        glow = pointer.calm ? (pointer.presence > 0.01 ? pointer.presence : 0) : 0
        flash = flash > 0.03 ? flash * exp(-dt / 0.22) : 0
        earned = 0
        isWatching = !pointer.calm && pointer.presence > 0.35
        if let press = pointer.press {
            if pointer.calm { flash = 1 } else if size.x > 1 { strike(press / pointer.size * size, painter, game, inDrop) }
        }
        let from = pointer.previous / pointer.size * size
        play(pointer, from: SIMD2(from.x, size.y - from.y), painter, dt: dt, amount: inDrop ? 0.4 : 1)
        advance(game, painter, dt: dt)
        walk(game, painter, dt: dt, inDrop: inDrop)
    }

    /// 地面在主角前方 x 格的高度（由底部算起）。
    private func ground(_ x: Float, _ painter: PixelPainter) -> Float { Float(painter.height - painter.floor(painter.heroX + Int(x.rounded()))) }

    /// 按下：小怪、木箱、地上的方塊，或是空中。
    private mutating func strike(_ point: SIMD2<Float>, _ painter: PixelPainter, _ game: PixelGame, _ inDrop: Bool) {
        let x = point.x - Float(painter.heroX), y = Float(painter.height) - point.y
        serial &+= 1
        reward = 1.4
        if rings.count < 8 { rings.append(Ring(x: x, y: y, age: 0)) }
        var i = 0
        while i < game.walkers.count, !inDrop {
            let w = game.walkers[i], at = w.due * PixelGame.pace
            if abs(at - x) < 10, abs(ground(at, painter) + 6 - y) < 13, !hides(w.seed), struck.count < 10 {
                struck.append(Struck(seed: w.seed, age: 0, isCrate: false))
                events.append(PixelGame.Event(kind: .stomp, x: at, y: 5, age: 0.001, seed: serial, value: 2))
                toss(x: at, y: ground(at, painter) + 12, up: 1.1)
                earned += 2
                return
            }
            i += 1
        }
        i = 0
        while i < game.crates.count, !inDrop {
            let c = game.crates[i], at = c.due * PixelGame.pace + 19
            if abs(at - x) < 10, abs(ground(at, painter) + 6 - y) < 12, struck.count < 10 {
                struck.append(Struck(seed: c.seed, age: 0, isCrate: true))
                toss(x: at, y: ground(at, painter) + 14, up: 1.25)
                return
            }
            i += 1
        }
        let top = ground(x, painter)
        if y <= top + 1 {
            // 從底下頂了方塊一下：它跳起來，金幣從上面蹦出來，兩旁的方塊跟著一波。
            push(at: point.x, by: 9)
            toss(x: x, y: top + 5, up: 1.35)
        } else {
            push(at: point.x, by: 3)
            toss(x: x, y: y, up: 1)
        }
    }

    private mutating func toss(x: Float, y: Float, up: Float) {
        if coins.count >= 8 { coins.removeFirst() }
        coins.append(Coin(x: x, y: y, speedX: 0, speedY: 92 * up))
    }

    func hides(_ seed: Int) -> Bool {
        var i = 0
        while i < struck.count { if struck[i].seed == seed, !struck[i].isCrate { return true }; i += 1 }
        return false
    }

    /// 木箱被頂起來幾格。
    func bump(_ seed: Int) -> Int {
        var i = 0
        while i < struck.count {
            if struck[i].seed == seed, struck[i].isCrate, struck[i].age < 0.24 { return Int((sin(struck[i].age / 0.24 * .pi) * 8).rounded()) }
            i += 1
        }
        return 0
    }

    // MARK: 地面的方塊

    private mutating func push(at column: Float, by rows: Float) {
        guard !keys.isEmpty else { return }
        let middle = Int(column) / Self.cell
        var i = max(0, middle - 5)
        while i <= min(keys.count - 1, middle + 5) {
            let d = Float(i - middle) / 2.2
            keys[i].velocity += rows * exp(-d * d) * 2 * .pi * 3.4
            i += 1
        }
    }

    /// 劃過的地方方塊像琴鍵一樣彈起來；越靠近地面越明顯，劃得越快越高。
    private mutating func play(_ pointer: PointerField, from: SIMD2<Float>, _ painter: PixelPainter, dt: Float, amount: Float) {
        if columns != painter.width {
            columns = painter.width
            keys = [TouchSpring](repeating: TouchSpring(), count: columns / Self.cell + 2)
        }
        let low = min(from.x, hand.x), high = max(from.x, hand.x)
        let power = pointer.calm ? 0 : pointer.presence * amount * (3.5 + 16 * pointer.pace)
        var i = 0, before: Float = 0
        while i < keys.count {
            let x = (Float(i) + 0.5) * Float(Self.cell), gap = max(0, max(low - x, x - high)), after = i + 1 < keys.count ? keys[i + 1].value : 0
            var target = 0.22 * (before + after)
            if power > 0, gap < 15 {
                let d = 1 - gap * gap / 225, above = max(0, hand.y - ground(x - Float(painter.heroX), painter))
                target += power * d * d * (0.35 + 0.65 * max(0, 1 - above / 45))
            }
            before = keys[i].value
            keys[i].advance(dt: dt, to: abs(target) < 0.3 ? 0 : target, frequency: 3.4, damping: 0.30, snap: 0.3)
            i += 1
        }
    }

    /// 畫布第 x 欄的方塊抬高幾格。
    func lift(_ x: Int) -> Float { keys.isEmpty ? 0 : max(-3, keys[min(keys.count - 1, max(0, x / Self.cell))].value) }

    // MARK: 會動的東西

    private mutating func advance(_ game: PixelGame, _ painter: PixelPainter, dt: Float) {
        let roll = game.speed * PixelGame.pace * dt
        reward = reward > dt ? reward - dt : 0
        var i = 0
        while i < rings.count {
            rings[i].age += dt
            rings[i].x -= roll
            if rings[i].age > 0.42 { rings.remove(at: i) } else { i += 1 }
        }
        i = 0
        while i < struck.count {
            struck[i].age += dt
            // 音樂進行中要一直記到牠走出畫面，才不會又活過來。
            if struck[i].age > (struck[i].isCrate || game.walkers.isEmpty ? 0.3 : 5) { struck.remove(at: i) } else { i += 1 }
        }
        i = 0
        while i < events.count {
            events[i].age += dt
            events[i].x -= roll * 0.5
            if events[i].age > 0.7 { events.remove(at: i) } else { i += 1 }
        }
        i = 0
        while i < coins.count {
            fly(i, roll, game, painter, dt: dt)
            if coins[i].taken > 0.22 || coins[i].age > Self.coinLife { coins.remove(at: i) } else { i += 1 }
        }
    }

    private mutating func fly(_ i: Int, _ roll: Float, _ game: PixelGame, _ painter: PixelPainter, dt: Float) {
        coins[i].age += dt
        if coins[i].taken >= 0 { coins[i].taken += dt; return }
        coins[i].x -= roll
        coins[i].speedY -= Self.gravity * dt
        coins[i].y += coins[i].speedY * dt
        let rest = ground(coins[i].x, painter) + 1
        if coins[i].y < rest, coins[i].speedY < 0 {
            coins[i].y = rest
            coins[i].speedY = coins[i].speedY < -40 ? -coins[i].speedY * 0.52 : 0
        }
        // 主角碰到了：撿起來。
        let feet = ground(offset, painter) + altitude + game.altitude
        if coins[i].age > 0.16, abs(coins[i].x - offset) < 8, coins[i].y + 8 > feet, coins[i].y < feet + 20 {
            coins[i].taken = 0
            (earned, reward) = (earned + 1, 1.0)
        }
    }

    // MARK: 主角

    private mutating func walk(_ game: PixelGame, _ painter: PixelPainter, dt: Float, inDrop: Bool) {
        let resting = game.camp > 0, busy = inDrop || game.bossRise > 0.05
        var goal: Float = 0, quick: Float = 1.5
        if isWatching { gaze = SIMD2(hand.x - Float(painter.heroX) - offset, hand.y - ground(offset, painter) - 14) }
        if isWatching, !busy { goal = resting ? min(14, max(-34, gaze.x + offset) * 0.6) : min(34, max(-20, (gaze.x + offset) * 0.55)) }
        // 有金幣就先去撿。
        var i = 0, nearest = Float.greatestFiniteMagnitude
        while i < coins.count, !busy {
            let far = abs(coins[i].x - offset)
            if coins[i].taken < 0, coins[i].x > -48, coins[i].x < 66, far < nearest { (nearest, goal, quick) = (far, coins[i].x, 2.3) }
            i += 1
        }
        let wants = isWatching || nearest < 1e6
        if resting, wants { (awake, tired) = (awake + dt, 0) } else if awake > 0 { tired += stroll.isStill && leapAge >= leapTime ? dt : 0 }
        if !resting { (awake, tired) = (0, 0) }
        blaze = resting && wants ? min(1, blaze + dt * 5) : max(0, blaze - dt * 0.75)
        let before = offset
        if !resting || awake > Self.rises + 0.12 || !stroll.isStill { stroll.advance(dt: dt, to: goal, frequency: quick, damping: 0.86, snap: 0.45) }
        travel += abs(offset - before)
        // 腳下的地面高低不同：跟著走，不會一格一格跳。
        let step = offset == 0 ? 0 : ground(offset, painter) - ground(0, painter)
        footing += (step - footing) * (1 - exp(-dt / 0.05))
        if abs(footing) < 0.3, step == 0 { footing = 0 }
        leap(resting: resting, busy: busy, dt: dt)
    }

    /// 滑鼠（或金幣）在頭上搆得到的地方：跳起來抓。
    private mutating func leap(resting: Bool, busy: Bool, dt: Float) {
        leapAge = min(9, leapAge + dt)
        guard isWatching, !busy, leapAge > leapTime + 0.10, gaze.y > 9, abs(gaze.x) < 26, !resting || awake > Self.rises + 0.10 else { return }
        (leapAge, leapHeight, leapTime) = (dt, min(30, max(8, gaze.y - 5)), 0.44)
    }
}
