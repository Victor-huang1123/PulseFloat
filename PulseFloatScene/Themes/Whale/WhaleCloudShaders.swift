/// 雲海：在高度場裡前進的體積（分成鯨前與鯨後兩層），以及爆開、灑落的雲團。
enum WhaleCloudShaders {
    static let source = """

    constant float kTile = 6.4;
    constant float kFloor = -1.10;
    constant float kRelief = 0.66;

    inline float cloudBase(constant WhaleFrame &f, texture2d<float> noise, float2 xz, float lod) {
        float2 uv = xz / kTile;
        float a = noise.sample(mipRepeat, float2(uv.x + f.drift.x, uv.y + 0.13), level(lod)).r;
        float b = noise.sample(mipRepeat, float2(uv.x * 3 + f.drift.x * 3, uv.y * 3 + 0.41), level(lod + 1.2)).r;
        return a * 0.80 + b * 0.20;
    }
    // 打擊推開的波紋、爆點的雲穹與雲浪，加在高度上；y 是它們帶的光、z 是光的顏色。
    inline float3 cloudRings(constant WhaleFrame &f, float2 xz) {
        float height = 0, light = 0, hue = 0;
        for (int i = 0; i < 9; i++) {
            WhaleRing r = f.rings[i];
            if (r.shape.w == 0 && r.look.y == 0) continue;
            float2 d = (xz - r.shape.xy) * float2(1.0 / r.look.w, 1);
            float gap = (length(d) - r.shape.z) / r.look.x, crest = exp(-gap * gap);
            // 波峰外側陡、內側拖著一道淺谷。
            float trough = exp(-(gap + 1.7) * (gap + 1.7) * 0.6);
            height += r.shape.w * (crest - 0.45 * trough);
            float glow = r.look.y * (crest + 0.25 * trough);
            light += glow;
            hue += glow * r.look.z;
        }
        return float3(height, light, light > 1e-4 ? hue / light : 0);
    }
    inline float cloudDome(constant WhaleFrame &f, float2 xz) {
        float2 d = (xz - float2(-0.10, 0.05)) / float2(1.15, 0.85);
        return exp(-dot(d, d));
    }

    // 月光、鯨的影子、鯨身上的光與雲底下的光。thin 0 厚…1 邊緣；lit 0 背光…1 迎著月光。
    inline float3 cloudLight(constant WhaleFrame &f, float3 p, float lit, float thin, float hollow) {
        float3 dark = f.mist.rgb * (0.34 + 0.42 * hollow);
        float3 color = mix(dark, f.moon.rgb * 0.86, lit * lit * 0.62 + lit * 0.20) + f.moon.rgb * thin * lit * 0.16;
        color *= f.mist.w;
        float3 glow = 0;
        for (int i = 0; i < 6; i++) {
            float3 d = f.lamps[i].xyz - p;
            glow += tone(f, float(i) / 5.0) * f.lamps[i].w / (0.16 + dot(d, d));
        }
        // 貼著身體的雲不過曝：光越強越往上限靠。
        glow /= 1 + 0.28 * max(glow.r, max(glow.g, glow.b));
        return color + glow * (0.05 + 0.10 * hollow) + tone(f, 0.50) * f.stage.z * cloudDome(f, p.xz) * (0.22 + 0.7 * thin + 1.1 * (1 - hollow) * (1 - hollow));
    }

    struct CloudPixel { float4 front [[color(0)]]; float4 back [[color(1)]]; };

    fragment CloudPixel whale_cloud(FullscreenOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]],
                                    texture2d<float> noise [[texture(0)]], texture2d<float> depth [[texture(1)]]) {
        CloudPixel out;
        out.front = 0;
        out.back = 0;
        float2 plane = fromUV(f, in.uv);
        float2 cover = depth.sample(linearClamp, in.uv).rg;
        float whaleZ = cover.y > 0.02 ? cover.x / cover.y : -1e3;
        float3 slope = float3(plane - f.eye.xy, -f.eye.z);          // t = 1 在畫面平面上
        float extra = f.stage.w * 1.15;
        for (int i = 6; i < 9; i++) extra += max(0.0, f.rings[i].shape.w);
        float ceiling = -0.40 + extra, dy = slope.y;
        float near = 0.42, far = 3.9;
        float a = (ceiling - f.eye.y) / dy, b = (-1.30 - f.eye.y) / dy;
        if (abs(dy) < 1e-4) { if (f.eye.y > ceiling) return out; } else {
            if (f.eye.y > ceiling || dy < 0) near = max(near, dy < 0 && f.eye.y > ceiling ? a : near);
            if (dy > 0) { if (f.eye.y > ceiling) return out; far = min(far, a); } else far = min(far, b);
        }
        if (far <= near) return out;
        int steps = f.eye.w > 1.5 ? 56 : (f.eye.w > 0.5 ? 36 : 20);
        float ratio = pow(far / near, 1.0 / float(steps));
        float jitter = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
        float t = near * pow(ratio, jitter - 0.5), clear = 1;
        float4 front = 0, back = 0;
        float2 toward = moonDirection().xz / moonDirection().y;
        for (int i = 0; i < steps; i++) {
            float dt = t * (ratio - 1);
            float3 p = f.eye.xyz + slope * t;
            float lod = max(0.0, log2(t * 2.2));
            float3 wave = cloudRings(f, p.xz);
            float base = cloudBase(f, noise, p.xz, lod), dome = f.stage.w * cloudDome(f, p.xz) * (0.45 + 1.1 * base);
            float top = kFloor + kRelief * base + wave.x * (0.7 + 0.6 * base) + dome;
            float gap = top - p.y;
            if (gap > 0) {
                float soft = 0.055 + 0.035 * t;
                float density = saturate(gap / soft);
                // 小雲球咬出邊緣。
                float fine = noise.sample(mipRepeat, float2(p.x / kTile * 8 + f.drift.x * 8, p.z / kTile * 8 + p.y * 0.7), level(lod + 0.6)).r;
                density *= saturate(density * 1.4 + fine * 0.9 - 0.30);
                float alpha = 1 - exp(-density * dt * f.eye.z * 7.0);
                // 往月亮的方向找兩步，比自己高的雲就是影子。
                float q1 = cloudBase(f, noise, p.xz + toward * 0.10, lod + 0.5), q2 = cloudBase(f, noise, p.xz + toward * 0.26, lod + 1.5);
                float shade = saturate((kFloor + kRelief * q2 + dome - p.y - 0.20) * 3.0);
                float lit = saturate(0.40 + (base - q1) * 3.4) * (0.30 + 0.70 * smoothstep(0.22, 0.62, base)) * (1 - 0.7 * shade) * saturate(1.1 - gap * 3.0);
                // 雲穹與雲浪自己的坡面：迎著月亮的一側亮、背面沉下去。
                float ahead = f.stage.w * cloudDome(f, p.xz + toward * 0.12) * (0.45 + 1.1 * q1) + cloudRings(f, p.xz + toward * 0.12).x;
                lit = saturate(lit + (dome + wave.x - ahead) * 2.6);
                float2 under = p.xz + toward * (0.15 - p.y);
                float2 e = (under - f.lamps[2].xz) / float2(1.75, 0.42);
                lit *= 1 - 0.62 * exp(-dot(e, e)) * saturate(1.4 - abs(f.lamps[2].y - 0.1)) * saturate(f.lamps[2].y + 1.0);
                float3 color = cloudLight(f, p, lit, 1 - density, saturate(1.2 - gap * 3.4) * smoothstep(0.15, 0.62, base));
                color += tone(f, wave.z) * wave.y * (0.35 + 0.7 * base);
                // 遠處溶進天色。
                float haze = saturate((t - 1.1) / 2.9);
                color = mix(color, f.mist.rgb * 0.75 * f.mist.w, haze * 0.75);
                alpha *= 1 - smoothstep(2.7, 3.9, t);
                float4 add = float4(color, 1) * alpha * clear;
                if (p.z > whaleZ) front += add; else back += add;
                clear *= 1 - alpha;
                if (clear < 0.012) break;
            }
            t *= ratio;
        }
        out.front = front;
        out.back = back;
        return out;
    }

    // MARK: 雲團（爆開的雲冠、從身上灑落的雲、落下時的雲冠）

    struct PuffOut {
        float4 position [[position]];
        float2 at;
        float3 world;
        float4 look;      // x 不透明度、y 種子、z 前 1 後 0、w 光
    };

    vertex PuffOut whale_puff_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant WhaleFrame &f [[buffer(0)]],
                                     device const float4 *trail [[buffer(1)]], constant int4 &counts [[buffer(2)]]) {
        PuffOut out;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(float(iid) + 3.0), k = hash31(float(iid) * 1.37 + 71.0);
        float age = f.drop.x, size = 0, alpha = 0, glow = 0;
        float3 p = 0;
        if (int(iid) < counts.x) {
            // 破雲的雲冠：打下的那一幀已經炸開一圈。
            float t = age + 0.055, turn = h.x * TAU, out1 = 0.22 + 0.55 * h.y;
            float speed = 1.0 + 2.3 * k.x, up = (1.0 + 3.0 * k.y * k.y) * (1.15 - 0.4 * k.x);
            float ease = (1 - exp(-t * 2.6)) / 2.6;
            p = float3(-0.12 + cos(turn) * (out1 + speed * ease), -0.86 + up * t - 3.1 * t * t, 0.12 + sin(turn) * (out1 * 0.6 + speed * 0.42 * ease));
            size = (0.11 + 0.16 * h.z) * (1 + 1.2 * min(t, 0.9));
            alpha = (0.95 - 0.25 * k.z) * (1 - smoothstep(0.22 + 0.2 * k.z, 0.85 + 0.35 * k.z, age));
            glow = exp(-age * 3.2) * 0.40;
        } else if (int(iid) < counts.x + counts.y) {
            // 從身上灑落：在身體經過時離開，像水一樣往下掉。
            float4 born = trail[iid - uint(counts.x)];
            float t = age - born.w;
            if (t >= 0) {
                float3 v = float3((h.x - 0.62) * 0.55, 0.55 * h.y, (h.z - 0.3) * 0.6);
                p = born.xyz + v * t + float3(0, -1.55 * t * t, 0);
                size = (0.045 + 0.070 * k.y) * (1 + 1.9 * t);
                alpha = 0.72 * smoothstep(0.0, 0.05, t) * (1 - smoothstep(0.25, 0.62 + 0.3 * k.x, t));
                glow = 0.1;
            }
        } else {
            // 落下的雲冠：沿著身體的長度濺起來。
            float t = age - 1.255;
            if (t >= 0) {
                float turn = h.x * TAU, speed = 0.7 + 1.7 * k.x, up = (1.7 + 3.1 * k.y * k.y) * (1.15 - 0.35 * k.x), ease = (1 - exp(-t * 2.4)) / 2.4;
                p = float3(0.45 + cos(turn) * (0.85 * sqrt(h.y) + speed * ease), -0.92 + up * t - 3.6 * t * t, 0.32 + sin(turn) * (0.25 + speed * 0.40 * ease));
                size = (0.10 + 0.15 * h.z) * (1 + 1.5 * min(t, 0.8));
                alpha = 0.92 * smoothstep(0.0, 0.03, t) * (1 - smoothstep(0.24 + 0.12 * k.z, 0.64 + 0.22 * k.z, t));
                glow = exp(-t * 2.6) * 0.75;
            }
        }
        // 落回雲面就散開。
        alpha *= smoothstep(-1.12, -0.80, p.y + size * 0.6);
        float3 plane = toPlane(f, p);
        out.position = alpha > 0.004 ? toClip(f, plane.xy + corner * size / plane.z, 0.5) : float4(2, 2, 0, 1);
        out.at = corner;
        out.world = p;
        out.look = float4(alpha, h.x * 7.0 + k.z, p.z > 0.12 + f.drop.x * 0.35 ? 1 : 0, glow);
        return out;
    }

    fragment CloudPixel whale_puff(PuffOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
        float r = length(in.at);
        float2 uv = in.at * 0.13 + float2(in.look.y, in.look.y * 1.7);
        float n = noise.sample(mipRepeat, uv).r, up = noise.sample(mipRepeat, uv + float2(0.016, -0.018)).r;
        // 變淡時由邊緣往內溶成絲，不是整團變透明。
        float worn = 1 - in.look.x;
        float body = saturate((1.0 - r * r) * 1.25 - (0.95 - n) * (1.35 + 1.1 * worn) - worn * 0.42) * saturate((1 - r) * 2.5);
        float z = sqrt(max(0.0, 1 - r * r));
        float lit = saturate(0.62 + 0.38 * dot(float2(in.at.x, in.at.y), float2(0.62, 0.70)) + (n - up) * (1.7 - 0.8 * worn) - z * 0.10);
        float3 color = cloudLight(f, in.world, lit, (1 - body) * 0.5, 0.55 + 0.45 * n) + tone(f, 0.45) * in.look.w * (0.12 + 0.45 * (1 - n) * saturate(0.4 - in.at.y));
        float4 c = float4(color, 1) * body * saturate(in.look.x * 2.2);
        CloudPixel out;
        out.front = c * in.look.z;
        out.back = c * (1 - in.look.z);
        return out;
    }
    """
}
