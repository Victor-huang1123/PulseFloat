extension CymaticsShaders {
    /// 板子的振幅場、沙粒的運動，以及把沙粒堆成高度圖。
    static let sand = """

    // MARK: 振幅場：x 是 u，yz 是梯度（每單位板深）
    fragment float4 cymatics_field(FullscreenOut in [[stage_in]], constant Cymatics &u [[buffer(0)]]) {
        float2 a = in.uv * PI;
        a.y = PI - a.y;
        float2 k = float2(PI / u.view.w, PI);
        float3 now = 0, old = 0;
        float total = 1e-3, before = 1e-3;
        for (int i = 0; i < 6; i++) {
            float3 mode = u.modes[i].xyz;
            // 最後一個有值的模態隨音色輕重，節線會慢慢挪動。
            float amp = mode.z;
            float cx = cos(mode.x * a.x), cy = cos(mode.y * a.y);
            float3 value = amp * float3(cx * cy, -mode.x * k.x * sin(mode.x * a.x) * cy, -mode.y * k.y * cx * sin(mode.y * a.y));
            if (i < 3) { now += value; total += abs(amp); } else { old += value; before += abs(amp); }
        }
        return float4(mix(old / before, now / total, smoothstep(0.0, 1.0, u.motion.x)), 0);
    }

    // 往節線的位移：離節線的距離約是 u/|∇u|；每顆沙有自己的落點 offset，線才有寬度與堆疊。
    inline float2 toward_node(float3 f, float offset) {
        float slope = sqrt(dot(f.yz, f.yz) + 0.02);
        return -clamp(f.x / slope - offset, -0.12, 0.12) * f.yz / slope;
    }
    inline float2 home(uint id, float aspect) {
        float4 r = dice(id, 11u);
        return (r.xy - 0.5) * float2(aspect - 0.06, 0.94);
    }
    // 落點：大多緊貼節線，少數散在旁邊；約 3% 是沒被掃乾淨的細沙。
    inline float offset_of(uint id) {
        float4 r = dice(id, 23u);
        float g = (r.x + r.y + r.z - 1.5) * 0.021;
        return r.w > 0.90 ? g * 3.0 : g;
    }
    inline float2 keep_inside(float2 p, float aspect) {
        float2 b = float2(aspect * 0.5, 0.5) - 0.022;
        p = clamp(p, -b, b);
        float2 q = abs(p) - b + 0.035;
        float over = length(max(q, 0.0)) - 0.035;
        return over > 0 && q.x > 0 && q.y > 0 ? p - sign(p) * normalize(q) * over : p;
    }

    // 沒有前一刻可以接續時，直接從均勻撒開的沙子排成目前的圖形。
    kernel void cymatics_settle(uint id [[thread_position_in_grid]], device Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                                texture2d<float> field [[texture(0)]]) {
        float2 p = home(id, u.view.w);
        float offset = offset_of(id);
        bool dust = dice(id, 31u).x < 0.03;
        for (int i = 0; i < 44; i++) {
            float3 f = field.sample(linearClamp, plate_uv(p, u.view.w), level(0)).xyz;
            p = keep_inside(p + toward_node(f, offset) * (dust ? 0.01 : 0.16), u.view.w);
        }
        sand[id].at = float4(p, 0, 0);
        sand[id].move = 0;
    }

    kernel void cymatics_step(uint id [[thread_position_in_grid]], device Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                              constant float4 &tick [[buffer(2)]], texture2d<float> field [[texture(0)]]) {
        const float gravity = 15.0;
        float dt = tick.x, aspect = u.view.w, life = u.life.x, amount = u.life.y;
        Grain g = sand[id];
        float2 p = g.at.xy;
        float3 f = field.sample(linearClamp, plate_uv(p, aspect), level(0)).xyz;
        float4 r = dice(id, uint(tick.y) * 7919u + 101u), own = dice(id, 41u);
        float swing = abs(f.x), sound = band(u, ring(p, aspect));
        bool dust = dice(id, 31u).x < 0.03;

        // 大鼓：波前掃到的沙子彈起來；振幅大的地方彈得高，節線上的也會跳。
        float radius = length(p);
        for (int i = 0; i < 6; i++) {
            float4 s = u.shocks[i];
            if (tick.z < 0.5 || s.z <= 0 || radius < s.x || radius >= s.y) continue;
            float hit = s.z * sqrt(amount);
            float lift = (0.95 + 0.6 * swing) * (0.30 + 0.80 * own.w + 0.20 * r.w) * mix(1.0, 0.6, saturate(radius));
            g.at.w = max(g.at.w, 2.15 * hit * lift);
            float angle = r.x * TAU;
            g.move.xy += hit * (float2(cos(angle), sin(angle)) * (0.10 + 0.32 * r.y));
            g.move.z = max(g.move.z, s.z);
        }
        // 平常的振動：腹點附近的沙子一直在小跳，節線上的只微微顫動。
        float hop = u.motion.z * life * (0.25 + 1.2 * sound) * (0.10 + swing);
        if (g.at.z <= 0 && r.z < dt * 26.0 * hop) g.at.w = max(g.at.w, (0.22 + 0.45 * own.y) * (0.5 + 0.6 * sound));

        g.at.w -= gravity * dt;
        g.at.z += g.at.w * dt;
        if (g.at.z <= 0) {
            g.at.z = 0;
            g.at.w = g.at.w < -0.55 ? -g.at.w * 0.26 : 0;
        }
        bool air = g.at.z > 0;
        p += g.move.xy * dt;
        g.move.xy *= exp(-dt * (air ? 3.0 : 26.0));
        g.move.z = max(0.0, g.move.z * exp(-dt * 7.0) - dt * 0.05);

        float pull = 1.0 - exp(-dt * (air ? 2.0 : 9.0) * life);
        p += toward_node(f, offset_of(id)) * pull * (1.0 - u.motion.y) * (dust ? 0.04 : 1.0);
        // 換圖時先往各自的家散開，平常也沿著節線慢慢靠近家：沙子的密度才會一直保持均勻。
        float2 away = home(id, aspect) - p, along = float2(-f.z, f.y) / sqrt(dot(f.yz, f.yz) + 1.0);
        p += away * (1.0 - exp(-dt * 18.0 * u.motion.y)) + along * dot(along, away) * (1.0 - exp(-dt * 0.9 * life));
        float shiver = (0.10 * swing + 0.012 * sound) * u.motion.z * life + 0.25 * u.motion.y;
        float angle = r.y * TAU;
        p += float2(cos(angle), sin(angle)) * shiver * sqrt(dt * r.x);
        g.at.xy = keep_inside(p, aspect);
        sand[id] = g;
    }
    """

    /// 沙堆高度圖與影子。DROP 是張力與爆點專用的版本，平常的版本不受影響。
    static let heap = """

    // MARK: 沙堆：r 是落在板上的沙，g 是影子（跟著高度往背光處移開、變大變淡）
    struct HeapOut {
        float4 position [[position]];
        float size [[point_size]];
        float2 weight [[flat]];
    };
    template <bool DROP> inline HeapOut heap_point(uint id, Grain g, constant Cymatics &u, constant float4 &heap) {
        float h = g.at.z;
        float2 uv = plate_uv(g.at.xy + CAST * h * 1.1, u.view.w);
        HeapOut out;
        out.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0, 1);
        float spread = 1.0 + 22.0 * h;
        if (DROP) spread = min(spread, 2.6);   // 飛得再高也不畫成一大片，柔和由 mipmap 補
        out.size = heap.x * spread;
        float down = 1.0 - smoothstep(0.0, 0.012, h);
        out.weight = heap.y * float2(down, 1.0 / (spread * spread) * (1.0 - 0.5 * smoothstep(0.0, 0.2, h)));
        return out;
    }
    vertex HeapOut cymatics_heap_vertex(uint id [[vertex_id]], constant Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                                        constant float4 &heap [[buffer(2)]]) { return heap_point<false>(id, sand[id], u, heap); }
    vertex HeapOut cymatics_heap_drop(uint id [[vertex_id]], constant Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                                      constant float4 &heap [[buffer(2)]], texture2d<float> field [[texture(1)]]) {
        Grain g = sand[id];
        g.at.xyz = staged(id, g, u, field).at;
        return heap_point<true>(id, g, u, heap);
    }
    fragment float2 cymatics_heap_fragment(HeapOut in [[stage_in]], float2 at [[point_coord]]) {
        float d = length(at - 0.5) * 2.0;
        float bump = saturate(1.0 - d * d);
        return in.weight * bump;
    }
    fragment float2 cymatics_heap_blur(FullscreenOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2 &along [[buffer(0)]]) {
        float2 sum = src.sample(linearClamp, in.uv).rg * 0.227;
        sum += (src.sample(linearClamp, in.uv + along * 1.385).rg + src.sample(linearClamp, in.uv - along * 1.385).rg) * 0.316;
        sum += (src.sample(linearClamp, in.uv + along * 3.231).rg + src.sample(linearClamp, in.uv - along * 3.231).rg) * 0.0705;
        return sum;
    }
    """
}
