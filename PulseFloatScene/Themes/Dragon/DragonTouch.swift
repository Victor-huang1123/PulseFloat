import Foundation
import simd

/// 龍珠就是滑鼠：珠子飛到手指底下，龍盯著它、轉頭、游過去，身體沿著頭走過的路跟上；按下時撲上去咬住。
///
/// 疊在平常的姿勢上面：`weight` 是離開原位的程度，放手後走回剛好 0，下面的姿勢從頭到尾沒有被動過。
struct DragonTouch {
    /// 平常（沒有人碰）的頭與龍珠。
    struct Pose { var place, forward, pearl: SIMD3<Float> }

    /// 龍珠跟著手指時在這個深度：比身體近，不會被擋住。
    private static let depth: Float = 0.72
    /// 頭的原點到嘴、嘴到脖子末端的距離。
    private static let mouth: Float = 0.62 * DragonMotion.headSize, neck: Float = 0.33
    /// 每一節脖子最多轉多少（弧度）。
    private static let bend: Float = 0.21
    /// 咬住的那一刻：撲過去的時間上限。
    private static let reach: Float = 0.24
    /// 放手後游回原位的時間：先往回游，再接上原本的姿勢。
    private static let linger: Float = 0.25, landing: Float = 1.9

    private(set) var weight: Float = 0
    /// 醒著的程度 0...1：眼睛、珠光。
    private(set) var alert: Float = 0
    /// 咬住之後的秒數；沒有時是負的。
    private(set) var burst: Float = -1
    private(set) var bite = SIMD3<Float>.zero

    private var nodes: [SIMD3<Float>] = [], homes: [SIMD3<Float>] = []
    private var place = SIMD3<Float>.zero, forward = SIMD3<Float>(1, 0, 0), velocity = SIMD3<Float>.zero
    private var shownPlace = SIMD3<Float>.zero, shownForward = SIMD3<Float>(1, 0, 0)
    private var ball = SIMD3<Float>.zero, ballVelocity = SIMD3<Float>.zero
    /// 珠子抓緊手指的程度、珠子離開原位的程度、火焰的大小。
    private var grip: Float = 0, away: Float = 0, flame: Float = 1
    private var hand = SIMD2<Float>.zero, sway = SIMD2<Float>.zero
    private var isHeld = false, isCalm = false, isBusy = false
    private var released: Float = 10
    private var strike: Float = -1, flash: Float = 0
    private var coil: Float = 0
    private var hunger: Float = 0

    var isOver: Bool { !isHeld && weight == 0 && away == 0 && alert == 0 && burst < 0 && strike < 0 && flash == 0 && sway == .zero }

    // MARK: - 手指

    mutating func sense(_ pointer: PointerField, dt: Float, camera: SIMD2<Float>, isBusy: Bool, coil: Float) {
        (isCalm, self.isBusy, self.coil) = (pointer.calm, isBusy, coil)
        // 幾乎停住時再壓小一點：鱗片與毛髮很細，不到半個像素的最後一步也看得出來。
        sway = pointer.sway * (simd_length_squared(pointer.sway) / (simd_length_squared(pointer.sway) + 0.002))
        let isAwake = pointer.presence > alert || pointer.presence == 1
        // 換算到龍珠那個深度的平面，珠子才會剛好在手指底下。
        let size = pointer.size, unit = min(size.x / 5.2, size.y / 2), away = 6 - Self.depth
        let screen = SIMD2(pointer.position.x - size.x / 2, size.y / 2 - pointer.position.y) / unit
        let next = camera + away * (screen - camera) / 6
        let jumped = pointer.previous == pointer.position && simd_distance(next, hand) > 0.4
        hand = next
        if jumped { grip = 0 }
        let holds = isAwake && !pointer.calm && !isBusy && pointer.presence > 0
        if holds { released = 0 } else { released = min(10, released + dt) }
        isHeld = holds
        alert = pointer.presence > 0.002 ? pointer.presence : 0
        flash = flash > 0.012 ? flash * exp(-dt / 0.40) : 0
        if pointer.press != nil {
            flash = 1
            if !pointer.calm, !isBusy { (strike, flame) = (0, 1) }
        }
    }

    // MARK: - 追

    /// 讓龍往珠子靠過去，再把身體換成跟在後面的鏈子。軌道上的姿勢（`home`）是起點，也是放手後的終點。
    mutating func hunt(_ spine: inout DragonSpine, home: Pose, dt: Float) {
        if nodes.isEmpty { settle(spine, home) }
        let isHunting = isHeld || strike >= 0
        if isHunting, weight < 1 {
            // 從現在看到的樣子接著游，不會跳回放手前的位置。
            var i = 0
            while i < nodes.count { nodes[i] = simd_mix(homes[i], nodes[i], SIMD3(repeating: weight)); i += 1 }
            (place, forward, weight) = (shownPlace, shownForward, 1)
        } else if !isHunting, weight > 0 {
            let t = min(1, max(0, released - Self.linger) / (isBusy ? 0.3 : Self.landing - Self.linger))
            weight = t >= 1 ? 0 : 1 - simd_smoothstep(0, 1, t)
        }
        float(home, dt: dt)
        attack(dt: dt)
        guard weight > 0 else {
            settle(spine, home)
            lean(&spine)
            return
        }
        steer(home, dt: dt)
        drag(spine, home, dt: dt)
        let k = SIMD3<Float>(repeating: weight)
        shownPlace = simd_mix(home.place, place, k)
        shownForward = simd_normalize(simd_mix(home.forward, forward, k))
        lean(&spine)
    }

    /// 還沒有離開原位：記住原本的樣子當起點。
    private mutating func settle(_ spine: DragonSpine, _ home: Pose) {
        if nodes.isEmpty {
            nodes = spine.stations.map { SIMD3($0.place.x, $0.place.y, $0.place.z) }
            homes = nodes
            ball = home.pearl
        }
        var i = 0
        while i < nodes.count {
            let p = spine.stations[i].place
            nodes[i] = SIMD3(p.x, p.y, p.z)
            homes[i] = nodes[i]
            i += 1
        }
        (place, forward, velocity, shownPlace, shownForward) = (home.place, home.forward, .zero, home.place, home.forward)
    }

    /// 珠子：被手指吸過去、黏在手指上；放開後飄回原位。
    private mutating func float(_ home: Pose, dt: Float) {
        guard isHeld || away > 0 else { ball = home.pearl; return }
        if isHeld {
            if away < 1 { ball = simd_mix(home.pearl, ball, SIMD3(repeating: away)) }
            (away, grip) = (1, min(1, grip + dt / 0.22))
            let target = SIMD3(hand, Self.depth), before = ball
            ball += (target - ball) * (1 - exp(-dt / simd_mix(0.075, 0.006, grip * grip)))
            if dt > 0 { ballVelocity += ((ball - before) / dt - ballVelocity) * 0.4 }
        } else {
            grip = 0
            let speed = simd_length(ballVelocity)
            ballVelocity *= exp(-dt / 0.14) * min(1, 2.2 / max(speed, 1e-3))
            ball += ballVelocity * dt + (home.pearl - ball) * (1 - exp(-dt / 0.55))
            let t = min(1, released / (isBusy ? 0.25 : 2))
            away = t >= 1 ? 0 : 1 - simd_smoothstep(0.15, 1, t)
        }
    }

    /// 按下：張嘴撲過去，嘴碰到珠子（或時間到了）就咬碎它。
    private mutating func attack(dt: Float) {
        if strike >= 0 {
            strike += dt
            if simd_distance(place + forward * Self.mouth, ball) < 0.13 && strike > 0.10 || strike > Self.reach {
                (strike, burst, bite, flame) = (-1, 0, ball, 0)
                // 咬住之後順著衝勁往前帶一下。
                velocity += forward * 1.4
            }
        } else if burst >= 0 {
            burst += dt
            if burst > 0.98 { burst = -1 }
        }
        if burst < 0 || burst > 0.42 { flame = min(1, flame + dt / 0.38) }
    }

    /// 頭：眼睛先鎖定，脖子轉過去，再游到珠子旁邊。
    private mutating func steer(_ home: Pose, dt: Float) {
        guard dt > 0 else { return }
        let returning = !isHeld && strike < 0
        var look = home.forward, spot = home.place, quick: Float = 0.17
        if !returning {
            let toward = ball - place, flat = SIMD2(toward.x, toward.y), far = simd_length(flat)
            // 往左看時從鏡頭這一側轉過去，臉一直看得到。
            let aim = far > 0.05 ? flat / far : SIMD2(1, 0), left = simd_smoothstep(0.35, -0.35, forward.x)
            look = simd_normalize(SIMD3(aim.x, aim.y * 0.80, 0.42 + 0.25 * (1 - abs(aim.x))))
            let gap: Float = strike >= 0 ? -0.10 : 0.17
            spot = ball - look * (Self.mouth + gap)
            spot.z = 0.26 + 0.34 * left
            spot = simd_clamp(spot, SIMD3(-2.35, -0.42, 0), SIMD3(2.0, 0.42, 1.2))
            quick = strike >= 0 ? 0.05 : 0.11
            // 咬住之後先含著往前滑，珠子重新亮起來才再找它。
            if strike < 0, burst >= 0, burst < 0.42 { (look, spot) = (forward, place) }
        }
        // 兩個方向幾乎相反時由鏡頭這一側繞過去。
        let turn = 1 - exp(-dt / quick)
        var next = forward + (look - forward) * turn
        next.z += (1 - simd_dot(forward, look)) * 0.25 * turn * 2
        forward = simd_normalize(next + SIMD3(1e-5, 0, 0))
        let fastest: Float = strike >= 0 ? 15 : (returning ? 3.6 : 6.5), pull: Float = strike >= 0 ? 16 : (returning ? 2.6 : 5.5)
        var wish = (spot - place) * pull * (1 - 0.75 * simd_smoothstep(0, 1, coil))
        let speed = simd_length(wish)
        if speed > fastest { wish *= fastest / speed }
        velocity += (wish - velocity) * (1 - exp(-dt / (strike >= 0 ? 0.035 : 0.10)))
        place += velocity * dt
        let near = strike >= 0 ? 1 : simd_smoothstep(1.6, 0.2, simd_distance(place + forward * Self.mouth, ball))
        hunger += ((returning ? 0 : near) - hunger) * (1 - exp(-dt / 0.12))
    }

    /// 身體：一節一節被前面那一節帶著走，同時慢慢想回到原本的 S 形；彎得太急時脖子整段跟著甩。
    private mutating func drag(_ spine: DragonSpine, _ home: Pose, dt: Float) {
        let last = nodes.count - 1, turned = simd_quatf(from: home.forward, to: forward)
        let anchor = spine.stations[last].place, tangent = spine.stations[last].along
        let isHunting = isHeld || strike >= 0
        var i = 0
        while i <= last {
            let s = Float(i) / Float(last), ease = 1 - exp(-dt / (isHunting ? 0.28 + 1.3 * s * s : 0.16 + 0.24 * s))
            let p = spine.stations[i].place, now = SIMD3(p.x, p.y, p.z)
            // 音樂帶動的起伏照樣疊上去。
            nodes[i] += now - homes[i]
            nodes[i] += (now - nodes[i]) * ease
            homes[i] = now
            i += 1
        }
        nodes[last] = place + turned.act(SIMD3(anchor.x, anchor.y, anchor.z) - home.place)
        var ahead = turned.act(SIMD3(tangent.x, tangent.y, tangent.z))
        i = last - 1
        while i >= 0 {
            var way = nodes[i + 1] - nodes[i]
            let gap = simd_length(way), cosine: Float = cos(Self.bend)
            way = gap > 1e-5 ? way / gap : ahead
            let along = simd_dot(way, ahead)
            if along < cosine {
                var side = way - ahead * along
                let size = simd_length(side)
                side = size > 1e-4 ? side / size : SIMD3(0, 0, 1)
                way = ahead * cosine + side * sin(Self.bend)
            }
            nodes[i] = nodes[i + 1] - way * simd_distance(homes[i], homes[i + 1])
            ahead = way
            i -= 1
        }
    }

    /// 把鏈子（與拖動視窗時的晃動）寫回中心線。
    private func lean(_ spine: inout DragonSpine) {
        guard weight > 0 || sway != .zero else { return }
        let last = nodes.count - 1, k = SIMD3<Float>(repeating: weight), push = SIMD3(sway.x, -sway.y * 0.7, 0)
        func shown(_ i: Int) -> SIMD3<Float> { simd_mix(homes[i], nodes[i], k) }
        var i = 0
        while i <= last {
            // 尾巴最鬆，晃得最遠；切線由原本的樣子過渡過來，回到原位時沒有最後一跳。
            let s = Float(i) / Float(last), loose = 0.10 + 0.30 * (1 - s) * (1 - s) + 0.10 * sin(s * 9), slope = (0.90 * cos(s * 9) - 0.60 * (1 - s)) / 6.4
            let old = spine.stations[i].along, chain = simd_normalize(shown(min(last, i + 1)) - shown(max(0, i - 1)) + SIMD3(1e-6, 0, 0))
            let along = simd_mix(SIMD3(old.x, old.y, old.z), chain, k) + push * slope
            spine.move(i, to: shown(i) + push * loose, along: simd_normalize(along + SIMD3(1e-6, 0, 0)))
            i += 1
        }
    }

    // MARK: - 畫出來的樣子

    func head(place home: SIMD3<Float>, forward facing: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let swung = SIMD3(sway.x * 0.10, -sway.y * 0.07, 0)
        guard weight > 0 else { return (home + swung, simd_normalize(facing + SIMD3(-sway.x * 0.25, sway.y * 0.25, 0))) }
        return (shownPlace + swung, simd_normalize(shownForward + SIMD3(-sway.x * 0.25, sway.y * 0.25, 0)))
    }

    func pearl(_ home: SIMD4<Float>) -> SIMD4<Float> {
        let k = away, p = simd_mix(SIMD3(home.x, home.y, home.z), ball, SIMD3(repeating: k))
        let grown = 1 + 0.16 * alert * k + 0.5 * max(0, strike) / Self.reach
        return SIMD4(p.x + sway.x * 0.22 * (1 - k), p.y - sway.y * 0.15 * (1 - k), p.z, home.w * grown * simd_smoothstep(0, 1, flame))
    }

    func light(_ power: Float) -> Float { (power + 0.60 * glow + 1.1 * flash * flash) * (0.15 + 0.85 * flame) }

    /// 拖動視窗時吹過毛髮的風。
    var gust: SIMD3<Float> { SIMD3(sway.x, -sway.y, 0) * 0.7 }

    /// 醒過來的光，兩端都平順。
    var glow: Float { alert * alert * (3 - 2 * alert) }

    /// 眼睛的光。
    var eyes: Float { 1.25 * glow + 1.6 * flash * flash }

    func jaw(_ idle: Float) -> Float {
        if strike >= 0 { return max(idle, 0.30 + 0.45 * simd_smoothstep(0, 0.10, strike)) }
        let shut = burst >= 0 ? 1 - simd_smoothstep(0.30, 0.8, burst) : 0
        return (idle + 0.26 * hunger * weight) * (1 - shut)
    }

    var roar: Float { strike >= 0 ? 0.35 : 0 }

    /// 咬碎時的金光、光環（半徑、強度）；沿用爆點短片咬住龍珠之後的曲線。
    var gold: Float { burst >= 0 ? 0.62 * DragonDrop.gold(DragonDrop.catchTime + burst) : (isCalm ? 0.35 * flash * flash : 0) }
    var halo: SIMD2<Float> { burst >= 0 ? DragonDrop.halo(DragonDrop.catchTime + burst) * SIMD2(0.75, 0.8) : .zero }
}
