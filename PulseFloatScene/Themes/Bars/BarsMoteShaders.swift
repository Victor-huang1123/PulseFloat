/// 火花、彗星、閃點與光圈的 MSL；接在 `BarsShaders` 後面一起編譯（共用 `Bars` 與 `bars_vignette`）。
enum BarsMoteShaders {
    static let source = """

    // MARK: 火花與高音閃點
    struct Mote {
        float4 a;          // 火花：頭的位置、速度 pt/s；閃點：中心
        float4 b;          // 半徑 pt、不透明度、種類（0 火花、0.25 彗星、1 閃點、2 光圈）、發光強度
        float4 c;          // 火花：尾巴有幾秒長、重力 pt/s²、白熱程度 0…1、橫向的加速度 pt/s²
        float4 hot, edge, glow;
    };
    struct MoteOut {
        float4 position [[position]];
        float2 p;               // 視窗位置 pt
        float2 q;               // 火花：離頭多遠（往尾巴為正）、離軌跡多遠 pt；閃點：相對中心的位置 ÷ 半徑
        float reach [[flat]];   // 火花的尾巴全長 pt
        uint id [[flat]];
    };
    constant int moteSteps = 8;

    // 火花是沿著拋物線往回長的細帶，尾巴會跟著弧線彎；閃點用同一條帶子攤成方形。
    vertex MoteOut mote_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Mote *motes [[buffer(1)]],
                               constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[iid];
        MoteOut out;
        float side = float(vid & 1) * 2 - 1;
        int step = int(vid >> 1);
        out.reach = 0;
        if (m.b.z > 0.5) {
            out.q = float2(float(step) / float(moteSteps) * 2 - 1, side);
            out.p = m.a.xy + out.q * m.b.x;
        } else {
            // 彗星的最後一格留給尾端的圓頭：尾巴收到很短時仍是一顆完整的光點。
            bool comet = m.b.z > 0;
            int last = comet ? moteSteps - 1 : moteSteps;
            float half_ = 1.5 * m.b.x + 1.5 / u.view.z, ago = m.c.x * float(clamp(step - 1, 0, last - 1)) / float(last - 1);
            float2 fall = float2(m.c.w, m.c.y), then = m.a.xy - m.a.zw * ago + 0.5 * fall * ago * ago, v = m.a.zw - fall * ago;
            float2 dir = v / max(length(v), 1e-3);
            float along = distance(then, m.a.xy);
            if (comet) {
                // 尾巴比頭還短時整顆用同一個方向，才不會在弧頂扭成一團。
                float2 chord = m.a.zw - 0.5 * fall * m.c.x;
                float reach = length(chord) * m.c.x;
                dir = normalize(mix(chord / max(length(chord), 1e-3), dir, smoothstep(1.0, 5.0, reach / half_)) + float2(0, 1e-4));
                if (step > last) { then -= dir * half_; along += half_; }
            }
            if (step == 0) { then += dir * half_; along = -half_; }
            out.p = then + float2(-dir.y, dir.x) * side * half_;
            out.q = float2(along, side * half_);
            out.reach = distance(m.a.xy, m.a.xy - m.a.zw * m.c.x + 0.5 * fall * m.c.x * m.c.x);
        }
        out.position = float4(out.p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.id = iid;
        return out;
    }
    inline float4 mote_shade(MoteOut in, const device Mote &m, constant Bars &u) {
        float cover, heat;
        float3 tint = m.edge.rgb;
        if (m.b.z > 1.5) {
            // 落地的光圈：平躺在柱頂上往外散開的一圈。
            float r = length(in.q * float2(1.0, 4.2)), ring = (r - 0.8) / 0.13;
            cover = 0.75 * exp(-ring * ring) + 0.2 * (1 - smoothstep(0.0, 0.8, r));
            heat = 0.45 * exp(-ring * ring);
        } else if (m.b.z > 0.5) {
            // 四芒星：兩條細長的光加上一個小核心。
            float2 q = abs(in.q);
            float arm = exp(-q.x * 5.0 - q.y * 30.0) + exp(-q.y * 5.0 - q.x * 30.0), core = exp(-dot(q, q) * 90.0);
            cover = saturate((arm * 0.8 + core) * (1 - smoothstep(0.6, 1.0, max(q.x, q.y))));
            heat = saturate(core * 1.4 + arm * 0.3);
        } else {
            // 頭裡裹著一點白熱，尾巴收細、冷卻成更深的本色後散掉：淺色桌布上也是一顆實心的火花。
            float t = 1 - saturate(in.q.x / max(in.reach, 1e-3)), r = max(m.b.x * mix(0.2, 1.0, t * t), 0.5 / u.view.z);
            float d = length(float2(min(in.q.x, 0.0), in.q.y)) - r;
            float soft = max(0.5 / u.view.z, 0.45 * r);
            cover = (1 - smoothstep(-soft, soft, d)) * min(2 * m.b.x * u.view.z, 1.0) * t * t;
            float2 spot = float2(in.q.x * (in.q.x > 0 ? 0.3 : 1.0), in.q.y) / (0.45 * m.b.x);
            heat = m.c.z * exp(-dot(spot, spot));
            tint *= mix(tint, float3(1), t);
            if (m.b.z > 0) {
                // 彗星：一滴光後面拖著一路連回柱頂的細絲。
                float back = max(in.q.x, 0.0);
                r = max(m.b.x * (0.2 * (0.35 + 0.65 * t) + 0.8 * exp(-back / (3.2 * m.b.x))), 0.4 / u.view.z);
                d = length(float2(in.q.x < 0 ? in.q.x : max(in.q.x - in.reach, 0.0), in.q.y)) - r;
                soft = max(0.5 / u.view.z, 0.3 * r);
                cover = (1 - smoothstep(-soft, soft, d)) * mix(0.75 * sqrt(t) * smoothstep(0.0, 0.5, t), 1.0, exp(-back / (4 * m.b.x)));
                tint = mix(m.edge.rgb, m.glow.rgb, 0.5);
            }
        }
        return float4(mix(tint, m.hot.rgb, heat), 1) * cover * m.b.y * bars_vignette(in.p, u.view.xy, m.b.z == 0.25 ? min(16.0, 0.1 * u.view.y) : 5.0);
    }
    fragment float4 mote_main(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        return mote_shade(in, motes[in.id], u);
    }
    fragment float4 mote_light(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[in.id];
        // 光暈的解析度低時，彗星的細絲會被撐成一個像素寬：按比例調暗。
        float fine = m.b.z > 0 && m.b.z < 0.5 ? saturate(0.6 * m.b.x * u.view.z) : 1.0;
        return float4(m.glow.rgb * mote_shade(in, m, u).a * m.b.w * fine, 0);
    }
    """
}
