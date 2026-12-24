/// 鳳凰的 MSL（自動接在 `GPUShaders.common` 後面）：共用定義與羽毛。火與頭部在另外兩個檔案，這裡接成一份。
enum PhoenixShaders {
    static let source = GPUShader(common + feather + PhoenixHeadShaders.source + PhoenixFireShaders.source)

    private static let common = """
    struct PhoenixFrame {
        float4 view;    // 寬、高（px），z 每單位（視窗高）的 px，w 每 pt 的 px
        float4 deep;    // 羽根的深色；w 火焰流動的相位（秒）
        float4 body;    // 羽身；w 音樂播放的程度
        float4 bright;  // 羽尖；w 細節 0 低 / 1 中 / 2 高
        float4 hot;     // 火芯；w 動態強度
        float4 gold;    // 喙、眼、羽軸；w 1 表示中性配色（銀鳳凰）
        float4 drop;    // x 經過秒數（沒有爆點時很大）、y 強度、z 張力（平滑過）、w 種子
        float4 head;    // xy 位置、z 傾斜、w 不透明度
        float4 state;   // x 頭胸的發熱、y 火浪前緣、z 小鼓、w 音量
    };
    struct PhoenixFeather { float4 spine, form, fire, look; };

    // 流動的相位每 PHOENIX_PERIOD 秒回到 0。噪聲每 128 格重複一次，所以乘在相位上的倍率是 0.05 的倍數時接得起來。
    constant float PHOENIX_PERIOD = \(PhoenixMotion.flowPeriod);
    inline float phoenixNoise(float2 p) {
        float2 i = floor(p), f = p - i;
        i -= 128.0 * floor(i / 128.0);
        float2 j = select(i + 1.0, float2(0), i > 126.5);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(hash21(i), hash21(float2(j.x, i.y)), f.x), mix(hash21(float2(i.x, j.y)), hash21(j), f.x), f.y);
    }
    // 只有 z（時間）重複。
    inline float phoenixNoise3(float3 p) {
        float3 i = floor(p), f = p - i;
        i.z -= 128.0 * floor(i.z / 128.0);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float4 low, high;
        for (int k = 0; k < 4; k++) {
            float2 at = i.xy + float2(k & 1, k >> 1);
            low[k] = hash31f(float3(at, i.z));
            high[k] = hash31f(float3(at, i.z > 126.5 ? 0.0 : i.z + 1.0));
        }
        float4 c = mix(low, high, f.z);
        return mix(mix(c.x, c.y, f.x), mix(c.z, c.w, f.x), f.y);
    }

    inline float4 phoenixPosition(float2 p, constant PhoenixFrame &f) {
        return float4(p * f.view.z * 2.0 / f.view.xy, 0, 1);
    }
    // 火的溫度：深色的外緣、飽和的焰身、最熱的芯；永遠不到純白。
    inline float3 phoenixRamp(float t, constant PhoenixFrame &f) {
        float3 c = mix(f.deep.rgb * 0.9, f.body.rgb, smoothstep(0.0, 0.42, t));
        c = mix(c, f.bright.rgb, smoothstep(0.38, 0.78, t));
        return mix(c, f.hot.rgb, smoothstep(0.76, 1.15, t));
    }
    // 光變成 premultiplied 的火焰。中性配色沒有色相，外焰刻意壓暗成銀灰，淺色桌布上才看得見。
    inline float4 phoenixFlame(float3 c, constant PhoenixFrame &f) {
        float a = saturate(max(c.r, max(c.g, c.b)) * 0.97);
        return float4(c * mix(1.0, mix(0.46, 0.92, smoothstep(0.45, 1.0, a)), f.gold.w), a);
    }
    """

    private static let feather = """
    struct PhoenixVane {
        float4 position [[position]];
        float2 at;                 // x 沿羽軸（1 是羽尖，之後是火舌）、y 橫向（以半寬為 1）
        float2 world;
        float4 fire [[flat]];
        float4 look [[flat]];
        float4 geo [[flat]];       // x 半寬 px、y 長寬比、z 被蓋住的一側、w 全長（含火舌）
    };

    constant int PHOENIX_SEGMENTS = 18;

    inline float phoenixHeading(float t, PhoenixFeather q, bool isStreamer, constant PhoenixFrame &f) {
        float a = q.spine.z;
        if (isStreamer) {
            float r = 1.0 - min(t, 1.0);
            a += q.form.y * (1.0 - r * r) + q.form.z * pow(t, 6.0);
            a += q.fire.z * 0.34 * t * sin(6.2 * t - f.deep.w * (978.0 * TAU / PHOENIX_PERIOD) + q.look.y * 6.28);
        } else {
            a += q.form.y * t + q.form.z * t * t;
        }
        if (t > 1.0) {
            // 羽尖之後是火：慢慢轉向上方，並隨氣流左右飄。
            float up = PI * 0.5 - a;
            up -= TAU * round(up / TAU);
            float s = t - 1.0;
            a += clamp(up, -1.2, 1.2) * min(1.0, s * 1.1) + 0.9 * s * (phoenixNoise(float2(f.deep.w * 2.6 - s * 3.0, q.look.y * 91.0)) - 0.5);
        }
        return a;
    }

    vertex PhoenixVane phoenix_feather_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                              const device PhoenixFeather *feathers [[buffer(1)]], constant PhoenixFrame &f [[buffer(0)]]) {
        PhoenixFeather q = feathers[iid];
        PhoenixVane out;
        out.at = 0; out.world = 0;
        out.fire = q.fire;
        out.look = q.look;
        out.geo = 0;
        if (q.look.w <= 0.003 || q.spine.w <= 0.0) { out.position = float4(2, 2, 0, 1); return out; }
        bool isStreamer = q.look.x > 1.5 && q.look.x < 2.5;
        bool burns = !isStreamer && q.fire.z > 0.01;
        float reach = burns ? 1.0 + 0.85 * q.fire.z : 1.0;
        float t = float(vid / 2) / float(PHOENIX_SEGMENTS) * reach;
        float2 p = q.spine.xy;
        // 中點法積分羽軸；段數夠讓長帶也平滑。
        const int steps = isStreamer ? 14 : 7;
        float h = t / float(steps);
        for (int i = 0; i < steps; i++) {
            float a = phoenixHeading((float(i) + 0.5) * h, q, isStreamer, f);
            p += float2(cos(a), sin(a)) * h * q.spine.w;
        }
        float a = phoenixHeading(t, q, isStreamer, f);
        float half_ = max(q.form.x, 0.8 / f.view.z);
        float margin = 1.28 + 1.6 / (half_ * f.view.z);
        float side = (vid & 1) ? 1.0 : -1.0;
        p += float2(-sin(a), cos(a)) * side * half_ * margin;
        out.position = phoenixPosition(p, f);
        out.at = float2(t, side * margin);
        out.world = p;
        out.geo = float4(half_ * f.view.z, q.spine.w / half_, q.form.w, reach);
        return out;
    }

    // 一片鱗狀的羽毛：s 沿羽軸 0…1，回傳半寬。
    inline float phoenixShard(float s) { return 0.60 * sqrt(max(0.0, 1.0 - pow(saturate((s - 0.30) / 0.70), 1.7))) * smoothstep(-0.2, 0.25, s); }

    // 卵：炭黑的羽毛像松果一樣一層層包起來，裡面的火由縫隙透出來。p 以卵的半寬為 1（y 向上）。
    // gather 是成形的程度，burst 0…1 是裂開的程度。
    inline float4 phoenixEgg(float2 p, float px, float gather, float burst, constant PhoenixFrame &f) {
        float swell = 1.0 + 0.10 * burst;
        p /= swell;
        float girth = sqrt(max(0.0, 1.0 - p.y * p.y)) * (1.0 - 0.15 * p.y) * 0.96;
        float cover = saturate((girth - abs(p.x)) * px * 0.8 + 0.5) * step(abs(p.y), 1.0);
        if (cover <= 0.0) return 0;
        float sx = clamp(p.x / max(girth, 1e-3), -0.999, 0.999);
        float along = asin(sx) / PI, depth = sqrt(1.0 - sx * sx) * sqrt(max(0.0, 1.0 - 0.8 * p.y * p.y));
        float v = (1.0 - asin(clamp(p.y, -1.0, 1.0)) / (PI * 0.5)) * 4.0;
        // 上排蓋住下排：先看上一排的羽尖有沒有蓋到這裡。
        float edge = 1e3, s = 0, u = 0, id = 0;
        for (int k = 2; k >= 0; k--) {
            float row = floor(v) - float(k), local = (v - row) / 2.35;
            float columns = 9.0, c = along * columns + (fmod(abs(row), 2.0) > 0.5 ? 0.5 : 0.0);
            float across = c - floor(c) - 0.5;
            float inside = phoenixShard(local) - abs(across);
            if (local < 1.0 && inside > 0) { s = local; u = across; id = row * 17.0 + floor(c); edge = min(edge, 1e3); break; }
            edge = min(edge, length(float2(-inside, max(0.0, local - 0.9) * 0.8)));
        }
        float tone = hash11(id + 40.0);
        float light = 0.40 + 0.75 * saturate(0.55 * depth - 0.45 * sx + 0.35 * p.y);
        float stripe = 0.5 + 0.5 * cos(TAU * (s * 9.0 - abs(u) * 8.0));
        float3 coal = mix(f.deep.rgb * 0.55, float3(luma(f.deep.rgb)) * 0.7, 0.35) * light * (0.65 + 0.5 * tone) * (0.45 + 0.75 * s);
        coal *= 1.0 - 0.22 * stripe * smoothstep(50.0, 120.0, px);
        coal += f.body.rgb * 0.10 * smoothstep(0.045, 0.0, abs(u)) * (1.0 - s) * light;
        // 縫隙裡的火：貼著上排羽緣最亮，靠近中央與下方更熱，像呼吸一樣明滅。
        float breath = 0.78 + 0.44 * phoenixNoise(float2(p.x * 1.6 + 5.0, p.y * 1.6 - f.deep.w * 0.9));
        float core = saturate(1.05 - length(p * float2(0.85, 0.95) + float2(0, 0.12)));
        float seam = exp(-edge * mix(7.0, 2.2, burst)) * depth;
        float fire = seam * (0.32 + 1.7 * core) * breath * gather * gather + burst * (0.35 + 0.9 * core);
        float3 c = coal * (1.0 - saturate(fire * 0.8)) + phoenixRamp(0.10 + 0.66 * fire, f) * fire;
        // 右緣一道很暗的背光，輪廓在深色桌布上仍看得出來。
        float rim = smoothstep(0.55, 0.05, depth);
        c += f.body.rgb * rim * 0.16 * (0.5 + 0.5 * sx);
        return float4(c, 1.0) * cover * 0.97;
    }

    inline float phoenixProfile(int kind, float t, float ratio, float across, float covered) {
        switch (kind) {
            case 0: { // 飛羽：外側的羽片較窄，羽尖收成圓弧
                float open = 0.10 + 0.90 * smoothstep(0.02, 0.24, t);
                float tip = 1.0 - pow(saturate((t - 0.58) / 0.42), 2.3);
                return open * sqrt(max(tip, 0.0)) * (across * covered > 0 ? 0.66 : 1.0);
            }
            case 2: { // 長帶：細長的羽軸帶著鬆散的羽枝，末端是一隻眼
                float x = (t - 1.0) * ratio + 1.5;
                float eye = x < 0 ? exp(-x * x * 0.36) : sqrt(max(0.0, 1.0 - x * x * 0.45));
                return max(0.17 * smoothstep(0.0, 0.1, t) * step(x, 0.0), 0.96 * eye);
            }
            case 4: { // 冠羽：細柄、末端一滴
                float x = (t - 0.74) / 0.26;
                return max(0.16 * step(x, 0.0), 0.95 * (x < 0 ? exp(-x * x * 1.6) : pow(max(0.0, 1.0 - x * x), 0.8)));
            }
            case 5: return pow(max(0.0, 1.0 - pow(abs(2.0 * t - 1.0), 2.2)), 0.6);
            case 6: return sqrt(max(0.0, 1.0 - pow(2.0 * t - 1.0, 2.0)));
            case 7: { // 尾扇
                float tip = 1.0 - pow(saturate((t - 0.7) / 0.3), 2.0);
                return (0.2 + 0.8 * smoothstep(0.0, 0.7, t)) * sqrt(max(tip, 0.0));
            }
            default: { // 覆羽與胸羽：寬而圓，尖端略收
                float open = 0.35 + 0.65 * smoothstep(0.0, 0.40, t);
                float tip = 1.0 - pow(saturate((t - 0.42) / 0.58), 2.1);
                return open * pow(max(tip, 0.0), 0.62);
            }
        }
    }

    fragment float4 phoenix_feather(PhoenixVane in [[stage_in]], constant PhoenixFrame &f [[buffer(0)]]) {
        float t = in.at.x, x = in.at.y, ax = abs(x), px = in.geo.x, ratio = in.geo.y, seed = in.look.y;
        bool isGiant = in.look.x > 8.0;
        int kind = isGiant ? 0 : int(in.look.x + 0.5);
        float detail = f.bright.w;
        float opacity = in.look.w;
        if (isGiant) {
            // 火浪掃過的地方，巨翼已經燒完。
            float edge = in.look.x - 10.10 + 0.16 * (vnoise(in.world * 9.0 + 3.0) - 0.5);
            opacity *= smoothstep(edge - 0.10, edge + 0.08, length(float2(in.world.x, in.world.y * 0.55 + 0.05)));
            // 靠近視窗邊緣就燒散成不規則的火舌，不會露出矩形。
            float2 frame = abs(in.world) * f.view.z * 2.0 / f.view.xy;
            float burn = mix(hash11(seed * 173.0), phoenixNoise(float2(x * 2.6 + seed * 40.0, t * ratio * 0.45 - f.deep.w * 3.0)), 0.6);
            opacity *= smoothstep(1.06, 0.70, max(frame.x, frame.y * 0.98) + 0.46 * (burn - 0.45));
        }
        float heat = in.fire.x, reach = in.fire.y, flame = kind == 2 ? 0.0 : in.fire.z, ash = in.fire.w;

        if (kind == 6) {
            return phoenixEgg(float2(x, 1.0 - 2.0 * t), px, heat, reach, f) * opacity;
        }

        float w = phoenixProfile(kind, t, ratio, x, in.geo.z);
        float barb = t * ratio - ax * 1.05;                     // 羽枝斜向羽尖
        float cover = saturate((w - ax) * px + 0.5) * step(t, 1.0);
        bool hasVane = kind == 0 || kind == 1 || kind == 3 || kind == 7;
        float seam = 0;
        if (hasVane && detail > 0.5 && px > 4.0) {
            // 羽枝偶爾裂開：缺口由羽緣往羽軸收窄。
            float cell = barb * 0.75 + seed * 31.0, id = floor(cell);
            float depth = ax / max(w, 0.05) - 0.30 - 0.4 * hash21(float2(id, seed * 57.0));
            if (hash21(float2(id, seed * 91.0 + (x > 0 ? 7.0 : 0.0))) > 0.62 && depth > 0) {
                float gap = 0.16 * depth, d = abs(fract(cell) - 0.5);
                seam = (1.0 - smoothstep(gap * 0.6, gap + 0.9 / px, d)) * smoothstep(0.0, 0.12, depth);
                cover *= 1.0 - seam * (kind == 0 ? 0.92 : 0.45);
            }
        }

        // 羽色：根部深、羽身飽和、羽尖亮。
        float3 col = mix(f.deep.rgb, f.body.rgb, smoothstep(0.04, 0.62, t));
        col = mix(col, f.bright.rgb, smoothstep(0.52, 1.02, t) * (kind == 0 ? 0.80 : 0.62));
        if (kind == 3 || kind == 5) col = mix(f.deep.rgb * 1.1, mix(f.body.rgb, f.bright.rgb, saturate(in.look.z * 1.35 - 0.72)), smoothstep(0.12, 0.80, t));
        if (kind == 7) col = mix(f.deep.rgb * 0.8, f.body.rgb, smoothstep(0.2, 1.0, t));
        float exposed = -x * in.geo.z;                          // 正值是沒有被鄰羽蓋住的一側
        float shade = in.look.z * (0.80 + 0.26 * smoothstep(-0.8, 0.8, exposed));
        shade *= mix(0.42, 1.0, smoothstep(0.0, hasVane ? 0.50 : 0.12, t));   // 被上一排蓋住的根部
        shade *= 0.90 + 0.10 * cos(ax * 2.6);
        float period = px / 5.0;
        float fine = smoothstep(1.7, 3.4, period);
        float stripe = 0.5 + 0.5 * cos(TAU * 5.0 * barb);
        if (hasVane) shade *= 1.0 - 0.26 * fine * stripe;
        if (hasVane && detail > 1.5 && px > 34.0) shade *= 1.0 - 0.14 * (0.5 + 0.5 * cos(TAU * 15.0 * barb)) * smoothstep(34.0, 60.0, px);
        // 羽緣：外露的一側一道亮邊，另一側壓暗，層次才分得開。
        float rim = smoothstep(2.4 / px + 0.10, 0.0, w - ax) * step(ax, w);
        if (hasVane) shade *= 1.0 - 0.34 * rim * step(exposed, 0.0);
        // 暗處往羽身的色相走，亮黃壓暗才不會變成橄欖綠。
        float3 tint = f.body.rgb / max(1e-3, max(f.body.r, max(f.body.g, f.body.b)));
        col *= shade * mix(mix(float3(1), tint, 0.62), float3(1), smoothstep(0.45, 1.05, shade));
        if (hasVane) col += f.bright.rgb * rim * step(0.0, exposed) * 0.20 * smoothstep(0.15, 0.7, t);

        // 熱由羽根往外亮；羽軸與羽枝最先發光。
        float front = smoothstep(reach + 0.16, reach - 0.22, t);
        float glow = heat * front * (hasVane ? (0.42 + 0.58 * exp(-ax * ax * 5.0)) * (0.80 + 0.35 * fine * (stripe - 0.5)) : 0.8);
        float3 lava = phoenixRamp(0.30 + 0.62 * glow, f);
        col = mix(col, lava * (0.62 + 0.38 * min(shade, 1.1)), saturate(glow * 0.85)) + lava * max(0.0, glow - 0.55) * 0.55;

        // 羽軸。
        if (kind != 5) {
            float thick = max(0.075 * (1.0 - 0.7 * t), 0.55 / px);
            float shaft = saturate(1.0 - (ax - thick) * px) * step(ax, thick + 1.0 / px) * smoothstep(1.0, 0.72, t) * smoothstep(0.02, 0.16, t);
            float strength = (kind == 0 ? (isGiant ? 0.40 : 0.62) : (kind == 2 || kind == 4 ? 0.85 : 0.22)) * min(1.0, px / 7.0);
            col = mix(col, mix(f.gold.rgb, f.hot.rgb, saturate(glow)) * (0.62 + 0.38 * in.look.z), shaft * strength);
        }
        if (kind == 2 || kind == 4) {
            float2 e = kind == 2 ? float2((t - 1.0) * ratio * 0.72 + 1.02, x) : float2((t - 0.78) * ratio * 0.40, x);
            float r = length(e);
            float inside = smoothstep(1.15, 0.85, r);
            float3 eye = mix(f.gold.rgb * 0.95, f.body.rgb * 1.05, smoothstep(0.86, 0.66, r));
            eye = mix(eye, f.deep.rgb * 0.75, smoothstep(0.60, 0.44, length(e - float2(0.10, 0))));
            eye = mix(eye, mix(f.hot.rgb, f.gold.rgb, 0.3), smoothstep(0.30, 0.16, length(e - float2(0.16, 0))));
            eye += phoenixRamp(0.9, f) * max(0.0, heat - 0.2) * 0.75 * smoothstep(1.0, 0.1, r);
            if (px > 3.0) col = mix(col, eye, inside); else col = mix(col, f.gold.rgb * (0.8 + 0.4 * heat), inside);
            // 長帶兩側鬆散的羽枝。
            if (kind == 2 && detail > 0.5) {
                float s = t * ratio * 2.6 - ax * 3.4 - ax * ax * 1.2;
                float wisp = (0.55 + 0.45 * hash21(float2(floor(s), seed * 13.0))) * smoothstep(0.02, 0.22, t);
                float line = smoothstep(0.42, 0.10, abs(fract(s) - 0.5)) * smoothstep(wisp, wisp * 0.35, ax);
                float add = line * (1.0 - cover) * 0.80 * smoothstep(1.5, 4.0, px);
                col = mix(col, mix(f.body.rgb, f.bright.rgb, 0.35) * (0.8 + heat * 0.5), add / max(cover + add, 1e-3));
                cover = saturate(cover + add);
            }
        }

        // 張力：燒成炭，裂縫裡還有餘火。
        if (ash > 0) {
            float crack = vnoise(float2(barb * 1.6 + seed * 40.0, x * 2.0 + seed * 9.0));
            float ember = smoothstep(0.10, 0.0, abs(crack - 0.5)) * 0.65 + rim * 0.55;
            float3 coal = mix(f.deep.rgb * 0.22, float3(luma(f.deep.rgb)) * 0.34, 0.4) * (0.6 + 0.6 * in.look.z * smoothstep(0.0, 0.6, t));
            coal += phoenixRamp(0.42 + 0.35 * ember, f) * ember * (0.30 + 0.85 * f.drop.z * f.drop.z) * smoothstep(0.1, 0.5, t);
            col = mix(col, coal, ash);
        }

        float a = 0.95 * cover * opacity;
        float4 result = float4(col * a, a);

        // 羽尖化成火舌：羽片被噪聲咬掉，火絲沿著羽毛的方向往外流。
        if (flame > 0.01 && t > 0.45) {
            float flow = f.deep.w;
            float run = t * ratio * 0.42;
            float n = phoenixNoise(float2(run * 2.2 - flow * 5.0, x * 1.6 + seed * 50.0));
            float bite = smoothstep(0.66, 1.02, t) * min(1.0, flame * 2.2);
            result *= 1.0 - smoothstep(-0.06, 0.14, bite * 1.05 - n);
            float q = (t - 0.45) / (in.geo.w - 0.45);
            float sway = (phoenixNoise(float2(run * 1.1 - flow * 3.4, seed * 77.0)) - 0.5) * 1.5 * q;
            float fx = x + sway;
            float body = 0.92 * smoothstep(0.0, 0.22, q) * pow(1.0 - q, 0.65);
            float edge = smoothstep(body + 0.04, body * 0.25, abs(fx));
            float strand = phoenixNoise(float2(fx * 3.1 + seed * 19.0, run * 1.5 - flow * 6.2));
            if (detail > 0.5) strand = mix(strand, phoenixNoise(float2(fx * 7.0 + seed * 5.0, run * 2.6 - flow * 8.0)), 0.42);
            float I = edge * (0.25 + 1.45 * strand * strand) * (1.0 - q * q) * smoothstep(0.0, 0.3, q) * (0.55 + 0.75 * heat) * min(1.0, flame * 4.0);
            float3 c = phoenixRamp(0.12 + 0.85 * I, f) * saturate(I * 1.7);
            float4 fire = phoenixFlame(c * opacity, f);
            result = float4(fire.rgb + result.rgb * (1.0 - fire.a * 0.85), fire.a + result.a * (1.0 - fire.a));
        }
        return result;
    }
    """
}
