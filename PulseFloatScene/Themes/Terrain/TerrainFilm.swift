import Foundation
import simd

/// 張力與爆點的短片。張力把大地壓平、月亮沉下去，地平線只剩一條光；爆點那一幀山脈由前緣往地平線一路站起來，
/// 太陽越過山稜，鏡頭俯衝進縱谷貼地飛行、左右傾斜，衝上隘口看見整片山脈，再滑回原來的位置。
///
/// 全部是 `age` 的函數，2.4 秒整剛好回到平常；和音樂狀態無關，所以演到一半靜音也一定停得下來。
struct TerrainFilm {
    /// 低通後的張力；爆點那一幀交棒給 `held`（波前還沒到的地方維持壓平）。
    private(set) var pull: Float = 0
    private(set) var held: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    /// 縱谷彎曲的相位，每次爆點先往不同的一側彎；兩種的谷口都在畫面中央附近。
    private(set) var phase: Float = 0

    mutating func advance(_ beat: BeatField) {
        if beat.dropHit != nil {
            held = max(pull, 0.5)
            pull = 0
        }
        strength = beat.drop.strength
        age = strength > 0 ? beat.drop.age : 0
        phase = strength > 0 ? (beat.drop.seed < 0.5 ? 5.68 : 3.74) : 0
        // 短片演完之前不理會新的張力，結束時才不會跳。
        pull = approach(pull, strength > 0 ? 0 : beat.tension, dt: beat.dt, attack: 0.22, release: 0.35, snap: 3e-3)
        if strength == 0 { held = 0 }
    }

    var isPlaying: Bool { strength > 0 }
    var isSettled: Bool { strength == 0 && pull == 0 }

    /// 大地壓平的程度（波前還沒走到的地方）。
    var flat: Float { isPlaying ? held * (1 - Self.ease(0.45, 0.9, age)) : pull }
    /// 暗下來的程度：爆點一到，光馬上回來。
    var dim: Float { isPlaying ? held * (1 - Self.ease(-0.15, 0.22, age)) : pull }
    /// 飛行時兩壁上的光。
    var gates: Float { isPlaying ? 1.1 * Self.ease(0.15, 0.5, age) * (1 - Self.ease(1.0, 1.5, age)) * min(1, strength) : 0 }
    /// 山脈升起的波前走到多深。
    var front: Float { isPlaying ? 0.9 + 34 * pow(min(1, age / 0.62), 1.6) : 0 }
    /// 新山脈的分量：最後交還給音樂的大地。
    var weight: Float { isPlaying ? 1 - Self.ease(1.72, 2.36, age) : 0 }
    /// 壓低與湊近的程度：張力時慢慢蹲下，爆點後放開。
    private var crouch: Float { isPlaying ? held * (1 - Self.ease(0, 0.45, age)) : pull }

    /// 月亮下沉（張力）與升高（爆點）的正切。
    var sunRise: Float { isPlaying ? 0.022 * Self.ease(0.02, 0.5, age) * (1 - Self.ease(1.75, 2.38, age)) - 0.17 * held * (1 - Self.ease(-0.12, 0.26, age)) : -0.17 * pull }
    var sunSwell: Float { isPlaying ? Self.ease(-0.05, 0.35, age) * (1 - Self.ease(1.7, 2.38, age)) : 0 }
    var rays: Float { isPlaying ? Self.ease(-0.02, 0.2, age) * (1 - Self.ease(1.5, 2.3, age)) * min(1, strength) : 0 }
    /// 地平線上的那條光：爆點那一刻最亮，然後被站起來的山接走。
    var ember: Float { isPlaying ? held * 1.4 * max(0, 1 - age / 0.22) : Self.ease(0.25, 1, pull) * 1.1 }

    /// 雕塑模式：爆點時整塊地轉一圈。
    var turn: Double { isPlaying ? 2 * .pi * Double(Self.ease(0.05, 2.36, age)) : 0 }

    /// 縱谷中線；算式和著色器的 `land_path` 相同。
    func path(_ depth: Float) -> Float { 0.95 * sin(depth * 0.62 + phase) + 0.45 * sin(depth * 0.29 + 1.7) }

    /// 這一刻的鏡頭；`base` 是平常的位置。
    func stand(_ base: TerrainStand) -> TerrainStand {
        var pose = base
        pose.height -= 0.30 * crouch
        pose.depth += 0.55 * crouch
        pose.pitch += 0.022 * crouch
        guard isPlaying else { return pose }
        let go = Self.ease(0.04, 1.36, age), back = Self.ease(1.5, 2.39, age)
        let climb = Self.ease(0.72, 1.16, age), over = Self.ease(1.02, 1.42, age)
        let depth = pose.depth + (14.6 - pose.depth) * go
        pose.depth = depth + (base.depth - depth) * back
        // 貼地飛行：離谷底 0.36，隘口前拉起來。
        let sink = Self.ease(0.06, 0.52, age)
        var height = pose.height + (0.40 - pose.height) * sink
        height += (3.0 - height) * climb
        let pass = 1.15 * exp(-(depth - 11.8) * (depth - 11.8) / 1.1) * 0.55
        height = max(height, pass + 0.42 * sink)
        pose.height = height + (base.height - height) * back
        let inside = Self.ease(-2.6, 1.6, depth) * (1 - Self.ease(0.95, 1.4, age))
        let here = path(depth), ahead = path(depth + 1.9)
        pose.x = base.x + (here - base.x) * inside
        pose.yaw = base.yaw + atan((ahead - pose.x) / 1.9) * inside * 0.8
        pose.roll = base.roll + 0.44 * tanh((path(depth + 1.6) - 2 * path(depth + 0.6) + path(depth - 0.4)) * 2.6) * inside
        pose.pitch += (0.085 * sink * (1 - climb) + 0.11 * climb * (1 - over) - 0.065 * over) * (1 - back)
        pose.tall += 0.15 * Self.ease(0.05, 0.6, age) * (1 - Self.ease(1.45, 2.35, age))
        return pose
    }

    /// 起點與終點的速度、加速度都是 0。
    private static func ease(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
}
