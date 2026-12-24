import Foundation
import simd

/// 滑鼠碰到城市：兩盞屋頂的探照燈轉過來照亮它，按下就從最近的屋頂射一發煙火，剛好在那裡炸開。
///
/// 只在有人碰、還沒平復的時候存在；和音樂的煙火（`CityFireworks`）各算各的，亂數與位置互不相干。
/// 水平位置存成寬度的比例、高度存成離水面多高（設計點），視窗縮放後仍在原來的地方。
struct CityTouch {
    /// 一盞探照燈：燈座與光束照向哪裡（x 是寬度的比例、y 是離水面的高度）。
    struct Lamp {
        var home: SIMD2<Float>
        var x = TouchSpring(), y = TouchSpring()
        var aim: SIMD2<Float> { SIMD2(x.value, y.value) }
    }

    /// 一發由按下射出的煙火：炮口的火光、往上竄的光點、花。
    struct Rocket {
        var from: SIMD2<Float>, to: SIMD2<Float>
        var kind: CityFireworks.Kind
        var seed: Float, tone: Int, power: Float
        /// 炸開的地方有樓擋著：畫在樓的前面。
        var isNear: Bool
        /// 只有光（減少動態效果）。
        var isQuiet = false
        var age: Float = 0
    }

    static let climb: Float = 0.38, bloom: Float = 1.55
    static let rocketLimit = 6

    private(set) var lamps: [Lamp] = []
    private(set) var rockets: [Rocket] = []
    /// 探照燈的亮度 0...1；手停在哪裡（同 `Lamp`）與那裡的光。
    private(set) var light: Float = 0
    private(set) var spot = SIMD2<Float>.zero
    private(set) var time: Float = 0
    private(set) var isActive = true
    private(set) var calm = false

    // MARK: - 每一幀

    /// - Parameters:
    ///   - city: 目前的天際線。
    ///   - weight: 爆點與張力進行中小於 1。
    mutating func update(_ pointer: PointerField, city: [CityBuilding], width: Float, weight: Float, amount: Float, dt: Float) {
        time += dt
        calm = pointer.calm
        let wake = min(1, pointer.presence * (0.75 + 0.45 * pointer.pace) + 0.8 * simd_length(pointer.sway)) * weight
        light = approach(light, wake, dt: max(dt, 0.008), attack: 0.03, release: 0.24, snap: 4e-3)
        let place = Self.place(pointer.position, in: pointer.size)
        if pointer.presence > 0 { spot = place }
        swing(pointer, city: city, width: width, dt: dt)
        var index = 0
        while index < rockets.count {
            rockets[index].age += dt
            if rockets[index].age >= Self.climb + Self.bloom { rockets.remove(at: index) } else { index += 1 }
        }
        if let press = pointer.press {
            fire(at: Self.place(press, in: pointer.size), city: city, width: width, power: amount * (0.6 + 0.4 * weight), number: pointer.pressCount)
        }
        isActive = !pointer.isIdle || light > 0 || !rockets.isEmpty
    }

    /// 煙火升空之後探照燈讓一讓，煙火才是那一刻最亮的東西。
    var beam: Float {
        var bloom: Float = 0, index = 0
        while index < rockets.count {
            let since = rockets[index].age - Self.climb
            if !rockets[index].isQuiet { bloom = max(bloom, min(1, (since + Self.climb) / 0.25) * min(1, max(0, (Self.bloom - since) / 0.6))) }
            index += 1
        }
        return light * (1 - 0.68 * bloom)
    }

    /// 畫面上的 pt 換成寬度的比例與離水面的高度，和 `CityTheme.encode` 的版面相同。
    private static func place(_ point: SIMD2<Float>, in size: SIMD2<Float>) -> SIMD2<Float> {
        let unit = max(0.01, min(size.y / CityLayout.designHeight, size.x / (CityLayout.designHeight * 1.2)))
        return SIMD2(point.x / max(1, size.x), (size.y - point.y) / unit - CityLayout.designHeight * (1 - CityLayout.waterline))
    }

    // MARK: - 探照燈

    private mutating func swing(_ pointer: PointerField, city: [CityBuilding], width: Float, dt: Float) {
        guard light > 0 else { lamps.removeAll(keepingCapacity: true); return }
        if lamps.isEmpty {
            for place in [Float(0.17), 0.86] {
                var lamp = Lamp(home: Self.roof(near: place, in: city, width: width, reach: 0.07))
                // 開燈的那一刻已經大致照向手的方向，接著才甩過去。
                let aim = simd_mix(SIMD2(lamp.home.x, 150), spot, SIMD2(repeating: 0.72))
                (lamp.x, lamp.y) = (TouchSpring(aim.x), TouchSpring(aim.y))
                lamps.append(lamp)
            }
        }
        // 手離開之後燈往天上收，一邊暗下去。
        let isHeld = pointer.presence > 0
        var index = 0
        while index < lamps.count {
            let rest = SIMD2(lamps[index].home.x + (index == 0 ? 0.10 : -0.10), Float(150))
            let target = (isHeld ? spot : simd_mix(spot, rest, SIMD2(repeating: 0.5))) + SIMD2(pointer.sway.x * 0.22, -pointer.sway.y * 40)
            let pace: Float = index == 0 ? 2.6 : 2.1
            lamps[index].x.advance(dt: dt, to: target.x, frequency: pace, damping: 0.48, snap: 1e-4)
            lamps[index].y.advance(dt: dt, to: target.y, frequency: pace, damping: 0.48, snap: 0.02)
            index += 1
        }
    }

    /// 離 `place` 最近的一座像樣的屋頂；地標不算，留給音樂。
    private static func roof(near place: Float, in city: [CityBuilding], width: Float, reach: Float) -> SIMD2<Float> {
        var best = SIMD2(place, Float(20)), score: Float = -.infinity
        var index = 0
        while index < city.count {
            let tower = city[index]
            index += 1
            guard tower.layer > 0, tower.roof != .quay, tower.roof != .landmark else { continue }
            let away = abs(tower.x / max(1, width) - place), value = tower.height - 40 * max(0, away / reach - 0.3) - (away > reach ? 400 * away : 0)
            if value > score { (score, best) = (value, SIMD2(tower.x / max(1, width), tower.height)) }
        }
        return best
    }

    // MARK: - 按下

    private static let kinds: [CityFireworks.Kind] = [.willow, .chrysanthemum, .peony, .crossette, .chrysanthemum, .palm]

    private mutating func fire(at place: SIMD2<Float>, city: [CityBuilding], width: Float, power: Float, number: Int) {
        let count = max(0, number) % 4096, seed = (Float(count) * 0.618_034 + 0.13).truncatingRemainder(dividingBy: 1)
        if rockets.count >= Self.rocketLimit { rockets.removeFirst() }
        var from = Self.roof(near: place.x, in: city, width: width, reach: 0.045), to = place, isNear = place.y < 62
        if place.y <= 3 {
            // 按在水上：船上射出來的，倒影剛好落在按下的地方（和水面的取樣相同）。
            let depth = max(0, -place.y)
            to.y = min(96, max(20, depth * 1.3 + depth * depth * 0.19))
            (from, isNear) = (SIMD2(place.x + (seed - 0.5) * 0.02, 0.5), true)
        } else if from.y > place.y - 14 {
            // 比屋頂還低的地方：從河岸射上來。
            from = SIMD2(place.x + (seed - 0.5) * 0.03, 1)
        }
        rockets.append(Rocket(from: from, to: to, kind: Self.kinds[count % Self.kinds.count], seed: seed, tone: count % 3, power: power, isNear: isNear, isQuiet: calm))
    }
}
