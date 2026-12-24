import Foundation
import Metal
import PulseFloatCore
import simd

/// 錦鯉池：俯視的水池。每一下大鼓是一滴落進水裡的光，漣漪折射水下的一切、驚動附近的魚；
/// 頻譜由上緣的造波器推出來，左邊是長浪、右邊是細紋。爆點時最大的黃金躍出水面，化成光的龍游過全池再潛回去。
/// 靜音後水面如鏡，魚滑回各自的位置停住。
@MainActor
final class KoiTheme: GPUTheme {
    private static let bandCount = 32
    /// 水面平靜下來的秒數。
    private static let calmTime: Float = 2.1

    private let renderer: KoiRenderer
    private let water: KoiWater
    private var settings = SceneSettings()
    private var tones = KoiTones(.aurora)
    private var beat = BeatField()
    private(set) var school = KoiSchool()
    private(set) var dragon = KoiDragon()
    private var spray = KoiSpray()
    private var levels = [Float](repeating: 0, count: bandCount)
    /// 水的活動量：0 是靜止的鏡面。
    private var live: Float = 0
    /// 龍的不透明度；音樂中斷時提早淡出。
    private var radiance: Float = 0
    private var hasEmerged = false
    private var hasReturned = false
    private var spin: Float = 0
    private var energy: Float = 0
    private var pointer = PointerField()
    /// 只在有人碰、還沒平復時存在。
    private var touch: KoiTouch?

    init(context: GPUContext) {
        renderer = KoiRenderer(context: context)
        water = KoiWater(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && live == 0 && energy == 0 && spray.isEmpty && !dragon.isFlying && school.isHome && touch == nil }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = KoiTones(settings.palette)
    }

    /// 落水的位置由種子決定：大鼓散在池心各處，高頻打擊偏右。
    static func spot(_ seed: Float, isKick: Bool, world: SIMD2<Float>) -> SIMD2<Float> {
        func part(_ k: Float) -> Float { (seed * k) - (seed * k).rounded(.down) }
        return isKick ? world * SIMD2(0.17 + 0.62 * part(1), 0.27 + 0.48 * part(7.31))
            : world * SIMD2(0.56 + 0.36 * part(3.7), 0.20 + 0.60 * part(11.3))
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let dt = beat.dt, amount = settings.effects.amount, awake = beat.activity > 0.02
        live = awake ? min(1, live + dt / 0.25) : max(0, live - dt / Self.calmTime)
        energy = approach(energy, awake ? beat.energy : 0, dt: dt, attack: 0.12, release: 0.35)
        var index = 0
        while index < Self.bandCount {
            let target = awake ? BeatField.resample(frame.values, index, of: Self.bandCount) : 0
            levels[index] = approach(levels[index], target, dt: dt, attack: 0.02, release: 0.18)
            index += 1
        }
        if touch == nil, !pointer.isIdle { touch = KoiTouch(live: live) }
        touch?.wake(pointer, dt: dt)
        water.advance(dt: dt, live: max(live, touch?.live ?? 0), levels: levels, drive: awake ? 0.75 + 0.35 * amount : 0)

        school.scare = 0.55 + 0.45 * amount
        school.lastDrop = beat.kickHit.map { Self.spot($0.seed, isKick: true, world: school.world) }
        if let hit = beat.dropHit { leap(hit) }
        flyDragon(dt)
        school.update(beat, awake: awake, heroPath: heroPath())
        spin = school.gather > 0 ? (spin + dt * (2.5 + 9 * school.gather)).truncatingRemainder(dividingBy: 2 * .pi) : 0
        if awake { strike(amount) }
        spray.update(dt: dt) { [water] place, size in
            if size > 1.0 { water.press(place, radius: 2.2, force: 0.16 * size) }
        }
        let isBusy = dragon.isFlying || beat.tension > 0.25 || beat.dropHit != nil
        if beat.dropHit != nil { touch?.surrenderHero(to: school) }
        touch?.update(pointer, school: school, water: water, isBusy: isBusy, dt: dt)
        if touch?.isActive == false { touch = nil }
        // 尾巴撥動的水。
        let swimmers = touch?.visitors.fish ?? school.fish, isWet = max(live, touch?.live ?? 0) > 0.2
        index = 0
        while isWet, index < swimmers.count {
            let fish = swimmers[index]
            if fish.speed > 26 {
                let tail = fish.position - fish.direction * KoiBreed.school[index].length * 0.8
                water.stir(tail, radius: 3, force: min(0.05, fish.speed * 0.00028) * sin(fish.phase) * (1 - KoiBreed.school[index].depth * 0.6))
            }
            index += 1
        }
    }

    private func strike(_ amount: Float) {
        if let hit = beat.kickHit {
            let place = Self.spot(hit.seed, isKick: true, world: school.world), s = hit.strength
            water.press(place, radius: 3.2 + 2.6 * s, force: (0.22 + 1.05 * s * s) * (0.6 + 0.4 * amount))
            if s > 0.5 {
                spray.reseed(hit.seed)
                spray.burst(at: place, count: Int(5 + 5 * s * amount), power: 34 + 26 * s, size: 1.15)
            }
        }
        if let hit = beat.snapHit {
            let place = Self.spot(hit.seed, isKick: false, world: school.world)
            water.press(place, radius: 2.0 + hit.strength, force: (0.10 + 0.34 * hit.strength) * (0.6 + 0.4 * amount))
            // 夠重的小鼓再帶兩滴，落在旁邊。
            if hit.strength > 0.6 {
                water.press(place + SIMD2(13, -8), radius: 2, force: 0.22)
                water.press(place + SIMD2(-9, 11), radius: 2, force: 0.18)
            }
        }
    }

    private func leap(_ hit: BeatPulse) {
        let hero = school.fish[KoiBreed.hero]
        dragon.launch(from: hero.position, heading: hero.direction, gate: school.gate, world: school.world)
        radiance = 1
        hasEmerged = false
        hasReturned = false
        school.scatter(from: hero.position, amount: settings.effects.amount)
        water.press(hero.position, radius: 9, force: 2.2)
        spray.reseed(hit.seed)
        let amount = settings.effects.amount
        spray.burst(at: hero.position, count: Int(26 + 14 * amount), power: 132, size: 1.8, warm: 0.6, ring: 13)
        spray.burst(at: hero.position, count: Int(20 + 12 * amount), power: 88, size: 1.3, warm: 0.3, ring: 15)
    }

    private func flyDragon(_ dt: Float) {
        guard dragon.isFlying else { return }
        if beat.activity <= 0.02 || beat.drop.strength == 0 { radiance = max(0, radiance - dt / 0.55) }
        guard radiance > 0 else {
            dragon.cancel()
            return
        }
        dragon.pose(age: beat.drop.strength > 0 ? beat.drop.age : KoiDragon.end)
        guard dragon.isFlying, radiance == 1 else { return }
        if !hasEmerged, beat.drop.age >= KoiDragon.emerge {
            hasEmerged = true
            water.press(dragon.origin, radius: 6, force: -1.4)
        }
        if dragon.presence > 0, dragon.returned == 0 {
            // 貼著水面飛：身下拖出一道水痕，身上甩下水珠。
            water.stir(dragon.head, radius: 5, force: 0.13)
            let middle = dragon.body[26]
            if middle.w > 0.5 { water.stir(SIMD2(middle.x, middle.y), radius: 5, force: -0.05) }
            let place = dragon.body[(beat.kickCount * 7 + Int(beat.drop.age * 60) * 5) % 46]
            if place.w > 0.5 { spray.burst(at: SIMD2(place.x, place.y), count: 1, power: 34, size: 1.25, warm: 1, drift: dragon.facing * 26) }
        }
        if !hasReturned, dragon.returned > 0 {
            hasReturned = true
            water.press(dragon.head, radius: 7, force: 1.6)
            spray.burst(at: dragon.head, count: Int(12 + 8 * settings.effects.amount), power: 62, size: 1.5, warm: 0.7, drift: dragon.facing * 18, ring: 5)
        }
    }

    /// 躍起時停在龍門口，化龍時藏著；龍頭入水之後交還給魚群。
    private func heroPath() -> (position: SIMD2<Float>, heading: Float, speed: Float)? {
        guard dragon.isFlying, dragon.returned == 0 else { return nil }
        let isLeaping = beat.drop.age < 0.4, facing = dragon.facing
        let hero = school.fish[KoiBreed.hero]
        return (isLeaping ? dragon.origin : school.gate, dragon.presence > 0 ? atan2(facing.y, facing.x) : hero.heading, dragon.speed)
    }

    private func drift(_ speed: Double) -> Float { Float(beat.angle(speed) / (2 * .pi)) }

    func encode(_ pass: GPUPass) {
        // 太扁或太窄的視窗把池子拉伸，不讓座標失控。
        let aspect = min(8, max(0.6, Float(pass.width) / Float(max(1, pass.height)))), width = KoiSchool.height * aspect
        if width != school.world.x {
            let ratio = width / school.world.x
            school.resize(width: width)
            dragon.resize(ratio: ratio)
            spray.resize(ratio: ratio)
            touch?.resize(ratio: ratio)
        }
        // 被手指喚醒的靜水：焦散從原位開始，隨著音樂出現才捲到現在的位置，拖動時跟著晃。
        var scroll = SIMD4<Float>(drift(0.20), drift(-0.13), drift(-0.17), drift(0.15))
        if let touch {
            if touch.wasStill { scroll = (scroll - scroll.rounded(.toNearestOrAwayFromZero)) * live }
            let shift = touch.sway * 0.10
            scroll -= SIMD4(shift.x, shift.y, shift.x, shift.y)
        }
        let scene = KoiScene(
            beat: beat, tones: tones, effects: settings.effects, palette: settings.palette, isFine: settings.quality != .low && !pass.isThumbnail,
            isRich: settings.quality == .high, live: max(live, touch?.live ?? 0), scroll: scroll, energy: energy, spin: spin, radiance: radiance, levels: levels,
            school: school, dragon: dragon, spray: spray, touch: touch)
        renderer.draw(scene, water: water, pass: pass)
    }
}
