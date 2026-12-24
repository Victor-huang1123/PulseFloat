import PulseFloatCore
import simd

/// 爆點：躍遷。張力讓視野拉長、出口縮成一顆星，光都聚到那裡；節奏回來時那顆星迎面炸開，
/// 速度衝到平常的好幾倍，面板連成長長的光軌，截面變成圓、六角或星形，再平順地減速回來。
/// 除了張力的低通以外全部是 `beat.drop.age` 的函數，2.4 秒一定演完。
struct TunnelDrop {
    /// 張力的低通 0...1。
    private(set) var hush: Float = 0
    private var held: Float = 0
    private(set) var pulse = BeatPulse()

    var isActive: Bool { pulse.strength > 0 }
    /// 要用會變形的那一組著色器（`…_warp`）；平常的畫面與成本完全不變。
    var isStaged: Bool { isActive || hush > 0 }

    mutating func update(beat: BeatField) {
        if beat.dropHit != nil {
            held = hush
            hush = 0
        }
        hush = approach(hush, beat.tension, dt: beat.dt, attack: 0.30, release: 0.50, snap: 4e-3)
        pulse = beat.drop
        if !isActive { held = 0 }
    }

    /// 躍遷的程度 0...1：0.11 秒衝到頂，之後長長地減速。
    var warp: Float {
        guard isActive else { return 0 }
        return pulse.strength * smooth(-0.07, 0.11, pulse.age) * (1 - smooth(0.62, 2.15, pulse.age))
    }

    /// 截面變形 0...1。
    var morph: Float {
        guard isActive else { return 0 }
        return smooth(0.5, 0.8, pulse.strength + 0.3) * smooth(0.04, 0.40, pulse.age) * (1 - smooth(1.15, 2.0, pulse.age))
    }

    /// 還沒放完的張力：爆點之後 0.1 秒內彈開。
    var tension: Float { max(hush, isActive ? held * (1 - smooth(0, 0.12, pulse.age)) : 0) }

    /// 視野的倍率：張力拉長，躍遷時再張開一次。
    var stretch: Float { 1 + 1.15 * tension + 0.55 * warp }

    /// 炸開的光衝到哪個深度；沒有時為負值。
    var front: Float { isActive && pulse.age < 0.5 ? TunnelMotion.exit * exp(-pulse.age / 0.085) : -1 }
    var flash: Float { isActive ? pulse.strength * exp(-pulse.age / 0.16) : 0 }

    /// 截面：角數、外半徑、內半徑、每單位深度的扭轉。依種子輪流是圓、六角、星形。
    var form: SIMD4<Float> {
        let turn: Float = pulse.seed < 0.5 ? 1 : -1
        return switch Int(pulse.seed * 9) % 3 {
        case 0: SIMD4(6, 1.62, 1.403, 0.07 * turn)
        case 1: SIMD4(5, 2.05, 1.02, 0.10 * turn)
        default: SIMD4(32, 1.5, 1.4928, 0.05 * turn)
        }
    }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}

/// 躍遷專用的 MSL，插在 `TunnelShaders` 的結構之後。
enum TunnelDropShader {
    static let source = """
    // 截面變形：依方向縮放，讓目標形狀的牆落在圓角矩形的牆上，後面的面板與光照照舊計算。
    inline float2 morphed(constant TunnelUniforms &u, float2 q, float z) {
        float m = u.warp.z;
        if (m <= 0) return q;
        float spin = u.form.w * z * m, c = cos(spin), s = sin(spin);
        q = float2(c * q.x - s * q.y, s * q.x + c * q.y);
        float r = length(q);
        if (r < 1e-4) return q;
        float2 dir = q / r, box = abs(dir) / u.shape.xy;
        float frame = pow(pow(box.x, 5.0) + pow(box.y, 5.0), -0.2);
        float half_side = PI / u.form.x, angle = atan2(dir.x, -dir.y) + TAU, a = abs(fmod(angle + half_side, 2 * half_side) - half_side);
        float wall = u.form.y * u.form.z * sin(half_side) / (u.form.z * sin(half_side - a) + u.form.y * sin(a));
        return q * mix(1.0, frame / wall, m);
    }

    // 離中心越遠越偏紅的都卜勒色帶：冰藍 → 藍 → 紫 → 洋紅 → 琥珀，再與配色混合。
    inline float3 warp_shift(constant TunnelUniforms &u, constant GPUAudio &audio, float t) {
        t = saturate(t);
        float3 c = mix(float3(0.52, 0.86, 1.0), float3(0.22, 0.46, 1.0), smoothstep(0.0, 0.24, t));
        c = mix(c, float3(0.56, 0.24, 1.0), smoothstep(0.24, 0.50, t));
        c = mix(c, float3(1.0, 0.20, 0.62), smoothstep(0.50, 0.76, t));
        c = mix(c, float3(1.0, 0.56, 0.20), smoothstep(0.76, 1.0, t));
        return mix(palette3(audio.color, 1 - t), c, u.stage.w);
    }

    // 盡頭的一顆星：張力時收成一點與一道橫向的光芒，爆開時迎面放大。
    inline float3 warp_star(float2 off, constant TunnelUniforms &u, constant GPUAudio &audio) {
        float r = length(off), small = 0.050 + 0.040 * audio.bands.x, grow = 1 - u.stage.z;
        float gather = 1.9 * exp(-r / small) + 0.80 * exp(-abs(off.y) / 0.020 - abs(off.x) / (0.42 + 0.30 * audio.bands.x)) + 0.34 * exp(-r / 0.30);
        float swell = exp(-r * r / max(0.05, 0.60 * grow * grow));
        return mix(u.portal.rgb, float3(1), 0.45) * (gather * u.warp.y * (0.4 + 0.6 * u.warp.y) + swell * u.stage.z * 0.9);
    }

    // 空中的星芒：每個角度格一顆星，沿著 1/r 的深度拉成長線；近處（外圈）偏紅、遠處偏紫。
    inline float3 warp_stars(float2 p, constant TunnelUniforms &u, constant GPUAudio &audio) {
        float warp = u.warp.x;
        if (warp <= 0) return 0;
        float2 c = p - path_at(u, u.depth.y) / u.depth.y;
        float r = max(length(c), 1e-3), turn = atan2(c.y, c.x) / TAU + 0.5;
        float3 sum = 0;
        for (int layer = 0; layer < 2; layer++) {
            float count = 58 + 52 * layer, at = turn * count, id = floor(at);
            float3 rnd = hash31(id + layer * 191.0 + 7.0 + floor(audio.drop.w * 97.0));
            float z = mix(0.24, 0.95, rnd.x) / r;
            float along = fract((z + u.warp.w * (1 + step(0.6, rnd.y))) / 8.0 + rnd.z) * 8.0;
            float reach = 0.10 + 3.6 * warp * warp;
            float body = smoothstep(0.0, 0.12, along) * exp(-along / reach) * smoothstep(7.0, 2.0, z);
            float off = (at - id - 0.5) / count * TAU * r, wide = u.light.z * (0.70 + 0.70 * saturate(1.2 / z)) * max(1.0, audio.view.z * 0.7);
            float line = exp(-off * off / (wide * wide)) * body * step(hash11(id * 3.3 + layer), 0.72);
            // 頭是亮的，尾巴往紅移。
            sum += mix(warp_shift(u, audio, 0.10 + 0.46 * r + 0.08 * along), float3(1), 0.40 * exp(-along * 2.2)) * line * (1.7 - 0.5 * layer);
        }
        // 沒有色相的配色靠明暗分層，光線要收一點。
        sum *= mix(0.55, 1.0, saturate(u.stage.w * 1.5));
        return sum * smoothstep(0.0, 0.5, warp) * smoothstep(0.06, 0.45, r);
    }

    // 變形截面的骨架：一圈圈迎面衝來的光框，以及沿著稜角往前延伸的線。形狀由它們說清楚。
    inline float2 warp_frame(constant TunnelUniforms &u, float2 q, float z, float foot) {
        float along = fract((z + u.warp.w) / 4.0) * 4.0, blur = 0.05 + 0.02 * z + u.stage.y * 0.35;
        float near = min(along, 4.0 - along), hoop = exp(-near * near / (blur * blur)) + 0.16 * exp(-along / 0.8);
        float half_side = PI / u.form.x, angle = atan2(q.x, -q.y) + TAU, a = abs(fmod(angle + half_side, 2 * half_side) - half_side);
        float corner = u.form.x > 12 ? 0.0 : exp(-a * 1.6 / max(0.035, foot * 1.5)) + 0.25 * exp(-a / 0.12);
        return float2(hoop, corner);
    }

    // 牆上的光軌：頻道再細分，每一條是一段拖得很長的光。
    inline float warp_tracks(constant TunnelUniforms &u, float s, float side, float z, float foot) {
        float at = s * float(LANES) * 5.0, id = floor(at), f = abs(at - id - 0.5) / (float(LANES) * 5.0);
        float2 rnd = hash22(float2(id, side * 17.0 + 3.0));
        float along = fract((z + u.warp.w) / 16.0 + rnd.x) * 16.0;
        float line = saturate(0.5 + (0.0016 + 0.0016 * rnd.y - f) / max(foot, 1e-4));
        return line * smoothstep(0.0, 0.5, along) * exp(-along / 5.0) * step(rnd.y, 0.45);
    }
    """
}
