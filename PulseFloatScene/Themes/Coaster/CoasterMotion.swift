import Foundation
import PulseFloatCore
import simd

/// 樂園的時間狀態：頻譜燈柱、兩列車、摩天輪、旋轉木馬與跑馬燈。值型別，靜音後 3 秒內全部收斂。
struct CoasterMotion {
    static let columns = 52
    static let cars = 5
    static let carSpacing: Float = 0.74
    private static let gravity: Float = 11
    private static let chain: Float = 2.6
    /// 打烊時把還在跑的車送到最近的平直路段要多久。
    private static let parking: Float = 2.0

    private(set) var levels = [Float](repeating: 0, count: columns)
    private(set) var tops = [Float](repeating: 0, count: columns)
    private(set) var life: Float = 0
    private(set) var bands = SIMD3<Float>.zero
    private(set) var tension: Float = 0
    /// 正在跑的那列車（第一節的弧長）與在車站等的那列。
    private(set) var running: Float
    private(set) var speed: Float = 0
    private(set) var waiting: Float
    private(set) var wheel: Float = 0
    private(set) var carousel: Float = 0
    /// 跑馬燈的相位 0..<1；hi-hat 每打一下往前一格。
    private(set) var chase: Float = 0
    /// 摩天輪燈光圖案 0..<3：放射、螺旋、同心圓輪流。
    private(set) var pattern: Float = 0
    private var goal: Float = 0
    /// 煙火的時鐘：爆點秒數，走到 `CoasterRide.finale` 為止（比 `BeatField.drop` 多一點）；沒有時為 -1。
    private(set) var show: Float = -1
    private(set) var showSeed: Float = 0
    /// 打烊的煞車：起點、終點、初速、經過的秒數。
    private var brake: (from: Float, distance: Float, speed: Float, age: Float, time: Float)?

    init() {
        let track = CoasterTrack.shared
        waiting = track.marks.foot
        running = 17
    }

    var isAtRest: Bool {
        guard life == 0, tension == 0, speed == 0, brake == nil, show < 0, bands == .zero, waiting == CoasterTrack.shared.marks.foot,
              pattern == goal else { return false }
        var i = 0
        while i < levels.count {
            if levels[i] != 0 || tops[i] != 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt, playing = beat.activity > 0.02
        var i = 0
        while i < Self.columns {
            // 大聲的段落各頻段都很高，壓一下中段才看得出形狀。
            let raw = BeatField.resample(frame.values, i, of: Self.columns), value = raw * (0.60 + 0.40 * raw)
            levels[i] = approach(levels[i], value < 4e-3 ? 0 : value, dt: dt, attack: 0.014, release: 0.13, snap: 3e-3)
            tops[i] = levels[i] >= tops[i] ? levels[i] : approach(tops[i], levels[i], dt: dt, attack: 0, release: 0.45, snap: 6e-3)
            i += 1
        }
        life = approach(life, playing ? 1 : 0, dt: dt, attack: 0.35, release: 0.42, snap: 6e-3)
        func band(_ now: Float, _ next: Float) -> Float { approach(now, playing ? next : 0, dt: dt, attack: 0.04, release: 0.22, snap: 4e-3) }
        bands = SIMD3(band(bands.x, beat.bass), band(bands.y, beat.mid), band(bands.z, beat.treble))
        // 張力退掉時鏡頭用同一條路慢慢滑回去；爆點那一幀直接剪到車上，演完才理會新的張力，而且最快 0.6 秒才滿。
        tension = beat.drop.strength > 0 ? 0 : min(tension + dt / 0.6, approach(tension, beat.tension, dt: dt, attack: 0.05, release: 0.32, snap: 4e-3))
        spin(beat, playing: playing)
        if beat.dropHit != nil {
            (show, showSeed) = (0, beat.drop.seed)
        } else if show >= 0 {
            show += dt
            if show >= CoasterRide.finale { show = -1 }
        }
        drive(beat, playing: playing)
    }

    private mutating func spin(_ beat: BeatField, playing: Bool) {
        let dt = beat.dt
        wheel = Self.wrap(wheel + dt * life * (0.10 + 0.16 * beat.kick), 2 * .pi)
        carousel = Self.wrap(carousel + dt * life * 0.55, 2 * .pi)
        chase = Self.wrap(chase + dt * life * 0.35 + beat.snapNow * 0.16, 1)
        if beat.kickNow > 0.6, playing, beat.kickCount % 8 == 0 { goal += 1 }
        if beat.dropHit != nil { goal += 1 }
        pattern = approach(pattern, goal, dt: dt, attack: 0.25, release: 0.25, snap: 4e-3)
        if pattern == goal, goal >= 3 { (pattern, goal) = (pattern - 3, goal - 3) }
    }

    // MARK: 列車

    private mutating func drive(_ beat: BeatField, playing: Bool) {
        let track = CoasterTrack.shared, dt = beat.dt, foot = track.marks.foot
        waiting = approach(waiting, foot, dt: dt, attack: 0.35, release: 0.35, snap: 2e-3)
        if beat.drop.strength > 0 {
            running = track.wrapped(CoasterRide.distance(beat.drop.age, track))
            speed = CoasterRide.exitSpeed
            waiting = foot
            brake = nil
            return
        }
        guard playing else { return park(track, dt: dt) }
        brake = nil
        let queue = foot - 4.6
        if running < foot, running >= queue - 0.02 {
            // 兩列車輪流發車；鏡頭正要坐上等著的那列時先不換手。
            guard tension == 0, waiting == foot else { speed = 0; return }
            running = foot
            waiting = queue
            speed = 0.4
        }
        // 整列車一起受重力：取頭、中、尾的坡度平均。
        var slope: Float = 0, car = 0
        while car < Self.cars {
            slope += track.at(running - Float(car) * Self.carSpacing).forward.y
            car += 2
        }
        slope /= 3
        if running >= foot, running < track.marks.crest + 0.1 {
            speed = approach(speed, Self.chain, dt: dt, attack: 0.25, release: 0.25)
        } else {
            speed += (-Self.gravity * slope - speed * 0.045) * dt
            // 進站前的煞車輪。
            if running > 25, running < queue { speed = min(speed, 0.6 + 1.9 * (queue - running)) }
            speed = min(16, max(2.2, speed))
        }
        let next = running + speed * dt
        running = running < queue && next > queue ? queue : track.wrapped(next)
    }

    private mutating func park(_ track: CoasterTrack, dt: Float) {
        if brake == nil {
            guard speed > 0 else { return }
            brake = stop(track)
        }
        guard var now = brake else { return }
        now.age += dt
        let u = min(1, now.age / now.time), u2 = u * u, u3 = u2 * u
        let gone = (u3 - 2 * u2 + u) * now.time * now.speed + (3 * u2 - 2 * u3) * now.distance
        running = track.wrapped(now.from + gone)
        speed = ((3 * u2 - 4 * u + 1) * now.time * now.speed + 6 * (u - u2) * now.distance) / now.time
        brake = now
        if u >= 1 { (speed, brake) = (0, nil) }
    }

    /// 最近的平直路段；剛演完大場面（已經在水面上）與鏈條坡上（有防倒退齒）就地停下。
    private func stop(_ track: CoasterTrack) -> (from: Float, distance: Float, speed: Float, age: Float, time: Float) {
        let m = track.marks, chained = running >= m.foot && running < m.crest - 0.6
        if chained || (running > m.turnEnd && running < m.turnEnd + 9) { return (running, speed * 0.17, speed, 0, 0.5) }
        let least = speed * Self.parking * 0.36
        var best = track.length
        for place in [5, 11, 17, 23, m.foot - 4.6, m.loopEnd + 0.8, m.turnEnd + 1.5, m.turnEnd + 9] as [Float] {
            let gap = track.wrapped(place - running)
            if gap >= least, gap < best { best = gap }
        }
        return (running, best, speed, 0, Self.parking)
    }

    private static func wrap(_ value: Float, _ period: Float) -> Float { value >= period ? value.truncatingRemainder(dividingBy: period) : value }
}
