/// 脈動晶片的 MSL（自動接在 `GPUShaders.common` 後面）：共用的鏡頭、燈光與心跳，以及電路板的板面。
/// 走線與焊墊在 `BoardWireShaders`，晶片、接腳與零件在 `BoardSolidShaders`，景深、光點與最後的合成在 `BoardLensShaders`。
/// 所有顏色都是線性的，最後一步才壓縮亮度、轉成 sRGB。
enum BoardShaders {
    static let source = GPUShader(scene + ground + BoardWireShaders.source + BoardSolidShaders.source + BoardLensShaders.source)

    private static let scene = """
    struct Board {
        float4 right, up;    // 鏡頭的右與上；w 是 NDC 比例
        float4 back;         // 朝向觀者；w 是 1／鏡頭距離
        float4 target;       // 注視點；w 是畫面往上移多少（NDC）
        float4 view;         // x 每單位幾個像素、y 細節 0…1、z 最大的模糊半徑（px）
        float4 lid;          // 蓋板：轉角的 cos、sin、抬高幾個單位；w 蓋板的線有多不分頻段 0…1
        float4 die;          // 晶粒：轉角的 cos、sin、抬高幾個單位；w 打開的程度 0…1
        float4 state;        // x 演奏中 0…1、y 電流的相位、z 爆點前屏息的程度 0…1、w 響度
        float4 heart;        // x 核心脹大、y 核心變白、z 晶粒的爆發、w 晶片因大鼓抬高幾個單位
        float4 shock;        // 掃過板子的光環：x、y 是兩圈的半徑，z、w 是強度
        float4 core, glow, rim, deep;    // 晶片的光由內到外三色、板子的底色
        float4 warm, hot, metal;         // 走線的光、最亮處、金屬本色
    };

    constant float HALF = 49;            // 晶片半邊長
    constant float WAVE = 560;           // 心跳的光每秒走幾個單位
    constant float SPACING = 44;         // 電流亮段的間隔，與 `BoardMotion.spacing` 相同
    constant float R2 = 0.70710678;

    inline float4 project(float3 p, constant Board &b) {
        float3 v = p - b.target.xyz;
        float w = 1 - dot(v, b.back.xyz) * b.back.w;
        return float4(dot(v, b.right.xyz) * b.right.w, dot(v, b.up.xyz) * b.up.w + b.target.w * w, (w - 0.3) * 1.12, w);
    }
    inline float3 eye(constant Board &b) { return b.target.xyz + b.back.xyz / b.back.w; }
    // 這個像素看到的板面位置。
    inline float3 groundAt(float2 ndc, constant Board &b) {
        float D = 1 / b.back.w, y = ndc.y - b.target.w, k = b.up.z * y / b.up.w;
        float w = (b.back.z * D + b.target.z) / max(b.back.z * D - k, 1.0);
        return b.target.xyz + b.right.xyz * (ndc.x * w / b.right.w) + b.up.xyz * (y * w / b.up.w) + b.back.xyz * (D * (1 - w));
    }
    // 離畫面中央多遠：0 中央、1 剛好在邊緣上；與 Swift 的 `BoardCamera.reach` 相同。
    inline float reach(float2 ndc) { float2 q = abs(ndc); return q.x * q.x * q.x + q.y * q.y * q.y; }
    inline float2 rotate(float2 p, float2 cs) { return float2(p.x * cs.x - p.y * cs.y, p.x * cs.y + p.y * cs.x); }
    // 轉到順著晶片四邊的座標。
    inline float2 square(float2 p) { return float2(p.x + p.y, p.y - p.x) * R2; }
    // 離晶片邊緣多遠。
    inline float beside(float2 p) { return sdBox(square(p), float2(HALF), 3); }

    // 一下大鼓：光由核心出發，沿著線走到弧長 arc 的地方有多亮。x 是利落的前緣，y 是後面拖著的長尾巴；越遠越弱，屏息的時候幾乎出不了晶片。
    inline float2 pulse(float arc, constant Board &b, constant GPUAudio &a) {
        float2 sum = 0;
        for (int i = 0; i < 6; i++) {
            float s = a.kicks[i].y;
            if (s <= 0) continue;
            float behind = a.kicks[i].x * WAVE - arc, rise = behind > 0 ? 1.0 : exp(-behind * behind / 16);
            sum += s * s * rise * exp(-max(behind, 0.0) / float2(13, 46)) * exp(-arc / 260);
        }
        return min(sum, 1.4) * (0.5 + 0.5 * a.clock.w) * exp(-b.state.z * max(arc - 60, 0.0) / 45);
    }
    // 張力升高時電流倒著流回晶片：稀疏的彗星沿著走線、接腳、蝕刻線一路衝進核心，尾巴拖在外側，越靠近晶片越亮。
    // 每條線（code）各走各的，晶片才不會整片一閃一閃。
    inline float inflow(float arc, float code, constant Board &b) {
        if (b.state.z <= 0) return 0;
        const float GAP = SPACING * 2;    // 電流繞一圈是 64 個 SPACING，剛好整除
        float t = fract((arc - b.state.y) / GAP + hash11(code)) * GAP;
        return (exp(-t / 9) + exp(-(GAP - t) / 1.1)) * smoothstep(0.05, 0.70, b.state.z) * mix(1.0, 0.45, saturate((arc - 60) / 160));
    }
    // 爆點掃過板子的光環。
    inline float shock(float2 p, constant Board &b) {
        float r = length(p), x = (r - b.shock.x) / 15, y = (r - b.shock.y) / 12;
        return b.shock.z * exp(-x * x) + b.shock.w * exp(-y * y);
    }
    // 晶片發出的光：核心白熱、往外變成配色的顏色。at 是 0（核心）…1（邊緣）。
    inline float3 cool(float at, constant Board &b) { return at < 0.5 ? mix(b.core.rgb, b.glow.rgb, at * 2) : mix(b.glow.rgb, b.rim.rgb, at * 2 - 1); }

    // 攝影棚：左後上方一面大柔光箱、右後方一條冷色邊光、左邊一條窄燈、右邊一盞暖色的燈；地平線以下是板子上的銅光。
    inline float3 studio(float3 r, constant Board &b) {
        float key = smoothstep(0.80, 0.99, dot(r, normalize(float3(-0.34, 0.72, 0.62))));
        float side = smoothstep(0.86, 0.98, dot(r, normalize(float3(-0.88, -0.10, 0.45))));
        float back = smoothstep(0.80, 0.97, dot(r, normalize(float3(0.72, 0.62, 0.32))));
        float right = smoothstep(0.84, 0.98, dot(r, normalize(float3(0.86, -0.06, 0.50))));
        float3 tint = mix(float3(1), b.glow.rgb, 0.55), sky = tint * (0.02 + 0.06 * saturate(r.z));
        float3 light = sky + mix(float3(1), tint, 0.5) * (1.0 * key + 0.75 * side) + tint * 0.8 * back + b.hot.rgb * 0.6 * right;
        return mix(light, b.warm.rgb * (0.10 + 0.30 * b.state.w), smoothstep(0.02, -0.25, r.z)) * (1 - 0.45 * b.state.z);
    }
    """

    private static let ground = """
    // MARK: 板面
    fragment float4 board_ground(FullscreenOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]]) {
        float2 ndc = float2(in.uv.x * 2 - 1, 1 - in.uv.y * 2);
        float3 p = groundAt(ndc, b), v = normalize(eye(b) - p);
        float d = beside(p.xy), dark = 1 - 0.72 * b.state.z;
        // 防焊漆：深色、微微不勻，鋪銅的地方亮一點。
        float cloud = fbm(p.xy * 0.045 + 9, 3), grain = hash21(floor(p.xy * 2.2)) - 0.5;
        float pour = smoothstep(0.50, 0.56, vnoise(square(p.xy) * 0.034 + 3.7));
        float3 c = b.deep.rgb * (0.55 + 0.75 * cloud + 0.30 * pour + 0.10 * grain * b.view.y);
        // 亮面漆：把遠處的柔光箱映在板子上，越往遠處越亮。
        float3 n = normalize(float3((cloud - 0.45) * 0.10, (pour - 0.5) * 0.02, 1)), r = reflect(-v, n);
        c += studio(r, b) * b.glow.rgb * (0.012 + 0.4 * pow(1 - saturate(v.z), 5.0));
        // 晶片壓著的地方沒有環境光；核心越亮，周圍的板子被照得越亮。
        c *= dark * (1 - 0.75 * exp(-max(d, 0.0) / 6.0));
        float beatNow = b.heart.x, lamp = (0.10 + 0.62 * b.state.w + 0.55 * beatNow) * (0.75 + 0.5 * cloud);
        c += b.glow.rgb * lamp * (0.105 * exp(-max(d, 0.0) / 15.0) + 0.030 * exp(-max(d, 0.0) / 52.0)) * mix(1.0, 0.5, b.state.z);
        // 心跳與爆點的波前也在亮面漆上留下一圈淡淡的光。
        c += mix(b.glow.rgb, b.warm.rgb, saturate(d / 60)) * pulse(68 + max(d, 0.0) * 1.12, b, a).y * 0.035 * step(0.0, d);
        c += mix(b.glow.rgb, b.hot.rgb, 0.35) * shock(p.xy, b) * 0.20;
        // 晶片側面映在板子上：接腳是一根根銅色，蓋板下的縫是一道光。
        float2 q = square(p.xy), dir = square(-v.xy) / max(v.z, 0.2);
        float away = 1e3, along = 0;
        if (dir.x > 0.05 && q.x < -HALF) { float t = (-HALF - q.x) / dir.x, y = q.y + dir.y * t; if (abs(y) < HALF && t < away) { away = t; along = y; } }
        if (dir.y > 0.05 && q.y < -HALF) { float t = (-HALF - q.y) / dir.y, x = q.x + dir.x * t; if (abs(x) < HALF && t < away) { away = t; along = x; } }
        if (dir.x < -0.05 && q.x > HALF) { float t = (HALF - q.x) / dir.x, y = q.y + dir.y * t; if (abs(y) < HALF && t < away) { away = t; along = y; } }
        if (away < 14) {
            float soft = exp(-away / 5.0) * smoothstep(HALF, HALF - 9, abs(along)), pin = smoothstep(0.42, 0.20, abs(fract(along / 5.0) - 0.5)) * smoothstep(7.0, 3.0, away);
            float seam = exp(-pow((away - 6.2) / 1.6, 2.0)) * smoothstep(HALF, HALF - 9, abs(along));
            c += (b.metal.rgb * pin * 0.16 * soft + b.glow.rgb * seam * (0.03 + 0.22 * beatNow + 0.12 * b.state.w)) * dark;
        }
        return float4(c, 1) * 0.965 * (1 - smoothstep(0.30, 0.94, reach(ndc)));
    }
    """
}
