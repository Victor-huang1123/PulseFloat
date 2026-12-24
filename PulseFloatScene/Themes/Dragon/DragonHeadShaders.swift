/// 龍頭：用有號距離場雕塑，啟動時在 GPU 上轉成一次網格（surface nets），上顎與下顎分開，嘴才張得開。
/// 頭的座標：x 朝鼻尖、y 朝上、z 朝左右兩側；左右對稱，只雕一半。
enum DragonHeadShaders {
    static let sculpt = """
    struct DragonClay { float d, flesh, metal; };
    inline float clay_ball(float3 p, float3 r) { float k = length(p / r), m = length(p / (r * r)); return k * (k - 1) / max(m, 1e-4); }
    inline float clay_cone(float3 p, float3 a, float3 b, float ra, float rb) {
        float3 pa = p - a, ba = b - a;
        float h = saturate(dot(pa, ba) / dot(ba, ba));
        return length(pa - ba * h) - mix(ra, rb, h);
    }
    // 三點的彎曲錐。
    inline float clay_bend(float3 p, float3 a, float3 b, float3 c, float ra, float rb, float rc) {
        return min(clay_cone(p, a, b, ra, rb), clay_cone(p, b, c, rb, rc));
    }
    inline DragonClay clay_add(DragonClay a, float d, float k, float metal) {
        float h = saturate(0.5 + 0.5 * (a.d - d) / k);
        a.d = mix(a.d, d, h) - k * h * (1 - h);
        a.metal = mix(a.metal, metal, h);
        a.flesh *= 1 - h;
        return a;
    }
    inline float clay_cut(float a, float b, float k) { float h = saturate(0.5 - 0.5 * (a + b) / k); return mix(a, -b, h) + k * h * (1 - h); }

    constant float3 DRAGON_EYE = float3(0.185, 0.175, 0.182);
    constant float DRAGON_EYE_SIZE = 0.081;
    constant float2 DRAGON_HINGE = float2(-0.06, -0.13);

    inline DragonClay dragon_skull(float3 q) {
        float3 p = float3(q.xy, abs(q.z));
        DragonClay c = { clay_ball(p - float3(-0.08, 0.10, 0), float3(0.33, 0.235, 0.235)), 0, 0 };
        // 長而方的吻部：額下凹、鼻頭再隆起。
        c = clay_add(c, clay_cone(p, float3(0.12, 0.05, 0.05), float3(0.66, 0.015, 0.045), 0.165, 0.098), 0.10, 0);
        c = clay_add(c, clay_cone(p, float3(0.20, 0.155, 0), float3(0.80, 0.085, 0), 0.055, 0.050), 0.08, 0);
        // 鼻頭與外翻的鼻翼。
        c = clay_add(c, clay_ball(p - float3(0.865, 0.075, 0), float3(0.122, 0.106, 0.122)), 0.07, 0);
        c = clay_add(c, clay_ball(p - float3(0.880, 0.115, 0.098), float3(0.082, 0.070, 0.060)), 0.035, 0.10);
        c = clay_add(c, clay_bend(p, float3(0.80, 0.16, 0.10), float3(0.74, 0.215, 0.115), float3(0.67, 0.215, 0.15), 0.036, 0.026, 0.008), 0.03, 0.55);
        c.d = clay_cut(c.d, clay_ball(p - float3(0.945, 0.120, 0.132), float3(0.046, 0.032, 0.034)), 0.022);
        // 吻背的橫皺。
        float bridge = smoothstep(0.25, 0.40, p.x) * smoothstep(0.80, 0.68, p.x) * smoothstep(0.02, 0.10, p.y) * smoothstep(0.17, 0.05, p.z);
        c.d -= 0.013 * bridge * (0.5 + 0.5 * cos(p.x * 72 + p.z * 14));
        // 顴骨與臉頰的肌肉。
        c = clay_add(c, clay_ball(p - float3(0.02, -0.03, 0.165), float3(0.185, 0.105, 0.095)), 0.07, 0);
        c = clay_add(c, clay_bend(p, float3(0.34, 0.075, 0.150), float3(0.18, 0.055, 0.215), float3(-0.02, 0.095, 0.245), 0.026, 0.034, 0.024), 0.04, 0.12);
        // 眼窩：先挖再放眼球。
        c.d = clay_cut(c.d, clay_ball(p - float3(0.205, 0.165, 0.215), float3(0.100, 0.078, 0.080)), 0.035);
        c = clay_add(c, length(p - DRAGON_EYE) - DRAGON_EYE_SIZE, 0.006, 0);
        // 上下眼瞼壓在眼球上，眼神才會兇而不凸。
        c = clay_add(c, clay_bend(p, float3(0.285, 0.170, 0.205), float3(0.205, 0.240, 0.238), float3(0.085, 0.215, 0.248), 0.022, 0.030, 0.022), 0.018, 0.12);
        c = clay_add(c, clay_bend(p, float3(0.285, 0.140, 0.205), float3(0.205, 0.102, 0.240), float3(0.095, 0.130, 0.248), 0.014, 0.018, 0.014), 0.014, 0.05);
        // 眉骨：由鼻樑斜斜揚起，末端像火焰往後挑。
        c = clay_add(c, clay_bend(p, float3(0.375, 0.165, 0.095), float3(0.215, 0.275, 0.190), float3(0.02, 0.345, 0.255), 0.036, 0.056, 0.034), 0.035, 0.75);
        c = clay_add(c, clay_bend(p, float3(0.02, 0.345, 0.255), float3(-0.10, 0.40, 0.29), float3(-0.19, 0.49, 0.30), 0.034, 0.024, 0.006), 0.02, 0.9);
        // 額頭的尺木與兩側角座。
        c = clay_add(c, clay_ball(p - float3(0.07, 0.290, 0), float3(0.125, 0.082, 0.085)), 0.06, 0.25);
        c = clay_add(c, clay_cone(p, float3(-0.11, 0.24, 0.115), float3(-0.17, 0.365, 0.140), 0.070, 0.052), 0.05, 0.35);
        // 牛耳：薄、朝後外側張開。
        float3 e = p - float3(-0.26, 0.225, 0.335);
        e = float3(dot(e, float3(-0.74, 0.32, 0.59)), dot(e, float3(0.23, 0.95, -0.22)), dot(e, float3(0.63, 0.02, 0.77)));
        float ear = clay_ball(e, float3(0.165, 0.072, 0.034));
        ear = clay_cut(ear, clay_ball(e - float3(0.01, 0.0, 0.035), float3(0.125, 0.048, 0.030)), 0.012);
        c = clay_add(c, ear, 0.035, 0.05);
        // 腮後的骨刺，像扇子往後張開。
        float spike = 0.8 * smoothstep(-0.12, -0.36, p.x);
        c = clay_add(c, clay_bend(p, float3(-0.10, 0.06, 0.23), float3(-0.27, 0.075, 0.33), float3(-0.45, 0.13, 0.385), 0.050, 0.034, 0.006), 0.035, spike);
        c = clay_add(c, clay_bend(p, float3(-0.10, -0.03, 0.23), float3(-0.29, -0.055, 0.32), float3(-0.47, -0.04, 0.37), 0.050, 0.034, 0.006), 0.030, spike);
        c = clay_add(c, clay_bend(p, float3(-0.08, -0.10, 0.21), float3(-0.25, -0.175, 0.28), float3(-0.41, -0.215, 0.315), 0.046, 0.030, 0.006), 0.030, spike);
        // 上顎內側，嘴線往眼睛後面拉開。
        float mouth = clay_ball(p - float3(0.42, -0.115, 0), float3(0.42, 0.075, 0.118));
        float cut = clay_cut(c.d, mouth, 0.02);
        c.flesh = saturate((cut - c.d) * 60);
        c.d = max(cut, -(p.y + 0.145 + 0.03 * p.x));
        // 上唇：前端翹起、中段起伏。
        float wave = 0.014 * sin(p.x * 17 + 0.6);
        c = clay_add(c, clay_cone(p, float3(0.86, -0.030, 0.100), float3(0.45, -0.075 + wave, 0.140), 0.030, 0.030), 0.022, 0.45);
        c = clay_add(c, clay_cone(p, float3(0.45, -0.075 + wave, 0.140), float3(0.02, -0.135, 0.205), 0.030, 0.026), 0.022, 0.45);
        // 頸：接進身體。
        c = clay_add(c, clay_cone(p, float3(-0.20, 0.03, 0), float3(-0.78, -0.02, 0), 0.215, 0.205), 0.09, 0);
        return c;
    }
    inline DragonClay dragon_jaw(float3 q) {
        float3 p = float3(q.xy, abs(q.z));
        DragonClay c = { clay_cone(p, float3(-0.04, -0.155, 0.165), float3(0.40, -0.205, 0.105), 0.060, 0.048), 0, 0 };
        c = clay_add(c, clay_cone(p, float3(0.40, -0.205, 0.105), float3(0.70, -0.195, 0.045), 0.048, 0.052), 0.03, 0);
        c = clay_add(c, clay_ball(p - float3(0.32, -0.225, 0), float3(0.42, 0.045, 0.125)), 0.05, 0);
        c = clay_add(c, clay_ball(p - float3(0.735, -0.205, 0), float3(0.085, 0.062, 0.080)), 0.05, 0.10);
        float cut = clay_cut(c.d, clay_ball(p - float3(0.38, -0.140, 0), float3(0.36, 0.060, 0.092)), 0.02);
        c.flesh = saturate((cut - c.d) * 60);
        c.d = cut;
        // 舌頭往前翹。
        float tongue = clay_bend(p, float3(0.08, -0.185, 0), float3(0.42, -0.155, 0), float3(0.63, -0.120, 0), 0.050, 0.046, 0.022);
        if (tongue < c.d) { c.d = tongue; c.flesh = 1; c.metal = 0; }
        c = clay_add(c, clay_cone(p, float3(0.74, -0.150, 0.055), float3(0.30, -0.165, 0.120), 0.020, 0.022), 0.02, 0.45);
        // 下顎角往後的骨刺。
        c = clay_add(c, clay_bend(p, float3(-0.02, -0.19, 0.17), float3(-0.17, -0.265, 0.215), float3(-0.31, -0.335, 0.235), 0.046, 0.028, 0.006), 0.03, 0.8 * smoothstep(-0.05, -0.25, p.x));
        c = clay_add(c, clay_bend(p, float3(0.62, -0.235, 0.02), float3(0.60, -0.290, 0.025), float3(0.53, -0.335, 0.03), 0.040, 0.026, 0.006), 0.025, 0.55);
        return c;
    }
    inline DragonClay dragon_clay(float3 p, float part) { return part > 0.5 ? dragon_jaw(p) : dragon_skull(p); }
    """

    static let mesh = """
    struct DragonGrid { float4 origin; int4 count; }; // origin.w 格距；count.w：0 上顎與頭、1 下顎
    struct DragonHeadVertex { float4 place, normal, look; }; // place.w 部位、normal.w 遮蔽；look：肉、金屬、凹處
    struct DragonDraw { atomic_uint indices; uint instances, start; int base; uint first; atomic_uint vertices; };
    constant uint DRAGON_VERTEX_LIMIT = 60000, DRAGON_INDEX_LIMIT = 360000;
    inline int dragon_cell(int3 p, int3 n) { return p.x + n.x * (p.y + n.y * p.z); }

    kernel void dragon_field(uint3 id [[thread_position_in_grid]], device float *field [[buffer(0)]], constant DragonGrid &g [[buffer(3)]]) {
        field[dragon_cell(int3(id), g.count.xyz)] = dragon_clay(g.origin.xyz + float3(id) * g.origin.w, float(g.count.w)).d;
    }
    // 每個跨過表面的格子放一個頂點，再沿梯度投影到真正的表面上，粗網格也有平滑的法線。
    kernel void dragon_vertices(uint3 id [[thread_position_in_grid]], device const float *field [[buffer(0)]], device uint *cells [[buffer(1)]],
                                device DragonHeadVertex *vertices [[buffer(2)]], constant DragonGrid &g [[buffer(3)]], device DragonDraw &draw [[buffer(4)]]) {
        int3 n = g.count.xyz, c = int3(id);
        int at = dragon_cell(c, n);
        cells[at] = 0xffffffff;
        if (any(c >= n - 1)) return;
        float3 sum = 0;
        float hits = 0;
        for (int axis = 0; axis < 3; axis++) for (int k = 0; k < 4; k++) {
            int3 a = int3(0), b;
            a[(axis + 1) % 3] = k & 1;
            a[(axis + 2) % 3] = k >> 1;
            b = a;
            b[axis] = 1;
            float da = field[dragon_cell(c + a, n)], db = field[dragon_cell(c + b, n)];
            if ((da < 0) == (db < 0)) continue;
            sum += mix(float3(a), float3(b), da / (da - db));
            hits += 1;
        }
        if (hits == 0) return;
        uint slot = atomic_fetch_add_explicit(&draw.vertices, 1, memory_order_relaxed);
        if (slot >= DRAGON_VERTEX_LIMIT) return;
        cells[at] = slot;
        float part = float(g.count.w), e = 0.004;
        float3 p = g.origin.xyz + (float3(c) + sum / hits) * g.origin.w, normal = float3(0, 1, 0);
        for (int k = 0; k < 2; k++) {
            float3 grad = float3(1, -1, -1) * dragon_clay(p + e * float3(1, -1, -1), part).d + float3(-1, -1, 1) * dragon_clay(p + e * float3(-1, -1, 1), part).d
                        + float3(-1, 1, -1) * dragon_clay(p + e * float3(-1, 1, -1), part).d + float3(1) * dragon_clay(p + e, part).d;
            normal = normalize(grad + 1e-6);
            p -= normal * clamp(dragon_clay(p, part).d, -g.origin.w * 0.5, g.origin.w * 0.5);
        }
        float open = 0, weight = 1;
        for (int k = 1; k <= 5; k++) {
            float h = 0.022 * float(k);
            open += weight * saturate((h - min(dragon_skull(p + normal * h).d, dragon_jaw(p + normal * h).d)) / h);
            weight *= 0.75;
        }
        DragonClay clay = dragon_clay(p, part);
        float curve = (dragon_clay(p + normal * 0.02, part).d - 0.02) + (dragon_clay(p - normal * 0.02, part).d + 0.02);
        vertices[slot] = { float4(p, part), float4(normal, saturate(1 - open / 2.6)), float4(clay.flesh, clay.metal, curve * 40, 0) };
    }
    kernel void dragon_faces(uint3 id [[thread_position_in_grid]], device const float *field [[buffer(0)]], device const uint *cells [[buffer(1)]],
                             device uint *indices [[buffer(2)]], constant DragonGrid &g [[buffer(3)]], device DragonDraw &draw [[buffer(4)]]) {
        int3 n = g.count.xyz, c = int3(id);
        if (any(c < 1) || any(c >= n - 2)) return;
        bool here = field[dragon_cell(c, n)] < 0;
        for (int axis = 0; axis < 3; axis++) {
            int3 step = int3(0), u = int3(0), v = int3(0);
            step[axis] = 1;
            u[(axis + 1) % 3] = 1;
            v[(axis + 2) % 3] = 1;
            if ((field[dragon_cell(c + step, n)] < 0) == here) continue;
            uint a = cells[dragon_cell(c - u - v, n)], b = cells[dragon_cell(c - v, n)], d = cells[dragon_cell(c - u, n)], e = cells[dragon_cell(c, n)];
            if (max(max(a, b), max(d, e)) >= DRAGON_VERTEX_LIMIT) continue;
            uint at = atomic_fetch_add_explicit(&draw.indices, 6, memory_order_relaxed);
            if (at + 6 > DRAGON_INDEX_LIMIT) continue;
            indices[at] = a; indices[at + 1] = b; indices[at + 2] = e;
            indices[at + 3] = a; indices[at + 4] = e; indices[at + 5] = d;
        }
    }
    """

    static let surface = """
    struct DragonHeadOut {
        float4 position [[position]];
        float3 world, normal, clay, look;
        float ao, part;
    };
    inline float3 dragon_jaw_turn(float3 p, float angle) {
        float2 q = p.xy - DRAGON_HINGE;
        float c = cos(angle), s = sin(angle);
        return float3(c * q.x + s * q.y + DRAGON_HINGE.x, c * q.y - s * q.x + DRAGON_HINGE.y, p.z);
    }
    inline float3 dragon_head_turn(float3 v, constant DragonScene &s) { return s.headX.xyz * v.x + s.headY.xyz * v.y + s.headZ.xyz * v.z; }

    vertex DragonHeadOut dragon_head_vertex(uint id [[vertex_id]], device const DragonHeadVertex *vertices [[buffer(0)]], constant DragonScene &s [[buffer(1)]]) {
        DragonHeadVertex in = vertices[id];
        float3 p = in.place.xyz, n = in.normal.xyz;
        DragonHeadOut out;
        out.clay = p;
        if (in.place.w > 0.5) {
            p = dragon_jaw_turn(p, s.headX.w);
            n = dragon_jaw_turn(n + float3(DRAGON_HINGE, 0), s.headX.w) - float3(DRAGON_HINGE, 0);
        } else {
            // 吼叫時眉頭往下壓、鼻翼張開。
            p.y -= s.headP.w * 0.02 * exp(-dot(p - float3(0.25, 0.27, 0), p - float3(0.25, 0.27, 0)) * 30);
        }
        out.world = s.headP.xyz + dragon_head_turn(p, s) * s.headY.w;
        out.normal = dragon_head_turn(n, s);
        out.look = in.look.xyz;
        out.ao = in.normal.w;
        out.part = in.place.w;
        out.position = dragon_project(out.world, s);
        return out;
    }

    fragment DragonPixel dragon_head_fragment(DragonHeadOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> shadow [[texture(2)]]) {
        float3 n = normalize(in.normal), v = dragon_view(in.world, s), p = float3(in.clay.xy, abs(in.clay.z));
        DragonPixel out;
        float detail = saturate(1.6 - length(fwidth(in.clay)) * 60); // 導數要在提早 return 之前取
        float3 ball = p - DRAGON_EYE;
        if (in.part < 0.5 && dot(ball, ball) < pow(DRAGON_EYE_SIZE + 0.0045, 2.0)) {
            // 眼睛：瞳孔在角膜底下，用視線往內推一段，轉頭時會有深度；虹膜自己發光。
            float side = in.clay.z < 0 ? -1.0 : 1.0;
            float3 local = float3(dot(v, s.headX.xyz), dot(v, s.headY.xyz), dot(v, s.headZ.xyz) * side);
            float3 gaze = normalize(float3(0.60, -0.02, 0.80));
            float3 q = normalize(ball) - local * 0.22;
            float3 across = normalize(cross(gaze, float3(0, 1, 0))), up = cross(across, gaze);
            float2 e = float2(dot(q, across), dot(q, up));
            float r = length(e), slit = length(e * float2(2.1, 0.92));
            float pupil = smoothstep(0.30, 0.22, slit), iris = smoothstep(0.80, 0.70, r);
            float rays = 0.72 + 0.28 * sin(atan2(e.y, e.x) * 26 + 3 * sin(r * 14));
            float3 amber = mix(s.pearlLight.rgb, s.gold.rgb, 0.35);
            float power = s.headZ.w;
            float3 fire = amber * rays * mix(1.5, 0.55, smoothstep(0.24, 0.76, r)) * power;
            float3 c = mix(s.deep.rgb * 0.25 + amber * 0.10 * power, fire, iris);
            c *= 1 - 0.96 * pupil;
            float lid = smoothstep(0.85, 0.35, e.y);
            c = c * mix(0.35, 1.0, lid);
            float3 h = reflect(-v, normalize(in.normal));
            c += dragon_sky(h, normalize(s.pearl.xyz - in.world), s) * 0.35 + pow(saturate(dot(h, DRAGON_KEY)), 60.0) * 2.0 * s.look.x;
            out.color = dragon_encode(c);
            out.glow = float4(fire * iris * (1 - pupil) * 0.55, 1);
            return out;
        }
        // 皮膚：後腦與臉頰是細鱗，往吻部漸漸變成皮革。
        float crown = smoothstep(0.02, 0.24, p.y - 0.04 * p.x);
        float3 skin = mix(s.main.rgb, s.deep.rgb, 0.12 + 0.62 * crown);
        float armor = smoothstep(0.52, 0.10, p.x) * (1 - in.look.x) * (1 - saturate(in.look.y * 1.4));
        float2 grid = float2(p.x * 23 + 0.5, (p.y * 0.8 + p.z * 0.75) * 27);
        float row = floor(grid.y);
        grid.x += 0.5 * fmod(row, 2.0);
        float2 cell = fract(grid) - 0.5;
        float edge = length(cell * float2(0.95, 1.05) + float2(-0.12, 0));
        float bump = smoothstep(0.62, 0.42, edge) * armor * detail;
        float tint = hash21(floor(grid));
        n = normalize(n + (s.headX.xyz * cell.x + s.headY.xyz * cell.y) * 0.55 * armor * detail);
        skin *= mix(1.0, 0.42 + 0.62 * bump + 0.30 * (tint - 0.5), armor * detail);
        skin = mix(skin, s.metal.rgb * 0.7, smoothstep(0.30, 0.50, edge) * smoothstep(0.66, 0.54, edge) * armor * detail * 0.55);
        // 吻部的皮革：細小的疣粒與順著肌肉的色斑。
        float hide = vnoise(p.xy * 34 + p.z * 21), blotch = vnoise(p.xy * 9 + p.z * 5);
        skin *= mix(0.72 + 0.34 * hide + 0.30 * blotch, 1.0, armor);
        // 眼尾往後掃的暗影，眼神更沉。
        skin *= 1 - 0.55 * exp(-pow(length((p.xy - DRAGON_EYE.xy - float2(-0.05, 0.0)) * float2(0.75, 1.3)) / 0.105, 2.0)) * smoothstep(0.08, 0.15, p.z);
        // 腹側與下顎偏淡，像蛤蜊的肚子。
        float pale = in.part > 0.5 ? smoothstep(-0.18, -0.25, in.clay.y) : smoothstep(0.0, -0.10, p.y) * 0.4;
        skin = mix(skin, mix(s.main.rgb, s.cloudHigh.rgb, 0.45), pale * 0.6);
        float ridge = saturate(in.look.z), groove = saturate(-in.look.z);
        // 鼻孔一圈貴金屬，正面看時鼻頭才有細節。
        float nostril = length((p - float3(0.950, 0.120, 0.135)) * float3(1, 1.25, 1));
        float metal = saturate(in.look.y * 1.15 + ridge * 0.25 + 0.75 * smoothstep(0.072, 0.058, nostril) * smoothstep(0.034, 0.046, nostril));
        float3 albedo = mix(skin, s.metal.rgb * (0.42 + 0.5 * smoothstep(0.1, 0.7, ridge + in.ao - 0.4)), metal);
        albedo *= 1 - 0.65 * groove;
        float film = 0.5 + 0.5 * cos((dot(n, v) * 1.6 + tint * 0.3) * TAU);
        albedo = mix(albedo, mix(s.glow.rgb, s.mane.rgb, film) * 0.6, (1 - metal) * (0.05 + 0.25 * pow(1 - saturate(dot(n, v)), 2.0)));
        float3 flesh = mix(float3(0.30, 0.03, 0.03), s.main.rgb * 0.4 + float3(0.25, 0.05, 0.06), 0.35);
        albedo = mix(albedo, flesh, in.look.x);
        float ao = in.ao * in.ao * mix(1.0, 0.7, groove);
        if (in.look.x > 0.3) ao *= 0.45 + 0.55 * smoothstep(0.0, 0.75, in.clay.x);
        float3 c = dragon_shade(in.world, n, v, albedo, (0.22 + 0.65 * metal) * (1 - in.look.x), 0.45 + 0.30 * metal + 0.25 * in.look.x, ao, dragon_sun(in.world, normalize(in.normal), 0.020, s, shadow), s);
        // 鼻孔與喉嚨在吼叫時透出內裡的火光。
        float3 inside = s.pearlLight.rgb * float3(1.0, 0.42, 0.22) * s.headP.w * in.look.x * pow(smoothstep(0.55, -0.05, in.clay.x), 2.0) * 0.75;
        c += inside;
        out.color = dragon_encode(dragon_haze(c, in.world, s));
        out.glow = float4(inside * 0.35, 1);
        return out;
    }
    """
}
