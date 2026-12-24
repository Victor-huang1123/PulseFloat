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
    // 打擊推開的波紋與爆點的雲浪，加在高度上：x 波紋的高度、y 帶的光、z 光的顏色、w 雲浪的高度。
    inline float4 cloudRings(constant WhaleFrame &f, float2 xz) {
        float height = 0, surf = 0, light = 0, hue = 0;
        for (int i = 0; i < 9; i++) {
            WhaleRing r = f.rings[i];
            if (r.shape.w == 0 && r.look.y == 0) continue;
            float2 d = (xz - r.shape.xy) * float2(1.0 / r.look.w, 1);
            float gap = (length(d) - r.shape.z) / r.look.x, crest = exp(-gap * gap);
            // 波峰外側陡、內側拖著一道淺谷。
            float trough = exp(-(gap + 1.7) * (gap + 1.7) * 0.6);
            float lift = r.shape.w * (crest - 0.45 * trough);
            if (i < 6) height += lift; else surf += lift;
            float glow = r.look.y * (crest + 0.25 * trough);
            light += glow;
            hue += glow * r.look.z;
        }
        return float4(height, light, light > 1e-4 ? hue / light : 0, surf);
    }
    // 雲浪被扯成一朵一朵、高低不齊的浪頭：高度的倍數；沒有浪的地方不用查。
    inline float cloudSurf(texture2d<float> noise, float2 xz, float surf, float lod) {
        if (abs(surf) < 0.004) return 1;
        float2 uv = xz / kTile;
        float big = noise.sample(mipRepeat, uv * 2 + float2(0.37, 0.21), level(lod + 0.8)).r, small = noise.sample(mipRepeat, uv * 5 + float2(0.11, 0.63), level(lod + 1.8)).r;
        return 0.42 + 0.72 * big + 0.62 * small;
    }
    inline float cloudDome(constant WhaleFrame &f, float2 xz) {
        float2 d = (xz - float2(f.light.w, 0.05)) / float2(1.15, 0.85);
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
        float surge = 0;
        for (int i = 6; i < 9; i++) surge = max(surge, f.rings[i].shape.w); // 幾圈浪不會疊在同一個地方
        float extra = f.stage.w * 1.15 + 1.25 * surge;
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
            float4 wave = cloudRings(f, p.xz);
            float torn = cloudSurf(noise, p.xz, wave.w, lod);
            wave.w *= torn;
            float base = cloudBase(f, noise, p.xz, lod), dome = f.stage.w * cloudDome(f, p.xz) * (0.45 + 1.1 * base);
            float top = kFloor + kRelief * base + wave.x * (0.7 + 0.6 * base) + wave.w + dome;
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
                float2 beyond = p.xz + toward * 0.12;
                float4 rise = cloudRings(f, beyond);
                float ahead = f.stage.w * cloudDome(f, beyond) * (0.45 + 1.1 * q1) + rise.x + rise.w * torn;
                lit = saturate(lit + (dome + wave.x + wave.w - ahead) * 2.6);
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
        float2 at;                    // x 沿著飛的方向、y 橫向
        float3 world;
        float4 look [[flat]];         // x 不透明度、y 種子、z 前 1 後 0、w 光
        float4 way [[flat]];          // xy 飛的方向、z 在雲冠裡側的程度、w 拉長
    };

    // 噴出去的雲：起點、速度與經過的時間決定位置，形狀順著當下的速度拉長。
    struct Fling { float3 from, speed; float t, drag, fall; };
    inline float3 flung(Fling e, float t) {
        float ease = (1 - exp(-t * e.drag)) / e.drag;
        return e.from + float3(e.speed.x * ease, e.speed.y * t - e.fall * t * t, e.speed.z * ease);
    }

    vertex PuffOut whale_puff_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant WhaleFrame &f [[buffer(0)]],
                                     device const float4 *trail [[buffer(1)]], constant int4 &counts [[buffer(2)]]) {
        PuffOut out;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(float(iid) + 3.0), k = hash31(float(iid) * 1.37 + 71.0);
        float age = f.drop.x, size = 0, alpha = 0, glow = 0, inner = 0, pull = 0;
        Fling e = { 0, 0, 0, 1, 0 };
        float3 along = 0; // 雲冠的手指往哪裡長；0 就順著速度
        if (int(iid) < counts.x) {
            // 破雲的雲冠：一圈手指，每根由寬的底到細的尖；打下的那一幀已經張開。
            const float fingers = 12;
            float finger = fmod(float(iid), fingers), rank = saturate((floor(float(iid) / fingers) + h.x) / (float(counts.x) / fingers));
            float3 own = hash31(finger * 5.3 + 19.0);
            float turn = (finger + 0.7 * own.x + (h.y - 0.5) * (0.35 + 1.5 * (1 - rank) * (1 - rank))) / fingers * TAU;
            float2 way = float2(cos(turn), sin(turn));
            float reach = (0.50 + 0.85 * own.y) * (1 - 0.45 * saturate(way.y)), lift = rank * reach;
            e.from = float3(-0.12 + way.x * 0.42, -0.92, 0.12 + way.y * 0.28);
            e.speed = float3(way.x * (0.8 + 2.3 * lift * (0.7 + 0.6 * own.z)), 0.9 + 3.3 * lift, way.y * (0.5 + 0.9 * lift));
            e.t = age + 0.165;
            e.drag = 2.2;
            e.fall = 3.0;
            along = float3(way.x * 2.3 * (0.7 + 0.6 * own.z), 3.3, way.y * 0.9);
            size = mix(0.21, 0.085, rank) * (0.75 + 0.6 * h.z) * (1 + 1.6 * min(age, 0.9));
            alpha = (0.95 - 0.25 * k.z) * (1 - smoothstep(0.16 + 0.2 * k.z, 0.62 + 0.35 * k.z, age));
            glow = exp(-age * 3.6) * 0.30 * (1 - rank);
            inner = saturate(-way.y * 1.4) * (1 - 0.7 * rank);
            pull = 0.35 + 1.1 * rank;
        } else if (int(iid) < counts.x + counts.y) {
            // 從身上灑落：在身體經過時離開，像水一樣往下掉。
            float4 born = trail[iid - uint(counts.x)];
            float t = age - born.w;
            if (t >= 0) {
                e.from = born.xyz;
                e.speed = float3((h.x - 0.62) * 0.55, 0.55 * h.y, (h.z - 0.3) * 0.6);
                e.t = t;
                e.fall = 1.55;
                size = (0.026 + 0.044 * k.y) * (1 + 1.7 * t);
                alpha = 0.72 * smoothstep(0.0, 0.05, t) * (1 - smoothstep(0.25, 0.62 + 0.3 * k.x, t));
                glow = 0.1;
                pull = 1.4;
            }
        } else {
            // 落下的雲冠：沿著身體往左右兩邊掀開，中間讓出來給尾鰭。
            float t = age - 1.255;
            if (t >= 0) {
                float x = h.x * 2 - 1, side = x < 0 ? -1.0 : 1.0, off = abs(x);
                e.from = float3(0.45 + x * 1.40, -0.80, 0.10 + 0.50 * h.y);
                e.speed = float3(side * (0.35 + 2.7 * off * (0.6 + 0.4 * k.x)), (1.4 + 3.2 * k.y * k.y) * (0.60 + 0.60 * off), (h.y - 0.35) * 1.3);
                e.t = t + 0.02;
                e.drag = 1.9;
                e.fall = 3.3;
                size = (0.10 + 0.13 * h.z) * (1.15 - 0.55 * k.y) * (1 + 1.9 * min(t, 0.8));
                alpha = 0.95 * smoothstep(0.0, 0.05, t) * (1 - smoothstep(0.10 + 0.10 * off, 0.36 + 0.20 * off + 0.08 * k.z, t));
                glow = exp(-t * 2.8) * 0.45;
                pull = 0.6 + 0.8 * k.y;
            }
        }
        float3 p = flung(e, e.t), plane = toPlane(f, p), next = toPlane(f, any(along != 0) ? p + normalize(along) * 0.04 : flung(e, e.t + 0.02));
        // 落回雲面就散開。
        alpha *= smoothstep(-1.12, -0.80, p.y + size * 0.6);
        float2 move = next.xy - plane.xy;
        float fast = length(move) / 0.02, stretch = 1 + pull * saturate(fast * 0.55);
        float2 way = fast > 1e-3 ? move / (fast * 0.02) : float2(0, 1);
        float2 offset = way * corner.x * stretch + float2(-way.y, way.x) * corner.y;
        out.position = alpha > 0.004 ? toClip(f, plane.xy + offset * size / plane.z, 0.5) : float4(2, 2, 0, 1);
        out.at = corner;
        out.world = p;
        out.look = float4(alpha, h.x * 7.0 + k.z, p.z > 0.12 + f.drop.x * 0.35 ? 1 : 0, glow);
        out.way = float4(way, inner, stretch);
        return out;
    }

    fragment CloudPixel whale_puff(PuffOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
        // 順著飛的方向拉出細絲，邊緣被扯破；前端圓、後面收細。
        float2 seed = float2(in.look.y, in.look.y * 1.7), grain = float2(0.085 * in.way.w, 0.17);
        float4 torn = noise.sample(mipRepeat, in.at * grain * 0.8 + seed.yx);
        float2 at = in.at + (torn.rg - 0.5) * float2(0.30, 0.55);
        float slim = mix(0.52, 1.0, smoothstep(-1.0, 0.45, at.x)), r = length(float2(at.x, at.y / slim));
        CloudPixel out;
        out.front = 0;
        out.back = 0;
        if (r >= 1) return out;
        float2 uv = at * grain + seed;
        float n = mix(noise.sample(mipRepeat, uv).r, torn.b, 0.30);
        float2 across = float2(-in.way.y, in.way.x), moon = float2(0.62, 0.70), local = float2(dot(moon, in.way.xy), dot(moon, across));
        float up = mix(noise.sample(mipRepeat, uv + local * 0.022).r, torn.b, 0.30);
        // 變淡時由邊緣往內溶成絲，不是整團變透明。
        float worn = 1 - in.look.x;
        float body = saturate((1.0 - r * r) * 1.35 - (0.86 - n) * (1.45 + 1.1 * worn) - worn * 0.42) * saturate((1 - max(abs(in.at.x), abs(in.at.y))) * 4);
        // 月亮在後面：迎著月光的邊緣亮，肚子與雲冠裡側沉下去。
        float rim = saturate(0.5 + 0.55 * dot(at, local));
        float lit = saturate(rim * 0.72 + (n - up) * (2.2 - 0.8 * worn) + 0.30 * (1 - body)) * (1 - 0.65 * in.way.z);
        float3 color = cloudLight(f, in.world, lit, (1 - body) * 0.5 * rim, 0.70 + 0.30 * n) + tone(f, 0.45) * in.look.w * (0.10 + 0.40 * (1 - n) * (1 - rim));
        float4 c = float4(color, 1) * body * saturate(in.look.x * 2.2);
        out.front = c * in.look.z;
        out.back = c * (1 - in.look.z);
        return out;
    }
    """
}
