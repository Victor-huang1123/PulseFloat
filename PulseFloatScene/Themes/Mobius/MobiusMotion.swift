import PulseFloatCore
import simd

/// 一顆沿 ∞ 迴圈奔跑的脈衝：大鼓從左圈最外側（最低頻）出發繞一整圈，高頻起音從右圈反向出發，細而快。
struct MobiusRunner {
    var age: Float = 0
    var duration: Float
    var strength: Float
    /// true 為大鼓。
    var isKick: Bool

    /// 出發快、收尾慢的弧長位置（未取餘數）。
    var head: Float {
        let p = min(1, age / duration), travelled = 1 - pow(1 - p, 1.7)
        return isKick ? 0.25 + travelled : 0.75 - travelled
    }

    /// 起音瞬間最亮，之後沿路變淡。
    var envelope: Float {
        let p = min(1, age / duration)
        let landing = min(1, (1 - p) / 0.4)
        return strength * landing * landing * (3 - 2 * landing) * (0.68 + 0.32 * exp(-age / 0.16)) * min(1, age / 0.03 + 0.35)
    }
}

/// 無限雕塑的 CPU 狀態：每片鰭片的長度與位移彈簧、迴圈上的脈衝、整座雕塑的後座力與鏡頭擺動。
/// 音樂停止後 3 秒內全部回到精確的靜止值。
struct MobiusMotion {
    /// 與 MSL 的 `FinState` 逐位元相同。
    struct FinState: BitwiseCopyable {
        /// 半長、朝觀者位移、傾倒角、低頻脈衝。
        var a: SIMD4<Float>
        /// 能量、高頻脈衝、尖端閃光、保留。
        var b: SIMD4<Float>
    }

    private(set) var fins: [FinState]
    private(set) var runners: [MobiusRunner] = []
    /// 後座：x 沿視線退後、y 俯仰。
    private(set) var recoil = SIMD2<Float>(0, 0)
    private(set) var sway: Float = 0
    private(set) var isSettled = true
    private var lengths: [Float]
    private var flashes: [Float]
    private var velocity: [Float]
    private var energies: [Float]
    private var sorter = StrikeSorter()
    private var recoilVelocity = SIMD2<Float>(0, 0)
    private let positions: [SIMD2<Float>]

    init(frames: [MobiusGeometry.Frame]) {
        positions = frames.map { SIMD2($0.position.w, $0.width.w) }
        fins = positions.map { FinState(a: SIMD4(Self.rest(at: $0.x), 0, 0, 0), b: .zero) }
        lengths = positions.map { Self.rest(at: $0.x) }
        velocity = [Float](repeating: 0, count: frames.count)
        flashes = velocity
        energies = [Float](repeating: 0, count: frames.count)
    }

    /// 靜止時的長度也有起伏：兩圈外側長、交叉點短，沒有音樂時仍像一件雕塑。
    static func rest(at u: Float) -> Float { MobiusGeometry.restLength * (1 - 0.20 * cos(u * 4 * .pi)) }

    mutating func update(beat: BeatField, frame: SpectrumFrame, amount: Float) {
        let dt = beat.dt
        let hit = sorter.update(beat)
        advanceRunners(hit, dt: dt)
        recoilVelocity += SIMD2(1.55, 0.42) * hit.kick * amount
        recoil.x = Self.spring(recoil.x, &recoilVelocity.x, target: 0, omega: 13, damping: 0.34, dt: dt)
        recoil.y = Self.spring(recoil.y, &recoilVelocity.y, target: 0, omega: 13, damping: 0.34, dt: dt)
        sway = approach(sway, beat.activity > 0.5 ? 1 : 0, dt: dt, attack: 1.4, release: 0.30, snap: 2e-3)

        let listening = beat.activity > 0
        var moving = false
        var i = 0
        while i < fins.count {
            energies[i] = BeatField.sample(frame.values, at: positions[i].y)
            i += 1
        }
        i = 0
        while i < fins.count {
            let u = positions[i].x
            let energy = smoothedEnergy(i)
            var lift: Float = 0, lean: Float = 0, swell: Float = 0, kick: Float = 0, spark: Float = 0
            var r = 0
            while r < runners.count {
                let runner = runners[r]
                r += 1
                var d = u - runner.head
                d -= d.rounded()
                if !runner.isKick { d = -d }
                // d > 0 是還沒掃到的前方。波前陡、尾巴長；前方先微微往後縮（預備動作）。
                let width: Float = runner.isKick ? 1 : 0.5
                let q = d / width
                guard q > -0.22, q < 0.12 else { continue }
                let e = runner.envelope
                let body = q > 0 ? exp(-q * q / 0.00022) : exp(q / 0.030)
                let crest = exp(-q * q / 0.0009), dip = exp(-(q - 0.050) * (q - 0.050) / 0.0006)
                let rebound = exp(-(q + 0.062) * (q + 0.062) / 0.0009), settle = exp(-(q + 0.120) * (q + 0.120) / 0.0014)
                let size: Float = runner.isKick ? 1 : 0.45
                lift += e * (crest - 0.38 * dip - 0.34 * rebound + 0.12 * settle) * size
                lean += e * (exp(-(q + 0.022) * (q + 0.022) / 0.0010) - 0.8 * dip) * (runner.isKick ? 1 : -0.5)
                swell += e * (crest - 0.30 * dip - 0.22 * rebound) * size
                if runner.isKick { kick += e * body } else { spark += e * body }
            }
            kick = min(1.3, kick)
            spark = min(1.1, spark)
            let rest = Self.rest(at: u)
            // 小音量也看得出起伏，接近滿格時柔和收斂，永遠不超過取景用的上限。
            let reach = (MobiusGeometry.maxLength - rest) * (1 - exp(-1.75 * pow(energy, 1.15)))
            lengths[i] = Self.spring(lengths[i], &velocity[i], target: rest + reach * 0.92, omega: 26, damping: 0.52, dt: dt)
            // 奔跑的波形本身就有預備、頂點與回彈，直接疊在彈簧上；再過一次彈簧會被抹平。
            let length = min(MobiusGeometry.maxLength, max(MobiusGeometry.restLength * 0.5, lengths[i] + swell * 0.062 * min(1.3, amount)))
            let shift = min(1, max(-1, lift * min(1.25, 0.25 + 0.75 * amount))) * MobiusGeometry.maxLift
            flashes[i] = approach(flashes[i], energy > 0.05 ? beat.onset * energy : 0, dt: dt, attack: 0.01, release: 0.12)
            fins[i].a = SIMD4(length, shift, min(1, max(-1, lean)) * 0.36 * min(1.3, amount), kick)
            fins[i].b = SIMD4(energy, spark, flashes[i] * min(1.3, amount), 0)
            if abs(lengths[i] - rest) > 5e-4 || abs(velocity[i]) > 4e-3 || energy > 0 || flashes[i] > 0 { moving = true }
            i += 1
        }
        let recoiling = simd_length(recoil) > 6e-4 || simd_length(recoilVelocity) > 6e-3
        isSettled = !moving && !recoiling && runners.isEmpty && sway == 0 && !listening && sorter.isIdle && beat.isAtRest
        if isSettled { settle() }
    }

    /// 相鄰五片加權平均：頻段之間的折角變成連續的曲面。
    private func smoothedEnergy(_ i: Int) -> Float {
        let n = energies.count
        let near = energies[(i + 1) % n] + energies[(i + n - 1) % n], far = energies[(i + 2) % n] + energies[(i + n - 2) % n]
        let mean = (energies[i] * 3 + near * 2 + far) / 9
        return mean < 0.004 ? 0 : mean
    }

    /// 肉眼看不出差別時直接歸位，之後畫面逐像素相同。
    private mutating func settle() {
        recoil = .zero
        recoilVelocity = .zero
        var i = 0
        while i < fins.count {
            fins[i] = FinState(a: SIMD4(Self.rest(at: positions[i].x), 0, 0, 0), b: .zero)
            lengths[i] = Self.rest(at: positions[i].x)
            velocity[i] = 0
            flashes[i] = 0
            i += 1
        }
    }

    private mutating func advanceRunners(_ hit: StrikeSorter.Hit, dt: Float) {
        var i = 0
        while i < runners.count {
            runners[i].age += dt
            if runners[i].age >= runners[i].duration { runners.remove(at: i) } else { i += 1 }
        }
        if hit.kick > 0 { runners.append(MobiusRunner(duration: 1.45, strength: hit.kick, isKick: true)) }
        if hit.spark > 0 { runners.append(MobiusRunner(duration: 0.75, strength: hit.spark, isKick: false)) }
        while runners.count > 8 { runners.removeFirst() }
    }

    /// 半隱式阻尼彈簧；一幀最多 50 ms，拆成兩步保持穩定。
    private static func spring(_ value: Float, _ velocity: inout Float, target: Float, omega: Float, damping: Float, dt: Float) -> Float {
        var x = value, v = velocity
        let steps = dt > 0.02 ? 3 : 1, h = dt / Float(steps)
        var i = 0
        while i < steps {
            v += ((target - x) * omega * omega - v * 2 * damping * omega) * h
            x += v * h
            i += 1
        }
        velocity = v.isFinite ? v : 0
        return x.isFinite ? x : target
    }
}
