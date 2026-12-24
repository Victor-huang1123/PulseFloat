/// 祥龍的 MSL（自動接在 `GPUShaders.common` 後面）：資料結構、投影與燈光；各部位在自己的檔案，接成同一份來源。
enum DragonShaders {
    static let source = GPUShader([
        shared, DragonHeadShaders.sculpt, DragonHeadShaders.mesh, DragonHeadShaders.surface, DragonBodyShaders.source,
        DragonLimbShaders.source, DragonCloudShaders.source, DragonLightShaders.source
    ].joined(separator: "\n"))

    private static let shared = """
    struct DragonScene {
        float4 view;       // xy 投影比例、z 鏡頭到 z = 0 的距離、w 每單位的像素數
        float4 eye;        // xy 鏡頭平移、z 飄動的相位 0…2π（只能乘整數）、w 動態量 0…1（靜止為 0）
        float4 headX, headY, headZ, headP; // 頭的座標軸與位置；w：下顎角度、大小、眼睛的光、吼叫 0…1
        float4 pearl;      // xyz、w 半徑
        float4 pearlLight; // 線性 rgb、w 亮度
        float4 look;       // x 環境光、y 張力、z 金光、w 金箔的秒數
        float4 waves[3];   // 大鼓沿身體傳下去的力量：x 波前（0 頭…1 尾）、y 強度
        float4 flash;      // 雲裡的閃電：xyz、w 強度
        float4 wind;       // 毛髮被帶動的方向（世界座標）、w 龍鬚的甩動
        float4 burst;      // x 衝擊環半徑、y 強度、z 眼光、w 影子：0 沒有、1 查影子、2 正在畫影子貼圖
        float4 center;     // 衝擊環的中心、w 金色的程度
        float4 legs;       // 四條腿的擺角
        float4 deep, main, glow, metal, mane, cloudLow, cloudHigh, gold; // 線性 rgb
    };
    struct DragonStation { float4 place, up, along; }; // 位置與半徑；背的方向與累計鱗片座標；切線與位置 0（尾）…1（頭）
    struct DragonPixel { float4 color [[color(0)]]; float4 glow [[color(1)]]; };

    constant float DRAGON_NEAR = 0.6, DRAGON_FAR = 16.0;
    constant int DRAGON_STATIONS = 97, DRAGON_SPINES = 52;
    constant float3 DRAGON_KEY = float3(-0.4055, 0.7510, 0.5207);

    // 月光方向的正交投影，畫影子貼圖時由同一組頂點著色器使用。
    inline float3 dragon_moon(float3 p) {
        const float3 right = normalize(cross(float3(0, 1, 0), DRAGON_KEY)), up = cross(DRAGON_KEY, right);
        p.z -= 0.3;
        return float3(dot(p, right) / 2.9, dot(p, up) / 1.45, 0.5 - dot(p, DRAGON_KEY) / 8);
    }
    inline float4 dragon_project(float3 p, constant DragonScene &s) {
        if (s.burst.w > 1.5) return float4(dragon_moon(p), 1);
        float w = s.view.z - p.z;
        float2 q = (p.xy - s.eye.xy) * s.view.z + s.eye.xy * w;
        return float4(q * s.view.xy, DRAGON_FAR / (DRAGON_FAR - DRAGON_NEAR) * (w - DRAGON_NEAR), w);
    }
    inline float dragon_distance(float depth) { return DRAGON_FAR * DRAGON_NEAR / (DRAGON_FAR - depth * (DRAGON_FAR - DRAGON_NEAR)); }
    inline float3 dragon_view(float3 p, constant DragonScene &s) { return normalize(float3(s.eye.xy, s.view.z) - p); }

    struct DragonFrame { float3 p, n, t, b; float radius, u; };
    inline DragonFrame dragon_station(float at, constant DragonStation *stations) {
        float x = clamp(at, 0.0, 1.0) * float(DRAGON_STATIONS - 1);
        int i = min(int(x), DRAGON_STATIONS - 2);
        float f = x - float(i), f2 = f * f, f3 = f2 * f;
        constant DragonStation &a = stations[i], &b = stations[i + 1];
        float span = distance(a.place.xyz, b.place.xyz);
        DragonFrame o;
        o.p = a.place.xyz * (2 * f3 - 3 * f2 + 1) + b.place.xyz * (3 * f2 - 2 * f3)
            + (a.along.xyz * (f3 - 2 * f2 + f) + b.along.xyz * (f3 - f2)) * span;
        o.t = normalize(mix(a.along.xyz, b.along.xyz, f));
        float3 n = mix(a.up.xyz, b.up.xyz, f);
        o.n = normalize(n - o.t * dot(n, o.t));
        o.b = cross(o.t, o.n);
        o.radius = mix(a.place.w, b.place.w, f);
        o.u = mix(a.up.w, b.up.w, f);
        return o;
    }
    inline float dragon_level(float at, constant float4 *levels) {
        float x = clamp(at * float(DRAGON_SPINES) - 0.5, 0.0, float(DRAGON_SPINES) - 1.001);
        int i = int(x);
        return mix(levels[i / 4][i % 4], levels[(i + 1) / 4][(i + 1) % 4], x - float(i));
    }

    constexpr sampler dragonShadow(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    // 1 照得到月光、0 在影子裡；影子貼圖外面一律照得到。
    inline float dragon_sun(float3 p, float3 n, float soft, constant DragonScene &s, depth2d<float> shadow) {
        if (s.burst.w < 0.5) return 1;
        float3 q = dragon_moon(p + n * 0.016);
        float2 uv = q.xy * float2(0.5, -0.5) + 0.5;
        if (any(abs(q.xy) > 0.99)) return 1;
        float2 e = soft * float2(1.0 / 2.9, 1.0 / 1.45) * 0.5;
        float sum = shadow.sample_compare(dragonShadow, uv, q.z);
        sum += shadow.sample_compare(dragonShadow, uv + e * float2(0.9, 0.3), q.z) + shadow.sample_compare(dragonShadow, uv + e * float2(-0.3, 0.9), q.z);
        sum += shadow.sample_compare(dragonShadow, uv + e * float2(-0.9, -0.3), q.z) + shadow.sample_compare(dragonShadow, uv + e * float2(0.3, -0.9), q.z);
        return sum * 0.2;
    }

    // MARK: 燈光：左上方的月光、雲海的反光、龍珠的點光與雲裡的閃電。
    inline float3 dragon_sky(float3 r, float3 toPearl, constant DragonScene &s) {
        float3 c = mix(s.cloudLow.rgb * 0.22, s.cloudHigh.rgb * 0.26, smoothstep(-0.5, 0.95, r.y));
        c += s.cloudHigh.rgb * 0.26 * exp(-pow((r.y + 0.12) * 4.0, 2.0));
        float k = saturate(dot(r, DRAGON_KEY));
        c += (s.cloudHigh.rgb * 0.5 + 0.5) * (2.6 * pow(k, 48.0) + 0.42 * pow(k, 7.0));
        c *= s.look.x;
        c += s.pearlLight.rgb * s.pearlLight.w * 1.4 * pow(saturate(dot(r, toPearl)), 14.0);
        return c;
    }
    inline float3 dragon_shade(float3 p, float3 n, float3 v, float3 albedo, float metal, float gloss, float ao, float sun, constant DragonScene &s) {
        float3 toPearl = s.pearl.xyz - p;
        float far = length(toPearl);
        toPearl /= max(far, 1e-3);
        float nv = saturate(dot(n, v));
        float key = saturate((dot(n, DRAGON_KEY) + 0.10) / 1.10);
        key *= (key * 0.35 + 0.65) * sun;
        float3 moon = (s.cloudHigh.rgb * 0.6 + 0.4) * s.look.x;
        float3 diffuse = moon * key * 1.55 + mix(s.cloudLow.rgb * 0.42, s.cloudHigh.rgb * 0.17, n.y * 0.5 + 0.5) * s.look.x * ao;
        float near = s.pearlLight.w / (1 + 7 * far * far);
        diffuse += s.pearlLight.rgb * near * 2.2 * saturate((dot(n, toPearl) + 0.25) / 1.25);
        float3 toFlash = s.flash.xyz - p;
        float gap = length(toFlash);
        diffuse += (s.glow.rgb * 0.5 + 0.5) * s.flash.w * 1.6 / (1 + 5 * gap * gap) * saturate(dot(n, toFlash / max(gap, 1e-3)) * 0.7 + 0.3);
        float fresnel = pow(1 - nv, 4.0);
        float3 f0 = mix(float3(0.05), albedo, metal);
        float3 f = f0 + (1 - f0) * fresnel * mix(0.35, 0.75, gloss);
        float3 r = reflect(-v, n), mirror = dragon_sky(r, toPearl, s) * mix(0.55, 1.6, gloss) * mix(ao, 1.0, 0.35);
        // 貴金屬多一條細長的燈影，邊緣銳利才像金屬而不是塑膠。
        mirror += moon * metal * gloss * (2.6 * smoothstep(0.10, 0.03, abs(r.y - 0.52 - 0.25 * r.x)) + 0.9 * smoothstep(0.05, 0.01, abs(r.y - 0.18 + 0.2 * r.x))) * ao * (0.25 + 0.75 * sun);
        float rim = pow(1 - nv, 3.0) * saturate(n.y * 0.7 + 0.35 - n.x * 0.25);
        float3 c = albedo * (1 - metal * 0.72) * diffuse * mix(0.45, 1.0, ao) + mirror * f;
        return c + moon * (albedo * 0.7 + 0.3) * rim * 0.85 * ao * (0.4 + 0.6 * sun);
    }
    // 雲霧離視窗邊緣的距離（世界單位），帶一點起伏：散掉的地方看不出是矩形。
    inline float dragon_border(float2 pixel, constant DragonScene &s) {
        float2 inside = (1 - abs(pixel * s.view.xy / s.view.w - 1)) / s.view.xy;
        float rough = 0.16 * sin(pixel.x / s.view.w * 5.3) + 0.10 * sin(pixel.x / s.view.w * 11.7 + 2) + 0.10 * sin(pixel.y / s.view.w * 8);
        return smoothstep(0.02, 0.50, inside.x + rough * 0.8) * smoothstep(0.0, 0.34, inside.y + rough * 0.45);
    }
    inline float dragon_wave(float at, constant DragonScene &s) {
        float sum = 0;
        for (int i = 0; i < 3; i++) { float d = (1 - at - s.waves[i].x) / 0.085; sum += s.waves[i].y * exp(-d * d); }
        return min(sum, 1.6);
    }
    // 沉在雲海裡的部分染上雲的顏色，身體才像從雲裡長出來。
    inline float3 dragon_haze(float3 c, float3 p, constant DragonScene &s) {
        float sea = smoothstep(-0.30, -0.95, p.y) * 0.75 + smoothstep(-0.2, -1.6, p.z) * 0.45;
        float3 air = mix(s.cloudLow.rgb, s.cloudHigh.rgb, 0.22) * (0.25 + 0.75 * s.look.x);
        return mix(c, air, saturate(sea) * (1 - 0.8 * smoothstep(0.6, 1.8, p.z)));
    }
    inline float4 dragon_encode(float3 c) {
        c = max(c, 0.0);
        c = c / (1 + max(c.r, max(c.g, c.b)) * 0.22);
        return float4(min(softClip(toSRGB(c)), 1.0), 1);
    }
    """
}
