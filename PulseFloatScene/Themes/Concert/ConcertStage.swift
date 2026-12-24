import PulseFloatCore
import simd

/// 演唱會的場地：單位是公尺，x 向右、y 向上（舞台地板為 0）、z 朝觀眾；鏡頭在場中央的看台上。
/// 投影後的單位是 pt（以 155 pt 高的視窗為準），與 `ConcertShaders` 的 `stage_project` 相同。
struct ConcertStage {
    static let height: Float = 155
    static let eye: Float = 3, horizon: Float = 75, focal: Float = 260, distance: Float = 26

    /// 一顆電腦燈。
    struct Fixture {
        enum Group { case truss, crown, tower, floor }
        let group: Group
        let position: SIMD3<Float>
        /// 在這一組裡由左到右 -1...1。
        let u: Float
        let index: Int
        /// 往上打的燈為 1，由上往下打的為 -1。
        var up: Float { group == .truss ? -1 : 1 }
    }

    /// 觀眾；與 MSL 的 `ConcertPerson` 相同。
    struct Person: BitwiseCopyable {
        /// x、頭的高度、z、身材比例。
        var place: SIMD4<Float>
        /// 剪影編號（從 1 起；負的左右相反）、相位、散場後的剪影編號（從 0 起）、距離 0（最遠）...1（最近）。
        var look: SIMD4<Float>
    }

    /// 手燈與手機；與 MSL 的 `ConcertStick` 相同。
    struct Stick: BitwiseCopyable {
        /// 主人的 x、頭的高度、z、身材比例。
        var place: SIMD4<Float>
        /// 相位、亂數、顏色 0...1、種類（0 手燈、1 手機、2 看台上的光點）。
        var look: SIMD4<Float>
        /// 手相對於頭的位置（公尺）、擺動幅度、前後。
        var hand: SIMD4<Float>
    }

    let width: Float
    let people: [Person]
    let sticks: [Stick]

    static let fixtures: [Fixture] = {
        func row(_ group: Fixture.Group, _ count: Int, _ place: (Float) -> SIMD3<Float>) -> [Fixture] {
            (0..<count).map { i in
                let u = Float(i) / Float(count - 1) * 2 - 1
                return Fixture(group: group, position: place(u), u: u, index: i)
            }
        }
        let towers = [Float(-1), 1].flatMap { side in
            (0..<4).map { i in
                Fixture(group: .tower, position: SIMD3(side * 12.6, 1.5 + 1.7 * Float(i), 1), u: side * (0.55 + 0.15 * Float(i)), index: i)
            }
        }
        return row(.truss, 14) { SIMD3($0 * 11.5, 8.55 - $0 * $0, 1) }
            + row(.crown, 8) { SIMD3($0 * 6.1, 8.05, -2.5) }
            + towers
            + row(.floor, 10) { SIMD3($0 * 8.8, 0.12, -1) }
    }()

    /// 站立觀眾由遠到近的五排：z、頭的高度（場地往後漸高）、間距、舉手的比例。
    private static let rows: [SIMD4<Float>] = [
        SIMD4(8.8, -0.02, 0.5, 0.5), SIMD4(11.3, 0.1, 0.54, 0.45), SIMD4(14, 0.26, 0.62, 0.42), SIMD4(16.8, 0.6, 0.74, 0.4), SIMD4(19.5, 1.24, 0.98, 0.42),
    ]
    private static let raised = [0, 1, 2, 3, 5, 6, 10, 11, 13, 14], relaxed = [4, 7, 8, 9, 12, 15]
    /// 每個剪影舉起的那隻手（相對於頭，公尺）；nil 表示沒有拿東西。順序與 `concert_people_fragment` 一致。
    private static let hands: [SIMD2<Float>?] = [
        SIMD2(0.36, 0.52), SIMD2(0.22, 0.58), SIMD2(0, 0.47), nil, nil, SIMD2(0.31, 0.4), SIMD2(-0.30, 0.55), nil,
        nil, nil, SIMD2(0.38, 0.33), SIMD2(0.50, 0.49), nil, SIMD2(0.24, 0.47), SIMD2(0.28, 0.59), nil,
    ]
    /// 散場後放下手的樣子，髮型盡量相同。
    private static let lowered = [9, 8, 7, 9, 4, 12, 15, 7, 8, 9, 7, 8, 12, 8, 4, 15]

    init(width: Float) {
        self.width = width
        var state: UInt32 = 0x9E37_79B9
        func random() -> Float {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Float(state >> 8) / Float(1 << 24)
        }
        var people: [Person] = [], sticks: [Stick] = []
        for (index, row) in Self.rows.enumerated() {
            let z = row.x, step = row.z, half = width / 2 * (Self.distance - z) / Self.focal + 0.6
            var x = -half + random() * step
            while x < half {
                let size = 0.86 + 0.24 * random(), kinds = random() < row.w ? Self.raised : Self.relaxed
                let pose = kinds[min(kinds.count - 1, Int(random() * Float(kinds.count)))], mirrored = random() < 0.5
                let phase = random(), seed = random(), depth = Float(index) / 4
                let place = SIMD4(x, row.y - 0.13 + 0.24 * random(), z + 0.4 * (random() - 0.5), size)
                people.append(Person(place: place, look: SIMD4(mirrored ? -Float(pose) - 1 : Float(pose) + 1, phase, Float(Self.lowered[pose]), depth)))
                if let hand = Self.hands[pose] {
                    let color = random()
                    sticks.append(Stick(place: place, look: SIMD4(phase, seed, color, pose == 2 || pose == 13 ? 1 : 0),
                                        hand: SIMD4(mirrored ? -hand.x : hand.x, hand.y, 0.75 + 0.5 * random(), depth)))
                }
                // 遠處的手燈比看得見的人還多。
                if index < 3 {
                    let phase = random(), color = random()
                    sticks.append(Stick(place: SIMD4(x + 0.3 * random(), row.y, z - 1.2 * random(), 0.95), look: SIMD4(phase, random(), color, 0),
                                        hand: SIMD4(0.1, 0.32 + 0.25 * random(), 0.75 + 0.5 * random(), depth)))
                }
                x += step * (0.75 + 0.5 * random())
            }
        }
        // 兩側看台：一層層往上，越靠近視窗邊緣離鏡頭越近。
        for side in [Float(-1), 1] {
            for tier in 0..<7 {
                for _ in 0..<46 {
                    let z = -8 + 15 * random(), t = Float(tier)
                    let x = side * (14.9 + t * 0.85 + random() * 0.3), y = -0.6 + t * 0.82 + 0.25 * random()
                    guard abs(x) * Self.focal / (Self.distance - z) < width / 2 else { continue }
                    let phase = random(), seed = random(), color = random()
                    sticks.append(Stick(place: SIMD4(x, y, z, 0.9), look: SIMD4(phase, seed, color, 2), hand: SIMD4(0.1, 0.4, 0.6 + 0.6 * random(), 0)))
                }
            }
        }
        self.people = people
        // 畫質低時只畫前面幾根：先照亂數排，任何數量都平均分布。
        self.sticks = sticks.sorted { $0.look.y < $1.look.y }
    }
}
