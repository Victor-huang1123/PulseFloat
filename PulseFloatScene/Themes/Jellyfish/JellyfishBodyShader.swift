/// 水母的身體：傘蓋、腺體、觸手、口腕、傘緣的光點。資料由 `JellyfishSwarm.packed` 提供。
enum JellyfishBodyShader {
    static let source = """
    // 每隻水母 30 個 float4，欄位見 JellyfishSwarm.pack。
    constant int JELLY_STRIDE = 30;
    constant int JELLY_NODES = 20;

    struct Jelly {
        float2 pos; float size, depth;
        float3 U, A, V;          // 傘蓋的座標軸：右、傘頂、垂直兩者（z 朝觀眾）
        float roll, squeeze, margin, level, hue, seed, phase, slow, live, reach, dim, presence;
        float4 spark;
        constant float4 *raw;
    };
    inline Jelly jelly_load(constant float4 *all, uint index) {
        constant float4 *d = all + int(index) * JELLY_STRIDE;
        Jelly j;
        j.raw = d;
        j.pos = d[0].xy; j.size = d[0].z; j.depth = d[0].w;
        float th = d[1].x, pt = d[1].y;
        j.U = float3(cos(th), -sin(th), 0);
        j.A = float3(sin(th) * cos(pt), cos(th) * cos(pt), sin(pt));
        j.V = cross(j.U, j.A);
        j.roll = d[1].z; j.squeeze = d[1].w;
        j.margin = d[2].x; j.level = d[2].y; j.hue = d[2].z; j.seed = d[2].w;
        j.phase = d[3].x; j.slow = d[3].y; j.live = d[3].z; j.reach = d[3].w;
        j.spark = d[4]; j.dim = d[5].x; j.presence = d[5].y;
        return j;
    }
    inline float jelly_band(Jelly j, float t) {
        float x = saturate(t) * 15.0;
        int i = int(x), k = min(15, i + 1);
        return mix(j.raw[6 + i / 4][i % 4], j.raw[6 + k / 4][k % 4], x - float(i));
    }
    // 音訊時鐘推動的波；靜止時換成固定相位。m 必須是整數，時鐘繞回 0 時才不會跳。
    inline float jelly_wave(Jelly j, float m, float offset) { return mix(sin(offset), sin(offset + m * j.phase), j.live); }

    // 傘蓋的剖面：u 0 傘頂…1 傘緣；放鬆時寬而扁，收縮時高而窄、傘緣內捲。單位是傘蓋半徑。
    inline float3 jelly_bell(Jelly j, float u, float phi) {
        float c = mix(j.squeeze, j.margin, smoothstep(0.25, 1.0, u));
        float a = u * (1.60 + 0.46 * c);
        float r = jelly_pow(max(sin(a), 0.0), 0.88) * (1.07 - 0.47 * c);
        float h = (0.60 + 0.46 * c) * cos(a) - 0.18;
        float skirt = smoothstep(0.72, 1.0, u);
        r += (0.055 * (1.0 - c) + 0.022 * jelly_wave(j, 1, phi * 3.0 + j.seed * 9.0) + 0.016 * sin(phi * 8.0)) * skirt;
        h += 0.022 * jelly_wave(j, 1, phi * 4.0 - 1.3) * skirt;
        return float3(r * cos(phi), h, r * sin(phi));
    }
    inline float3 jelly_turn(Jelly j, float3 p) { return j.U * p.x + j.A * p.y + j.V * p.z; }

    // 中線上 s（0…1）的位置與收縮量。
    inline float3 jelly_spine(Jelly j, float s) {
        float x = saturate(s) * float(JELLY_NODES - 1);
        int i = min(int(x), JELLY_NODES - 2);
        float f = x - float(i);
        float3 a = j.raw[10 + max(0, i - 1)].xyz, b = j.raw[10 + i].xyz, c = j.raw[11 + i].xyz, d = j.raw[10 + min(JELLY_NODES - 1, i + 2)].xyz;
        return b + 0.5 * f * (c - a + f * (2.0 * a - 5.0 * b + 4.0 * c - d + f * (3.0 * (b - c) + d - a)));
    }

    // 大鼓的光：由傘頂沿著身體往下流；x 是離傘頂的路程（1 為觸手末端）。
    inline float jelly_flow(constant GPUAudio &audio, float x, float width) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float age = audio.kicks[i].x, power = audio.kicks[i].y;
            if (power <= 0) continue;
            float d = (x - age * 1.45 - 0.02) / (width * (1.0 + age));
            sum += power * exp(-d * d * (d > 0 ? 2.2 : 0.7)) * exp(-age * 1.1);
        }
        return (1.0 - exp(-sum * 1.25)) * 1.2 * audio.clock.w;
    }
    inline float3 jelly_tone(constant JellyFrame &f, Jelly j, float shift) { return palette3(f.tint, j.hue + shift); }
    // 對比色：配色裡離自己最遠的一端，提亮成身體裡的冷光。
    inline float3 jelly_accent(constant JellyFrame &f, Jelly j, float white) { return mix(j.hue < 0.45 ? f.tint[2].rgb : mix(f.tint[0].rgb, f.tint[1].rgb, 0.4), float3(1), white); }
    // 遠處的水把顏色拉向深色。
    inline float3 jelly_depth(constant JellyFrame &f, float3 c, float depth) { return mix(c, f.deep.rgb * 1.25, depth * 0.55); }

    struct JellyOut { float4 color [[color(0)]]; float4 light [[color(1)]]; };
    // color 是身體，light 只給光暈；presence 讓整隻退到背景（鯨魚出場時）。
    inline JellyOut jelly_out(Jelly j, float3 c, float a, float3 light, float cover) {
        JellyOut o;
        o.color = jelly_solid(c, a) * j.presence;
        o.light = float4(light, cover) * j.presence;
        return o;
    }

    // MARK: 傘蓋
    struct BellOut { float4 position [[position]]; float3 normal; float2 at; float3 flow; float up; uint id [[flat]]; };
    vertex BellOut jelly_bell_vertex(uint vid [[vertex_id]], uint row [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                     constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, draw.x);
        // 傘緣附近的列較密。
        float u = 1.0 - jelly_pow(1.0 - float(row + (vid & 1)) / float(draw.y), 1.25);
        float phi = float(vid >> 1) / float(draw.z) * TAU;
        float3 p = jelly_bell(j, u, phi);
        const float e = 0.012;
        float3 du = jelly_bell(j, min(u + e, 1.0), phi) - jelly_bell(j, max(u - e, 0.0), phi);
        float3 dp = jelly_bell(j, max(u, 0.02), phi + e) - jelly_bell(j, max(u, 0.02), phi - e);
        BellOut o;
        o.normal = normalize(jelly_turn(j, cross(dp, du)) + float3(0, 0, 1e-6));
        if (u < 0.001) o.normal = j.A;
        o.position = jelly_place(f, j.pos, jelly_turn(j, p).xy * j.size);
        o.at = float2(u, phi);
        o.flow = float3(jelly_flow(audio, u * 0.24, 0.09), jelly_band(j, 0.5 + 0.5 * cos(phi)), 0);
        o.up = p.y;
        o.id = draw.x;
        return o;
    }
    fragment JellyOut jelly_bell_fragment(BellOut in [[stage_in]], bool front [[front_facing]], constant GPUAudio &audio [[buffer(0)]],
                                          constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, in.id);
        float3 n = normalize(in.normal);
        bool outside = draw.w == 0;
        if (n.z < 0) n = -n;
        float u = in.at.x, phi = in.at.y + j.roll;
        float graze = saturate(1.0 - n.z);
        float detail = saturate(1.0 - fwidth(phi) * 3.0) * (1.0 - 0.5 * j.depth);

        // 膠質有厚度：外緣之內還有一圈內壁的輪廓。
        float wall = jelly_bump((graze - 0.60) / 0.075);
        float dome = 0.20 + 0.66 * jelly_pow(graze, 2.0) + 0.10 * wall;
        // 十六條水管，靠近傘緣分岔。
        float wob = 0.10 * sin(u * 17.0 + phi * 3.0);
        float canal = abs(fract(phi * 16.0 / TAU + wob * u) - 0.5) * 2.0;
        float fork = abs(fract(phi * 32.0 / TAU + wob) - 0.5) * 2.0;
        float lines = smoothstep(0.74, 1.0, canal) * smoothstep(0.20, 0.42, u) * smoothstep(0.99, 0.90, u)
                    + 0.6 * smoothstep(0.66, 1.0, fork) * smoothstep(0.58, 0.78, u) * smoothstep(0.99, 0.92, u);
        // 羅盤水母的 V 形色帶。
        float sector = abs(fract(phi * 8.0 / TAU) - 0.5) * 2.0;
        float band = smoothstep(0.62 - 0.45 * u, 0.80 - 0.42 * u, 1.0 - sector) * smoothstep(0.30, 0.52, u);
        float grain = vnoise(float2(cos(phi), sin(phi)) * u * 21.0 + j.seed * 40.0);
        float hem = smoothstep(0.86, 0.985, u);
        float ringCanal = jelly_bump((u - 0.905) / 0.016);

        float3 main = jelly_depth(f, jelly_tone(f, j, 0), j.depth), high = jelly_depth(f, jelly_tone(f, j, 0.42), j.depth);
        float3 body = mix(main, f.deep.rgb, 0.38 - 0.26 * graze);
        float3 accent = jelly_depth(f, jelly_accent(f, j, 0.30), j.depth);
        body = mix(body, f.deep.rgb * 1.15, 0.55 * band * detail);

        float key = saturate(dot(n, normalize(float3(-0.35, 0.80, 0.48))));
        float lit = 0.74 + 0.36 * key + 0.24 * jelly_pow(graze, 3.0);
        float pulse = in.flow.x, edge = jelly_pow(graze, 2.6);
        float inner = exp(-u * u * 5.5) * (0.26 + 0.22 * j.level + 0.5 * in.flow.x);
        // 光流過時膠質變得更透，看得到裡面。
        dome *= 1.0 - 0.22 * saturate(pulse) * (1.0 - edge);
        float density = dome + 0.16 * lines * detail + 0.24 * band * detail + 0.12 * (grain - 0.5) * detail + 0.22 * hem + 0.10 * inner;
        // 傘緣一片片的小葉。
        float lappet = 0.5 + 0.5 * cos(phi * 32.0);
        float cut = 1.0 - smoothstep(0.965, 0.972, u - 0.03 * lappet * detail + 0.012);
        density *= mix(1.0, cut, detail);
        if (!outside) density *= 0.62;

        float gloss = outside ? jelly_pow(saturate(dot(n, normalize(float3(-0.30, 0.62, 0.72)))), 46.0) * 0.34 + jelly_pow(key, 9.0) * 0.10 : 0.0;
        float glow = inner * 0.55 + edge * (0.16 + 0.14 * j.level) + ringCanal * (0.16 + 0.45 * in.flow.y) + lines * detail * (0.14 + 0.85 * pulse) + wall * (0.07 + 0.35 * pulse)
                   + pulse * (0.15 + 0.60 * edge + 0.12 * (1.0 - band * detail));
        glow *= (outside ? 1.0 : 0.36) * mix(1.0, cut, detail) * j.dim * (1.0 - 0.45 * j.depth);

        float a = saturate(density * (1.0 - 0.14 * j.depth));
        float3 c = body * lit * a * mix(1.0, j.dim, 0.6) + mix(main, accent, saturate(0.26 + 0.35 * lines * detail + 0.3 * inner + 0.45 * pulse)) * glow * 0.66 + mix(main, float3(1), 0.55) * gloss * a * 1.4;
        return jelly_out(j, c, a, mix(main, accent, 0.4) * glow * 0.55, a);
    }

    // MARK: 四葉形的腺體
    struct GonadOut { float4 position [[position]]; float2 p; float flow; uint id [[flat]]; };
    vertex GonadOut jelly_gonad_vertex(uint vid [[vertex_id]], constant GPUAudio &audio [[buffer(0)]], constant JellyFrame &f [[buffer(1)]],
                                       constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, draw.x);
        float2 q = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        float wide = 0.62 * (1.0 - 0.30 * j.squeeze);
        GonadOut o;
        o.p = q;
        o.position = jelly_place(f, j.pos, jelly_turn(j, float3(q.x * wide, 0.17 + 0.22 * j.squeeze, q.y * wide)).xy * j.size);
        o.flow = jelly_flow(audio, 0.03, 0.11);
        o.id = draw.x;
        return o;
    }
    fragment JellyOut jelly_gonad_fragment(GonadOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]]) {
        Jelly j = jelly_load(data, in.id);
        float th = atan2(in.p.y, in.p.x) + j.roll + 0.4;
        float r = length(in.p);
        float turn = (fract(th / (PI * 0.5)) - 0.5) * PI * 0.5;
        float2 q = r * float2(cos(turn), sin(turn)) - float2(0.46, 0);
        // 開口朝中央的馬蹄形。
        float ring = abs(length(q * float2(1.0, 0.92)) - 0.24);
        float open = smoothstep(-0.20, -0.05, q.x);
        float ruffle = 0.030 * (vnoise(float2(atan2(q.y, q.x) * 3.2, j.seed * 20.0 + floor(th / (PI * 0.5)) * 7.0)) - 0.5);
        float shape = smoothstep(0.115 + ruffle, 0.020, ring) * open;
        float fill = smoothstep(0.26, 0.05, length(q)) * 0.38;
        float halo = exp(-dot(in.p, in.p) * 4.2) * 0.30 * smoothstep(1.0, 0.7, r);
        float3 high = jelly_depth(f, jelly_accent(f, j, 0.42), j.depth), main = jelly_depth(f, jelly_tone(f, j, 0.05), j.depth);
        float power = (0.62 + 0.25 * j.level + 0.95 * in.flow) * j.dim * (1.0 - 0.4 * j.depth);
        // 張力：全身的光收進中央一點。
        float heart = exp(-dot(in.p, in.p) * mix(30.0, 90.0, f.drop.z)) * f.drop.z * f.drop.z * 1.5;
        float a = saturate(shape * 0.80 + fill * 0.55 + halo * 0.45);
        float3 c = high * (shape * power + fill * 0.55 * power) + main * halo * power + mix(high, float3(1), 0.4) * heart;
        return jelly_out(j, c, a * 0.9, high * ((shape + 0.4 * fill) * power * 0.55 + heart * 1.6), a * 0.9);
    }

    // MARK: 觸手
    struct TentacleOut { float4 position [[position]]; float2 at; float4 glow; float3 look; uint id [[flat]]; };
    // 第 k 條觸手上 s 處的位置（畫面座標）；z 是在傘的前面或後面。
    inline float3 jelly_tentacle(Jelly j, float phi, float s, float h, float h2) {
        float3 rim = jelly_turn(j, jelly_bell(j, 0.985, phi)) * j.size;
        float3 root = jelly_turn(j, float3(0, -0.15, 0)) * j.size;
        float3 line = jelly_spine(j, s);
        float3 begin = jelly_spine(j, 0);
        float open = mix(1.0, 0.42 + 0.35 * h, smoothstep(0.0, 0.75, s)) * (1.0 - 0.55 * (line.z - begin.z) * (1.0 - s * 0.4));
        float2 t = jelly_spine(j, min(1.0, s + 0.04)).xy - jelly_spine(j, max(0.0, s - 0.04)).xy;
        float2 side = normalize(float2(-t.y, t.x) + 1e-6);
        float grow = smoothstep(0.0, 0.45, s) * j.size;
        float curl = 0.15 * jelly_wave(j, -1, s * (7.0 + 4.0 * h) + h2 * TAU) + 0.055 * jelly_wave(j, -2, s * (17.0 + 6.0 * h2) + h * TAU * 2.0);
        float2 at = line.xy + (rim.xy - root.xy * s) * open + side * curl * grow * (0.7 + 0.9 * s);
        // 根部對準傘緣：中線的起點與傘心的差距逐漸接上。
        at += (j.pos - begin.xy) * (1.0 - smoothstep(0.0, 0.30, s));
        return float3(at, rim.z / j.size);
    }
    vertex TentacleOut jelly_tentacle_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                             constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, draw.x);
        float h = hash11(float(inst) * 7.31 + j.seed * 91.0), h2 = hash11(float(inst) * 3.77 + j.seed * 57.0 + 9.0);
        float phi = (float(inst) + 0.55 * (h - 0.5)) / float(draw.y) * TAU;
        float s01 = float(vid >> 1) / float(draw.z), s = jelly_pow(s01, 1.12);
        float reach = 0.52 + 0.48 * h2 * h2 + 0.0;
        float3 p = jelly_tentacle(j, phi, s * reach, h, h2);
        float3 q = jelly_tentacle(j, phi, min(1.0, s + 0.02) * reach, h, h2), q0 = jelly_tentacle(j, phi, max(0.0, s - 0.02) * reach, h, h2);
        float2 t = normalize(q.xy - q0.xy + 1e-7);
        float unit = f.map.z;
        // 比一個像素細時改成變淡，線條才不會斷斷續續。
        float want = (0.0135 * j.size + 0.0010) * unit * (1.0 - 0.72 * s) * (0.75 + 0.5 * h);
        float px = max(want, 0.62);
        float v = (vid & 1) ? 1.0 : -1.0;
        TentacleOut o;
        o.position = jelly_place(f, j.pos, p.xy - j.pos + float2(-t.y, t.x) * v * (px + 0.5) / unit);
        o.at = float2(s, v * (px + 0.5) / px);
        float level = jelly_band(j, 0.5 + 0.5 * cos(phi));
        // 頻段越響，觸手亮得越長。
        float lit = level * smoothstep(level * 0.95 + 0.10, level * 0.55 - 0.05, s);
        float spark = 0;
        if (j.spark.y > 0 && fract(h * 5.0 + j.spark.z * 3.0) < 0.34) {
            float d = (s - j.spark.x * (1.6 + h) - 0.03) / 0.035;
            spark = j.spark.y * exp(-d * d) * exp(-j.spark.x * 2.0) * audio.clock.w;
        }
        o.glow = float4(lit, jelly_flow(audio, 0.24 + s * 0.76, 0.075), spark, p.z);
        o.look = float3(min(1.0, want / px), h, h2);
        o.id = draw.x;
        return o;
    }
    fragment JellyOut jelly_tentacle_fragment(TentacleOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]]) {
        Jelly j = jelly_load(data, in.id);
        float s = in.at.x, across = saturate(1.0 - in.at.y * in.at.y * 0.72);
        float tail = smoothstep(1.0, 0.55, s);
        float pearl = 0.74 + 0.42 * jelly_pow(0.5 + 0.5 * sin(s * (130.0 + 60.0 * in.look.y) * j.reach + 2.2 * sin(s * 19.0 + in.look.z * 20.0)), 3.0);
        float3 main = jelly_depth(f, jelly_tone(f, j, 0.02), j.depth), high = jelly_depth(f, jelly_tone(f, j, 0.40), j.depth);
        float a = in.look.x * across * (0.30 + 0.42 * tail) * tail * pearl * (1.0 - 0.35 * j.depth);
        // 近側的觸手跨過傘口：根部淡一些，才看得到裡面。
        float veil = mix(1.0, smoothstep(0.0, 0.26, s) * 0.60 + 0.40, smoothstep(-0.25, 0.25, in.glow.w));
        a *= veil;
        float glow = (0.07 + 0.42 * in.glow.x + 1.25 * in.glow.y) * tail * pearl * j.dim * (1.0 - 0.4 * j.depth) + 1.6 * in.glow.z;
        glow *= in.look.x * across * veil;
        float3 tone = mix(mix(main, high, saturate(s * 0.9)), jelly_depth(f, jelly_accent(f, j, 0.5), j.depth), saturate(0.18 * pearl * tail + 0.75 * in.glow.y + in.glow.z));
        float3 c = tone * a * 0.80 * mix(1.0, j.dim, 0.7) + tone * glow * 0.85;
        return jelly_out(j, c, a, tone * glow * 0.8, a);
    }

    // MARK: 口腕（四條帶荷葉邊的長帶，每條由左右兩片組成）
    struct ArmOut { float4 position [[position]]; float3 at; float4 glow; uint id [[flat]]; };
    inline float2 jelly_arm(Jelly j, float s, float k) {
        float3 line = jelly_spine(j, s);
        float2 t = jelly_spine(j, min(1.0, s + 0.05)).xy - jelly_spine(j, max(0.0, s - 0.05)).xy;
        float2 side = normalize(float2(-t.y, t.x) + 1e-6);
        float angle = k * PI * 0.5 + j.roll + 0.8;
        float spread = 0.17 * mix(1.0, 1.5, s) * (1.0 - 0.45 * line.z);
        float bend = 0.17 * smoothstep(0.0, 0.5, s) * jelly_wave(j, -1, s * 8.0 + k * 1.7 + j.seed * 7.0);
        return line.xy + side * (cos(angle) * spread + bend) * j.size + j.A.xy * j.size * 0.16 * (1.0 - smoothstep(0.0, 0.12, s));
    }
    vertex ArmOut jelly_arm_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                   constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, draw.x);
        float k = float(inst >> 1), dir = (inst & 1) ? 1.0 : -1.0;
        float t01 = float(vid >> 1) / float(draw.z);
        float reach = 0.56 + 0.12 * sin(k * 2.4 + j.seed * 11.0), s = t01 * reach;
        float2 p = jelly_arm(j, s, k);
        float2 t = normalize(jelly_arm(j, s + 0.015, k) - jelly_arm(j, max(0.0, s - 0.015), k) + 1e-7), side = float2(-t.y, t.x);
        float edge = float(vid & 1);
        // 帶子邊走邊扭轉，寬度隨轉角忽寬忽窄；荷葉邊用兩種頻率疊出不規則的皺褶。
        float twist = 0.62 + 0.38 * jelly_wave(j, -1, t01 * 9.0 + k * 2.1 + dir);
        float frill = jelly_wave(j, -2, t01 * 33.0 + k * 3.0 + dir * 1.4) + 0.45 * jelly_wave(j, -1, t01 * 51.0 + k * 5.0 - dir);
        float width = j.size * (0.155 * (1.0 - t01) + 0.028) * (0.25 + 0.75 * smoothstep(0.02, 0.26, t01)) * smoothstep(1.0, 0.86, t01) * twist;
        float2 off = side * dir * width * (1.0 + 0.30 * frill) + t * width * 0.42 * jelly_wave(j, -2, t01 * 33.0 + k * 3.0 + dir * 1.4 + 1.57);
        ArmOut o;
        o.position = jelly_place(f, j.pos, p - j.pos + off * edge);
        o.at = float3(t01, edge, frill);
        o.glow = float4(jelly_flow(audio, 0.18 + s, 0.085), j.level, twist, 0);
        o.id = draw.x;
        return o;
    }
    fragment JellyOut jelly_arm_fragment(ArmOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]]) {
        Jelly j = jelly_load(data, in.id);
        float t = in.at.x, v = in.at.y;
        float fade = smoothstep(1.0, 0.55, t);
        float hem = smoothstep(0.72, 0.97, v), fold = 0.5 + 0.5 * sin(in.at.z * 1.9 + v * 2.6);
        float3 main = jelly_depth(f, jelly_tone(f, j, 0.10), j.depth), high = jelly_depth(f, jelly_accent(f, j, 0.45), j.depth);
        float a = (0.16 + 0.20 * fold * v + 0.34 * hem + 0.20 * smoothstep(0.25, 0.0, v)) * fade * (1.0 - 0.3 * j.depth);
        float3 body = mix(mix(main, f.deep.rgb, 0.20), high, 0.60 * hem + 0.15 * t);
        float glow = (0.12 + 0.12 * in.glow.y + 1.05 * in.glow.x) * (0.35 + 0.65 * hem) * fade * j.dim * (1.0 - 0.4 * j.depth);
        float3 c = body * a * (0.60 + 0.40 * fold) * mix(1.0, j.dim, 0.7) + mix(main, high, 0.5) * glow * 0.80;
        return jelly_out(j, c, a, mix(main, high, 0.5) * glow * 0.55, a);
    }

    // MARK: 傘緣的光點
    struct BeadOut { float4 position [[position]]; float2 p; float2 look; uint id [[flat]]; };
    vertex BeadOut jelly_bead_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                     constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]], constant uint4 &draw [[buffer(3)]]) {
        Jelly j = jelly_load(data, draw.x);
        float phi = float(inst) / float(draw.y) * TAU;
        float3 p = jelly_turn(j, jelly_bell(j, 0.975, phi));
        float level = jelly_band(j, 0.5 + 0.5 * cos(phi));
        float power = 0.28 + 0.90 * level + 0.7 * jelly_flow(audio, 0.24, 0.08);
        float px = max(0.9, j.size * f.map.z * 0.021) * (0.85 + 0.75 * level);
        float2 q = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        BeadOut o;
        o.position = jelly_place(f, j.pos, p.xy * j.size + q * px * 2.4 / f.map.z);
        o.p = q * 2.4;
        o.look = float2(power * j.dim * (1.0 - 0.4 * j.depth) * smoothstep(-0.9, 0.3, p.z), level);
        o.id = draw.x;
        return o;
    }
    fragment JellyOut jelly_bead_fragment(BeadOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]], constant float4 *data [[buffer(2)]]) {
        Jelly j = jelly_load(data, in.id);
        float r2 = dot(in.p, in.p);
        float core = exp(-r2 * 1.5) * in.look.x;
        float3 tone = jelly_depth(f, mix(jelly_tone(f, j, 0.05), jelly_accent(f, j, 0.4), 0.4 + 0.6 * in.look.y), j.depth * 0.7);
        float3 c = mix(tone, float3(1), 0.25 * saturate(core)) * core;
        return jelly_out(j, c, core * 0.7, tone * core * 0.8, 0);
    }
    """
}
