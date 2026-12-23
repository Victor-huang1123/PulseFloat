import PulseFloatCore
import simd

/// 爆點的大場面。張力像 DJ 的手按上唱片：轉盤拖慢、往回搓，燈光收到唱片中央；爆點那一刻放手，
/// 唱片暴衝，音溝裡的光一圈圈飛離盤面、掃過整座唱機，指針打到底、真空管全開，再一起回到平常的轉速。
/// 除了平滑後的張力，全部是爆點經過時間的純函數。
struct VinylDrop {
    /// 手按得多緊 0...1；爆點那一幀歸零。
    private(set) var hold: Float = 0
    /// 暴衝的程度 0...1（爆點之後的包絡）。
    private(set) var rush: Float = 0
    /// 指針被打到底的程度 0...1。
    private(set) var pin: Float = 0
    /// 比平常多轉的倍數。
    private static let surge: Float = 6

    var isAtRest: Bool { hold == 0 && rush == 0 }

    mutating func update(beat: BeatField) {
        if beat.dropHit != nil { hold = 0 }
        hold = approach(hold, beat.tension, dt: beat.dt, attack: 0.18, release: 0.40)
        let drop = beat.drop
        rush = 0
        pin = 0
        guard drop.strength > 0 else { return }
        // 前 0.35 秒全速，再平滑煞回平常的轉速。
        rush = drop.strength * (1 - Self.smooth(drop.age, 0.35, 2.05))
        pin = drop.strength * (1 - Self.smooth(drop.age, 0.55, 1.05))
    }

    /// 手按著時的轉速：先拖慢，按緊之後慢慢來回搓、整體往回帶一點。
    func grip(_ full: Float, beat: BeatField) -> Float {
        let rub = 0.55 * beat.wave(7.5) - 0.28
        return full * (1 - hold * (1 - Self.smooth(hold, 0.5, 1) * rub))
    }

    /// 這一刻多出來的轉速。
    func extra(_ speed: Float) -> Float { speed * rush * Self.surge }

    static func smooth(_ x: Float, _ a: Float, _ b: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 接在 `VUniforms` 與 `v_tone` 之後。
    static let source = """
    // 飛離盤面的光環 j：半徑、高度、強度與傾斜。前六圈在爆點一口氣射出，之後每一下大鼓再補一圈。
    struct VHalo { float radius, height, power, tone, age; float2 tilt; };
    inline VHalo v_halo(int j, constant GPUAudio &audio) {
        VHalo h;
        float time = audio.drop.x, seed = audio.drop.w, born;
        h.power = audio.drop.y;
        if (j < 6) {
            born = (0.075 + 0.010 * float(j)) * float(j) - 0.017;
            h.tone = fract(float(j) / 5.01 + (seed > 0.5 ? 0.0 : 0.5));
        } else {
            float4 k = audio.kicks[j - 6];
            born = time - k.x;
            h.power *= born > 0.20 ? k.y * k.y * 0.85 : 0.0;
            h.tone = k.w;
        }
        h.age = time - born;
        float t = max(h.age, 0.0);
        h.radius = V_LABEL_R + 1.0 + 360.0 * (1.0 - exp(-2.0 * t));
        h.height = V_DISC.y + 78.0 * t * t / (0.18 + t);
        float a = (seed + float(j) * 0.382) * TAU;
        h.tilt = float2(cos(a), sin(a)) * 0.15 * smoothstep(0.05, 0.5, t);
        h.power *= step(0.0, h.age) * smoothstep(1.05, 0.25, t) * smoothstep(2.25, 1.5, time);
        return h;
    }

    // 光環與它後面拖著的一片發光音溝（像一張光做的唱片）。回傳 sRGB 的光。
    float3 v_halos(float2 at, constant VUniforms &u, constant GPUAudio &audio) {
        VRay ray = v_ray(at, u.view);
        float foot = u.view.w / u.view.z;
        float3 sum = 0;
        for (int j = 0; j < 12; j++) {
            VHalo h = v_halo(j, audio);
            if (h.power <= 0.01) continue;
            float2 o = ray.o.xz - V_DISC.xz;
            float t = (h.height - ray.o.y + dot(h.tilt, o)) / (ray.d.y - dot(h.tilt, ray.d.xz));
            float2 q = o + ray.d.xz * t;
            float r = length(q), d = r - h.radius;
            if (d > 40.0 || r < V_LABEL_R * 0.8) continue;
            float w = 1.5 + 2.6 * h.age + foot * 0.6;
            float rim = exp(-d * d / (w * w)) + 0.30 * exp(-abs(d) / (w * 4.0));
            float groove = 0.35 + 0.65 * pow(vnoise(float2(r * 0.55 - h.age * 26.0, float(j) * 9.0)), 2.0) * 2.0;
            float veil = d < 0 ? exp(d / (20.0 + 40.0 * h.age)) * groove * 0.62 : 0.0;
            // 兩道對稱的反光跟著轉速掃過去，看得出光環在自轉。
            float sweep = 0.5 + 0.5 * cos(2.0 * (atan2(q.y, q.x) - h.age * 9.0 - h.tone * 6.0));
            float3 tone = toSRGB(v_tone(u, h.tone));
            // 中性配色沒有色相，同樣的亮度會洗成一片白：壓低一些。
            tone *= 0.55 + 0.45 * saturate(3.0 * (max(tone.r, max(tone.g, tone.b)) - min(tone.r, min(tone.g, tone.b))));
            float energy = 0.65 + 0.75 * v_band(u, h.tone);
            sum += tone * h.power * energy * (rim * (0.95 + 1.0 * sweep * sweep) + veil * (0.30 + 1.0 * sweep * sweep * sweep));
        }
        return sum * (0.65 + 0.35 * audio.clock.w);
    }

    // 光環經過時照亮的東西（線性）：地板與音溝都用同一圈光。r 是離唱片中心的水平距離。
    float3 v_wash(float r, float reach, constant VUniforms &u, constant GPUAudio &audio) {
        float3 sum = 0;
        for (int j = 0; j < 12; j++) {
            VHalo h = v_halo(j, audio);
            if (h.power <= 0.01) continue;
            float d = (r - h.radius) / (reach + 0.12 * h.radius);
            sum += v_tone(u, h.tone) * h.power * exp(-d * d);
        }
        return sum * min(1.3, audio.clock.w);
    }

    // 爆點時舞台燈暗下來，只剩光環掃過的地方發亮。
    inline float v_house(constant VUniforms &u) { return 1.0 - 0.66 * min(1.0, u.drop.z); }

    // 盤面上的光：張力時沿著音溝往圓標收，爆點後整片音溝發亮、帶著旋轉的光尾。
    float3 v_charge(float2 q, float r, float groove, float lines, constant VUniforms &u, constant GPUAudio &audio) {
        float hold = u.drop.x, rush = u.drop.z;
        float across = saturate((r - V_LABEL_R) / (V_GROOVE_OUT - V_LABEL_R));
        float3 c = 0;
        if (hold > 0) {
            float ring = pow(0.5 + 0.5 * cos(r * 0.33 + audio.clock.x * 5.0), 12.0);
            c += v_tone(u, 0.15 + across) * groove * hold * hold * (0.03 + 0.55 * ring * exp(-across * 2.2)) * (0.5 + lines);
            c += v_tone(u, 0.0) * hold * hold * 1.5 * exp(-pow((r - V_LABEL_R - 1.0) / 2.4, 2.0));
        }
        if (rush > 0) {
            float a = atan2(q.y, q.x), swirl = fract((a - audio.drop.x * 15.0 + across * 2.4) / TAU * 3.0);
            float tail = (0.55 * pow(swirl, 3.0) + 2.6 * pow(swirl, 26.0)) * smoothstep(1.0, 0.975, swirl);
            float etched = lines * lines * lines;
            c += v_tone(u, 1.0 - across) * groove * rush * (0.06 + 1.5 * etched) * (0.03 + 1.2 * tail) * (0.5 + 0.8 * v_band(u, 1.0 - across));
        }
        return c;
    }
    """
}
