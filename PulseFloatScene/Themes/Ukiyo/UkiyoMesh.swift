import Metal
import simd

/// 浪的靜態網格（浪身、墨線、浪爪）與手工設計的浪爪、船、海鳥筆劃。只在建立主題時算一次，形狀由頂點著色器依控制點展開。
struct UkiyoMesh {
    /// x：0 浪身、1 墨線、2 浪爪外框、3 浪爪白底、4 浪爪裡的淡墨線；其餘依種類是 s／t 或 手指編號／走到哪裡／哪一側。
    typealias Vertex = SIMD4<Float>

    /// 一根浪爪：從浪緣長出來、往前勾的彎指。與 MSL 的 `UkFinger` 逐位元相同。
    struct Finger: BitwiseCopyable {
        /// 根部在浪緣的位置 0...1、外側 1／內側 −1、相對切線往外張的角度、長度。
        var root: SIMD4<Float>
        /// 根部寬度、往前勾的角度、張開的先後 0...1、種子。
        var form: SIMD4<Float>
    }

    /// 手繪的爪形：每根是（沿浪緣的偏移、角度、長度、寬度、勾）。大小與間隔刻意不一致。
    private static let paws: [[SIMD4<Float>]] = [
        [SIMD4(-0.030, 74, 0.62, 0.36), SIMD4(-0.012, 58, 0.95, 0.42), SIMD4(0.006, 40, 1.12, 0.40), SIMD4(0.020, 20, 0.80, 0.33)],
        [SIMD4(-0.026, 88, 0.45, 0.32), SIMD4(-0.010, 66, 0.78, 0.38), SIMD4(0.004, 47, 1.05, 0.36), SIMD4(0.016, 30, 1.22, 0.38), SIMD4(0.030, 8, 0.72, 0.30)],
        [SIMD4(-0.018, 62, 0.86, 0.46), SIMD4(0.004, 36, 1.18, 0.42), SIMD4(0.022, 12, 0.88, 0.34)],
        [SIMD4(-0.034, 96, 0.40, 0.30), SIMD4(-0.020, 80, 0.66, 0.34), SIMD4(-0.004, 60, 0.92, 0.36), SIMD4(0.010, 42, 1.15, 0.36), SIMD4(0.022, 24, 1.02, 0.34), SIMD4(0.034, 4, 0.62, 0.28)],
        [SIMD4(-0.014, 52, 0.70, 0.44), SIMD4(0.010, 30, 0.96, 0.40), SIMD4(0.026, 6, 1.10, 0.33)],
        [SIMD4(-0.028, 82, 0.74, 0.34), SIMD4(-0.012, 70, 0.50, 0.40), SIMD4(0.004, 44, 1.24, 0.42), SIMD4(0.020, 26, 0.70, 0.36), SIMD4(0.032, 10, 0.94, 0.28)],
        [SIMD4(-0.016, 70, 1.02, 0.40), SIMD4(0.002, 50, 0.72, 0.38), SIMD4(0.018, 22, 1.20, 0.38), SIMD4(0.030, -4, 0.66, 0.30)],
    ]
    private static let hooks: [Float] = [-1.9, -2.3, -1.6, -2.1, -2.6, -1.8, -2.2]

    /// 一組爪：哪一種、在浪緣何處、哪一側、大小、張開的先後。
    private typealias Paw = (kind: Int, s: Float, side: Float, size: Float, delay: Float)
    private static let swellPaws: [Paw] = [
        (4, 0.66, 1, 0.52, 0.55), (0, 0.77, 1, 0.72, 0.3), (6, 0.875, 1, 0.92, 0.12), (2, 0.90, -1, 0.62, 0.35), (1, 0.975, 1, 1.05, 0),
    ]
    private static let greatPaws: [Paw] = [
        (2, 0.50, 1, 0.42, 0.6), (4, 0.555, 1, 0.55, 0.5), (0, 0.615, 1, 0.66, 0.42), (6, 0.67, 1, 0.80, 0.34), (5, 0.725, 1, 0.72, 0.3),
        (3, 0.785, 1, 1.0, 0.22), (2, 0.835, 1, 0.82, 0.16), (1, 0.885, 1, 1.12, 0.1), (6, 0.935, 1, 0.95, 0.05),
        (4, 0.76, -1, 0.5, 0.5), (0, 0.815, -1, 0.66, 0.4), (5, 0.875, -1, 0.82, 0.26), (2, 0.93, -1, 0.72, 0.14), (3, 0.985, 1, 1.2, 0),
    ]

    let vertices: any MTLBuffer
    let fingers: any MTLBuffer
    let strokes: any MTLBuffer
    let swell: Range<Int>
    let great: Range<Int>
    let thumbnail: Range<Int>
    /// `strokes` 前段是船、後段是海鳥。
    let boatStrokes: Int
    let gullStrokes: Int

    init?(device: any MTLDevice) {
        var fingers: [Finger] = [], vertices: [Vertex] = []
        func range(_ build: () -> Void) -> Range<Int> { let start = vertices.count; build(); return start..<vertices.count }
        let small = Self.lay(Self.swellPaws, into: &fingers), large = Self.lay(Self.greatPaws, into: &fingers)
        swell = range { Self.horn(&vertices, rows: 22, columns: 3, fingers: small, joints: 9) }
        great = range { Self.horn(&vertices, rows: 56, columns: 8, fingers: large, joints: 14) }
        thumbnail = range { Self.horn(&vertices, rows: 12, columns: 2, fingers: small, joints: 5) }
        let strokes = UkiyoStrokes.boat + UkiyoStrokes.gull
        (boatStrokes, gullStrokes) = (UkiyoStrokes.boat.count, UkiyoStrokes.gull.count)
        guard let a = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared),
              let b = device.makeBuffer(bytes: fingers, length: fingers.count * MemoryLayout<Finger>.stride, options: .storageModeShared),
              let c = device.makeBuffer(bytes: strokes, length: strokes.count * MemoryLayout<UkiyoStroke>.stride, options: .storageModeShared) else { return nil }
        (self.vertices, self.fingers, self.strokes) = (a, b, c)
    }

    private static func lay(_ paws: [Paw], into fingers: inout [Finger]) -> Range<Int> {
        let start = fingers.count
        for (number, paw) in paws.enumerated() {
            for (index, f) in Self.paws[paw.kind].enumerated() {
                let seed = UkiyoSea.hash(Float(number * 7 + index) * 0.37 + paw.s)
                fingers.append(Finger(root: SIMD4(min(1, paw.s + f.x * 1.1), paw.side, f.y * .pi / 180, f.z * paw.size),
                                      form: SIMD4(f.w * paw.size, hooks[paw.kind] * (0.85 + 0.3 * seed), paw.delay, seed)))
            }
        }
        return start..<fingers.count
    }

    /// 一道浪由底到面：浪身 → 墨線 → 爪的外框 → 爪的白底 → 爪裡的線。外框先畫、白底後畫，重疊的手指就會合成一隻爪。
    private static func horn(_ out: inout [Vertex], rows: Int, columns: Int, fingers: Range<Int>, joints: Int) {
        func quad(_ a: Vertex, _ b: Vertex, _ c: Vertex, _ d: Vertex) { out += [a, b, c, c, b, d] }
        // s = −1 是往下延伸的底邊。
        let s = [Float(-1)] + (0...rows).map { Float($0) / Float(rows) }
        for i in 0..<(s.count - 1) {
            for j in 0..<columns {
                let t0 = Float(j) / Float(columns), t1 = Float(j + 1) / Float(columns)
                quad(Vertex(0, s[i], t0, 0), Vertex(0, s[i], t1, 0), Vertex(0, s[i + 1], t0, 0), Vertex(0, s[i + 1], t1, 0))
            }
        }
        for side in [Float(-1), 1] {
            for i in 1..<(s.count - 1) {
                quad(Vertex(1, s[i], side, -1), Vertex(1, s[i], side, 1), Vertex(1, s[i + 1], side, -1), Vertex(1, s[i + 1], side, 1))
            }
        }
        for part in [Float(2), 3, 4] {
            for finger in fingers {
                for i in 0..<joints {
                    let a = Float(i) / Float(joints), b = Float(i + 1) / Float(joints), n = Float(finger)
                    quad(Vertex(part, n, a, -1), Vertex(part, n, a, 1), Vertex(part, n, b, -1), Vertex(part, n, b, 1))
                }
            }
        }
    }
}

/// 一筆：三次 Bezier 加上寬度變化。與 MSL 的 `UkStroke` 逐位元相同。
struct UkiyoStroke: BitwiseCopyable {
    var ab: SIMD4<Float>, cd: SIMD4<Float>
    /// 起點、中段、終點的寬度，外框的粗細（0 表示沒有外框）。
    var widths: SIMD4<Float>
    /// 顏色編號（`UkView.ink` 的順序）、槳的擺動相位（負的表示不是槳）、是否只畫外框。
    var style: SIMD4<Float>
}

enum UkiyoStrokes {
    /// 千鳥：身體與一對翅膀，朝左飛。
    static let gull: [UkiyoStroke] = {
        var all: [UkiyoStroke] = []
        all.stroke(SIMD2(0.2, 0), SIMD2(1.6, -2.2), SIMD2(3.4, -3.4), SIMD2(6.4, -3.6), SIMD3(1.5, 1.7, 0.3), ink: 4, line: 0.5, flap: 1)
        all.stroke(SIMD2(-2.4, 0.2), SIMD2(-0.8, -0.5), SIMD2(1.2, 0.3), SIMD2(3.2, 0.9), SIMD3(1.3, 1.9, 0.5), ink: 7, line: 0.5)
        all.stroke(SIMD2(-0.4, 0.1), SIMD2(-0.6, -2.4), SIMD2(-1.8, -4.0), SIMD2(-4.4, -5.0), SIMD3(1.6, 1.8, 0.3), ink: 7, line: 0.5, flap: 1)
        return all
    }()

    /// 押送船，船頭朝左衝向浪：長而低的船身、高高翹起的船頭、伏著身子的船伕與槳。單位以船長 46 為準。
    static let boat: [UkiyoStroke] = {
        var all: [UkiyoStroke] = []
        // 遠側的槳先畫，被船身蓋住。
        for i in 0..<4 {
            let x = Float(i) * 6.2 - 6.5
            all.stroke(SIMD2(x, -3.6), SIMD2(x + 1.6, -0.5), SIMD2(x + 3, 3), SIMD2(x + 4.6, 7.4), SIMD3(0.75, 0.75, 1.5), ink: 1, line: 0, oar: Float(i) * 0.35)
        }
        // 船伕：弓著的背、頭巾、頭髮。
        for i in 0..<4 {
            let x = Float(i) * 6.2 - 4.6, ink: Float = i % 2 == 0 ? 3 : 2
            all.stroke(SIMD2(x + 2.6, 0.2), SIMD2(x + 3.4, -3.4), SIMD2(x + 1.4, -6.2), SIMD2(x - 1.4, -5.6), SIMD3(4.4, 4.2, 2.8), ink: ink)
            all.stroke(SIMD2(x - 2.0, -6.0), SIMD2(x - 2.4, -6.1), SIMD2(x - 2.8, -6.1), SIMD2(x - 3.1, -5.9), SIMD3(2.5, 2.7, 2.3), ink: 7)
        }
        // 蓋著草蓆的貨。
        all.stroke(SIMD2(18.6, -1.2), SIMD2(16.5, -4.6), SIMD2(22.0, -4.8), SIMD2(22.4, -1.4), SIMD3(2.4, 3.4, 2.4), ink: 4)
        // 船身由船尾到船頭。
        all.stroke(SIMD2(26, -3.6), SIMD2(12, 3.4), SIMD2(-10, 3.6), SIMD2(-27, -8.4), SIMD3(3.4, 5.6, 1.2), ink: 5)
        all.stroke(SIMD2(24.6, -3.9), SIMD2(12, 1.9), SIMD2(-9, 1.9), SIMD2(-24, -7.3), SIMD3(0.4, 1.5, 0.4), ink: 7, line: 0)
        all.stroke(SIMD2(24.8, -2.7), SIMD2(12, 3.3), SIMD2(-9, 3.4), SIMD2(-24, -6.4), SIMD3(0.2, 0.65, 0.2), ink: 1, line: 0)
        // 浪花蓋過船底，船才是浮在水裡，不是貼在上面。
        for (from, to) in [(SIMD2<Float>(-23.5, -1.2), SIMD2<Float>(-15.6, 3.1)), (SIMD2(-16.4, 3.3), SIMD2(-7.6, 4.9)), (SIMD2(-8.6, 5.3), SIMD2(-0.4, 5.0)),
                           (SIMD2(0.6, 5.2), SIMD2(9.6, 4.7)), (SIMD2(8.8, 4.9), SIMD2(16.4, 3.0)), (SIMD2(16.2, 3.1), SIMD2(24.4, 0.2))] {
            let lap = SIMD2<Float>(0, 0.9)
            all.stroke(from, from + (to - from) * 0.33 + lap, from + (to - from) * 0.67 + lap, to, SIMD3(0.7, 2.3, 0.7), ink: 7, line: 0.5)
        }
        // 近側的手臂連著槳。
        for i in 0..<4 {
            let x = Float(i) * 6.2 - 6.2
            all.stroke(SIMD2(x + 2.2, -3.8), SIMD2(x + 1.0, -2.2), SIMD2(x, -1.8), SIMD2(x - 0.8, -1.6), SIMD3(1.3, 1.1, 0.8), ink: 7, line: 0, oar: Float(i) * 0.35)
        }
        return all
    }()
}

extension [UkiyoStroke] {
    /// 加上一筆；line 大於 0 時先鋪一層較寬的墨線當外框。
    fileprivate mutating func stroke(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>, _ w: SIMD3<Float>,
                                     ink: Float, line: Float = 0.75, oar: Float = -1, flap: Float = 0) {
        let ab = SIMD4(a.x, a.y, b.x, b.y), cd = SIMD4(c.x, c.y, d.x, d.y), widths = SIMD4(w.x, w.y, w.z, line)
        if line > 0 { append(UkiyoStroke(ab: ab, cd: cd, widths: widths, style: SIMD4(1, oar, 1, flap))) }
        append(UkiyoStroke(ab: ab, cd: cd, widths: widths, style: SIMD4(ink, oar, 0, flap)))
    }
}
