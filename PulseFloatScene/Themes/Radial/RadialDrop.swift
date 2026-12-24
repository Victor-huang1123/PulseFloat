import Foundation
import PulseFloatCore
import simd

/// 圓環的張力與爆點。張力：放射線收短、圓環縮緊、轉得越來越慢，光從視窗兩端被吸進來。
/// 爆點：放射線甩到整個視窗那麼長、彎成漩渦轉一整圈；三圈傾斜的光環先後衝出去；封面像一塊玻璃彈到眼前再落回。
/// 爆點的部分全部是 `drop.age` 的函數；狀態只有低通過的張力、落後的角度與流動的相位。
struct RadialDrop: Sendable {
    /// 低通過的張力 0...1。
    private(set) var squeeze: Float = 0
    /// 放射線甩開的程度 0...1；收回時略微低於 0。
    private(set) var open: Float = 0
    /// 加在圓環旋轉上的角度，與放射線末端落後根部的角度。
    private(set) var spin: Float = 0, twist: Float = 0
    /// 每秒轉幾弧度（帶方向），用來畫動態模糊。
    private(set) var speed: Float = 0
    /// 封面大小的倍率與玻璃感 0...1。
    private(set) var pop: Float = 1, glass: Float = 0
    /// 光往內流的相位 0...1。
    private(set) var flow: Float = 0
    private(set) var pulse = BeatPulse()
    private var lag: Float = 0

    private static let spinTime: Float = 1.75
    private static let ringDelay: SIMD3<Float> = SIMD3(0, 0.17, 0.38)

    /// 收回到最後一小段時 1→0：漩渦才有的樣子淡掉、平常的樣子淡入，兩種畫法接得起來。
    var swirl: Float { min(1, max(0, open) / 0.25) }

    /// 正在演出；false 時所有值都是平常的樣子。
    var isActive: Bool { squeeze > 0 || pulse.strength > 0 || lag > 0 }

    mutating func update(_ beat: BeatField, amount: Float) {
        let dt = beat.dt
        pulse = beat.drop
        squeeze = beat.dropHit == nil ? approach(squeeze, beat.tension, dt: dt, attack: 0.28, release: 0.4, snap: 3e-3) : 0
        // 張力越高轉得越慢：累積落後的角度，之後再補回來。
        if squeeze > 0.05 { lag = min(0.8, lag + 0.1 * squeeze * dt) } else { lag = approach(lag, 0, dt: dt, attack: 0.35, release: 0.35, snap: 2e-3) }
        flow += dt * (0.22 + 0.9 * squeeze * squeeze)
        if flow >= 1 || squeeze == 0 { flow = squeeze == 0 ? 0 : flow - 1 }
        (open, spin, twist, speed, pop, glass) = (0, -lag, 0, 0, 1 - 0.1 * squeeze, 0)
        guard pulse.strength > 0 else { return }

        let t = pulse.age, force = (0.65 + 0.35 * pulse.strength) * (0.72 + 0.28 * min(1.4, amount)), way: Float = pulse.seed < 0.5 ? -1 : 1
        let left = 1 - min(1, t / Self.spinTime)
        spin += way * 2 * .pi * (1 - left * left * left)
        speed = way * 6 * .pi / Self.spinTime * left * left
        open = force * (min(1, 0.35 + t / 0.13) * (1 - Self.smooth((t - 0.85) / 0.95)) - 0.06 * Self.bump((t - 1.72) / 0.5))
        twist = way * (0.12 + 1.15 * left * left) * max(0, open)
        glass = Self.smooth(0.3 + t / 0.1) * (1 - Self.smooth((t - 0.75) / 0.6))
        // 衝到最大、停一下、落下，然後兩次小小的回彈。
        let landing = max(0, t - 0.92)
        pop += force * (0.36 * min(1, 0.4 + t / 0.09) * (1 - Self.fall((t - 0.42) / 0.5)) + (landing > 0 ? 0.06 * exp(-landing * 5) * -sin(landing * 13) : 0) * min(1, (2.3 - t) * 4))
    }

    /// 三圈光環：半徑（pt）、扁平程度、傾斜角、亮度。
    func ring(_ index: Int, size: SIMD2<Float>, disc: Float) -> SIMD4<Float> {
        guard pulse.strength > 0, index < 3 else { return .zero }
        let life = (pulse.age - Self.ringDelay[index]) / 1.25
        guard life > 0, life < 1 else { return .zero }
        let way: Float = pulse.seed < 0.5 ? -1 : 1, start = [0.24, -0.30, 0.06][index] as Float
        let grown = 1 - pow(1 - life, 2.1), radius = disc + (size.x * 0.66 - disc) * grown
        // 剛離開時比較正，越大越扁，整圈才留在寬而矮的視窗裡。
        let flat = min(0.92, (0.30 + 0.05 * Float(index)) * size.y / 155 * 402 / max(1, size.x) + 0.6 * exp(-life * 7))
        let light = min(1, life / 0.03) * pow(1 - life, 0.8) * (0.75 + 0.25 * pulse.strength)
        return SIMD4(radius, flat, way * (start + 0.35 * life) + (pulse.seed - 0.5) * 0.3, light * (index == 0 ? 1 : 0.88))
    }

    static func smooth(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    private static func fall(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t
    }

    private static func bump(_ x: Float) -> Float { x > 0 && x < 1 ? sin(x * .pi) : 0 }

    // MARK: - 繪製

    /// 甩開的放射線：末端落後根部，整圈彎成漩渦；轉得快的時候後面拖著兩道殘影，像長時間曝光。
    @MainActor
    func drawSwirl(on canvas: Canvas2D, _ g: RadialTheme.Geometry, angle: Float, length: Float, root: SIMD3<Float>, tip: SIMD3<Float>, value: Float, ghosts: Int) {
        func point(_ s: Float, _ late: Float) -> SIMD2<Float> {
            let a = angle - late - twist * s * (0.45 + 0.55 * s), r = g.base + g.width * 0.5 + length * s
            return g.center + SIMD2(cos(a), sin(a)) * r
        }
        let end = point(1, 0), fade = 1 - (1 - RadialTheme.edge(end, g.size)) * min(1, max(0, open)), glow = 0.3 + 0.6 * value + 0.4 * max(0, open)
        var ghost = ghosts
        while ghost >= 0 {
            let late = speed * 0.011 * Float(ghost), faint: Float = ghost == 0 ? 1 : min(1, abs(speed) / 5) * (ghost == 1 ? 0.30 : 0.14)
            if faint > 0.02 {
                var from = point(0, late), i = 1
                // 視窗越大段數越多，彎曲處才看不出折角。
                let steps = ghost == 0 ? 4 + min(g.size.y > 230 ? 14 : 8, Int(abs(twist) * (g.size.y > 230 ? 13 : 7))) : 6
                while i <= steps {
                    let s0 = Float(i - 1) / Float(steps), s1 = Float(i) / Float(steps), to = point(s1, late)
                    let c0 = simd_mix(root, tip, SIMD3(repeating: s0)), c1 = simd_mix(root, tip, SIMD3(repeating: s1))
                    canvas.line(from: from, to: to, width: g.width * (1 - 0.25 * swirl * s0), endWidth: g.width * (1 - 0.25 * swirl * s1),
                                color: SIMD4(c0, faint * (1 + (fade - 1) * s0)), endColor: SIMD4(c1, faint * (1 + (fade - 1) * s1)), glow: ghost == 0 ? glow : 0)
                    from = to
                    i += 1
                }
            }
            ghost -= 1
        }
        canvas.circle(center: end, radius: g.width * 0.75, color: SIMD4(lifted(tip, 0.45), fade * swirl), glow: 1.6 * max(0, open) * fade)
    }

    /// 張力：細小的光從視窗四周被吸向圓環，越近越快、越亮。
    @MainActor
    func drawInflow(on canvas: Canvas2D, _ g: RadialTheme.Geometry, rotation: Float, palette: VividPalette, count: Int) {
        let shown = min(1, squeeze * 1.8)
        var index = 0
        while index < count {
            let seed = (Float(index) * 0.618_034).truncatingRemainder(dividingBy: 1), order = (Float(index) * 0.754_878).truncatingRemainder(dividingBy: 1)
            var at = order + flow
            at -= at.rounded(.down)
            index += 1
            let a = seed * 2 * .pi + rotation, direction = SIMD2(cos(a), sin(a)), near = at * at
            let rim = 1 / max(1e-4, simd_length(direction / (g.size * 0.5 - SIMD2(8, 6))))
            let from = g.base + g.reach * 0.8 + 4, radius = from + max(0, rim - from) * (1 - near), long = (3 + 20 * at) * (0.5 + 0.5 * squeeze)
            let head = g.center + direction * radius, tail = g.center + direction * min(rim, radius + long)
            let light = shown * min(1, at * 5) * min(1, (1 - at) * 8) * (0.35 + 0.65 * at)
            guard light > 0.01 else { continue }
            let tint = palette.color(at: abs(seed * 2 - 1))
            canvas.line(from: tail, to: head, width: 0.5, endWidth: 1.5, color: SIMD4(tint, 0), endColor: SIMD4(tint, light), glow: 1.2 * light)
        }
    }

    static let shader = """
    // 一圈傾斜的光環；near 為 1 時只畫前半圈（從封面前面經過），0 是後半圈。
    inline float4 radial_ring(float2 q, float4 ring, float near, float clock, constant float4 *color) {
        if (ring.w < 0.004) return float4(0);
        float cs = cos(ring.z), sn = sin(ring.z);
        float2 e = float2(q.x * cs + q.y * sn, q.y * cs - q.x * sn);
        float side = smoothstep(-1.5, 1.5, e.y);
        float2 k = float2(e.x, e.y / ring.y);
        float r = max(length(k), 1e-3), slope = length(float2(k.x, k.y / ring.y)) / r;
        float d = (r - ring.x) / max(slope, 1e-3);
        // 亮的那一段沿著光環跑；內側拖著一片剛剛經過的光。
        float a = atan2(k.y, k.x) / TAU, run = fract(a - clock), comet = exp(-run * 3.0) + exp(-(1 - run) * 22.0);
        float3 own = vivid(color, 0.5 + 0.5 * cos(TAU * (a + clock * 0.4)));
        float thick = 0.8 + 2.2 * ring.w * ring.w, core = smoothstep(thick + 0.7, thick - 0.3, abs(d));
        float halo = exp(-abs(d) / 7.0), wake = d < 0 ? exp(d / (0.13 * ring.x + 4)) : 0.0;
        float light = ring.w * mix(1 - side, side, near);
        float soft = saturate((halo * 0.55 + wake * 0.30) * (0.45 + 0.75 * comet)) * light, line = saturate(core * (0.6 + 0.6 * comet) * min(1.0, light * 1.5));
        float4 out = float4(vivid_pure(own, 1.7), 1) * soft;
        return float4(vivid_hot(own, 0.45 + 0.55 * saturate(comet)), 1) * line + out * (1 - line);
    }

    // 封面外的一圈玻璃：像放大鏡的邊，把後面的放射線擠進來，三個色光略微分開。
    inline float4 radial_bezel(float4 out, float2 q, float4 disc, float bezel, float glass, float4 view, float3 own, texture2d<float> stage) {
        float r = length(q), R = disc.z, x = saturate((r - R) / bezel), bend = (1 - x) * (1 - x) * 0.55 + 0.25 * x;
        float2 dir = q / max(r, 1e-3), at = disc.xy + dir * (r + bezel * (3.4 * bend + 0.4)), split = dir * bezel * 0.22;
        float4 a = stage.sample(linearClamp, (at - split) / view.xy), b = stage.sample(linearClamp, at / view.xy), c = stage.sample(linearClamp, (at + split) / view.xy);
        float4 lens = saturate(float4(softClip(float3(a.r, b.g, c.b)), max(a.a, max(b.a, c.a))));
        float lip = exp(-pow((x - 0.93) / 0.07, 2.0)) + 0.5 * exp(-pow((x - 0.05) / 0.08, 2.0));
        float spot = pow(saturate(dot(dir, normalize(float2(-0.5, -0.85)))), 6.0) + 0.6 * pow(saturate(dot(dir, normalize(float2(0.55, 0.8)))), 12.0);
        float shine = saturate(lip * (0.35 + 0.65 * spot) + 0.55 * spot * exp(-pow((x - 0.55) / 0.2, 2.0)));
        lens = float4(own * 0.35, 0.35) + lens * 0.8;
        lens = float4(vivid_hot(own, 0.8), 1) * shine + saturate(lens) * (1 - shine);
        return mix(out, lens, saturate(0.5 - (r - R - bezel) * view.z) * smoothstep(0.0, 0.25, glass));
    }

    """
}
