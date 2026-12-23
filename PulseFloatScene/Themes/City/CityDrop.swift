import simd

/// 爆點：跨年倒數的那一刻。張力讓整座城市一區一區熄燈，只留下地標的皇冠；節奏回來時地標由下往上逐節噴發、
/// 河岸的彗尾扇由中央往兩側一波波升空、幾朵巨大的金柳蓋住天空，燈光同時掃過全城。
/// 除了熄燈的低通以外全部由 `beat.drop.age` 解析計算，2.4 秒一定演完。
struct CityDrop {
    /// 燈光從地標掃到最遠那棟樓的秒數。
    static let sweep: Float = 0.42
    /// 地標由下往上噴發的秒數。
    static let climb: Float = 0.34

    /// 現在有多暗 0...1（張力的低通）。
    private(set) var dark: Float = 0
    /// 爆點那一刻有多暗：燈光掃過之後才亮回來。
    private(set) var held: Float = 0
    private(set) var pulse = BeatPulse()

    var isActive: Bool { pulse.strength > 0 }
    /// 要用會熄燈、亮燈的那一組著色器（`…_staged`）。
    var isStaged: Bool { isActive || dark > 0 }
    /// 開場的兩秒半裡，平常的升空先讓位給大場面，尾聲再補上，落地時天空才不會是空的。
    var holdsLaunches: Bool { dark > 0.12 || (isActive && pulse.age < 1.15) }

    mutating func update(beat: BeatField) {
        if beat.dropHit != nil {
            held = dark
            dark = 0
        }
        dark = approach(dark, beat.tension, dt: beat.dt, attack: 0.30, release: 0.55, snap: 2e-3)
        pulse = beat.drop
        if !isActive { held = 0 }
    }

    /// 金柳：中心 x、y、半徑、開花的秒數（設計點）。
    func willow(_ index: Int, size: SIMD2<Float>, amount: Float) -> SIMD4<Float> {
        let places: [SIMD3<Float>] = Self.places
        let place = places[index % places.count], turn = pulse.seed * 6.283 + Float(index) * 2.1
        // 輪流由左、由右先開；左右的位置也略有不同。
        let order = pulse.seed < 0.5 ? index : places.count - 1 - index
        let radius = min(64, size.x * 0.165) * place.z * (0.80 + 0.20 * min(1.3, amount))
        return SIMD4(size.x * (place.x + 0.018 * sin(turn)), max(size.y * (place.y + 0.02 * cos(turn)), radius * 0.62), radius, 0.36 + 0.13 * Float(order))
    }
    static let willowCount = 3
    private static let places = [SIMD3<Float>(0.165, 0.30, 1.0), SIMD3(0.395, 0.24, 0.82), SIMD3(0.850, 0.27, 0.96)]

    /// 河岸的發射點數與間距：特別寬的視窗拉開間距，數量才有上限。
    static func mortars(width: Float) -> (count: Int, gap: Float) {
        let count = min(21, max(3, Int(width / 23)))
        return (count, width * 0.94 / Float(count))
    }
}

/// 與 MSL 的 `CityDropCall` 逐位元相同。
struct CityDropCall: BitwiseCopyable {
    /// 種類（0 地標、1 河岸、2 金柳）、火花數、每條光跡的點數、強度。
    var call: SIMD4<Float>
    /// 地標與河岸：發射點數、間距；金柳：中心與半徑、開花秒數。
    var place: SIMD4<Float>
    var first: SIMD4<Float>, second: SIMD4<Float>, third: SIMD4<Float>
}

/// 爆點專用的火花與燈光（接在 `CityFireworkShader` 後面，共用光跡的畫法）。
enum CityDropShader {
    /// 熄燈與亮燈：大樓、河岸、水面共用。
    static let lights = """
    constant float DROP_SWEEP = \(CityDrop.sweep), DROP_CLIMB = \(CityDrop.climb);

    // 這個位置熄燈的程度 0…1：最遠的街區先暗，最後才輪到地標腳下。
    inline float city_dark(constant CityView &view, float x, float seed) {
        float r = saturate(abs(x - view.calm.z) / view.calm.w), from = 0.74 * (1 - r) + 0.10 * seed;
        float dark = smoothstep(from, from + 0.16, view.calm.x);
        if (view.drop.y > 0) {
            float passed = smoothstep(0.0, 0.05, view.drop.x - r * DROP_SWEEP);
            dark = max(dark, smoothstep(from, from + 0.16, view.calm.y) * (1 - passed));
        }
        return dark;
    }

    // 燈光掃過之後整棟樓全亮，再慢慢退回平常；row 是樓層 0…1，由下往上亮。
    inline float city_lift(constant CityView &view, float x, float row) {
        if (view.drop.y <= 0) return 0;
        float r = saturate(abs(x - view.calm.z) / view.calm.w), t = view.drop.x + 0.03 - r * DROP_SWEEP - row * 0.10;
        return view.drop.y * smoothstep(0.0, 0.03, t) * (0.62 * exp(-max(t, 0.0) / 0.16) + 0.55 * (1 - smoothstep(0.5, 1.7, t)));
    }
    """

    static let sparks = """
    struct CityDropCall { float4 call, place, first, second, third; };

    // 有阻力的拋物線：v 是阻力把它停下來之前走的總距離。
    inline float2 flight(float2 v, float drag, float fall, float t) {
        float travel = 1 - exp(-drag * t);
        return v * travel + float2(0, fall * (t - travel / drag));
    }

    vertex SparkOut city_drop_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityDropCall &b [[buffer(0)]],
                                     constant CityView &view [[buffer(1)]]) {
        int group = int(b.call.x);
        float i = float(iid), n = b.call.y, step = float(vid / 2) / max(1.0, b.call.z - 1), seed = view.drop.w, now = view.drop.x + 0.035;
        float3 rnd = hash31(i * 1.71 + seed * 533.0 + float(group) * 97.0);
        float amount = 0.80 + 0.20 * min(view.water.w, 1.4), ground = view.water.x;
        float2 from, v;
        float born, life, drag, fall, trail, width, light, front;
        float3 color;
        if (group == 0) {
            // 地標：十一層平台，每層左右各八道噴流；噴流隨時間擺動，像整座塔在搧動羽翼。
            float tiers = 11, rays = 8, tier = fmod(i, tiers), side = fmod(floor(i / tiers), 2.0) * 2 - 1, ray = fmod(floor(i / (tiers * 2)), rays);
            float shot = floor(i / (tiers * 2 * rays)), shots = max(1.0, n / (tiers * 2 * rays));
            float up = tier / (tiers - 1), wave = seed < 0.5 ? 1.0 : -1.0;
            born = up * DROP_CLIMB + (shot + 0.35 * rnd.x) / shots * (1.10 - 0.25 * up);
            float swing = 0.20 * sin((born - up * 0.45 * wave) * 5.5);
            float angle = mix(0.10, 0.62, up) + (ray / (rays - 1) - 0.42) * mix(0.62, 0.95, up) + swing;
            float reach = b.place.z * (1.0 - 0.42 * pow(abs(up - 0.42) / 0.58, 1.6)) * (0.70 + 0.30 * cos((ray / (rays - 1) - 0.42) * 2.6)) * (0.94 + 0.06 * rnd.z);
            from = float2(view.calm.z + side * mix(7.0, 2.6, up), ground - b.place.y * mix(0.17, 0.90, up));
            v = float2(side * cos(angle), -sin(angle)) * reach * amount;
            life = 0.70 + 0.22 * rnd.z; drag = 3.6; fall = 26; trail = 0.27; width = 0.42; front = 0.5;
            float mixer = fract(seed * 7.0);
            float3 paint = mixer < 0.34 ? b.first.rgb : mixer < 0.67 ? (fmod(tier, 2.0) < 1 ? b.first.rgb : b.second.rgb) : mix(b.first.rgb, b.third.rgb, up);
            color = mix(b.first.rgb, paint, 0.85);
            light = 1.15;
        } else if (group == 1) {
            // 河岸：每個發射點一把彗尾扇，由地標腳下往兩側傳開；兩輪齊射，第二輪向外傾。
            float count = b.place.x, gap = b.place.y, comets = 5, grains = 6;
            float grain = fmod(i, grains), comet = fmod(floor(i / grains), comets), slot = fmod(floor(i / (grains * comets)), count);
            float salvo = floor(i / (grains * comets * count));
            float x = view.frame.x * 0.5 + (slot - (count - 1) * 0.5) * gap, lean = x - view.calm.z, r = saturate(abs(lean) / view.calm.w);
            float tall = 0.86 + 0.24 * hash11(slot * 3.7 + salvo * 11 + seed * 61);
            float k = comet / (comets - 1) * 2 - 1, angle = k * 0.52 + (salvo > 0 ? sign(lean) * 0.34 : 0.0);
            from = float2(x, ground - 2);
            v = float2(sin(angle), -cos(angle)) * b.place.z * amount * tall * (1 - 0.12 * k * k);
            born = 0.05 + r * 0.46 + salvo * 0.52 + 0.015 * abs(k);
            life = 1.05; drag = 2.9; fall = 24; trail = 0.40; width = 0.80; front = 0.9;
            color = fmod(slot + salvo, 3.0) < 1 ? b.first.rgb : fmod(slot + salvo, 3.0) < 2 ? b.second.rgb : b.third.rgb;
            light = 1.9;
            if (grain > 0) {
                // 彗尾沿路抖落的金粉。
                float drop = (grain - 1 + rnd.x) * 0.085;
                from += flight(v, drag, fall, drop);
                v = v * 0.10 + (rnd.yz - 0.5) * 9;
                born += drop; life = 0.60; trail = 0.10; width = 0.46; light = 1.2;
                color = mix(color, view.warm.rgb, 0.5);
            }
        } else {
            // 金柳：開得比平常大一倍，長長的枝條一路垂到水面。
            float z = 1 - 2 * (i + 0.5) / n, phi = i * 2.399963 + seed * TAU, r = sqrt(max(0.0, 1 - z * z));
            from = b.place.xy;
            v = float2(r * cos(phi), r * sin(phi) * 0.86 - 0.14) * b.place.z * (0.80 + 0.20 * rnd.x);
            born = b.place.w; life = 1.98 - b.place.w * 0.25; life *= 0.80 + 0.20 * rnd.y;
            drag = 3.4; fall = 33; trail = 0.62; width = 0.44; front = 0.30;
            color = b.first.rgb;
            light = 1.15;
        }
        float age = now - born, q = saturate(age / life);
        float t = max(0.0, age - step * trail);
        float2 at = from + flight(v, drag, fall, t), ahead = from + flight(v, drag, fall, t + 0.012);
        light *= age <= 0 ? 0.0 : pow(1 - q, group == 2 ? 0.75 : 1.1) * pow(1 - step, group == 1 ? 1.7 : 1.3);
        if (group == 2) {
            // 球殼中心壓暗，剛開的花是一圈往外衝的光環而不是一團亮餅。
            float reach = b.place.z * (1 - exp(-drag * max(age, 0.0)));
            light *= mix(0.16, 1.0, smoothstep(0.25, 0.95, distance(at, from) / max(reach, 0.5)));
        }
        // 尾聲各自閃爍，像還在燒的金屬屑。
        float strobe = hash21(float2(i, floor(age * 20.0 + rnd.y * 7.0)));
        light *= mix(1.0, strobe > 0.5 ? 1.8 : 0.25, smoothstep(0.45, 0.85, q) * 0.8);
        if (group == 1) {
            // 彗星：頭是圓的，尾巴收細。
            light *= step <= 0 ? 0.35 : 1.0;
            width *= 1 - 0.55 * step;
        }
        light *= (1 + 0.9 * exp(-max(age, 0.0) / 0.09)) * view.drop.y * (0.65 + 0.35 * min(view.water.w, 1.4));
        // 全部在落地之前熄滅。
        light *= 1 - smoothstep(2.05, 2.36, view.drop.x);
        // 頭是熾熱的淡金，往尾端與尾聲退成橘紅的餘燼。
        float hot = (1 - smoothstep(0.0, 0.45, step)) * (1 - smoothstep(0.25, 0.8, q)), cold = smoothstep(0.35, 1.1, q + 0.45 * step);
        color = pow(color, 1.2);
        if (group != 1) color = mix(color, color * float3(1.0, 0.72, 0.48), cold * (1 - 0.6 * view.body.a));
        color = mix(color, mix(color, float3(1.0, 0.95, 0.82), group == 1 ? 0.40 : 0.50), hot);
        SparkOut out = spark_ribbon(at, ahead, color, light, width, vid, view);
        out.front = front;
        return out;
    }

    // alpha 帶著「有多少在大樓前面」：合成時河岸的彗尾才不會被樓擋住。
    fragment float4 city_drop_fragment(SparkOut in [[stage_in]]) {
        float d = in.across / in.color.a;
        float3 c = in.color.rgb * exp(-0.5 * d * d);
        return float4(c, max(c.r, max(c.g, c.b)) * in.front);
    }
    """
}
