import PulseFloatCore
import simd

/// 沙盤的 CPU 狀態：圖形與過場、板子的振幅、大鼓的衝擊波，以及還沒交給 GPU 的模擬時間。
struct CymaticsMotion {
    /// 一下大鼓從板子中心往外掃；`reach` 是上次交給 GPU 時已經掃到的半徑。
    struct Shock {
        var age: Float = 0
        var strength: Float = 0
        var reach: Float = 0
        var seed: Float = 0
    }

    /// 停止供聲後，沙子還有這麼久可以落定（秒）。
    static let settling: Float = 2.2
    /// 超過這麼久沒有畫，就直接從新的圖形重新排列，不逐步追趕。
    static let longestCatchUp: Float = 0.3
    static let bandCount = 32

    private(set) var conductor = CymaticsConductor()
    private(set) var figure = CymaticsFigure.catalogue[14]
    private(set) var previous = CymaticsFigure.catalogue[14]
    /// 舊圖形 → 新圖形 0…1。
    private(set) var blend: Float = 1
    /// 換圖時把沙子打散的力道 0…1。
    private(set) var scatter: Float = 0
    /// 板子的振動 0…1（反光、沙子的躁動）。
    private(set) var drive: Float = 0
    /// 沙子還會不會動 0…1。
    private(set) var life: Float = 0
    /// 節線隨低頻與高頻的比例緩慢挪動。
    private(set) var lean: Float = 0
    private(set) var phase: Float = 0
    private(set) var bands = [Float](repeating: 0, count: bandCount)
    private(set) var shocks = [Shock](repeating: Shock(), count: 6)
    /// 還沒模擬的秒數。
    private(set) var pending: Float = 0
    private var quiet: Float = .infinity
    private var bandsMoving = false

    var isAtRest: Bool { quiet >= Self.settling && drive == 0 && life == 0 && scatter == 0 && blend == 1 && !bandsMoving }

    /// 衝擊波在打下的那一幀已經佔據中央，再以固定速度往外（以板高為 1）。
    static func reach(_ age: Float) -> Float { 0.34 + 6.5 * age }

    mutating func update(beat: BeatField, values: [Float]) {
        let dt = beat.dt
        if isAtRest && beat.activity == 0 { return }
        quiet = beat.activity > 0 ? 0 : min(Self.settling, quiet + dt)
        if conductor.update(beat: beat, values: values) {
            previous = figure
            figure = CymaticsFigure.catalogue[conductor.index]
            blend = 0
            scatter = 1
        }
        blend = min(1, blend + dt / 0.16)
        scatter = approach(scatter, 0, dt: dt, attack: 0.09, release: 0.09, snap: 0.01)
        let loud = beat.activity * min(1, 0.25 + 0.75 * beat.level + 0.25 * beat.energy)
        drive = approach(drive, beat.activity > 0 ? loud : 0, dt: dt, attack: 0.08, release: 0.3, snap: 0.004)
        life = quiet >= Self.settling ? 0 : 1 - smooth((quiet - 1.4) / (Self.settling - 1.4))
        if beat.activity > 0 { lean = approach(lean, beat.treble + 0.5 * beat.mid - beat.bass, dt: dt, attack: 0.9, release: 0.9) }
        phase = (phase + dt * (9 + 7 * beat.centroid)).truncatingRemainder(dividingBy: 2 * .pi)
        updateBands(values, activity: beat.activity, dt: dt)
        advanceShocks(beat, dt: dt)
        pending = min(Self.longestCatchUp * 2, pending + dt)
    }

    /// GPU 已經跑完（或重排）目前累積的時間。
    mutating func consume() {
        pending = 0
        var i = 0
        while i < shocks.count {
            shocks[i].reach = shocks[i].strength > 0 ? Self.reach(shocks[i].age) : 0
            i += 1
        }
    }

    private mutating func updateBands(_ values: [Float], activity: Float, dt: Float) {
        bandsMoving = false
        var i = 0
        while i < Self.bandCount {
            let target = activity > 0 ? BeatField.resample(values, i, of: Self.bandCount) : 0
            bands[i] = approach(bands[i], target, dt: dt, attack: 0.02, release: 0.18, snap: 0.004)
            if bands[i] > 0 { bandsMoving = true }
            i += 1
        }
    }

    private mutating func advanceShocks(_ beat: BeatField, dt: Float) {
        var oldest = 0, i = 0
        while i < shocks.count {
            if shocks[i].strength > 0 {
                shocks[i].age += dt
                if shocks[i].age > 0.5 { shocks[i] = Shock() }
            }
            if shocks[i].strength == 0 || (shocks[oldest].strength > 0 && shocks[i].age > shocks[oldest].age) { oldest = i }
            i += 1
        }
        if let hit = beat.kickHit { shocks[oldest] = Shock(strength: hit.strength, seed: hit.seed) }
    }

    private func smooth(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}
