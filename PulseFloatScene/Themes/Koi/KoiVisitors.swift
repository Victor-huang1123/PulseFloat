import Foundation
import simd

/// 被手指引過來的魚與水面的飼料。畫出來的是這裡的魚：沒被吸引的每幀照抄原本的魚群，
/// 被吸引的由牠當時的樣子游過來，之後沿曲線游回原本那尾魚此刻的位置與姿勢，接得逐位元相同。
struct KoiVisitors {
    /// 一粒飼料：落下、浮著、被吃掉；太久沒人吃就沉下去。
    struct Pellet: BitwiseCopyable {
        var place: SIMD2<Float>, delay: Float
        var age: Float = 0
        /// 離水面的高度。
        var height: Float { let left = max(0, 1 - age / KoiVisitors.fall); return left * (2 - left) * 30 }
        var alpha: Float { min(1, max(0, age * 30)) * min(1, max(0, (KoiVisitors.fall + KoiVisitors.afloat + 0.2 - age) / 0.2)) }
    }

    private enum Mode {
        /// 在原本的地方；`notice` 是離注意到手指還有幾秒。
        case away
        case noticing(Float)
        case visiting
        case leaving(KoiFishState, progress: Float, duration: Float)
    }

    static let pelletCount = 12
    private static let fall: Float = 0.2, afloat: Float = 1.0

    private(set) var fish: [KoiFishState] = KoiBreed.school.map { _ in KoiFishState() }
    private(set) var pellets: [Pellet] = []
    /// 這一幀水面被碰了哪裡：xy、力道。
    private(set) var splashes: [SIMD3<Float>] = []
    private var modes = [Mode](repeating: .away, count: KoiBreed.school.count)
    private var clock: Float = 0
    /// 離下一口還有幾秒：一粒一粒地吃，不會同時消失。
    private var untilBite: Float = 0

    init() {
        pellets.reserveCapacity(Self.pelletCount)
        splashes.reserveCapacity(32)
    }

    var isAway: Bool {
        var index = 0
        while index < modes.count {
            guard case .away = modes[index] else { return false }
            index += 1
        }
        return pellets.isEmpty
    }

    mutating func resize(ratio: Float) {
        var index = 0
        while index < fish.count {
            fish[index].position.x *= ratio
            if case .leaving(var start, let progress, let duration) = modes[index] {
                start.position.x *= ratio
                modes[index] = .leaving(start, progress: progress, duration: duration)
            }
            index += 1
        }
        index = 0
        while index < pellets.count { pellets[index].place.x *= ratio; index += 1 }
    }

    /// 一把飼料：散在指尖周圍，先後落水。
    mutating func feed(at place: SIMD2<Float>, count: Int, seed: Int, world: SIMD2<Float>) {
        var index = 0
        while index < count {
            if pellets.count >= Self.pelletCount { pellets.removeFirst() }
            let turn = Float((seed * 7 + index * 5) % 13) / 13 * 2 * .pi + Float(index) * 2.4
            let reach = 6 + 24 * (Float(index) / Float(max(1, count))).squareRoot()
            let spot = place + SIMD2(cos(turn), sin(turn) * 0.8) * reach
            pellets.append(Pellet(place: simd_clamp(spot, SIMD2(18, 18), world - SIMD2(18, 18)), delay: Float(index) * 0.022))
            index += 1
        }
    }

    /// - Parameters:
    ///   - bait: 手指的位置；nil 是沒有人碰，魚失去興趣。
    ///   - patience: 還剩幾秒必須回到原位。
    ///   - isBusy: 漩渦與化龍進行中，魚另有要事。
    mutating func update(_ school: KoiSchool, bait: SIMD2<Float>?, patience: Float, isBusy: Bool, dt: Float) {
        splashes.removeAll(keepingCapacity: true)
        clock += dt
        untilBite = max(0, untilBite - dt)
        float(dt)
        let world = school.world, isFed = !pellets.isEmpty
        var index = 0
        while index < fish.count {
            let real = school.fish[index], isCalled = !isBusy && (bait != nil || isFed)
            switch modes[index] {
            case .away:
                fish[index] = real
                if isCalled {
                    let spot = bait ?? pellets[0].place
                    modes[index] = .noticing(min(0.45, simd_distance(real.position, spot) / 620) * (isFed ? 0.4 : 1))
                }
            case .noticing(let left):
                fish[index] = real
                modes[index] = !isCalled ? .away : left > dt ? .noticing(left - dt) : .visiting
            case .visiting:
                if isCalled {
                    swim(index, toward: bait, world: world, dt: dt)
                } else {
                    modes[index] = .leaving(fish[index], progress: 0, duration: isBusy ? 0.7 : max(1.1, patience))
                    leave(index, to: real, dt: dt)
                }
            case .leaving:
                if isCalled { modes[index] = .visiting; swim(index, toward: bait, world: world, dt: dt) } else { leave(index, to: real, dt: dt) }
            }
            index += 1
        }
    }

    /// 化龍的那一尾立刻交還：水花正好蓋住牠。
    mutating func release(_ index: Int, to real: KoiFishState) {
        modes[index] = .away
        fish[index] = real
    }

    private mutating func float(_ dt: Float) {
        var index = 0
        while index < pellets.count {
            if pellets[index].delay > 0 {
                pellets[index].delay -= dt
            } else {
                let before = pellets[index].age
                pellets[index].age += dt
                if before < Self.fall, pellets[index].age >= Self.fall { splashes.append(SIMD3(pellets[index].place, 0.34)) }
            }
            if pellets[index].age > Self.fall + Self.afloat + 0.2 { pellets.remove(at: index) } else { index += 1 }
        }
    }

    // MARK: - 游過來

    private mutating func swim(_ index: Int, toward bait: SIMD2<Float>?, world: SIMD2<Float>, dt: Float) {
        guard dt > 0 else { return }
        let breed = KoiBreed.school[index], me = fish[index], reach = breed.length * 0.36
        let mouth = me.position + me.direction * reach
        // 最近的一粒；沒有飼料就圍著手指。
        var meal: Int?, nearest = Float.infinity, other = 0
        while other < pellets.count {
            // 別的魚快吃到的就讓給牠，才不會全部擠向同一粒。
            var distance = simd_distance(pellets[other].place, mouth)
            distance += Float((other + index * 3) % max(1, pellets.count)) * 5
            if pellets[other].age < Self.fall + Self.afloat, distance < nearest { (meal, nearest) = (other, distance) }
            other += 1
        }
        if untilBite == 0, let target = meal, pellets[target].age >= Self.fall, simd_distance(pellets[target].place, mouth) < 6.5 {
            splashes.append(SIMD3(pellets[target].place, 0.62))
            pellets.remove(at: target)
            fish[index].swing = 0.62
            untilBite = 0.075
            meal = nil
        }
        let isRacing = meal != nil
        var spot = bait ?? me.position + me.direction * 30
        if let meal, meal < pellets.count { spot = pellets[meal].place }
        spot = simd_clamp(spot, SIMD2(34, 26), world - SIMD2(34, 26))
        let line = spot - me.position, far = max(simd_length(line), 0.1)
        // 嘴停在手指外面一點，慢慢地一進一退。
        let stand = isRacing ? 0 : reach + 13 + 3.5 * sin(clock * 3.1 + Float(index) * 1.7)
        let error = KoiFishState.wrap(atan2(line.y, line.x) - me.heading)
        let ahead = max(0, cos(error))
        let want = isRacing ? min(270, 120 + far * 2.2) * (0.25 + 0.75 * ahead)
            : max(-14, min(150, (far - stand) * 3.0)) * (far > stand ? 0.22 + 0.78 * ahead : 1)
        let agility = (isRacing ? 11 : 6.5) + me.speed * 0.02
        fish[index].steer(toward: me.heading + error, rate: agility, dt: dt)
        fish[index].speed += (want - me.speed) * (1 - exp(-dt / (want > me.speed ? 0.14 : 0.10)))
        // 互相讓出位置：身體側滑，頭仍然朝著手指。
        var slide = SIMD2<Float>.zero
        other = 0
        while other < fish.count {
            if other != index {
                let away = me.position - fish[other].position, distance = simd_length(away)
                if distance < 34, distance > 0.01 { slide += away / distance * (1 - distance / 34) }
            }
            other += 1
        }
        fish[index].position += (fish[index].direction * fish[index].speed + slide * (isRacing ? 75 : 120)) * dt
        fish[index].position = simd_clamp(fish[index].position, SIMD2(16, 19), world - SIMD2(16, 19))
        flex(index, from: me, breed: breed, dt: dt)
        fish[index].pose = max(0, me.pose - dt / 0.35)
        let open = 1.0 - 0.75 * KoiFishState.smooth(35, 120, fish[index].speed)
        fish[index].fin += (open - me.fin) * (1 - exp(-dt / 0.10))
    }

    /// 身體順著轉彎彎曲、擺尾；游得越快，尾巴擺得越快。
    private mutating func flex(_ index: Int, from before: KoiFishState, breed: KoiBreed, dt: Float) {
        let turned = KoiFishState.wrap(fish[index].heading - before.heading) / dt
        fish[index].turn += (turned - before.turn) * (1 - exp(-dt / 0.07))
        let curl = max(-1, min(1, -fish[index].turn * 0.24))
        fish[index].bend += (curl - before.bend) * (1 - exp(-dt / 0.09))
        fish[index].speed = max(-14, fish[index].speed)
        let speed = fish[index].speed
        fish[index].speed = abs(speed)
        fish[index].beatTail(length: breed.length, dt: dt)
        fish[index].speed = speed
    }

    // MARK: - 游回去

    /// 終點是原本那尾魚此刻的樣子；有音樂時牠還在游，所以每幀重新瞄準。
    private mutating func leave(_ index: Int, to real: KoiFishState, dt: Float) {
        guard dt > 0, case .leaving(let start, let progress, let duration) = modes[index] else { return }
        let next = progress + dt / duration
        guard next < 1 else {
            release(index, to: real)
            return
        }
        modes[index] = .leaving(start, progress: next, duration: duration)
        let before = fish[index], breed = KoiBreed.school[index], distance = simd_distance(real.position, start.position)
        let u = 1 - pow(1 - next, 2.4), u2 = u * u, u3 = u2 * u
        let a = start.direction * max(10, min(110, start.speed)) * duration / 2.4, b = real.direction * max(12, min(130, distance * 0.9))
        let place = start.position * (2 * u3 - 3 * u2 + 1) + a * (u3 - 2 * u2 + u) + real.position * (3 * u2 - 2 * u3) + b * (u3 - u2)
        let slope = (start.position - real.position) * (6 * u2 - 6 * u) + a * (3 * u2 - 4 * u + 1) + b * (3 * u2 - 2 * u)
        fish[index].speed = min(300, simd_distance(place, before.position) / dt)
        if simd_length(slope) > 1 { fish[index].steer(toward: atan2(slope.y, slope.x), rate: 9, dt: dt) }
        flex(index, from: before, breed: breed, dt: dt)
        fish[index].position = place
        // 最後一段逐漸交給原本那尾魚的姿勢；收到 1 時剛好相同。
        let ending = KoiFishState.smooth(0.62, 1, next), blend = 1 - (1 - ending) * exp(-dt * 6 * ending)
        fish[index].heading += KoiFishState.wrap(real.heading - fish[index].heading) * blend
        fish[index].bend += (real.bend - fish[index].bend) * blend
        fish[index].swing += (real.swing - fish[index].swing) * blend
        fish[index].fin += (real.fin - fish[index].fin) * blend
        let lag = (real.phase - fish[index].phase + 6 * .pi).truncatingRemainder(dividingBy: 4 * .pi) - 2 * .pi
        fish[index].phase += lag * blend
        fish[index].pose = start.pose + (real.pose - start.pose) * KoiFishState.smooth(0.42, 0.98, next)
    }
}
