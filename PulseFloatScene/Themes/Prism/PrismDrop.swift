import Foundation
import simd

/// 爆點：燈塔。張力讓白光細成一條線、光譜合攏成一束，稜鏡往反方向慢慢上緊；節奏回來時稜鏡浮起來、
/// 繞著自己的軸快轉一整圈，三個面同時射出完整的彩虹，像燈塔一樣掃過整個視窗，最後帶著阻尼晃回原位。
/// 除了張力的低通以外全部是 `beat.drop.age` 的函數，2.4 秒一定演完。
struct PrismDrop {
    /// 張力的低通 0...1。
    private(set) var hush: Float = 0
    private var held: Float = 0
    private(set) var pulse = BeatPulse()
    /// 旋轉的方向：每次爆點輪流；張力時往反方向上緊。
    private var turn: Float = 1
    /// 目前的方向已經用在一次爆點上。
    private var spent = false

    var isActive: Bool { pulse.strength > 0 }
    /// 要用會旋轉、會合攏的那一組著色器（`…_staged`）；平常的畫面與成本完全不變。
    var isStaged: Bool { isActive || hush > 0 }

    mutating func update(beat: BeatField) {
        if beat.dropHit != nil {
            held = hush
            hush = 0
        }
        hush = approach(hush, beat.tension, dt: beat.dt, attack: 0.30, release: 0.50, snap: 4e-3)
        pulse = beat.drop
        if isActive {
            spent = true
            return
        }
        held = 0
        // 平靜下來之後才換方向，下一次的張力往另一邊上緊、爆點也往那一邊放開。
        if spent && hush == 0 { (turn, spent) = (-turn, false) }
    }

    /// 合攏的程度：爆點之後 0.12 秒內彈開。
    var tension: Float { max(hush, isActive ? held * (1 - Self.smooth(0, 0.12, pulse.age)) : 0) }

    /// 稜鏡繞軸的轉角（弧度）：欠阻尼的彈簧走完一整圈，衝過頭約 25 度再晃回來。
    var roll: Float {
        // 張力時轉到上緊的角度；爆點從那個角度放開。
        let wound = -turn * 0.20 * (isActive ? held * exp(-pulse.age / 0.10) : 0) - turn * 0.20 * hush
        guard isActive else { return wound }
        let t = pulse.age + 0.05, zeta: Float = 0.65, omega: Float = 4.7, damped = omega * (1 - zeta * zeta).squareRoot()
        let left = exp(-zeta * omega * t) * (cos(damped * t) + zeta * omega / damped * sin(damped * t))
        // 收尾把最後半度的殘餘補平，接回平常時不會跳。
        return wound - turn * 2 * .pi * left * (1 - Self.smooth(1.7, 2.3, pulse.age))
    }

    /// 旋轉的角速度（弧度／秒，帶正負號）：光的拖尾與彎曲都看它。
    var spin: Float {
        guard isActive else { return 0 }
        let t = pulse.age + 0.05, zeta: Float = 0.65, omega: Float = 4.7, damped = omega * (1 - zeta * zeta).squareRoot()
        return turn * 2 * .pi * omega * omega / damped * exp(-zeta * omega * t) * sin(damped * t) * (1 - Self.smooth(1.7, 2.3, pulse.age))
    }

    /// 三個面的彩虹 0...1。
    var blades: Float { isActive ? pulse.strength * Self.smooth(-0.07, 0.06, pulse.age) * (1 - Self.smooth(0.95, 1.75, pulse.age)) : 0 }
    /// 每一面的半張角（弧度）：由一束光展開，收尾時再合攏。
    var spread: Float { 0.07 + 0.46 * Self.smooth(0, 0.42, pulse.age) - 0.22 * Self.smooth(1.0, 1.75, pulse.age) }
    /// 浮起來、往中央移的程度 0...1。
    var lift: Float { isActive ? min(1, pulse.strength * 1.5) * Self.smooth(-0.03, 0.24, pulse.age) * (1 - Self.smooth(1.05, 2.05, pulse.age)) : 0 }
    /// 原本那道扇形的亮度：稜鏡轉開時它射不出來，轉回來才接上。
    var main: Float {
        guard isActive else { return 1 }
        let away = abs(roll - (2 * Float.pi) * (roll / (2 * .pi)).rounded())
        return (1 - Self.smooth(0.45, 0.80, away)) * (1 - 0.9 * blades)
    }
    var flash: Float { isActive ? pulse.strength * exp(-pulse.age / 0.15) : 0 }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}

/// 燈塔專用的 MSL，接在 `PrismShaders` 的結構之後。
enum PrismDropShader {
    static let source = """

    // 離哪一面最近就轉到那一面的座標：x 沿著那一面往外、y 往側面。三個面差 120 度，算一次就畫完三道彩虹。
    inline float2 prism_sector(float2 p, constant PrismU &u) {
        float third = TAU / 3.0, a = atan2(p.y, p.x) - u.stage.z;
        a -= third * round(a / third);
        return length(p) * float2(cos(a), sin(a));
    }

    // 完整的彩虹（線性光）：t 0 紅 → 1 紫。
    inline float3 prism_rainbow(float t) {
        float3 c = saturate(1.45 - abs(t - float3(0.06, 0.44, 0.80)) * float3(3.0, 3.3, 3.4));
        c.r += 0.42 * smoothstep(0.82, 1.0, t);
        return c * c;
    }
    inline float3 prism_hue(float3 own, float t, constant PrismU &u) { return mix(own, prism_rainbow(saturate(t)) * 1.15, u.stage.w); }

    // 玻璃裡：白熱的中心把光送往三個面，途中散開。
    inline float3 prism_heart(float2 p, constant PrismU &u, constant PrismRay *rays) {
        if (u.stage.y <= 0) return 0;
        float2 q = prism_sector(p, u);
        float w = 0.012 + max(q.x, 0.0) * tan(u.turn.z) * 0.55, x = q.y / w, t = saturate(0.5 - 0.5 * x);
        float3 tint = mix(u.white.rgb, prism_hue(prism_ray(rays, t).color.rgb, t, u), smoothstep(0.02, 0.20, q.x));
        float r2 = dot(p, p);
        return u.stage.y * (tint * exp(-pow(abs(x), 4.0)) * smoothstep(-0.02, 0.02, q.x) * 0.030 / w
                            + u.white.rgb * ((0.9 + 2.6 * u.turn.y) * exp(-r2 / 0.0016) + (0.20 + 0.9 * u.turn.y) * exp(-r2 / 0.014)));
    }

    // 三道彩虹：遠處落後一點（光柱微微彎曲），轉過的地方留下拖尾。
    inline float3 prism_blades(float2 p, float pixel, constant GPUAudio &audio, constant PrismU &u, constant PrismRay *rays) {
        float spin = u.sweep.x, r0 = length(p);
        float lag = clamp(spin * 0.030 * r0, -0.9, 0.9), c0 = cos(lag), s0 = sin(lag);
        float2 q = prism_sector(float2(c0 * p.x - s0 * p.y, s0 * p.x + c0 * p.y), u);
        // 虛焦點在玻璃中心：離開那一面時已經散開。
        float2 f = q + float2(0.02, 0);
        float s = max(0.0, length(f) - 0.25), half_angle = u.turn.z, angle = atan2(f.y, f.x), at = angle / half_angle;
        float t = 0.5 - 0.5 * at, level = prism_ray(rays, saturate(t)).data.x;
        float edge = 1.0 - smoothstep(0.90, 1.06, abs(at));
        float behind = -angle * sign(spin) - half_angle * 0.9, tail = behind > 0 ? 0.42 * exp(-behind / max(0.02, abs(spin) * 0.013)) * smoothstep(1.0, 6.0, abs(spin)) : 0.0;
        float lines = PRISM_RAYS * 2.0, comb = abs(fract(saturate(t) * lines) - 0.5), pitch = length(f) * 2.0 * half_angle / lines;
        float ridge = exp(-comb * comb / 0.060);
        float structure = mix(1.0, 0.38 + 0.90 * ridge, smoothstep(1.5, 5.0, pitch / pixel) * (1.0 - 0.7 * smoothstep(2.0, 11.0, abs(spin))));
        float dust = 0.70 + 0.60 * vnoise(float2(s * 6.0 - u.drive.w * 2.4, t * 26.0 + round((atan2(p.y, p.x) - u.stage.z) / (TAU / 3.0)) * 41.0));
        dust *= 0.74 + 0.52 * vnoise(float2(s * 2.0 - u.drive.w * 0.4, t * 190.0));
        float glow = (0.55 + 1.9 * level) * structure * dust * max(edge, tail) / (0.42 + 0.80 * s);
        // 爆點的波前先衝出去，之後每一下大鼓照樣沿著彩虹往外跑。
        float wave = 0;
        float d = s - audio.drop.x * 4.6;
        wave += 1.6 * audio.drop.y * (d > 0 ? exp(-d * d / 0.0009) : exp(d / 0.24)) * exp(-audio.drop.x / 0.5);
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0 || k.x > 0.6) continue;
            float e = s - k.x * 3.4;
            wave += pow(k.y, 1.6) * (1.0 - k.x / 0.6) * (e > 0 ? exp(-e * e / 0.0003) : 0.55 * exp(e / 0.12)) * audio.clock.w;
        }
        glow += wave * max(edge, 0.5 * tail) * 0.85;
        // 光還沒走到的地方是暗的；收尾時由外往內收回玻璃裡。
        glow *= smoothstep(0.0, 0.10, audio.drop.x * 4.6 + 0.24 - s) * (1.0 - smoothstep(2.2, 4.0, s + 4.0 * (1.0 - smoothstep(0.0, 0.8, u.stage.y))));
        float3 hue = prism_hue(prism_ray(rays, saturate(t)).color.rgb, t, u);
        return mix(hue, u.white.rgb, saturate(0.55 * exp(-s / 0.09) + 0.20 * wave)) * glow * u.stage.y * 0.80;
    }

    // 桌面：彩虹掃過時整片地上都是跳動的焦散光斑。q 是離稜鏡的橫向距離，depth 0（靠牆）…1（下緣）。
    inline float3 prism_sparkle(float2 p, float drop, constant GPUAudio &audio, constant PrismU &u, constant PrismRay *rays) {
        float depth = drop / 0.24;
        if (depth < 0 || depth > 1) return 0;
        float2 g = float2(p.x * 15.0 / (0.75 + 0.5 * depth), depth * 5.0), cell = floor(g), local = fract(g) - 0.5;
        float2 rnd = hash22(cell + floor(u.sweep.y * 71.0));
        float2 off = (local - (rnd - 0.5) * 0.7) * float2(1.0, 1.5);
        float beat = 0.5 + 0.5 * sin(u.stage.z * 3.0 + rnd.x * TAU + p.x * 2.5), twinkle = pow(beat, 4.0);
        float d2 = dot(off, off), star = exp(-d2 / 0.010) + 0.55 * exp(-abs(off.x) / 0.22 - abs(off.y) / 0.035);
        float t = fract(p.x * 0.32 + rnd.y * 0.35 + u.stage.z * 0.16);
        float3 hue = prism_hue(prism_ray(rays, t).color.rgb, t, u);
        return mix(hue, u.white.rgb, 0.35 * twinkle) * star * twinkle * 4.2 * u.stage.y * (1 - depth) * smoothstep(0.0, 0.2, depth);
    }
    """
}
