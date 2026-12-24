import Foundation
import PulseFloatCore

/// 一種打擊的節奏：估計下一下什麼時候來，小怪與木箱才能剛好在那一刻走到主角面前。
struct PixelRhythm {
    private(set) var since: Float = 10
    private(set) var interval: Float = 0.5

    mutating func advance(_ dt: Float) { since = min(10, since + dt) }

    mutating func hit() {
        if since > 0.26, since < 1.4 { interval += (since - interval) * 0.45 }
        since = 0
    }

    /// 兩隻之間的間隔：太快的節奏隔一拍來一隻。
    var step: Float { interval < 0.4 ? interval * 2 : interval }

    /// 離 due 最近的一拍還有多久。
    func beat(near due: Float) -> Float {
        let n = max(1, ((due + since) / interval).rounded())
        return n * interval - since
    }
}

/// 遊戲的狀態。水平座標是「主角前方幾格」，垂直座標是「地面上幾格」，和視窗尺寸無關；
/// 演出（爆點）是 `drop.age` 的函數，不存在這裡。
struct PixelGame {
    /// 路上的東西；due 是還有幾秒走到主角面前。
    struct Walker { var due: Float; var seed: Int; var gone = false }
    struct Coin { var x, y: Float; var taken: Float = -1 }
    enum EventKind { case stomp, smash, dust, puff, twinkle }
    struct Event { var kind: EventKind; var x, y, age: Float; var seed: Int; var value = 0 }

    /// 世界的速度（邏輯像素／秒）。
    static let pace: Float = 62
    /// 靜音後多久坐下，以及坐下、生火、睡著的動畫有多長（秒）。
    static let campAfter: Float = 0.7, campEnd: Float = 1.4
    static let slashTime: Float = 0.26
    static let bandCount = 48

    private(set) var stage = PixelStage.meadow
    /// 爆點時要離開的那一關。
    private(set) var previous = PixelStage.meadow
    private(set) var clock = 0.0, distance = 0.0
    private(set) var speed: Float = 0
    /// 靜音了多久。
    private(set) var idle: Float = 10
    /// 營火動畫演到哪裡；0 是還沒坐下。爆點的短片落地之前不坐下。
    private(set) var camp = PixelGame.campEnd
    private var campPace: Float = 1
    private(set) var levels = [Float](repeating: 0, count: PixelGame.bandCount)
    private(set) var dusk: Float = 1
    private(set) var bossRise: Float = 0
    private(set) var riseAtDrop: Float = 0
    private(set) var duskAtDrop: Float = 0
    private(set) var walkers: [Walker] = []
    private(set) var crates: [Walker] = []
    private(set) var coins: [Coin] = []
    private(set) var events: [Event] = []
    private(set) var jumpAge: Float = 9, jumpTime: Float = 0.4, jumpHeight: Float = 0, jumpFrom: Float = 0
    private(set) var slashAge: Float = 9
    private(set) var lunge: Float = 0
    private(set) var spin = 0.0
    private(set) var purse = 0
    private(set) var combo = 0
    private var kicks = PixelRhythm(), claps = PixelRhythm()
    private var serial = 0
    /// 視窗右緣離主角多遠；由繪製端告知。
    var reach: Float = 140

    init() {
        // 啟動後不再為了這幾個小陣列配置記憶體。
        walkers.reserveCapacity(12); crates.reserveCapacity(8); coins.reserveCapacity(24); events.reserveCapacity(32)
    }

    var isStill: Bool {
        camp >= Self.campEnd && speed == 0 && bossRise == 0 && dusk == 1 && events.isEmpty && walkers.isEmpty && crates.isEmpty && coins.isEmpty
            && jumpAge >= jumpTime && slashAge >= Self.slashTime && lunge == 0 && levels.allSatisfy { $0 == 0 }
    }

    /// 離地高度（格）。新的一跳從目前的高度接上去。
    var altitude: Float {
        guard jumpAge < jumpTime else { return 0 }
        let p = jumpAge / jumpTime
        return max(4 * jumpHeight * p * (1 - p), jumpFrom * max(0, 1 - jumpAge / 0.12))
    }
    /// 上升為正。
    var climb: Float { jumpAge < jumpTime ? 1 - 2 * jumpAge / jumpTime : 0 }

    mutating func update(_ beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt, inDrop = beat.drop.strength > 0, age = beat.drop.age
        let playing = beat.activity > 0.04
        if playing {
            if idle > 0.5, !inDrop || age >= PixelDrop.flipStart { wake() }
            (idle, camp) = (0, 0)
        } else {
            idle = min(10, idle + dt)
            advanceCamp(dt, ready: idle > Self.campAfter && (!inDrop || age >= PixelDrop.landing))
        }
        if playing || camp < Self.campEnd { clock += Double(dt); spin += Double(dt * (7 + 26 * beat.snap)) }

        var i = 0
        while i < Self.bandCount {
            let target = playing ? BeatField.resample(values, i, of: Self.bandCount) * beat.activity : 0
            levels[i] = approach(levels[i], target, dt: dt, attack: 0.025, release: 0.13, snap: 0.004)
            i += 1
        }

        if beat.dropHit != nil { beginDrop() }
        let charging = !inDrop && beat.tension > 0.06
        bossRise = inDrop ? 0 : approach(bossRise, charging ? min(1, beat.tension * 1.8) : 0, dt: dt, attack: 0.28, release: 0.3, snap: 0.01)
        let running = playing && !charging && (!inDrop || age > 2.05)
        speed = approach(speed, running ? 1 : 0, dt: dt, attack: 0.1, release: 0.14, snap: 0.02)
        distance += Double(speed * Self.pace * dt)
        let resting = min(1, camp / 0.7)
        let night = inDrop ? (age < 0.5 ? duskAtDrop : resting) : max(bossRise * 2, resting)
        dusk = approach(dusk, night, dt: dt, attack: 0.12, release: 0.2, snap: 0.01)

        kicks.advance(dt); claps.advance(dt)
        jumpAge = min(9, jumpAge + dt)
        slashAge = min(9, slashAge + dt)
        lunge = approach(lunge, 0, dt: dt, attack: 0.16, release: 0.16, snap: 0.1)
        advanceEvents(dt)
        // 翻牌露出的下一關已經有小怪與金幣在等。
        let settled = !inDrop || age >= PixelDrop.flipStart
        let scattering = charging || !playing || !settled
        if inDrop, playing, settled, age - dt < PixelDrop.flipStart { populate(from: 0.95) }
        advanceRoad(dt, scattering: scattering, silent: !playing)
        if running, beat.dropHit == nil { spawn() }
        if let hit = beat.kickHit { kick(hit.strength * min(1.25, 0.6 + amount * 0.4), raw: hit.strength, busy: scattering || inDrop) }
        if let hit = beat.snapHit { snap(hit.strength, busy: scattering || inDrop) }
    }

    /// 滑鼠點出來的金幣，被主角撿到了。
    mutating func earn(_ count: Int) { purse += count }

    // MARK: 打擊

    private mutating func kick(_ power: Float, raw: Float, busy: Bool) {
        let strong = raw >= 0.5
        if strong { kicks.hit() }
        guard !busy else { return }
        guard strong else {
            // 輕的一下：貼地的小跳與腳下一點塵土。
            if jumpAge >= jumpTime, raw > 0.12 { jump(height: 2 + 7 * power, time: 0.2) ; emit(.dust, -2, 0, value: 0) }
            return
        }
        var target = -1, i = 0
        while i < walkers.count {
            if walkers[i].due > -0.14, walkers[i].due < 0.4, target < 0 || abs(walkers[i].due) < abs(walkers[target].due) { target = i }
            i += 1
        }
        if target >= 0 {
            let x = walkers[target].due * Self.pace
            combo = min(9, combo + 1)
            emit(.stomp, x, 0, value: combo)
            lunge = max(-8, min(14, x))
            walkers.remove(at: target)
        } else {
            combo = 0
            emit(.dust, 0, 0, value: 1)
        }
        jump(height: 11 + 11 * power, time: min(0.52, max(0.3, kicks.interval * 0.9)))
    }

    private mutating func jump(height: Float, time: Float) {
        (jumpFrom, jumpHeight, jumpTime, jumpAge) = (altitude, height, time, beatLead)
    }
    /// 打下的那一幀就已經離地：從跳躍的第二幀開始。
    private var beatLead: Float { 1.0 / 60 }

    private mutating func snap(_ strength: Float, busy: Bool) {
        if strength >= 0.55 { claps.hit() }
        guard !busy else { return }
        collectCoin()
        guard strength >= 0.55, slashAge > 0.2 else { return }
        slashAge = 0.001
        var i = 0
        while i < crates.count {
            if crates[i].due < 0.42 { smash(i); return }
            i += 1
        }
    }

    private mutating func smash(_ index: Int) {
        emit(.smash, crates[index].due * Self.pace + 19, 5, value: 1)
        crates.remove(at: index)
        purse += 1
    }

    private mutating func collectCoin() {
        var best = -1, i = 0
        while i < coins.count {
            if coins[i].taken < 0, coins[i].x > -8, coins[i].x < 52, best < 0 || coins[i].x < coins[best].x { best = i }
            i += 1
        }
        if best >= 0 { take(best) }
    }

    private mutating func take(_ index: Int) {
        coins[index].taken = 0
        purse += 1
        emit(.twinkle, coins[index].x, coins[index].y, value: 0)
    }

    private mutating func beginDrop() {
        previous = stage
        stage = stage.next
        riseAtDrop = bossRise
        duskAtDrop = dusk
        jumpAge = 9
        slashAge = 9
        lunge = 0
        purse += PixelDrop.coinCount
    }

    private mutating func wake() {
        // 被音樂叫醒：嚇一跳，營火化成一團煙；小怪、木箱與金幣同時從煙裡冒出來，第一下大鼓就有東西踩。
        emit(.puff, 20, 4, value: 1)
        jump(height: 9, time: 0.3)
        crates.removeAll(keepingCapacity: true)
        coins.removeAll(keepingCapacity: true)
        populate(from: 0.36)
        var i = 0
        while i < walkers.count { emit(.puff, walkers[i].due * Self.pace, 4, value: 1); i += 1 }
        i = 0
        while i < crates.count { emit(.puff, crates[i].due * Self.pace + 19, 4, value: 1); i += 1 }
    }

    /// 坐下得晚（演完爆點才坐）就用兩倍速，靜音後三秒內一定睡著。
    private mutating func advanceCamp(_ dt: Float, ready: Bool) {
        guard ready else { return }
        if camp == 0 { campPace = idle > Self.campAfter + 0.1 ? 2 : 1 }
        camp = min(Self.campEnd, camp + dt * campPace)
    }

    // MARK: 路上的東西

    private mutating func emit(_ kind: EventKind, _ x: Float, _ y: Float, value: Int) {
        serial &+= 1
        if events.count >= 30 { events.removeFirst() }
        events.append(Event(kind: kind, x: x, y: y, age: 0.001, seed: serial, value: value))
    }

    private mutating func advanceEvents(_ dt: Float) {
        var i = 0
        while i < events.count {
            events[i].age += dt
            events[i].x -= speed * Self.pace * dt * (events[i].kind == .stomp ? 0.5 : 1)
            if events[i].age > 0.9 { events.remove(at: i) } else { i += 1 }
        }
    }

    private mutating func advanceRoad(_ dt: Float, scattering: Bool, silent: Bool) {
        var i = 0
        while i < walkers.count {
            var due = walkers[i].due - dt * speed
            if scattering {
                // 大王要來了，小怪往左邊逃命；音樂停了就地散掉。
                due -= dt * 2.6
            } else {
                due += max(-0.4 * dt, min(0.4 * dt, kicks.beat(near: due) - due)) * speed
                // 節奏改變時兩隻可能被拉到同一拍：後面那隻讓一步。
                if i > 0, due < walkers[i - 1].due + 0.24 { due += dt * 0.9 }
            }
            walkers[i].due = due
            let lost = silent && idle > 0.25 + 0.05 * Float(i)
            if lost { emit(.puff, due * Self.pace, 3, value: 0) }
            if lost || due < -1.9 { walkers.remove(at: i) } else { i += 1 }
        }
        i = 0
        while i < crates.count {
            var due = crates[i].due - dt * speed
            if !scattering { due += max(-0.3 * dt, min(0.3 * dt, claps.beat(near: due) - due)) * speed }
            crates[i].due = due
            if scattering {
                emit(.puff, due * Self.pace + 19, 4, value: 0)
                crates.remove(at: i)
            } else if due < -0.12 {
                // 沒等到小鼓：直接撞開。
                smash(i)
            } else { i += 1 }
        }
        i = 0
        while i < coins.count {
            coins[i].x -= dt * speed * Self.pace
            if coins[i].taken >= 0 { coins[i].taken += dt } else if scattering { coins[i].taken = 0 } else if coins[i].x < 3 { take(i) }
            if coins[i].taken > 0.35 { coins.remove(at: i) } else { i += 1 }
        }
    }

    /// 把路面排滿；first 是第一隻還有幾秒走到主角面前。
    private mutating func populate(from first: Float) {
        walkers.removeAll(keepingCapacity: true)
        let horizon = (reach + 12) / Self.pace
        var due = first
        while due < horizon, walkers.count < 8 {
            serial &+= 1
            walkers.append(Walker(due: due, seed: serial))
            due += kicks.step
        }
        crates.append(Walker(due: first + 0.25 + kicks.step * 0.5, seed: serial))
        addCoins(from: 3 + first * Self.pace)
    }

    private mutating func addCoins(from start: Float) {
        serial &+= 1
        let shape = serial % 3
        var i = 0
        while i < 6 {
            let t = Float(i) / 5 * 2 - 1
            let y: Float = shape == 0 ? 30 - 7 * t * t : (shape == 1 ? 25 : 23 + Float(i % 2) * 6)
            coins.append(Coin(x: start + Float(i) * 10, y: y))
            i += 1
        }
    }

    private mutating func spawn() {
        let horizon = (reach + 12) / Self.pace
        let last = walkers.last?.due ?? 0
        if walkers.count < 8, last < horizon {
            serial &+= 1
            // 每五隻空一拍，隊伍才有呼吸。
            let due = max(horizon, last + kicks.step * (serial % 5 == 0 ? 2 : 1))
            walkers.append(Walker(due: kicks.beat(near: due), seed: serial))
        }
        let lastCrate = crates.last?.due ?? -1
        let gap = max(1.5, claps.interval * 2)
        if crates.count < 4, lastCrate + gap < horizon {
            serial &+= 1
            crates.append(Walker(due: claps.beat(near: horizon), seed: serial))
        }
        if coins.isEmpty || (coins.count < 14 && (coins.last?.x ?? 0) < reach - 46) { addCoins(from: reach + 14) }
    }
}
