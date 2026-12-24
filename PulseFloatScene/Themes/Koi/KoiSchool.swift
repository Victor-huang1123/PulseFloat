import Foundation
import PulseFloatCore
import simd

/// 魚群：各自在家附近漫遊、互相讓路、避開岸邊；鼓點驚動附近的魚，張力讓牠們繞著同一個圓心越游越快。
struct KoiSchool {
    /// 池子的高固定 155，寬依視窗比例。
    static let height: Float = 155
    /// 停止後游回原位的秒數；加上活動量降到門檻的時間仍在 3 秒內。
    static let glideTime: Float = 2.25

    private(set) var world = SIMD2<Float>(402, KoiSchool.height)
    private(set) var fish: [KoiFishState] = KoiBreed.school.map { breed in
        var state = KoiFishState()
        state.settle(breed, world: SIMD2(402, KoiSchool.height))
        return state
    }
    /// 0...1：魚群被漩渦帶著走的程度。
    private(set) var gather: Float = 0
    private var awake = false

    /// 漩渦的圓心，也是龍門。
    var gate: SIMD2<Float> { world * SIMD2(0.46, 0.51) }

    var isHome: Bool {
        var index = 0
        while index < fish.count {
            if fish[index].homing != 1 { return false }
            index += 1
        }
        return gather == 0
    }

    /// 視窗比例改變：位置等比例移動，靜止的魚正好落在新的原位。
    mutating func resize(width: Float) {
        guard width != world.x else { return }
        let ratio = width / world.x
        world.x = width
        var index = 0
        while index < fish.count {
            fish[index].position.x *= ratio
            fish[index].origin.x *= ratio
            if fish[index].homing == 1 { fish[index].settle(KoiBreed.school[index], world: world) }
            index += 1
        }
    }

    /// heroPath 不是 nil 時，黃金正在化龍：位置與方向由龍的路徑決定。
    mutating func update(_ beat: BeatField, awake nowAwake: Bool, heroPath: (position: SIMD2<Float>, heading: Float, speed: Float)?) {
        let dt = beat.dt
        gather = approach(gather, nowAwake ? beat.tension : 0, dt: dt, attack: 0.35, release: 0.16, snap: 4e-3)
        if awake && !nowAwake {
            var index = 0
            while index < fish.count {
                fish[index].goHome()
                index += 1
            }
        } else if nowAwake {
            var index = 0
            while index < fish.count {
                fish[index].homing = nil
                index += 1
            }
        }
        awake = nowAwake
        var index = 0
        while index < fish.count {
            if fish[index].homing != nil {
                fish[index].glide(KoiBreed.school[index], world: world, dt: dt, duration: Self.glideTime)
            } else {
                swim(index, beat)
            }
            index += 1
        }
        if let heroPath, awake {
            fish[KoiBreed.hero].position = heroPath.position
            fish[KoiBreed.hero].heading = heroPath.heading
            fish[KoiBreed.hero].speed = heroPath.speed
        }
    }

    private mutating func swim(_ index: Int, _ beat: BeatField) {
        let breed = KoiBreed.school[index], dt = beat.dt, me = fish[index]
        let own = Double(index)
        // 漫遊：以自己的家為中心，慢慢繞一個壓扁的圈。
        let drift = SIMD2(beat.wave(0.21 + 0.017 * own, own * 1.9) * 62, beat.wave(0.33 - 0.013 * own, own * 2.7 + 1) * 26)
        let goal = breed.home * world * SIMD2(0.86, 0.86) + world * SIMD2(0.07, 0.07) + drift
        var push = SIMD2<Float>.zero
        let pull = goal - me.position, far = simd_length(pull)
        push += pull / max(far, 1) * min(1.5, far / 48)
        push += me.direction * 0.9
        // 每尾自己的閒晃：方向慢慢左右擺。
        let wander = me.heading + beat.wave(0.9 + 0.11 * own, own * 4.1) * 1.1
        push += SIMD2(cos(wander), sin(wander)) * 0.55
        var other = 0
        while other < fish.count {
            if other != index {
                let away = me.position - fish[other].position, distance = simd_length(away)
                if distance < 52, distance > 0.01 {
                    push += away / distance * (1 - distance / 52) * 2.6
                } else if distance < 80 {
                    push += fish[other].direction * 0.12
                }
            }
            other += 1
        }
        // 不要一直躲在蓮花下面；最大的那尾尤其要看得見。
        let bloom = me.position - world * SIMD2(0.63, 0.36), hidden = simd_length(bloom)
        if hidden < 58, hidden > 0.1 { push += bloom / hidden * (1 - hidden / 58) * (index == KoiBreed.hero ? 3.4 : 1.5) }
        push += shore(me.position + me.direction * 14) * 3.2
        var cruise = (11 + 24 * beat.energy) * (0.85 + 0.3 * breed.seed) * (breed.length / 34)
        var agility: Float = 1.7 + me.speed * 0.022
        if gather > 0 {
            // 橢圓軌道：內圈的魚轉得快。
            let squash = SIMD2<Float>(1.55, 1), q = (me.position - gate) / squash
            let radius = max(1, simd_length(q)), orbit = 19 + 33 * Float((index * 5) % 8) / 7
            let swirl = SIMD2(-q.y, q.x) / radius * squash + q / radius * squash * max(-1, min(1, (orbit - radius) / 13)) * 1.1
            push = push * (1 - gather) + simd_normalize(swirl) * gather * 5
            cruise += (34 + 150 * gather * gather - cruise) * gather
            agility += 9 * gather
        }
        let target = atan2(push.y, push.x), before = me.heading
        fish[index].steer(toward: target, rate: agility, dt: dt)
        fish[index].wary = max(0, me.wary - dt)
        // 受驚的衝刺會被水慢慢拖住；巡游的速度則慢慢跟上。
        let tau: Float = me.speed > cruise ? 0.34 : 0.45
        fish[index].speed += (cruise - me.speed) * (1 - exp(-dt / tau))
        if let hit = beat.kickHit { startle(index, hit) }
        fish[index].position += fish[index].direction * fish[index].speed * dt
        fish[index].position = simd_clamp(fish[index].position, SIMD2(16, 19), world - SIMD2(16, 19))
        fish[index].turn += (KoiFishState.wrap(fish[index].heading - before) / max(dt, 1e-3) - me.turn) * (1 - exp(-dt / 0.07))
        let curl = max(-1.0, min(1.0, -fish[index].turn * 0.24))
        fish[index].bend += (curl - me.bend) * (1 - exp(-dt / 0.09))
        fish[index].beatTail(length: breed.length, dt: dt)
        fish[index].pose = max(0, me.pose - dt / 0.6)
        // 巡游時胸鰭張開慢慢划，衝刺時貼緊身體。
        let open = 1.0 - 0.75 * KoiFishState.smooth(35, 120, fish[index].speed)
        fish[index].fin += (open - me.fin) * (1 - exp(-dt / 0.10))
    }

    /// 這一幀大鼓的落點附近的魚彈開：方向一折、身體彎成 C、猛甩一下尾巴；遠處的只順勢推一下。
    private mutating func startle(_ index: Int, _ hit: BeatPulse) {
        fish[index].speed += 9 * hit.strength
        guard hit.strength > 0.5, let drop = lastDrop, fish[index].wary == 0 else { return }
        let away = fish[index].position - drop, distance = simd_length(away)
        guard distance < 78 else { return }
        let fear = (1 - distance / 78) * hit.strength * scare
        let turn = KoiFishState.wrap(atan2(away.y, away.x) - fish[index].heading)
        let snap = max(-1.3, min(1.3, turn)) * min(1, fear * 1.6)
        fish[index].heading += snap * 0.45
        fish[index].bend = -snap * 0.95
        fish[index].turn = snap * 5
        fish[index].speed += 215 * fear
        fish[index].swing = 0.6
        fish[index].wary = 0.75
    }

    /// 最近一次大鼓的落點與跳動力度（每幀在 `update` 之前設定）。
    var lastDrop: SIMD2<Float>?
    var scare: Float = 1

    /// 爆點：所有的魚往外衝。
    mutating func scatter(from centre: SIMD2<Float>, amount: Float) {
        var index = 0
        while index < fish.count - 1 {
            let away = fish[index].position - centre
            let angle = atan2(away.y, away.x), turn = KoiFishState.wrap(angle - fish[index].heading)
            fish[index].heading += turn * 0.7
            fish[index].bend = -max(-1.1, min(1.1, turn))
            fish[index].speed = 210 * min(1.2, 0.6 + 0.5 * amount)
            fish[index].wary = 0.9
            index += 1
        }
        gather = 0
    }

    /// 靠近岸邊或角落的石頭時往內推（向量長度 0...約 2）。
    private func shore(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let half = world * 0.5, c = p - half, room = SIMD2(max(20, half.x - 44), max(20, half.y - 36))
        var push = SIMD2<Float>.zero
        push.x = -c.x.sign(of: max(0, abs(c.x) - room.x) / 16)
        push.y = -c.y.sign(of: max(0, abs(c.y) - room.y) / 13)
        return push + rock(p - SIMD2(30, world.y - 24)) + rock(p - SIMD2(world.x - 32, 26))
    }

    private func rock(_ away: SIMD2<Float>) -> SIMD2<Float> {
        let distance = simd_length(away)
        return distance < 58 && distance > 0.1 ? away / distance * (1 - distance / 58) * 2.2 : .zero
    }
}

private extension Float {
    /// 大小取 magnitude、正負號跟著自己。
    func sign(of magnitude: Float) -> Float { self < 0 ? -magnitude : magnitude }
}
