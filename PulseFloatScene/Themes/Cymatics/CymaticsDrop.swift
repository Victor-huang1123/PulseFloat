import PulseFloatCore
import simd

/// 爆點的大場面：張力讓沙子往中央爬成一堆、板面暗下來；爆點那一擊把所有沙子拋上半空，
/// 停在下一個圖形的立體駐波上（節線是一道道收口，腹點鼓成泡），再像雨一樣落進新的圖形。
///
/// 只改變「畫在哪裡」：沙粒的模擬照常往新圖形排，落地時兩者重合，所以一定會無縫接回。
struct CymaticsDrop {
    /// 平滑後的張力 0...1；爆點那一幀交給 `charge` 之後歸零。
    private(set) var gather: Float = 0
    /// 爆點那一刻沙堆收得多緊。
    private(set) var charge: Float = 0
    private var beat = BeatField()

    var isAtRest: Bool { gather == 0 }
    /// 張力或爆點正在演。
    var isStaging: Bool { gather > 0 || beat.drop.strength > 0 }
    /// 與 MSL 的 `Cymatics.drop`、`stage` 相同。
    var uniforms: (SIMD4<Float>, SIMD4<Float>) {
        (SIMD4(gather, beat.drop.strength > 0 ? beat.drop.age + 0.017 : 10, beat.drop.strength, beat.drop.seed), SIMD4(charge, beat.kick, 0, 0))
    }

    mutating func update(beat: BeatField) {
        self.beat = beat
        if beat.dropHit != nil {
            charge = max(0.35, gather)
            gather = 0
        }
        gather = approach(gather, beat.tension, dt: beat.dt, attack: 0.25, release: 0.45, snap: 4e-3)
    }

    /// 接在振幅場與沙粒的共用函式之後。
    static let source = """

    // MARK: 爆點
    inline float2 rotate2_(float2 p, float a) { float s = sin(a), c = cos(a); return float2(p.x * c - p.y * s, p.x * s + p.y * c); }
    struct Staged { float3 at; float3 normal; float form; float air; float shine; float2 dye; };   // form：normal 的比重；dye 是取色用的板面位置

    inline float show_arrive(uint id, float2 home_) { return 1.62 + 0.40 * dice(id, 71u).x + 0.05 * saturate(length(home_)); }
    // 立體駐波還在空中的程度 0…1（給板面的光與影子用）。
    inline float show_aloft(constant Cymatics &u) { return u.drop.z * smoothstep(0.10, 0.40, u.drop.y) * (1.0 - smoothstep(1.25, 1.95, u.drop.y)); }

    // 張力：整個圖形往中央收，最後堆成一座小沙丘。
    inline float3 creep(uint id, float3 at, float k, thread float3 &normal, thread float &form) {
        float4 own = dice(id, 67u);
        float c = smoothstep(0.0, 1.0, saturate(k * 1.5 - 0.5 * own.x)), m = smoothstep(0.35, 1.0, c);
        float a = own.y * TAU, r = pow(own.z, 0.62) * (1.0 + 0.25 * own.w * own.w * own.w);
        float2 mound = float2(cos(a) * 0.46, sin(a) * 0.34) * r;
        // 沙丘：圓頂、安息角的斜坡，坡腳慢慢攤平。
        float height = 0.26 * exp(-r * r * 3.4), slope = 2.0 * 3.4 * r * height / 0.40;
        normal = normalize(float3(cos(a) * slope, sin(a) * slope, 0.8));
        form = m;
        float2 p = mix(at.xy * (1.0 - 0.50 * c), mound, m);
        return float3(p, at.z * (1.0 - 0.5 * m) + m * height);
    }

    // 沙粒停在半空的立體駐波：上面一張網跟著新圖形起伏，波峰與波谷慢慢對調、節線不動；
    // 下面一層是它的倒影。沿著橫線與縱線排列、由遠到近畫，曲面才讀得出來。
    inline Staged sculpture(uint id, constant Cymatics &u, texture2d<float> field) {
        float aspect = u.view.w, time = u.drop.y;
        float4 own = dice(id, 61u);
        float2 p = home(id, aspect);
        float order = float(id) / u.life.z;
        bool mirror = order < 0.22;
        float along = mirror ? order / 0.22 : (order - 0.22) / 0.78, rows = mirror ? 11.0 : 19.0, columns = floor(aspect * 17.0);
        if (!mirror && own.x < 0.26) {
            p.x = ((floor(own.y * columns) + 0.5) / columns - 0.5) * (aspect - 0.06) + (own.z - 0.5) * 0.010;
        } else {
            // 三成的沙沒有排進線裡，散在線與線之間：看起來是沙織成的，不是畫出來的格線。
            float loose = own.w < 0.30 ? 0.94 / rows : 0.010;
            p.y = (0.5 - (floor(along * rows) + 0.5) / rows) * 0.94 + (own.y - 0.5) * loose;
        }
        float3 f = field.sample(linearClamp, plate_uv(p, aspect), level(0)).xyz;
        float swing = 0.06 + 0.94 * cos((time - 0.42) * 5.2);
        float amp = 0.23 * pow(u.life.y, 0.3) * (0.65 + 0.55 * band(u, ring(p, aspect)) + 0.35 * u.stage.y) * (mirror ? -0.55 * swing : swing);
        // 四角收圓，看起來是一張張開的膜而不是方塊。
        float2 flat_ = float2(p.x * 0.99 * sqrt(1.0 - 1.1 * p.y * p.y), p.y * 0.62 * (1.0 - 0.10 * p.x * p.x) - 0.03);
        float yaw = (u.drop.w > 0.5 ? 0.20 : -0.20) * (time - 0.75);
        Staged s;
        s.at = float3(rotate2_(flat_, yaw), (mirror ? 0.17 : 0.29) + amp * f.x);
        s.normal = normalize(float3(-amp * f.yz * float2(1.0, 1.4), 1.0));
        s.form = 1;
        s.air = 1;
        float crest = saturate(0.5 + 2.6 * amp * f.x);
        s.shine = mirror ? 0.10 : 0.25 + 1.15 * crest * crest;
        s.dye = p;
        return s;
    }

    inline Staged staged(uint id, Grain g, constant Cymatics &u, texture2d<float> field) {
        Staged s;
        s.at = creep(id, g.at.xyz, u.drop.x, s.normal, s.form);
        s.air = 0;
        s.shine = 0;
        s.dye = g.at.xy;
        float time = u.drop.y;
        if (u.drop.z <= 0) return s;
        float4 own = dice(id, 73u);
        Staged high = sculpture(id, u, field);
        float arrive = show_arrive(id, g.at.xy), fall = 0.42;
        float x = saturate((time - arrive + fall) / fall);
        if (time < arrive) {
            // 拋上去：先快後慢，衝過頭一點再停住。
            float rise = saturate(time / (0.24 + 0.34 * own.x)), out = 1.0 - pow(1.0 - rise, 3.0);
            float3 slope; float form;
            float3 from = creep(id, g.at.xyz, u.stage.x, slope, form);
            float3 up = mix(from, high.at, float3(out, out, 1.0 - pow(1.0 - rise, 2.2)));
            up.z += (0.08 + 0.20 * exp(-dot(high.dye, high.dye) * 3.0)) * sin(PI * rise) * own.y;
            // 落下：高度是自由落體，水平方向滑向新圖形裡自己的位置。
            float slide = x * x * (3.0 - 2.0 * x);
            s.at = float3(mix(up.xy, s.at.xy, slide), mix(up.z, s.at.z, x * x));
            s.normal = high.normal;
            s.air = out * (1.0 - x * x);
            s.form = s.air;
            s.shine = high.shine;
            s.dye = mix(high.dye, g.at.xy, slide);
        } else {
            float since = (time - arrive) / 0.20;
            if (since < 1.0) s.at.z += 0.055 * own.z * 4.0 * since * (1.0 - since);
            s.form = 0;
        }
        // 強度不到 1 的爆點拋得低一點。
        s.at.z = mix(s.at.z, s.at.z * u.drop.z, s.air);
        return s;
    }
    """
}
