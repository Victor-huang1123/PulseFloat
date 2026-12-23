/// 無限雕塑的 MSL：鰭片與中央導軌的立體著色、投影陰影、地面接觸陰影與發光來源。
enum MobiusShaders {
    static let source = GPUShader("""
    struct FinFrame { float4 p, w, n, k, b, q; };
    struct FinState { float4 a, b; }; // a：半長、朝觀者位移、傾倒角、低頻脈衝；b：能量、高頻脈衝、尖端閃光、保留
    struct FinVertex { float4 shape, normal; };
    struct Scene {
        float4 right;      // xyz 右、w NDC x 縮放
        float4 up;         // xyz 上、w NDC y 縮放
        float4 forward;    // xyz 朝觀者、w 1/相機距離
        float4 offset;     // xy NDC 平移、z 整體後座（沿視線）、w 每幾片畫一片
        float4 viewport;   // 寬高 px、每 pt 像素數、鰭片總數
        float4 shape;      // 中段半寬、尖端半寬、半厚、導軌半徑
        float4 base[5];    // 線性 RGB；w 依序為粗糙度、金屬度、燈管發光量、陰影取樣數、效果強度
        float4 pulse;      // 線性 RGB、w 發光倍率
        float4 accent;     // 線性 RGB、w 地面高度
        float4 lightRight; // xyz；w 陰影貼圖半徑
        float4 lightUp;    // xyz；w 導軌帶多少主體色
        float4 lightDir;   // 世界座標，指向光源；w 奔跑中的脈衝數
        float4 lamp[8];    // 奔跑中的脈衝也是點光源：xyz 世界座標、w 亮度
        float4 tone[2];    // 各脈衝所在的頻率位置（決定光色）
    };

    // 光源固定在觀者座標：雕塑轉動時，高光會沿著鰭片滑動。
    constant float3 KEY = float3(-0.5000, 0.7000, 0.5100);
    constant float3 RIM_A = float3(0.7100, 0.2600, -0.6540);
    constant float3 RIM_B = float3(-0.7800, -0.0600, -0.6230);

    inline float3 rotateAbout(float3 v, float3 axis, float s, float c) { return v * c + cross(axis, v) * s + axis * dot(axis, v) * (1 - c); }
    inline float3 toView(float3 v, constant Scene &s) { return float3(dot(v, s.right.xyz), dot(v, s.up.xyz), dot(v, s.forward.xyz)); }
    inline float4 project(float3 view, constant Scene &s) {
        float depth = view.z - s.offset.z;
        float w = 1 - depth * s.forward.w;
        const float near = 0.36, far = 1.7;
        float2 xy = view.xy * float2(s.right.w, s.up.w) + s.offset.xy * w;
        return float4(xy, far * (w - near) / (far - near), w);
    }
    inline float3 baseColor(constant Scene &s, float f) {
        float x = saturate(f) * 4;
        int i = min(3, int(x));
        return mix(s.base[i].rgb, s.base[i + 1].rgb, x - i);
    }

    struct FinPoint { float3 p; float3 n; float3 local; float gap; float3 w, nn, t; };
    inline FinPoint finPoint(FinVertex v, const device FinFrame &f, const device FinState &st, constant Scene &s) {
        float lean = st.a.z, sn = sin(lean), cs = cos(lean);
        float3 w = rotateAbout(f.w.xyz, f.b.xyz, sn, cs), n = rotateAbout(f.n.xyz, f.b.xyz, sn, cs), t = cross(w, n);
        float half_ = v.shape.x == 0 ? s.shape.x : s.shape.y;
        float bevel = v.normal.w * min(s.shape.z * 0.55, s.shape.y * 0.35);
        float x = v.shape.x * (st.a.x - s.shape.y) + v.shape.y * (s.shape.y - bevel);
        float y = v.shape.z * (half_ - bevel);
        float3 across = w * x + n * y;
        // 彎道內側間距變小：板厚跟著收窄，像拱石一樣，鰭片再長也不會互相穿過。
        float spread = clamp(1 - dot(f.k.xyz, across), 0.34, 1.5);
        FinPoint out;
        out.p = f.p.xyz + f.q.xyz * st.a.y + across + t * (v.shape.w * s.shape.z * s.offset.w * mix(1.0, spread, 0.85));
        // 板面法線往兩端微微外翻：平板看起來像打磨過的凸面，高光會沿著長邊滾動。
        out.n = normalize(w * (v.normal.x + v.shape.x * abs(v.normal.z) * 0.50) + n * v.normal.y + t * v.normal.z);
        out.local = float3(x, y, v.normal.z);
        out.gap = f.n.w * s.offset.w * spread;
        out.w = w; out.nn = n; out.t = t;
        return out;
    }

    struct FinOut {
        float4 position [[position]];
        float3 p;         // 世界座標
        float3 view;      // 觀者座標
        float3 n;         // 觀者座標法線
        float3 local;     // 長軸、短軸位置與厚度方向法線
        float3 keyLocal;  // 主光在鰭片座標中的方向
        float4 state;     // 能量、低頻脈衝、高頻脈衝、尖端閃光
        float3 dims;      // 半長、間距、頻率位置
    };

    vertex FinOut fin_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                             constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]]) {
        uint i = iid * uint(s.offset.w);
        const device FinState &st = states[i];
        FinPoint q = finPoint(vertices[vid], frames[i], st, s);
        FinOut out;
        out.p = q.p;
        out.view = toView(q.p, s);
        out.position = project(out.view, s);
        out.n = toView(q.n, s);
        out.local = q.local;
        out.keyLocal = float3(dot(s.lightDir.xyz, q.w), dot(s.lightDir.xyz, q.nn), dot(s.lightDir.xyz, q.t));
        out.state = float4(st.b.x, st.a.w, st.b.y, st.b.z);
        out.dims = float3(st.a.x, q.gap, frames[i].w.w);
        return out;
    }

    // 導軌：每個 instance 是相鄰兩片之間的一段圓管。
    vertex FinOut rail_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Scene &s [[buffer(1)]],
                              const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]]) {
        const uint sides = 8;
        uint quad = vid / 6, corner = vid % 6;
        uint2 c = corner == 0 ? uint2(0, 0) : corner == 1 || corner == 3 ? uint2(1, 0) : corner == 2 || corner == 5 ? uint2(0, 1) : uint2(1, 1);
        uint count = uint(s.viewport.w), i = (iid + c.y) % count;
        float a = TAU * float(quad + c.x) / float(sides);
        const device FinFrame &f = frames[i];
        const device FinState &st = states[i];
        float3 n = f.b.xyz * cos(a) + f.q.xyz * sin(a);
        FinOut out;
        out.p = f.p.xyz + f.q.xyz * st.a.y + n * s.shape.w;
        out.view = toView(out.p, s);
        out.position = project(out.view, s);
        out.n = toView(n, s);
        out.local = float3(0);
        out.keyLocal = float3(0, 0, 1);
        out.state = float4(st.b.x, st.a.w, st.b.y, st.b.z);
        out.dims = float3(st.a.x, f.n.w, f.w.w);
        return out;
    }

    // MARK: 著色
    inline float ggx(float nh, float a) { float a2 = a * a, d = nh * nh * (a2 - 1) + 1; return a2 / max(PI * d * d, 1e-5); }
    inline float3 specular(float3 n, float3 v, float3 l, float3 f0, float a) {
        float3 h = normalize(l + v);
        float nl = saturate(dot(n, l)), nv = saturate(dot(n, v)) + 1e-3, nh = saturate(dot(n, h)), vh = saturate(dot(v, h));
        float k = (a + 1) * (a + 1) / 8;
        float g = 1 / max((nl * (1 - k) + k) * (nv * (1 - k) + k) * 4, 1e-3);
        return (f0 + (1 - f0) * pow(1 - vh, 5)) * ggx(nh, a) * g * nl;
    }
    // 攝影棚環境：頭頂大柔光箱、左右兩道長條燈、暗地板。粗糙的材質看到的是模糊版。
    inline float3 studio(float3 r, float rough) {
        float e = mix(0.05, 0.55, rough);
        float top = smoothstep(0.62 - e, 0.72 + e, dot(r, normalize(float3(-0.35, 0.86, 0.36))));
        float left = smoothstep(0.10 + e, 0.0, abs(r.x + 0.80)) * smoothstep(0.9, 0.2, abs(r.y - 0.1));
        float right = smoothstep(0.08 + e, 0.0, abs(r.x - 0.88)) * smoothstep(0.9, 0.1, abs(r.y));
        float sky = mix(0.05, 0.42, smoothstep(-0.55, 0.9, r.y));
        return float3(1.0, 0.985, 0.96) * (sky + top * mix(2.3, 0.7, rough)) + float3(0.88, 0.94, 1.0) * (left * 0.9 + right * 1.2) * mix(1.0, 0.35, rough);
    }
    // 平行板之間在深度 d 處看得到開口（寬 g）的比例。
    inline float openness(float d, float g) { d = max(d, 0.0); return 1 - d / sqrt(d * d + g * g); }

    inline float shadowAt(float3 p, constant Scene &s, depth2d<float> map, float taps) {
        if (taps < 1) return 1;
        constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float3 q = float3(dot(p, s.lightRight.xyz), dot(p, s.lightUp.xyz), dot(p, s.lightDir.xyz)) / s.lightRight.w;
        float2 uv = q.xy * float2(0.5, -0.5) + 0.5;
        float z = 0.5 - q.z * 0.5 - 0.075; // 只算另一段緞帶的影子；相鄰鰭片由解析式處理
        float sum = 0;
        for (int i = 0; i < int(taps); i++) {
            float a = 2.39996 * float(i), r = sqrt((float(i) + 0.5) / taps) * 0.042;
            sum += map.sample_compare(compare, uv + float2(cos(a), sin(a)) * r, z);
        }
        return mix(0.30, 1.0, sum / taps);
    }

    // 脈衝色加深飽和度：萊姆、櫻紅在淺色桌布與白瓷上才分得出來，白色脈衝不受影響。
    inline float3 pulseColor(constant Scene &s) {
        float3 c = s.pulse.rgb, deep = c * c / max(max(c.r, max(c.g, c.b)), 1e-3);
        return mix(c, deep, 0.85);
    }
    // 把混了深色底的主體色還原成飽和的光色。
    inline float3 lampColor(constant Scene &s, float f) {
        float3 c = baseColor(s, f), deep = c * c;
        return deep / max(max(deep.r, max(deep.g, deep.b)), 1e-3) * 0.9;
    }
    // 脈衝灑出去的光：白色或近白的脈衝改用所在位置的主體色，光暈才不會是一團灰白。
    inline float3 glowColor(constant Scene &s, float f) {
        float3 c = s.pulse.rgb;
        float chroma = 1 - min(c.r, min(c.g, c.b)) / max(max(c.r, max(c.g, c.b)), 1e-3);
        return mix(lampColor(s, f), pulseColor(s), saturate(chroma * 1.4));
    }
    // 奔跑的脈衝照在表面上的光（線性）；falloff 越大照得越近。
    inline float3 pulseLight(float3 p, float3 n, constant Scene &s, float falloff) {
        float3 sum = float3(0);
        for (int i = 0; i < int(s.lightDir.w); i++) {
            float3 d = toView(s.lamp[i].xyz - p, s);
            float r2 = dot(d, d), facing = saturate((dot(n, d) / sqrt(r2 + 1e-4) + 0.30) / 1.30);
            sum += glowColor(s, s.tone[i / 4][i % 4]) * s.lamp[i].w * facing / (1 + r2 * falloff);
        }
        return sum * s.pulse.w;
    }
    inline float lampHeat(FinOut in) {
        float along = saturate(abs(in.local.x) / max(in.dims.x, 1e-3));
        return (0.05 + 0.75 * in.state.x * in.state.x) * mix(0.12, 1.0, along * along * along);
    }
    // x 整片的脈衝量、y 尖端的亮度
    inline float2 heat(FinOut in) {
        float along = saturate(abs(in.local.x) / max(in.dims.x, 1e-3));
        float tip = smoothstep(0.80, 1.0, along);
        float body = saturate(in.state.y * mix(0.80, 1.05, along) + in.state.z * mix(0.30, 0.95, along));
        return float2(body, tip * saturate(in.state.x * in.state.x * 0.35 + in.state.w * 0.8));
    }

    // 一片鰭片的顏色（線性）；平常的環帶與爆點剪開的環帶（`MobiusCutShaders`）共用。
    inline float3 shadeFin(FinOut in, constant Scene &s, depth2d<float> shadowMap) {
        float3 n = normalize(in.n), v = normalize(float3(0, 0, 1 / s.forward.w) - in.view);
        float rough = s.base[0].w, metal = s.base[1].w, a = max(rough * rough, 0.05);
        float2 hot = heat(in);
        float3 plain = baseColor(s, in.dims.z), charge = pulseColor(s), albedo = mix(plain, charge, hot.x * 0.92);

        // 相鄰鰭片之間：環境遮蔽與主光被隔壁擋住的部分都用解析式。
        float inner = smoothstep(0.35, 0.95, abs(in.local.z));
        float air = max(in.dims.y - 2 * s.shape.z * s.offset.w * 0.8, in.dims.y * 0.2);
        float reach = mix(s.shape.x, s.shape.y, saturate(abs(in.local.x) / max(in.dims.x, 1e-3)));
        float open = 0.62 * (openness(reach - in.local.y, air) + openness(reach + in.local.y, air)) + 0.7 * openness(in.dims.x - abs(in.local.x), air);
        float ao = mix(1.0, saturate(0.05 + open * 0.95), inner);
        float side = sign(in.local.z) * in.keyLocal.z;
        float travel = air / max(side, 0.05);
        float escapeY = in.local.y * sign(in.keyLocal.y) + abs(in.keyLocal.y) * travel - reach;
        float escapeX = in.local.x * sign(in.keyLocal.x) + abs(in.keyLocal.x) * travel - in.dims.x;
        float soft = max(s.shape.y * 0.6, travel * 0.42); // 主光是柔光箱：隔得越遠，半影越寬
        float slot = max(smoothstep(-soft, soft, escapeY), smoothstep(-soft, soft, escapeX));
        float key = mix(1.0, slot, inner) * shadowAt(in.p, s, shadowMap, s.base[3].w);

        float3 f0 = mix(float3(0.045), albedo, metal), diffuseColor = albedo * (1 - metal * 0.82);
        float wrap = saturate((dot(n, KEY) + 0.18) / 1.18);
        float3 light = float3(1.0, 0.965, 0.915) * wrap * key * 1.22;
        light += float3(0.80, 0.88, 1.0) * saturate(dot(n, normalize(float3(0.75, 0.05, 0.62)))) * 0.24 * ao;
        light += mix(float3(0.07, 0.07, 0.085), float3(0.28, 0.31, 0.38), saturate(n.y * 0.5 + 0.55)) * ao;
        float3 color = diffuseColor * light;
        color += specular(n, v, KEY, f0, a) * key * 1.5;
        float3 fresnel = f0 + (max(float3(1 - rough), f0) - f0) * pow(1 - saturate(dot(n, v)), 5);
        color += studio(reflect(-v, n), rough) * fresnel * ao * mix(0.55, 1.0, metal);
        // 非金屬外面再上一層釉：窄而亮的高光隨雕塑轉動滑過鰭片邊緣。
        float glaze = (1 - metal) * 0.8;
        color += specular(n, v, KEY, float3(0.04), 0.11) * key * glaze * 1.4;
        color += studio(reflect(-v, n), 0.14) * (0.03 + 0.55 * pow(1 - saturate(dot(n, v)), 5)) * ao * glaze;
        float rim = pow(saturate(dot(n, RIM_A)), 2) * 0.55 + pow(saturate(dot(n, RIM_B)), 2) * 0.28;
        color += (0.35 * plain + 0.10) * rim * mix(0.35, 1.0, ao);
        // 脈衝照亮前方的鰭片，以及從旁邊交叉過去的另一段緞帶；發光的那幾片自己不重複計算。
        color += pulseLight(in.p, n, s, 34) * (diffuseColor * 0.9 + f0 * 0.5 + 0.03) * mix(0.35, 1.0, ao) * (1 - hot.x) * 1.5;
        // 淺色材質的板面往導軌方向壓暗，正對光的寬面也不會白成一片：淺色桌布上靠明暗分出每一片，不靠描邊。
        float pale = smoothstep(0.35, 0.75, luma(plain)), along = saturate(abs(in.local.x) / max(in.dims.x, 1e-3));
        float3 core = mix(float3(0.50, 0.51, 0.58), float3(0.95, 0.94, 0.93), along * along);
        color *= mix(float3(1), core, pale * inner);
        // 遠處稍暗：在透明背景上也看得出前後。
        color *= mix(0.66, 1.05, smoothstep(-0.85, 0.75, in.view.z));
        // 脈衝經過時材質本身變成脈衝色並自己發光；尖端只在大聲時接住一點光。
        color = mix(color, charge * mix(0.34, 1.05, saturate(luma(light) * 0.85)), hot.x * 0.62);
        color += mix(plain, charge, 0.5) * hot.y * 0.55;
        // 霓虹、極光：底色本身是燈管，能量越高、越靠近尖端越亮。
        float3 lamp = lampColor(s, in.dims.z);
        color += lamp * s.base[2].w * lampHeat(in) * (1 - hot.x);
        return color;
    }
    fragment float4 fin_fragment(FinOut in [[stage_in]], constant Scene &s [[buffer(1)]], depth2d<float> shadowMap [[texture(0)]]) {
        return dither(float4(softClip(toSRGB(shadeFin(in, s, shadowMap))), 1), in.position.xy);
    }

    inline float3 shadeRail(FinOut in, constant Scene &s) {
        float3 n = normalize(in.n), v = normalize(float3(0, 0, 1 / s.forward.w) - in.view);
        float3 plain = baseColor(s, in.dims.z), metalColor = mix(float3(0.05), plain, s.lightUp.w);
        float3 color = metalColor * (0.25 + 0.6 * saturate(dot(n, KEY))) + studio(reflect(-v, n), 0.3) * metalColor * 0.6;
        return mix(color, pulseColor(s) * 1.25, saturate(in.state.y * 1.2 + in.state.z * 0.8));
    }
    fragment float4 rail_fragment(FinOut in [[stage_in]], constant Scene &s [[buffer(1)]]) { return float4(softClip(toSRGB(shadeRail(in, s))), 1); }

    // 光暈來源（半解析度）：只有脈衝與尖端發光，其他部分是黑色遮擋。
    inline float4 finGlow(FinOut in, constant Scene &s) {
        float2 hot = heat(in);
        float3 lamp = toSRGB(lampColor(s, in.dims.z)) * s.base[2].w * lampHeat(in) * 0.7;
        return float4((toSRGB(glowColor(s, in.dims.z)) * (hot.x * hot.x * 0.85 + hot.y * 0.22) + lamp) * s.pulse.w, 1);
    }
    fragment float4 fin_glow_fragment(FinOut in [[stage_in]], constant Scene &s [[buffer(1)]]) { return finGlow(in, s); }
    fragment float4 rail_glow_fragment(FinOut in [[stage_in]], constant Scene &s [[buffer(1)]]) {
        return float4(toSRGB(glowColor(s, in.dims.z)) * saturate(in.state.y + in.state.z * 0.7) * s.pulse.w, 1);
    }

    // MARK: 投影陰影貼圖
    struct DepthOut { float4 position [[position]]; };
    vertex DepthOut fin_depth_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                                     constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]]) {
        uint i = iid * uint(s.offset.w);
        float3 p = finPoint(vertices[vid], frames[i], states[i], s).p / s.lightRight.w;
        DepthOut out;
        out.position = float4(dot(p, s.lightRight.xyz), dot(p, s.lightUp.xyz), 0.5 - 0.5 * dot(p, s.lightDir.xyz), 1);
        return out;
    }

    // MARK: 地面：從上方看的遮蔽量（存在 A），模糊後貼在地面；脈衝灑下的光另外用解析式計算
    constant float2 GROUND = float2(1.75, 0.95);
    struct GroundOut { float4 position [[position]]; float4 color; float2 uv; };
    inline GroundOut groundShadow(float3 p, constant Scene &s) {
        float height = p.y - s.accent.w;
        float2 g = p.xz + float2(0.16, -0.10) * height; // 光從左上方來，影子往右後方偏一點
        GroundOut out;
        out.uv = g / GROUND * 0.5 + 0.5;
        out.position = float4(g.x / GROUND.x, -g.y / GROUND.y, 0, 1);
        float near = 1 / (1 + 2.2 * max(height, 0.0));
        out.color = float4(0, 0, 0, near);
        return out;
    }
    vertex GroundOut fin_ground_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                                       constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]]) {
        uint i = iid * uint(s.offset.w);
        const device FinState &st = states[i];
        return groundShadow(finPoint(vertices[vid], frames[i], st, s).p, s);
    }
    fragment float4 fin_ground_fragment(GroundOut in [[stage_in]]) { return in.color; }

    vertex GroundOut ground_vertex(uint vid [[vertex_id]], constant Scene &s [[buffer(1)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        float2 g = (c * 2 - 1) * GROUND;
        GroundOut out;
        out.position = project(toView(float3(g.x, s.accent.w, g.y), s), s);
        out.uv = c;
        out.color = float4(0);
        return out;
    }
    fragment float4 ground_fragment(GroundOut in [[stage_in]], constant Scene &s [[buffer(1)]], texture2d<float> shadow [[texture(0)]]) {
        float4 c = shadow.sample(linearZero, in.uv);
        float2 px = in.position.xy, size = s.viewport.xy, e = min(px, size - px) / s.viewport.z;
        // 淡出距離跟著視窗放大：固定幾 pt 在大視窗裡會變成一條看得出來的水平切線。
        float2 soft = max(float2(26, 16), size / s.viewport.z * float2(0.06, 0.15));
        float edge = smoothstep(2.0, soft.x, e.x) * smoothstep(1.0, soft.y, e.y);
        float2 border = smoothstep(0.0, 0.16, min(in.uv, 1 - in.uv));
        edge *= border.x * border.y;
        float alpha = (1 - exp(-c.a * 0.85)) * 0.42 * edge;
        // 懸空的光源照在地上是一片大而柔的光池：離地越高越寬、越淡（cos⁴ 衰減）。
        float2 g = (in.uv * 2 - 1) * GROUND;
        float3 pool = float3(0);
        for (int i = 0; i < int(s.lightDir.w); i++) {
            float4 lamp = s.lamp[i];
            float2 d = g - lamp.xz;
            float h = max(lamp.y - s.accent.w, 0.12), h2 = h * h, e = h2 / (h2 + dot(d, d));
            pool += toSRGB(glowColor(s, s.tone[i / 4][i % 4])) * lamp.w * e * e * (0.30 / (0.12 + h2));
        }
        float3 spill = (1 - exp(-pool * 0.55)) * 0.44 * edge * s.pulse.w;
        // 光帶著自己的 alpha：淺色桌布上是乾淨的染色，而不是一團灰。
        float cover = saturate(max(spill.r, max(spill.g, spill.b)) * 0.85);
        float3 ground = float3(0.012, 0.014, 0.022) * alpha;
        return dither(float4(spill + ground * (1 - cover), alpha + cover * (1 - alpha)), px);
    }
    """ + MobiusCutShaders.source)
}
