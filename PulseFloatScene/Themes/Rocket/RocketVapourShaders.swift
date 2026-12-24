/// 有體積的霧與煙：半解析度的光線行進。遠景是正投影，每個像素的光線都平行於 z，所以只要沿著 z 走。
/// 輸出兩層：火箭後面與前面。
enum RocketVapourShaders {
    static let source = """
    // 64³ 可以無縫重複的噪聲：r 大團的雲（Perlin 被 Worley 侵蝕）、g 邊緣的細節。
    inline float3 rocket_cell(int3 c, int period) {
        int3 w = ((c % period) + period) % period;
        return hash31(float(w.x + w.y * 57 + w.z * 113) + float(period) * 7.31);
    }
    inline float rocket_worley(float3 p, int period) {
        p *= period;
        int3 base = int3(floor(p));
        float best = 4;
        for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            int3 c = base + int3(x, y, z);
            float3 d = float3(c) + rocket_cell(c, period) - p;
            best = min(best, dot(d, d));
        }
        return 1 - min(1.0, sqrt(best));
    }
    inline float rocket_value(float3 p, int period) {
        p *= period;
        float3 f = fract(p);
        int3 i = int3(floor(p));
        f = f * f * (3 - 2 * f);
        float s = 0;
        for (int k = 0; k < 8; k++) {
            int3 o = int3(k & 1, (k >> 1) & 1, k >> 2);
            float3 w = mix(1 - f, f, float3(o));
            s += rocket_cell(i + o, period).x * w.x * w.y * w.z;
        }
        return s;
    }
    kernel void rocket_solid_kernel(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
        float3 p = (float3(id) + 0.5) / float(out.get_width());
        float soft = rocket_value(p, 3) * 0.5 + rocket_value(p, 6) * 0.3 + rocket_value(p, 12) * 0.2;
        float puffs = rocket_worley(p, 3) * 0.55 + rocket_worley(p, 7) * 0.30 + rocket_worley(p, 13) * 0.15;
        float body = saturate((soft - (1 - puffs) * 0.55) * 1.75 + 0.18);
        float fine = rocket_worley(p, 8) * 0.6 + rocket_worley(p, 16) * 0.4;
        out.write(float4(body, saturate(fine), 0, 0), id);
    }

    struct RocketDust { float density, fire; };

    // 從導焰槽往外翻滾的煙頭：噪聲跟著煙頭的中心走、一邊繞著它轉，看起來才是往前滾，不是原地變大。
    inline float rocket_billow(float3 p, float t, float reach, float height, texture3d<float> solid) {
        float x = abs(p.x), front = 0.9 + reach * (1 - exp(-t * 3.0)), tall = 0.35 + height * (1 - exp(-t * 3.6));
        float3 head = float3((x - front * 0.70) / (front * 0.40), (p.y - tall * 0.42) / (tall * 0.60), p.z / (1.0 + front * 0.16));
        float3 tail = float3((x - front * 0.30) / (front * 0.52), (p.y - tall * 0.20) / (tall * 0.46), p.z / (0.9 + front * 0.12));
        float shape = max(1 - length(head), 1 - length(tail));
        if (shape < -0.45) return 0;
        float scale = 0.34 / (0.55 + 0.17 * front);
        float2 r = float2(x - front * 0.70, p.y - tall * 0.42);
        float spin = -2.4 * (1 - exp(-t * 2.2)) * exp(-dot(r, r) / (tall * tall));
        r = float2(r.x * cos(spin) - r.y * sin(spin), r.x * sin(spin) + r.y * cos(spin));
        float3 q = float3(r * scale, p.z * scale) + float3(p.x < 0 ? 0.31 : 0.77, t * 0.10, 0.2);
        float2 n = solid.sample(rocketSolid, q).rg;
        float fine = solid.sample(rocketSolid, q * 2.7 + 0.4).g;
        return saturate((shape * 1.25 + (n.r - 0.52) * 1.15 - (1 - fine) * 0.24 + 0.08) * 3.4);
    }

    inline float rocket_ambient(float3 p, constant RocketView &v, texture3d<float> solid) {
        float d = 0, amount = v.steam.y;
        // 靜止時是一張固定的霧；音樂進行中換成往下流的霧，兩者淡入淡出。
        float3 q = p * float3(0.30, 0.20, 0.30);
        float still = v.mood.x < 1 ? solid.sample(rocketSolid, q + 0.17).r : 0, moving = v.mood.x > 0 ? solid.sample(rocketSolid, q + float3(-v.flow.y, v.flow.x, 0.13)).r : 0;
        float n = mix(still, moving, v.mood.x);
        // 沿著箭身往下流，被海風往右帶開。
        if (p.y < 4.6) {
            float fall = max(0.0, 3.55 - p.y), w = 0.30 + 0.20 * fall;
            float2 c = float2(p.x - 0.16 - 0.15 * fall, p.z - 0.05);
            float shape = 1 - length(c / float2(w, w * 0.9));
            d += amount * 0.85 * saturate(shape * 0.95 + (n - 0.62) * 2.1) * smoothstep(4.3, 3.2, p.y);
        }
        // 貼著台面爬開的薄霧。
        float low = 1 - p.y / (0.62 + 0.25 * n) - length(p.xz * float2(0.16, 0.42));
        d += amount * 1.15 * saturate(low * 0.9 + (n - 0.55) * 1.5) * smoothstep(-0.05, 0.12, p.y);
        for (int i = 0; i < 3; i++) {
            float2 ring = v.rings[i].xy;
            if (ring.y <= 0) continue;
            float radius = 0.7 + 6.4 * (1 - exp(-ring.x * 2.5)), thick = 0.30 + 0.50 * ring.x;
            float2 c = float2(length(p.xz * float2(1, 1.7)) - radius, (p.y - 0.24 - 0.40 * ring.x) * 1.25);
            float shape = 1 - length(c) / thick;
            d += ring.y * saturate(shape * 1.15 + (n - 0.55) * 1.5) * exp(-ring.x * 2.3) * (1 - smoothstep(1.0, 1.5, ring.x)) * 2.3;
        }
        return d * smoothstep(-0.02, 0.05, p.y);
    }

    inline float rocket_dust(float3 p, constant RocketView &v, texture3d<float> solid) {
        float d = 0;
        if (v.steam.y > 0) d += rocket_ambient(p, v, solid);
        if (v.blast.y > 0) d += 3.6 * v.blast.y * rocket_billow(p, v.blast.x, 9.5, 3.7, solid);
        if (v.blast.w > 0) d += 2.7 * v.blast.w * rocket_billow(p, v.blast.z * 1.5, 7.0, 2.0, solid);
        if (v.steam.x > 0) {
            float age = v.film.x - 1.98, top = 7.2, w = 0.72 + 0.9 * age + 0.10 * p.y;
            float shape = 1 - length(float2(p.x, p.z * 0.9)) / w;
            float2 n = solid.sample(rocketSolid, float3(p.x, p.y - age * 7.0, p.z) * float3(0.20, 0.17, 0.20) + 0.4).rg;
            d += 4.6 * v.steam.x * saturate((shape * 1.4 + (n.r - 0.45) * 1.2 - (1 - n.g) * 0.2) * 2.4) * smoothstep(top, top - 1.2, p.y) * smoothstep(0.0, 0.2, p.y);
        }
        return d;
    }

    struct RocketVapourOut { float4 back [[color(0)]]; float4 front [[color(1)]]; };

    fragment RocketVapourOut rocket_vapour_fragment(FullscreenOut in [[stage_in]], constant RocketView &v [[buffer(0)]], texture3d<float> solid [[texture(0)]]) {
        RocketVapourOut out;
        out.back = 0;
        out.front = 0;
        float2 px = in.position.xy / v.anchor.w * v.frame.z;   // anchor.w：這張貼圖每單位的像素
        float2 w = rocket_world(rocket_screen(px, v), v);
        float cloud = smoothstep(9.0, 21.0, w.y) * (1 - smoothstep(38.0, 50.0, w.y));
        if (cloud > 0 && v.film.x > 0) {
            // 衝過雲層：快門時間裡移動的距離把雲拉成直的條紋。
            float smear = 1 / (1 + abs(v.camera.w) * 0.9);
            float2 q = float2(w.x * 0.055, w.y * 0.05 * smear);
            float a = solid.sample(rocketSolid, float3(q, 0.2)).r, b = solid.sample(rocketSolid, float3(q * 2.3 + 0.3, 0.6)).r;
            float d = saturate((a * 0.65 + b * 0.45 - 0.42 + 0.30 * cloud) * 2.2) * cloud;
            float3 light = v.night.rgb * 2.2 + v.tone[1].rgb * 0.085 * (0.4 + b);
            float2 e = (w - float2(v.fire.x, v.fire.y)) * float2(0.16, 0.10);
            light += float3(1.0, 0.45, 0.14) * v.steam.w * (0.10 + 0.9 * exp(-dot(e, e))) * (0.4 + 0.9 * a);
            out.front = float4(light, 1) * d * 0.93;
            return out;
        }
        float3 p = float3(w.x - v.anchor.z, w.y, 0);
        bool big = v.blast.y > 0 || v.blast.w > 0 || v.steam.x > 0;
        float wide = big ? 13.0 : 8.6, tall = v.steam.x > 0 ? 7.4 : big ? 6.4 : 4.7;
        if (p.y < -0.03 || p.y > tall || abs(p.x) > wide) return out;
        float depth = big ? 2.9 : 1.5;
        int steps = v.frame.w > 1.5 ? (big ? 30 : 16) : v.frame.w > 0.5 ? (big ? 20 : 12) : (big ? 12 : 8);
        float span = 2 * depth / steps, jitter = fract(52.9829189 * fract(dot(floor(in.position.xy), float2(0.06711056, 0.00583715))));
        float3 sum = 0;
        float through = 1;
        bool behind = false;
        float3 lamp = v.keyTone.rgb * v.keyTone.w;
        for (int i = 0; i < steps; i++) {
            p.z = depth - (i + jitter) * span;
            if (!behind && p.z < 0) {
                out.front = float4(sum, 1 - through);
                sum = 0;
                through = 1;
                behind = true;
            }
            float d = rocket_dust(p, v, solid);
            if (d < 0.004) continue;
            float3 toward;
            float3 fire = rocket_fire_light(p + float3(v.anchor.z, 0, 0), v, toward);
            float shade = 0, sky = 0;
            if (big) {
                shade = rocket_dust(p + toward * 0.38, v, solid) * 0.5 + (v.frame.w > 0.5 ? rocket_dust(p + toward * 0.95, v, solid) * 0.6 : 0);
                sky = rocket_dust(p + float3(-0.25, 0.42, 0.35), v, solid);
            }
            // 泛光燈從低處照上來；越高越弱。
            float2 e = p.xy * float2(0.30, 0.26);
            float3 light = lamp * 0.62 * exp(-dot(e, e)) * (big ? exp(-shade * 0.5) : 1.0);
            light += fire * (exp(-shade * 1.35) + 0.10 * exp(-shade * 0.3)) * 0.95;
            light += (v.night.rgb * 1.1 + v.tone[1].rgb * v.night.w) * (0.25 + 0.95 * exp(-sky * 1.1));
            float alpha = 1 - exp(-d * span * 1.55);
            sum += light * alpha * through;
            through *= 1 - alpha;
            if (through < 0.01) { through = 0; if (behind) break; }
        }
        out.back = float4(sum, 1 - through);
        return out;
    }

    // 把霧疊回場景；front 為 1 時畫前面那一層。
    fragment float4 rocket_layer_fragment(FullscreenOut in [[stage_in]], texture2d<float> layer [[texture(0)]]) { return layer.sample(linearClamp, in.uv); }

    """
}
