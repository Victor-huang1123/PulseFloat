import PulseFloatCore
import simd

/// 固定容量的火花（CPU 模擬、`Canvas2D` 畫成帶光暈的短線）。亂數由固定種子產生，所以每次重播都一樣。
/// 音樂停止後最長 `maxLife` 秒就會全部消失。只在主執行緒使用。
@MainActor
public final class SparkPool {
    public struct Spark: Sendable {
        /// 位置與速度（pt、pt/s，y 向下）。
        public var position: SIMD2<Float>
        public var velocity: SIMD2<Float>
        /// 剩餘與總壽命（秒）。
        public var life: Float
        public var maxLife: Float
        /// 半徑（pt）。
        public var radius: Float
        public var color: SIMD3<Float>
        /// 已經落地彈起的次數。
        public var bounces = 0

        /// 0...1 的亮度：fadeIn 秒內亮起（不會在噴出的瞬間劃出一條白線），之後隨壽命熄滅。
        public func brightness(fadeIn: Float) -> Float {
            let t = maxLife > 0 ? life / maxLife : 0
            return t * t * (3 - 2 * t) * (fadeIn > 0 ? min(1, (maxLife - life) / fadeIn) : 1)
        }
    }

    public private(set) var sparks: [Spark] = []
    public let capacity: Int
    private var state: UInt64

    public init(capacity: Int = 320, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) {
        self.capacity = max(1, capacity)
        state = seed | 1
        sparks.reserveCapacity(self.capacity)
    }

    public var isEmpty: Bool { sparks.isEmpty }

    /// 下一個 0...1 的亂數。
    public func random() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / Float(1 << 24)
    }

    /// 下一個 a...b 的亂數。
    public func random(_ a: Float, _ b: Float) -> Float { a + (b - a) * random() }

    /// 噴出一顆；滿了就忽略。
    public func emit(at position: SIMD2<Float>, velocity: SIMD2<Float>, life: Float, radius: Float, color: SIMD3<Float>) {
        guard sparks.count < capacity, life > 0, position.x.isFinite, position.y.isFinite, velocity.x.isFinite, velocity.y.isFinite else { return }
        sparks.append(Spark(position: position, velocity: velocity, life: min(2, life), maxLife: min(2, life), radius: radius, color: color))
    }

    public func removeAll() { sparks.removeAll(keepingCapacity: true) }

    /// 前進一幀。gravity 為 pt/s²（正值往下），drag 為每秒速度衰減率。floor 有值時碰到地面會彈起並失去能量，
    /// 彈過 maxBounces 次就停在地面上滑行到熄滅。
    public func update(dt: Float, gravity: Float, drag: Float = 1.2, floor: Float? = nil, maxBounces: Int = 2) {
        let damping = exp(-drag * dt)
        var index = 0
        while index < sparks.count {
            sparks[index].life -= dt
            if sparks[index].life <= 0 {
                sparks.swapAt(index, sparks.count - 1)
                sparks.removeLast()
                continue
            }
            sparks[index].velocity *= damping
            sparks[index].velocity.y += gravity * dt
            sparks[index].position += sparks[index].velocity * dt
            if let floor, sparks[index].position.y > floor, sparks[index].velocity.y > 0 {
                sparks[index].position.y = floor
                sparks[index].velocity.y *= sparks[index].bounces < maxBounces ? -0.38 : 0
                sparks[index].velocity.x *= 0.7
                sparks[index].bounces += 1
            }
            index += 1
        }
    }

    /// 畫成沿速度方向拉長的亮線；越接近熄滅越小、越暗。尾巴不會長過已經飛過的距離。
    public func draw(on canvas: Canvas2D, stretch: Float = 0.028, glow: Float = 1.4, alpha: Float = 1, fadeIn: Float = 0.05) {
        var index = 0
        while index < sparks.count {
            let spark = sparks[index]
            let t = spark.life / spark.maxLife
            let fade = spark.brightness(fadeIn: fadeIn) * alpha
            let hot = lifted(spark.color, 0.65 * t)
            let tail = spark.position - spark.velocity * min(stretch, spark.maxLife - spark.life)
            canvas.line(from: tail, to: spark.position, width: spark.radius * 0.5, endWidth: spark.radius * 2 * (0.4 + 0.6 * t),
                        color: SIMD4(spark.color, 0), endColor: SIMD4(hot, fade), glow: glow * t, additive: 0.35)
            index += 1
        }
    }
}
