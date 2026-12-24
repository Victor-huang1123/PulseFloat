import Foundation
import simd

/// 手指輕觸水面：漣漪、晃動的浮葉、灑下的飼料，和被引過來的魚（`KoiVisitors`）。座標是池子的單位。
///
/// 沒有音樂時由它的 `live` 把水喚醒；此時兩層焦散停在靜止的位置，喚醒與收尾都看不出接縫。
/// 原本的魚群與亂數一步也不動，全部平復之後整個狀態丟掉，畫面就和沒碰過時相同。
@MainActor
struct KoiTouch {
    /// 一圈漣漪；strength 決定大小、亮度與壽命。
    struct Ring: BitwiseCopyable {
        var place: SIMD2<Float>, strength: Float
        var age: Float = 0
        var life: Float { 0.42 + 0.63 * min(1, strength) }
    }

    /// 與 MSL 的 `KoiTouch` 相同。
    nonisolated static let ringCount = 16, vectorCount = 4 + ringCount + KoiVisitors.pelletCount + KoiStage.pads.count
    /// 漣漪之間的距離。
    private static let stride: Float = 26
    /// 沒有人碰之後，水面從幾秒開始收、幾秒時完全平靜；魚回到原位的期限。
    private static let settling: Float = 0.4, settled: Float = 1.9, deadline: Float = 2.45

    private(set) var isActive = true
    /// 被手指喚醒的水的活動量 0...1。
    private(set) var live: Float
    /// 碰到的時候水面是靜止的：焦散留在原位，音樂開始後才慢慢跟上捲動。
    let wasStill: Bool
    private(set) var visitors = KoiVisitors()
    private(set) var spray = KoiSpray()
    private(set) var sway = SIMD2<Float>.zero
    private var rings: [Ring] = []
    /// 手指與按下的那一點：xy、照亮水底的程度。
    private var finger = SIMD3<Float>.zero, flash = SIMD3<Float>.zero
    /// 每片浮葉被推開多少，兩軸各一個彈簧。
    private var leaves = [TouchSpring](repeating: TouchSpring(), count: KoiStage.pads.count * 2)
    private var presence: Float = 0
    private var untilRing: Float = 0, untilKiss: Float = 0.4
    /// 沒有人碰的秒數、最近一次事件之後的秒數。
    private var quiet: Float = 0, since: Float = 0

    init(live: Float) {
        self.live = live
        wasStill = live == 0
        rings.reserveCapacity(Self.ringCount)
    }

    mutating func resize(ratio: Float) {
        visitors.resize(ratio: ratio)
        spray.resize(ratio: ratio)
        var index = 0
        while index < rings.count { rings[index].place.x *= ratio; index += 1 }
        finger.x *= ratio
        flash.x *= ratio
    }

    /// 水要先知道這一幀醒著沒有，所以在它前進之前呼叫。
    mutating func wake(_ pointer: PointerField, dt: Float) {
        let isHeld = pointer.presence > 0 && pointer.presence >= presence
        since = isHeld || pointer.press != nil || simd_length(pointer.sway) > 0.5 ? 0 : since + dt
        quiet = isHeld || pointer.press != nil || simd_length(pointer.sway) > 0.14 ? 0 : quiet + dt
        presence = pointer.presence
        if quiet > 0 {
            let top = 1 - KoiFishState.smooth(Self.settling, Self.settled, quiet)
            live = min(live, top)
        } else if !pointer.calm {
            // 靜止的水面還沒有波，一下子醒來也看不出來。
            live = live == 0 ? 1 : min(1, live + dt / 0.2)
        }
    }

    /// - Parameter isBusy: 漩渦或化龍進行中：魚不理會手指，水的反應減弱。
    mutating func update(_ pointer: PointerField, school: KoiSchool, water: KoiWater, isBusy: Bool, dt: Float) {
        let world = school.world, unit = world / pointer.size
        let from = pointer.previous * unit, to = pointer.position * unit, gain: Float = isBusy ? 0.4 : 1
        finger = SIMD3(to, pointer.presence * (0.30 + 0.70 * pointer.pace) * gain)
        flash.z = approach(flash.z, 0, dt: dt, attack: 0.1, release: 0.28, snap: 4e-3)
        age(dt)
        if !pointer.calm, pointer.presence > 0 { touch(from: from, to: to, pace: pointer.pace, gain: gain, water: water) }
        if let press = pointer.press {
            let place = press * unit
            flash = SIMD3(place, gain)
            if !pointer.calm {
                add(Ring(place: place, strength: 0.95 * gain))
                water.press(place, radius: 5.2, force: 1.15 * gain)
                if !isBusy {
                    visitors.feed(at: place, count: 9, seed: pointer.pressCount, world: world)
                    spray.burst(at: place, count: 9, power: 46, size: 1.2)
                }
            }
        }
        rock(pointer, from: from, to: to, world: world, water: water, dt: dt)
        let isCalling = quiet == 0 && pointer.presence > 0 && !pointer.calm
        visitors.update(school, bait: isCalling ? to : nil, patience: Self.deadline - since, isBusy: isBusy, dt: dt)
        for splash in visitors.splashes {
            let place = SIMD2(splash.x, splash.y)
            add(Ring(place: place, strength: splash.z))
            water.press(place, radius: 2.6, force: 0.55 * splash.z)
            if splash.z > 0.5 { spray.burst(at: place, count: 4, power: 40, size: 1.1) }
        }
        kiss(isCalling && pointer.speed < 60, at: to, dt: dt)
        spray.update(dt: dt) { place, size in water.press(place, radius: 2, force: 0.14 * size) }
        isActive = !pointer.isIdle || live > 0 || !rings.isEmpty || flash.z > 0 || !spray.isEmpty || !visitors.isAway || leaves.contains { !$0.isStill }
    }

    /// 化龍的那一尾由爆點接手。
    mutating func surrenderHero(to school: KoiSchool) { visitors.release(KoiBreed.hero, to: school.fish[KoiBreed.hero]) }

    private mutating func age(_ dt: Float) {
        var index = 0
        while index < rings.count {
            rings[index].age += dt
            if rings[index].age >= rings[index].life { rings.remove(at: index) } else { index += 1 }
        }
    }

    /// 滿了就不再加：提早拿掉一圈還亮著的會跳一下。
    private mutating func add(_ ring: Ring) {
        if rings.count < Self.ringCount { rings.append(ring) }
    }

    /// 指尖壓下水面，沿路留下一串漣漪；劃得越快，水推得越用力。
    private mutating func touch(from: SIMD2<Float>, to: SIMD2<Float>, pace: Float, gain: Float, water: KoiWater) {
        let path = to - from, length = simd_length(path)
        guard length > 0 || untilRing == 0 else { return }
        let count = min(12, Int((length / 7).rounded(.up)))
        var index = 0
        while index < count {
            water.stir(from + path * (Float(index + 1) / Float(count)), radius: 3.6, force: (0.14 + 1.0 * pace) * gain)
            index += 1
        }
        var walked = untilRing
        while walked <= length {
            let place = length > 0 ? from + path * (walked / length) : to
            // 剛碰到的那一下最明顯。
            add(Ring(place: place, strength: (length == 0 ? 0.75 : 0.30 + 0.55 * pace) * gain))
            walked += Self.stride
        }
        untilRing = max(0.01, walked - length)
    }

    /// 浮葉被手指帶著走，拖動視窗時整池往一邊湧。
    private mutating func rock(_ pointer: PointerField, from: SIMD2<Float>, to: SIMD2<Float>, world: SIMD2<Float>, water: KoiWater, dt: Float) {
        let shift = pointer.sway - sway
        sway = pointer.sway
        if simd_length(shift) > 1e-3 {
            var index = 0
            while index < 5 {
                let along = (Float(index) + 0.5) / 5
                water.stir(SIMD2(20, world.y * along), radius: 24, force: shift.x * 0.5)
                water.stir(SIMD2(world.x - 20, world.y * along), radius: 24, force: -shift.x * 0.5)
                water.stir(SIMD2(world.x * along, 18), radius: 20, force: shift.y * 0.4)
                water.stir(SIMD2(world.x * along, world.y - 18), radius: 20, force: -shift.y * 0.4)
                index += 1
            }
        }
        let path = to - from, length = simd_length_squared(path)
        let push = pointer.calm ? .zero : pointer.velocity / max(200, pointer.speed) * min(1, pointer.speed / 200)
        var index = 0
        while index < KoiStage.pads.count {
            let leaf = KoiStage.pads[index], home = SIMD2(leaf.x * world.x, leaf.y)
            let along = length > 0 ? min(1, max(0, simd_dot(home - from, path) / length)) : 1
            let near = max(0, 1 - simd_distance(home, from + path * along) / (leaf.z + 24)) * pointer.presence
            let target = push * min(1, near * 2) * (7 + 8 * pointer.pace) + sway * (5 + 40 / leaf.z)
            // 大片的葉子重，晃得慢。
            let frequency = 1.35 + 5 / leaf.z
            leaves[index * 2].advance(dt: dt, to: target.x, frequency: frequency, damping: 0.32, snap: 0.006)
            leaves[index * 2 + 1].advance(dt: dt, to: target.y, frequency: frequency, damping: 0.32, snap: 0.006)
            index += 1
        }
    }

    /// 圍在手指旁的魚偶爾碰一下水面。
    private mutating func kiss(_ isCalm: Bool, at place: SIMD2<Float>, dt: Float) {
        guard isCalm else { untilKiss = 0.35; return }
        untilKiss -= dt
        guard untilKiss <= 0 else { return }
        untilKiss = 0.34
        var index = 0, best: SIMD2<Float>?, nearest: Float = 26
        while index < visitors.fish.count {
            let fish = visitors.fish[index], mouth = fish.position + fish.direction * KoiBreed.school[index].length * 0.36
            // 輪流：剛碰過的地方讓給別人。
            let distance = simd_distance(mouth, place) + (rings.contains { simd_distance($0.place, mouth) < 9 } ? 12 : 0)
            if distance < nearest { (nearest, best) = (distance, mouth) }
            index += 1
        }
        if let best { add(Ring(place: best, strength: 0.40)) }
    }

    // MARK: - 給 shader

    func fill(_ out: inout [SIMD4<Float>], world: SIMD2<Float>) {
        out.removeAll(keepingCapacity: true)
        let pellets = visitors.pellets
        var low = SIMD2<Float>(repeating: .infinity), high = -low, index = 0
        while index < pellets.count {
            (low, high) = (simd_min(low, pellets[index].place), simd_max(high, pellets[index].place))
            index += 1
        }
        out.append(SIMD4(finger, Float(rings.count)))
        out.append(SIMD4(flash, 0))
        out.append(SIMD4(sway.x, sway.y, 0, 0))
        out.append(pellets.isEmpty ? .zero : SIMD4((low.x + high.x) / 2, (low.y + high.y) / 2, simd_distance(low, high) / 2 + 42, Float(pellets.count)))
        index = 0
        while index < Self.ringCount {
            out.append(index < rings.count ? SIMD4(rings[index].place.x, rings[index].place.y, rings[index].age, rings[index].strength) : .zero)
            index += 1
        }
        index = 0
        while index < KoiVisitors.pelletCount {
            out.append(index < pellets.count ? SIMD4(pellets[index].place.x, pellets[index].place.y, pellets[index].height, pellets[index].alpha) : .zero)
            index += 1
        }
        index = 0
        while index < KoiStage.pads.count {
            let leaf = KoiStage.pads[index]
            out.append(SIMD4(leaf.x * world.x, leaf.y, leaves[index * 2].value, leaves[index * 2 + 1].value))
            index += 1
        }
    }
}
