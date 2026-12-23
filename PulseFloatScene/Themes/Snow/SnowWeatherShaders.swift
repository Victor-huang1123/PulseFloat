/// 雪夜會飛的東西：三種遠近的雪、大鼓震起的雪粉與滑落的積雪、六角雪晶、流星、森林的燈串。位置全部解析計算，沒有跨幀的 GPU 狀態。
extension SnowShaders {
    static let weather = """

    struct FlakeOut {
        float4 position [[position]];
        float2 uv;
        float4 color [[flat]];
        float4 look [[flat]];   // 種類：0 柔圓、1 雪晶、2 流星；柔和度；像素大小；種子
    };
    inline FlakeOut hidden() { FlakeOut out; out.position = float4(0, 0, -2, 1); out.uv = 0; out.color = 0; out.look = 0; return out; }
    inline FlakeOut flake(float2 at, float2 corner, float radius, float3 color, float alpha, float kind, float soft, float turn, constant SnowView &V) {
        FlakeOut out;
        // 太小的雪花固定一個像素大，改用透明度變淡，縮圖裡才不會閃爍。
        float px = radius * V.frame.w, grow = max(1.0, 0.95 / max(px, 1e-3));
        float2 d = corner * radius * grow; float s = sin(turn), c = cos(turn);
        out.position = scene_position(at + float2(d.x * c - d.y * s, d.x * s + d.y * c), V);
        out.uv = corner;
        out.color = float4(color, alpha / (grow * grow) * vignette(at, V) * (1 - smoothstep(142.0, 150.0, at.y)));
        out.look = float4(kind, soft, px * grow, 0);
        return out;
    }

    // 相位以 64 為一圈，整數倍速率讓它繞回來時沒有接縫。
    vertex FlakeOut snow_flake_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SnowView &V [[buffer(0)]],
                                      texture2d<float> soft [[texture(0)]], texture2d<float> matter [[texture(1)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(float(iid) + 3.0), g = hash31(float(iid) * 1.7 + 511.0);
        float kind = h.z;     // 62% 遠、33% 中、5% 近
        float depth = kind < 0.62 ? 0.0 : kind < 0.95 ? 1.0 : 2.0;
        float shown = smoothstep(g.x, g.x + 0.10, V.air.y * 1.1) * V.air.x;
        if (shown <= 0.004) return hidden();
        float rate = floor(mix(9.0, 15.0, g.y) * (1 + 0.75 * depth)), drift = floor(mix(5.0, 11.0, g.z) * (1 + 0.6 * depth));
        float turns = floor(mix(10.0, 26.0, h.x));
        float2 at;
        at.y = fract(h.y + V.air.z * rate / 64) * 172 - 10;
        at.x = fract(h.x + g.x + V.air.w * drift / 64) * (V.frame.x + 40) - 20 + (1.2 + 3.2 * depth) * sin(TAU * (V.air.z * turns / 64 + g.y));
        // 爆點：懸著的雪從星星向外炸開，再慢慢飄回風裡。
        if (V.drop.y > 0) {
            float t = V.drop.x; float2 away = at - V.star.xy; float r = length(away);
            float push = (1 - exp(-max(0.0, t - r / 620) * 9)) * (1 - smoothstep(0.35, 2.3, t));
            at += away / max(r, 6.0) * push * V.drop.y * (24 + 26 * depth) * (0.6 + 0.8 * g.x) * exp(-r / 260);
        }
        float radius = depth < 0.5 ? mix(0.42, 0.72, h.x) : depth < 1.5 ? mix(0.75, 1.35, h.x) : mix(2.6, 4.6, h.x);
        float alpha = depth < 0.5 ? 0.62 : depth < 1.5 ? 0.85 : 0.20;
        float2 uv = (at + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z);
        // 遠的雪被近處的樹擋住。
        if (depth < 0.5) alpha *= 1 - smoothstep(0.35, 0.60, matter.sample(linearClamp, uv, level(0)).g);
        float3 light = soft.sample(linearZero, uv, level(0)).rgb;
        float3 color = float3(0.60, 0.72, 0.95) * (0.88 - 0.30 * V.mood.z) + (1 - exp(-light * 2.4)) * 0.75;
        return flake(at, corner, radius, color, alpha * shown, 0, depth > 1.5 ? 0.85 : 0.45, 0, V);
    }

    // 大鼓震起的雪粉：從聖誕樹腳往兩側傳的一道低浪；每下的最後 36 顆是從枝條滑落的積雪。
    vertex FlakeOut snow_powder_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SnowView &V [[buffer(0)]],
                                       constant GPUAudio &audio [[buffer(1)]], constant int &count [[buffer(2)]], texture2d<float> soft [[texture(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        int slot = int(iid) / count, k = int(iid) - slot * count;
        float4 kick = audio.kicks[slot];
        if (kick.y <= 0.05) return hidden();
        float3 h = hash31(float(k) + kick.w * 977.0), g = hash31(float(k) * 2.3 + kick.w * 311.0);
        float force = kick.y * mix(0.55, 1.0, saturate(V.mood.y)) * (0.8 + 0.2 * V.mood.y);
        float2 at; float alpha, radius; float twinkle = 1;
        if (k >= count - 36) {
            if (kick.y < 0.55) return hidden();
            int clump = (k - count + 36) / 12;
            float3 c = hash31(kick.w * 531.0 + clump * 17.0);
            float along = 0.30 + 0.55 * c.x, side = (c.y < 0.5 ? -1.0 : 1.0) * (0.45 + 0.5 * c.z);
            float t = max(0.0, kick.x + 0.05 - 0.05 * clump - 0.16 * g.z), life = 0.85;
            if (t >= life) return hidden();
            float2 from = float2(V.hero.x + side * along * V.hero.w * 0.92, V.hero.y - V.hero.z * (0.95 - 0.86 * along) + 6 * along);
            at = from + float2((h.x - 0.5) * (4 + 13 * t) + side * 7 * t, 62 * t * t + 8 * t + (h.y - 0.5) * 3);
            alpha = (1 - smoothstep(0.35, 1.0, t / life)) * smoothstep(0.0, 0.05, t) * 0.85 * force;
            radius = mix(0.32, 1.15, h.z * h.z) * (1 + 1.4 * t);
        } else {
            float reach = V.frame.x * mix(0.16, 0.62, kick.y);
            float dx = (h.x * 2 - 1); dx = sign(dx) * pow(abs(dx), 1.25) * reach;
            float x = V.hero.x + dx, delay = abs(dx) / 430, t = kick.x + 0.035 - delay;
            float life = 0.55 + 0.35 * h.z;
            if (t <= 0 || t >= life || x < 0 || x > V.frame.x) return hidden();
            float up = (30 + 58 * h.y * h.y) * force * exp(-abs(dx) / (V.frame.x * 0.55));
            float ground = mix(snow_line(2, x / V.frame.x) + 5, 147.0, 0.15 + 0.75 * g.x);
            at = float2(x + sign(dx) * 13 * t * (0.4 + g.y), ground - up * t + 62 * t * t);
            if (at.y > ground + 1) return hidden();
            float f = t / life;
            alpha = smoothstep(0.0, 0.06, f) * (1 - f) * mix(0.55, 1.0, force);
            bool mist = k % 9 == 0;
            radius = mist ? 2.2 + 4.5 * g.z * f + 1.5 : mix(0.45, 1.15, g.z);
            alpha *= mist ? 0.26 : 1.25;
            twinkle = mist ? 1.0 : 0.65 + 0.7 * step(0.72, fract(g.z * 7 + t * 9));
        }
        float2 uv = (at + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z);
        float3 light = 1 - exp(-soft.sample(linearZero, uv, level(0)).rgb * 2.6);
        return flake(at, corner, radius, min(float3(0.70, 0.81, 1.0) * twinkle + light * 0.6, 1.2), min(1.0, alpha), 0, radius > 2 ? 0.95 : k >= count - 36 ? 0.75 : 0.4, 0, V);
    }

    // 爆點拋出的六角雪晶：向外炸開、旋轉、再慢慢落下。
    vertex FlakeOut snow_crystal_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SnowView &V [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(float(iid) * 3.1 + 13.0), g = hash31(float(iid) * 5.7 + 90.0 + 13.0);
        float t = V.drop.x + 0.02, angle = TAU * (iid * 0.38197 + 0.05 * h.x);
        float2 dir = float2(cos(angle), sin(angle) * 0.62 - 0.10);
        float2 at = V.star.xy + dir * V.frame.x * (0.14 + 0.44 * h.y) * (1 - exp(-t * (2.6 + 1.4 * h.z)));
        at += float2(5 * sin(t * 2.2 + h.z * 6), 7 * t * t + 5 * t);
        float alpha = smoothstep(0.0, 0.10, t) * (1 - smoothstep(1.35 + 0.35 * g.x, 2.32, t)) * V.drop.y;
        if (alpha <= 0) return hidden();
        float radius = mix(2.6, 7.2, g.y * g.y) * (0.45 + 0.55 * smoothstep(0.0, 0.4, t));
        float3 color = mix(float3(0.84, 0.92, 1.0), V.tones[iid % 3].rgb, 0.22) * (0.95 + 0.25 * sin(t * 7 + g.z * 20));
        return flake(at, corner * float2(0.55 + 0.45 * abs(cos(t * (1.0 + g.x) + g.z * 5)), 1), radius, color, alpha * 0.92, 1, 0, g.z * 6 + t * (g.x - 0.5) * 2.4, V);
    }

    vertex FlakeOut snow_meteor_vertex(uint vid [[vertex_id]], constant SnowView &V [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float t = V.meteor.x, s = V.meteor.y;
        float2 from = float2(V.frame.x * (0.30 + 0.30 * s), 30 + 9 * fract(s * 7)), way = normalize(float2(-1, 0.30 + 0.16 * fract(s * 3)));
        float ease = 1 - (1 - t) * (1 - t);
        float2 head = from + way * 96 * (ease + 0.04), side = float2(-way.y, way.x);
        float len = 52 * smoothstep(0.0, 0.25, t + 0.06) * (1 - 0.4 * t);
        FlakeOut out;
        out.position = scene_position(head - way * len * (corner.x * 0.5 + 0.5) + side * 2.4 * corner.y, V);
        out.uv = float2(corner.x * 0.5 + 0.5, corner.y);
        out.color = float4(float3(0.80, 0.90, 1.0), V.meteor.z * smoothstep(1.0, 0.45, t) * vignette(head, V));
        out.look = float4(2, 0, 0, 0);
        return out;
    }

    // 森林每棵樹的燈串：爆點的光環到了才亮，之後慢慢熄掉。look 給光貼圖與畫面共用。
    vertex FlakeOut snow_forest_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SnowView &V [[buffer(0)]],
                                       constant float4 *bulbs [[buffer(1)]], constant float &spread [[buffer(2)]], texture2d<float> matter [[texture(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float4 b = bulbs[iid];
        float late = length((b.xy - V.star.xy) * float2(1, 1.18)) - V.star.w, since = -late / 420;
        if (since < 0 || V.star.w < 0) return hidden();
        float on = min(1.0, since * 14) * (1 + 1.3 * exp(-since * 6)) * (1 - smoothstep(1.05 + 0.5 * b.w, 1.75 + 0.6 * b.w, V.drop.x)) * V.drop.y;
        on *= 0.78 + 0.22 * sin(V.drop.x * 11 + b.w * 40);
        float2 uv = (b.xy + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z);
        // 前面有更近的東西就看不到。
        on *= 1 - smoothstep(0.05, 0.13, matter.sample(linearClamp, uv, level(0)).g - (0.24 + 0.19 * b.z));
        if (on <= 0.01) return hidden();
        float pick = fract(b.w * 5.3);
        float3 tone = pick < 0.45 ? V.gold.rgb : V.tones[int(pick * 97) % 3].rgb;
        float radius = (0.95 + 0.30 * b.z) * spread;
        FlakeOut out = flake(b.xy, corner, radius, tone, spread > 1.5 ? on * (0.72 - 0.15 * b.z) : on, spread > 1.5 ? 4 : 3, 0, 0, V);
        return out;
    }

    fragment float4 snow_flake_fragment(FlakeOut in [[stage_in]]) {
        float2 p = in.uv; float r = length(p), kind = in.look.x, a = in.color.a;
        if (kind < 0.5) {
            a *= in.look.y > 0.8 ? smoothstep(1.0, 0.15, r) : smoothstep(1.0, 1.0 - in.look.y - 0.8 / max(1.0, in.look.z), r);
            return float4(min(in.color.rgb, 1.0) * a, a);
        }
        if (kind < 1.5) {
            // 六重對稱：一根主枝、兩對斜枝、中央的六角板。
            float angle = atan2(p.y, p.x), f = abs(fract(angle / (PI / 3) + 0.5) - 0.5) * (PI / 3);
            float2 q = r * float2(cos(f), sin(f));
            float w = max(0.035, 0.55 / in.look.z);
            float d = sdSegment(q, float2(0), float2(0.94, 0));
            d = min(d, sdSegment(q, float2(0.40, 0), float2(0.62, 0.22)));
            d = min(d, sdSegment(q, float2(0.62, 0), float2(0.80, 0.18)));
            d = min(d, abs(q.x - 0.24));
            float line = smoothstep(w * 1.7, w * 0.5, d) * smoothstep(1.0, 0.9, r);
            float plate = smoothstep(0.27, 0.20, q.x) * 0.30;
            a *= saturate(line + plate);
            float3 c = min(in.color.rgb, 1.0);
            return float4(c * a, a) + float4(c, 1) * 0.16 * in.color.a * exp(-r * r * 5) * smoothstep(1.0, 0.7, r) * (1 - a);
        }
        if (kind < 2.5) {
            float tail = pow(1 - p.x, 2.2), wide = mix(0.10, 0.42, tail);
            float c = tail * exp(-p.y * p.y / (wide * wide)) + 1.2 * exp(-(p.x * p.x * 380 + p.y * p.y * 9));
            return glowing(in.color.rgb * c * a);
        }
        if (kind < 3.5) {
            float core = smoothstep(0.72, 0.15, r), halo = exp(-r * r * 4) * smoothstep(1.0, 0.75, r);
            return glowing(mix(in.color.rgb, float3(1), 0.35 * core) * (core + 0.4 * halo) * a);
        }
        float k = saturate(1 - r * r);
        return float4(in.color.rgb * a * k * k, 0);
    }
    """
}
