/// 火：雙翼後面的火幕（輪廓就是頻譜）、重生的火柱與火浪、火星，以及最後的合成。
enum PhoenixFireShaders {
    static let source = """
    // MARK: 火幕

    struct PhoenixCurtainOut {
        float4 position [[position]];
        float2 at;                 // x 由左翼尖 0 到右翼尖 1，y 離翼緣的高度（單位是視窗高）
        float level;
    };

    constant float PHOENIX_FLAME = 0.42;

    vertex PhoenixCurtainOut phoenix_curtain_vertex(uint vid [[vertex_id]], const device float4 *ridge [[buffer(1)]], constant PhoenixFrame &f [[buffer(0)]]) {
        uint i = vid / 2;
        float4 r = ridge[i];
        float v = (vid & 1) ? PHOENIX_FLAME : -0.07;
        float2 d = float2(cos(r.w), sin(r.w));
        PhoenixCurtainOut out;
        out.position = phoenixPosition(r.xy + d * v, f);
        out.at = float2(float(i) / 64.0, v);
        out.level = r.z;
        return out;
    }

    fragment float4 phoenix_curtain(PhoenixCurtainOut in [[stage_in]], constant PhoenixFrame &f [[buffer(0)]]) {
        float level = in.level, y = in.at.y, s = in.at.x * 58.0, flow = f.deep.w;
        if (level < 0.004) return 0;
        float lift = max(0.0, y);
        float sway = (phoenixNoise(float2(s * 0.42, y * 4.6 - flow * 1.5)) - 0.5) * (1.0 + 9.0 * lift);
        float X = s + sway;
        float tongue = phoenixNoise(float2(X * 0.95 + 7.0, y * 3.0 - flow * 1.15));
        float height = 0.030 + 0.40 * level * (0.42 + 0.95 * tongue);
        float q = lift / height;
        if (q >= 1.0) return 0;
        float strand = phoenixNoise(float2(X * 2.3 + 3.0, y * 7.5 - flow * 3.4));
        if (f.bright.w > 0.5) strand = mix(strand, phoenixNoise(float2(X * 5.2 + sway * 2.0, y * 12.0 - flow * 5.0)), 0.45);
        float ridge = 1.0 - abs(2.0 * strand - 1.0);
        float I = (1.0 - q) * (1.0 - q * 0.4) * (0.16 + 1.15 * ridge * ridge) * smoothstep(0.0, 0.10, level) * (0.60 + 0.55 * level);
        I *= smoothstep(-0.07, -0.01, y) * smoothstep(PHOENIX_FLAME, PHOENIX_FLAME * 0.72, y);
        float3 c = phoenixRamp(0.05 + 1.05 * I * (1.0 - 0.45 * q), f) * saturate(I * 1.5);
        return phoenixFlame(c, f) * f.body.w;
    }

    // MARK: 火柱與火浪（只在爆點期間畫）

    fragment float4 phoenix_blaze(FullscreenOut in [[stage_in]], constant PhoenixFrame &f [[buffer(0)]]) {
        float2 p = (in.uv - 0.5) * f.view.xy / f.view.z * float2(1, -1);
        float age = f.drop.x, flow = f.deep.w;
        float3 c = 0;
        float cover = 0;
        // 火柱：由裂開的卵往上竄，再散開。
        float column = smoothstep(-0.01, 0.03, age + 0.017) * (1.0 - smoothstep(0.26, 0.66, age));
        if (column > 0.002) {
            float up = p.y + 0.24, top = 1.25 * (1.0 - exp(-(age + 0.02) / 0.055));
            float sway = (phoenixNoise(float2(p.y * 5.0 - flow * 5.0, 3.0)) - 0.5) * 0.10 * saturate(up * 2.0);
            float width = (0.055 + 0.10 * smoothstep(0.0, 0.3, age) + 0.10 * exp(-up * up * 14.0)) * (0.75 + 0.5 * saturate(up));
            float x = (p.x + sway) / width;
            float strand = phoenixNoise(float2(x * 3.0 + 11.0, up * 5.0 - flow * 9.0));
            strand = mix(strand, phoenixNoise(float2(x * 7.0, up * 9.0 - flow * 13.0)), 0.45);
            float ridge = 1.0 - abs(2.0 * strand - 1.0);
            float I = exp(-x * x * 1.5) * (0.42 + 0.95 * ridge * ridge) * smoothstep(top, top - 0.35, up) * smoothstep(-0.10, 0.10, up) * column;
            float3 fire = phoenixRamp(0.10 + 0.88 * I, f) * saturate(I * 1.6);
            c += fire;
            cover = max(fire.r, max(fire.g, fire.b));
            // 裂開那一瞬間衝出去的一圈斷續火絲。
            float2 o = p * float2(1.0, 0.85) - float2(0, -0.02);
            float ray = vnoise(o / max(length(o), 0.02) * 5.0 + float2(9.0, 4.0 + age * 6.0));
            float ring = abs(length(o) - (0.16 + age * 3.2) - 0.10 * (ray - 0.5));
            float flash = exp(-ring * ring * 5000.0 / (1.0 + age * 60.0)) * exp(-age / 0.09) * smoothstep(0.30, 0.75, ray) * 1.1;
            c += phoenixRamp(0.30 + 0.55 * flash, f) * flash;
            cover = max(cover, flash);
        }
        // 火浪：前緣是一道翻捲的火牆，後面拖著往外拉長的火絲。
        float front = f.state.y;
        if (front > -0.3 && front < 2.2) {
            float2 e = float2(p.x, p.y * 0.55 + 0.05);
            float r = length(e), twist = 0.5 * r;
            float2 ray = float2x2(cos(twist), sin(twist), -sin(twist), cos(twist)) * (e / max(r, 0.02));
            float curlx = phoenixNoise3(float3(ray * 1.8 + 2.0, r * 4.0 - flow * 2.0));
            float finger = phoenixNoise3(float3(ray * 9.0 + 5.0, r * 2.0 - flow * 3.0)) * 0.72 + phoenixNoise3(float3(ray * 24.0, r * 4.0 - flow * 5.0)) * 0.28;
            float d = front - r + (curlx - 0.5) * 0.30 + (finger - 0.6) * 0.52;               // 正值在浪的後面
            float strand = phoenixNoise3(float3(ray * 10.0 + curlx * 1.7, r * 2.6 - flow * 3.6));
            strand = mix(strand, phoenixNoise3(float3(ray * 26.0 + curlx * 3.2, r * 4.4 - flow * 5.4)), 0.42 + 0.30 * saturate(r));
            float ridge = 1.0 - abs(2.0 * strand - 1.0);
            float wall = smoothstep(-0.08, 0.07, d) * exp(-max(0.0, d) * 2.3);
            float I = wall * (0.08 + 1.10 * ridge * ridge) * (0.55 + 0.45 * smoothstep(0.05, 0.6, r)) * (1.0 - smoothstep(1.05, 1.75, front));
            float2 frame = abs(p) * f.view.z * 2.0 / f.view.xy;
            I *= smoothstep(1.02, 0.68, max(frame.x, frame.y * 0.96) + 0.34 * (curlx - 0.45));
            float3 fire = phoenixRamp(0.04 + 0.84 * I, f) * saturate(I * 1.55);
            float a = max(fire.r, max(fire.g, fire.b));
            c = c * (1.0 - a * 0.7) + fire;
            cover = max(cover, a);
        }
        return float4(c * mix(1.0, 0.80, f.gold.w), saturate(cover * 0.97)) * f.drop.y;
    }

    // MARK: 火星與灰燼

    struct PhoenixEmberOut {
        float4 position [[position]];
        float2 at;
        float4 tint [[flat]];      // rgb、亮度
    };

    // 第 id 顆火星在 age 時的位置。kind：0 大鼓的一對渦旋、1 小鼓的羽緣火花、2 平常上升的餘燼、3 爆點、4 張力時飄的灰。
    inline float2 phoenixEmberPath(int kind, float3 h, float side, float age, constant PhoenixFrame &f) {
        if (kind == 0) {
            // 翼下的渦旋對：中心往外往下走，火星繞著它捲開。
            float2 centre = float2(0.40 + 0.42 * (1.0 - exp(-age * 2.2)), -0.06 - 0.15 * (1.0 - exp(-age * 2.6)) + 0.06 * age * age);
            float radius = (0.05 + 0.17 * h.x) * (0.55 + 0.9 * (1.0 - exp(-age * 3.0)));
            float spin = -(TAU * h.y + (1.0 - exp(-age * 1.7)) * (2.6 + 3.2 * (1.0 - h.x)));
            float2 p = centre + float2(cos(spin) * 1.35, sin(spin)) * radius + float2(0.35 * (h.z - 0.5), 0.10 * age * h.z);
            return p * float2(side, 1);
        }
        if (kind == 3) {
            float a = mix(0.15, PI - 0.15, h.x), v = 0.35 + 1.25 * h.y;
            float s = 1.0 - exp(-age * 2.2);
            // 沿著火柱的不同高度甩出去。
            float2 p = float2(0.06 * cos(a), -0.12 + 0.50 * h.z * min(1.0, age * 9.0)) + float2(cos(a) * 1.5, sin(a) * 0.55) * v * s;
            p.y -= 0.18 * age * age * (0.4 + h.z);
            return p + 0.05 * float2(sin(age * 5.0 + h.z * 20.0), cos(age * 4.0 + h.x * 20.0)) * s;
        }
        return 0;
    }

    vertex PhoenixEmberOut phoenix_ember_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device PhoenixFeather *feathers [[buffer(1)]],
                                                constant PhoenixFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(2)]], constant int4 &range [[buffer(3)]]) {
        PhoenixEmberOut out;
        out.position = float4(2, 2, 0, 1); out.at = 0; out.tint = 0;
        float amount = min(f.hot.w, 1.5);
        float2 p = 0, q = 0;
        float size = 1, light = 0, heat = 0.8;
        int id = int(iid), perKick = range.x, perSnap = range.y, idle = range.z;
        float3 h = hash31(float(id) + 11.0);
        float side = h.z > 0.5 ? 1.0 : -1.0;
        if (id < perKick * 6) {
            float4 kick = audio.kicks[id / perKick];
            int n = id % perKick;
            h = hash31(float(n) * 1.7 + kick.w * 911.0);
            side = (n & 1) ? 1.0 : -1.0;
            float life = 0.55 + 0.85 * h.z, age = kick.x + 0.017;
            if (kick.y <= 0 || age >= life || float(n) > float(perKick) * kick.y * kick.y * (0.35 + 0.65 * amount)) return out;
            float t = age / life;
            p = phoenixEmberPath(0, h, side, age, f);
            q = phoenixEmberPath(0, h, side, max(0.0, age - 0.030), f);
            light = kick.y * smoothstep(0.0, 0.06, age) * (1.0 - t) * (1.0 - t) * 1.35;
            heat = 0.88 - 0.42 * t;
            size = 0.65 + 0.85 * h.x;
        } else if (id < (perKick + perSnap) * 6) {
            // 高頻打擊：火花由羽緣彈開。
            int k = id - perKick * 6, n = k % perSnap;
            float4 snap = audio.snaps[k / perSnap];
            h = hash31(float(n) * 2.3 + snap.w * 577.0);
            float life = 0.22 + 0.30 * h.z, age = snap.x + 0.012;
            if (snap.y <= 0 || age >= life || float(n) > float(perSnap) * snap.y * (0.4 + 0.6 * amount)) return out;
            PhoenixFeather w = feathers[side < 0 ? (range.w & 0xffff) + int(h.x * 27.99) : (range.w >> 16) + int(h.x * 27.99)];
            float2 d = float2(cos(w.spine.z + w.form.y * 0.8), sin(w.spine.z + w.form.y * 0.8));
            float2 start = w.spine.xy + d * w.spine.w * (0.72 + 0.3 * h.y);
            float2 v = d * (0.16 + 0.30 * h.y) + float2(0, 0.10 + 0.14 * h.z);
            p = start + v * age - float2(0, 0.45) * age * age;
            q = p - (v - float2(0, 0.9) * age) * 0.024;
            float t = age / life;
            light = (0.35 + 0.65 * snap.y) * (1.0 - t) * 1.25 * w.look.w;
            heat = 1.15;
            size = 0.55 + 0.35 * h.z;
        } else if (id < (perKick + perSnap) * 6 + idle) {
            // 平常慢慢上升的餘燼；張力時變成往下飄的灰。
            float turns = floor((0.08 + 0.096 * h.y) * PHOENIX_PERIOD), turn = f.deep.w * turns / PHOENIX_PERIOD + h.x, t = fract(turn);
            float3 g = hash31(float(id) * 3.1 + fmod(floor(turn), turns) * 17.0);
            float calm = f.drop.z;
            float2 base = float2((g.x * 2.0 - 1.0) * mix(1.12, 0.62, calm), mix(-0.30 + 0.38 * g.y, 0.36 - 0.2 * g.y, calm));
            p = base + float2(0.05 * sin(t * 7.0 + g.z * TAU), mix(0.42, -0.50, calm) * t);
            q = p - float2(0.0015, mix(0.004, -0.002, calm));
            light = f.body.w * sin(t * PI) * (0.22 + 0.45 * f.state.w + 0.25 * calm) * (0.4 + 0.6 * g.z);
            heat = mix(0.70, 0.45, calm);
            size = 0.45 + 0.6 * g.y;
        } else {
            float life = 0.8 + 1.5 * h.z, age = f.drop.x + 0.017;
            if (f.drop.y <= 0 || age >= life) return out;
            h = hash31(float(id) * 1.3 + f.drop.w * 311.0);
            p = phoenixEmberPath(3, h, 1.0, age, f);
            q = phoenixEmberPath(3, h, 1.0, max(0.0, age - 0.028), f);
            float t = age / life;
            light = f.drop.y * smoothstep(0.02, 0.16, age) * (1.0 - t) * 1.4;
            heat = 0.92 - 0.40 * t;
            size = 0.6 + 0.8 * h.x;
        }
        if (light <= 0.004) return out;
        float unit = max(1.0, f.view.z / 155.0);                  // 1 pt 左右
        float radius = max(0.8, size * unit * 0.80) * 1.35;
        float2 a = p * f.view.z, b = q * f.view.z, d = a - b;
        float len = length(d);
        d = len > 0.01 ? d / len : float2(1, 0);
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float stretch = min(len * 0.7, 16.0 * unit);
        float2 at = (a + b) * 0.5 + d * corner.x * (stretch + radius) + float2(-d.y, d.x) * corner.y * radius;
        out.position = float4(at * 2.0 / f.view.xy, 0, 1);
        out.at = corner;
        out.tint = float4(phoenixRamp(heat, f) * mix(1.0, 0.78, f.gold.w), light * sqrt(radius / (radius + stretch * 0.6)));
        return out;
    }

    fragment float4 phoenix_ember(PhoenixEmberOut in [[stage_in]]) {
        float r = dot(in.at, in.at);
        float core = saturate(1.0 - r);
        float I = core * core * in.tint.w * 1.5;
        float3 c = in.tint.rgb * I;
        return float4(c, saturate(max(c.r, max(c.g, c.b)) * 0.95));
    }

    // MARK: 光暈來源與合成

    fragment float4 phoenix_emit(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], constant PhoenixFrame &f [[buffer(0)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float m = max(c.r, max(c.g, c.b));
        return float4(c.rgb * smoothstep(0.62, 1.25, m) * 0.9, 0);
    }

    fragment float4 phoenix_compose(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]],
                                    constant float4 &view [[buffer(0)]]) {
        // 高畫質的來源比輸出大 1.5 倍：四點平均縮回來。
        float2 o = 0.3 / view.xy;
        float4 c = 0.25 * (scene.sample(linearClamp, in.uv + o) + scene.sample(linearClamp, in.uv - o)
            + scene.sample(linearClamp, in.uv + float2(o.x, -o.y)) + scene.sample(linearClamp, in.uv + float2(-o.x, o.y)));
        float3 g = glow.sample(linearClamp, in.uv).rgb;
        g = 1.0 - exp(-g * 0.62);
        float ga = max(g.r, max(g.g, g.b));
        float3 rgb = softClip(c.rgb + g * (1.0 - 0.55 * c.a));
        float a = saturate(c.a + (1.0 - c.a) * ga * 0.92);
        a = max(a, saturate(max(rgb.r, max(rgb.g, rgb.b)) * 0.9));
        float mask = edge_mask(in.position.xy / view.z, view.xy / view.z, view.w);
        return dither(float4(min(rgb, 1.0), a) * mask, in.position.xy);
    }
    """
}
