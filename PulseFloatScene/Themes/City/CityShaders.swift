/// 城市煙火的 MSL（自動接在 `GPUShaders.common` 後面）：共用結構、煙火、大樓、合成四段組成一份。
enum CityShaders {
    static let source = GPUShader(types + CityDropShader.lights + CityFireworkShader.source + CityDropShader.sparks + CitySeasonShader.source
        + CityBuildingShader.source + CityCompositeShader.source + CityTouchShader.source)

    /// 與 `CityTheme` 填入的 float4 陣列逐位元相同。長度單位是設計點（畫面高 155）。
    private static let types = """
    constant int CITY_LIGHTS = 10;
    struct CityView {
        float4 frame;   // 設計寬、設計高、每設計點的 px、每 pt 的 px
        float4 water;   // 水面 y、水深、畫質 0…2、跳動力度
        float4 beat;    // 大鼓包絡、高頻打擊包絡、該下的種子、音訊時鐘
        float4 level;   // 活動量、地標的燈柱 0…1、皇冠亮度、窗格 px 倍率
        float4 tone[3]; // 適合發光的配色低／中／高
        float4 warm;    // 鎢絲燈色的窗與河岸路燈
        float4 cool;    // 日光燈色的窗
        float4 body;    // 夜裡的建築；a 是中性配色（沒有色相可用）為 1
        float4 haze;    // 城市上空的光害；a 是強度
        float4 lights[CITY_LIGHTS];      // 爆炸的光：x、y、強度、半徑
        float4 lightColors[CITY_LIGHTS];
        float4 drop;    // 爆點：經過秒數、強度（0 表示沒有）、張力、種子
        float4 calm;    // 熄燈的程度、爆點那一刻熄燈的程度、地標 x、地標到最遠邊緣的距離
    };
    """
}

/// 煙火：每顆火花是一條細帶，帶上每一點都是同一顆火花在較早時間的解析位置——也就是長時間曝光的光跡。
enum CityFireworkShader {
    static let source = """
    constant int KIND_PEONY = 0, KIND_WILLOW = 1, KIND_RING = 2, KIND_PALM = 3, KIND_CROSSETTE = 4, KIND_CHRYSANTHEMUM = 5,
                 KIND_JET = 6, KIND_CRACKLE = 7, KIND_SHELL = 8;
    //                                 牡丹  垂柳  圓環  棕櫚  分裂  菊花  噴花  銀花  升空
    constant float SPARK_DRAG[9] =    { 6.2,  3.8,  6.0,  4.6,  6.2,  5.4,  4.2,  9.0, 1.0 };
    constant float SPARK_FALL[9] =    { 8.0, 17.0,  6.0, 15.0,  8.0,  9.0, 20.0,  6.0, 8.0 };
    constant float SPARK_TRAIL[9] =   { 0.26, 0.90, 0.16, 0.55, 0.22, 0.55, 0.50, 0.06, 0.50 };
    constant float SPARK_WIDTH[9] =   { 0.46, 0.38, 0.52, 0.62, 0.50, 0.38, 0.32, 0.50, 0.62 };

    struct CityBurst {
        float4 place;   // 中心 x、y（升空時是起點）、年齡、半徑
        float4 look;    // 花型、種子、強度、壽命
        float4 first;   // 主色；a 是火花數
        float4 second;  // 花蕊；a 是每條光跡的點數
        float4 path;    // 升空專用：頂點 x、y、爬升秒數、引爆後的秒數（負值是還在飛）
    };
    struct SparkOut {
        float4 position [[position]];
        float4 color;                 // rgb 光、a 寬度（px）
        float across;                 // 離中心線的 px
        float front [[flat]];         // 在大樓前面的比例；只有爆點的火花使用
    };

    // 光跡帶上的一個頂點：at 是這一點、ahead 是同一顆火花稍後的位置（決定帶子的方向）。
    inline SparkOut spark_ribbon(float2 at, float2 ahead, float3 color, float light, float width, uint vid, constant CityView &view) {
        float px = view.frame.z, sigma = width * pow(px * 0.5, 0.55) * 1.1, fine = max(sigma, 0.55);
        light *= sigma / fine;
        float2 along = ahead - at;
        float len = length(along);
        along = len > 1e-4 ? along / len : float2(0, 1);
        float reach = fine * 2.2 + 0.5, side = (vid & 1) ? 1.0 : -1.0;
        float2 pixel = at * px + float2(-along.y, along.x) * side * reach;
        SparkOut out;
        out.position = float4(pixel / (view.frame.xy * px) * float2(2, -2) + float2(-1, 1), 0, 1);
        out.color = float4(color * light, fine);
        out.across = side * reach;
        out.front = 0;
        return out;
    }

    inline float2 shell_at(constant CityBurst &b, float t) {
        float s = t / max(b.path.z, 0.01), rise = 1 - (1 - s) * (1 - s);
        return float2(mix(b.place.x, b.path.x, s), mix(b.place.y, b.path.y, rise));
    }

    // 第 i 顆火花在 t 秒的位置（設計點）。
    inline float2 spark_at(constant CityBurst &b, int kind, float i, float n, float3 rnd, float t) {
        float seed = b.look.y, R = b.place.w, k = SPARK_DRAG[kind];
        float travel = (1 - exp(-k * t)), fall = SPARK_FALL[kind] * (t - travel / k);
        float z = 1 - 2 * (i + 0.5) / n, phi = i * 2.399963 + seed * TAU + rnd.y * 0.5, r = sqrt(max(0.0, 1 - z * z));
        // 球面再轉一個隨機的傾角，花就不會每朵都同一個方向對稱。
        float3 dir = float3(r * cos(phi), r * sin(phi), z);
        float tilt = seed * 9.7; dir.yz = float2(cos(tilt) * dir.y - sin(tilt) * dir.z, sin(tilt) * dir.y + cos(tilt) * dir.z);
        float2 v = dir.xy;
        float2 origin = b.place.xy;
        switch (kind) {
        case KIND_PEONY: v *= fmod(i, 4.0) == 3.0 ? 0.40 : 0.93 + 0.07 * rnd.x; break;
        case KIND_WILLOW: v = v * (0.55 + 0.45 * rnd.x) + float2(0, -0.16); break;
        case KIND_RING: {
            if (fmod(i, 5.0) == 4.0) { v *= 0.34; break; }
            float a = i / n * TAU, s = sin(seed * 21.0) * 0.6, c = sqrt(1 - s * s);
            float2 e = float2(cos(a), sin(a) * (0.34 + 0.3 * fract(seed * 7.3))) * (0.98 + 0.03 * rnd.x);
            v = float2(c * e.x - s * e.y, s * e.x + c * e.y);
            break;
        }
        case KIND_PALM: {
            float arms = 11, arm = fmod(i, arms), a = (arm + 0.35 * hash11(arm + seed * 50)) / arms * TAU + seed * 5;
            float reach = 0.78 + 0.22 * hash11(arm * 3.1 + seed * 90);
            a += (rnd.y - 0.5) * 0.10;
            v = float2(cos(a), sin(a)) * reach * (0.62 + 0.38 * sqrt(rnd.x)) + float2(0, -0.12);
            break;
        }
        case KIND_CROSSETTE: {
            float child = fmod(i, 4.0), parent = floor(i / 4.0), m = max(1.0, floor(n / 4.0));
            float a = parent * 2.399963 + seed * TAU, q = sqrt((parent + 0.7) / m);
            v = float2(cos(a), sin(a)) * q * 0.80;
            float split = b.look.w * 0.20, later = max(0.0, t - split);
            float c = child * PI * 0.5 + hash11(parent + seed * 31) * PI;
            origin += float2(cos(c), sin(c)) * R * 0.30 * (1 - exp(-5.5 * later));
            break;
        }
        case KIND_CHRYSANTHEMUM: v *= 0.86 + 0.14 * rnd.x; break;
        case KIND_JET: {
            float side = fmod(i, 2.0) * 2 - 1, tier = floor(rnd.x * 4.0), a = mix(0.10, 0.95, rnd.y);
            origin += float2(side * 5.0, -(36 + tier * 6.0 + 5.0 * fract(rnd.x * 7.0)));
            v = float2(side * cos(a), -sin(a) * 0.8) * (0.45 + 0.55 * rnd.z);
            break;
        }
        case KIND_CRACKLE: v *= 0.35 + 0.65 * rnd.x; break;
        default: break;
        }
        return origin + v * R * travel + float2(0, fall);
    }

    vertex SparkOut city_spark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityBurst &b [[buffer(0)]],
                                      constant CityView &view [[buffer(1)]]) {
        int kind = int(b.look.x);
        float i = float(iid), n = max(1.0, b.first.w), points = b.second.w, step = float(vid / 2) / max(1.0, points - 1);
        float3 rnd = hash31(i * 1.37 + b.look.y * 311.0 + 3.1);
        float age = b.place.z, life = b.look.w, p = saturate(age / life);
        float2 at, ahead;
        float light, width = SPARK_WIDTH[kind];
        float3 color;
        if (kind == KIND_SHELL) {
            // 第 0 條是主光跡，其餘是沿路掉落的餘燼。
            float spent = max(0.0, b.path.w), fade = b.path.w >= 0 ? exp(-spent / 0.14) : 1.0, s = age / max(b.path.z, 0.01);
            fade *= smoothstep(0.0, 0.16, s) * (1 - smoothstep(1.0, 1.4, s));
            if (iid == 0) {
                float t = max(0.0, age - step * SPARK_TRAIL[kind]);
                at = shell_at(b, t); ahead = shell_at(b, t + 0.02);
                light = fade * 0.95 * pow(1 - step, 1.6);
                width *= 1 - 0.45 * step;
            } else {
                float back = (i - rnd.x) * 0.035, born = max(0.0, age - back), t = max(0.0, back + spent - step * 0.05);
                float2 drift = float2((rnd.y - 0.5) * 7 * t, 11 * t * t);
                at = shell_at(b, born) + drift; ahead = at + float2(0, 1);
                light = fade * 0.5 * rnd.z * (1 - back / 0.5) * (1 - step);
                width *= 0.7;
            }
            color = mix(b.first.rgb, view.warm.rgb, 0.5);
        } else {
            float trail = SPARK_TRAIL[kind] * (0.75 + 0.5 * rnd.z);
            float t = max(0.0, age - step * trail);
            at = spark_at(b, kind, i, n, rnd, t);
            ahead = spark_at(b, kind, i, n, rnd, t + 0.012);
            // 每顆火花的壽命略有不同，花是一點一點熄滅的。
            float q = saturate(p / (0.72 + 0.28 * rnd.x));
            light = pow(1 - q, kind == KIND_WILLOW ? 0.8 : 0.85) * pow(1 - step, kind == KIND_WILLOW ? 1.0 : kind == KIND_RING ? 4.5 : 2.1);
            // 球殼投影後中心的光跡最密：壓暗中心，花才是空心的球而不是一塊亮餅。
            if (kind == KIND_PEONY || kind == KIND_CHRYSANTHEMUM || kind == KIND_WILLOW || kind == KIND_PALM) {
                float reach = b.place.w * (1 - exp(-SPARK_DRAG[kind] * age)) * (kind == KIND_PEONY && fmod(i, 4.0) == 3.0 ? 0.4 : 1.0);
                light *= mix(kind == KIND_WILLOW ? 0.45 : 0.14, 1.0, smoothstep(0.10, 0.85, distance(at, b.place.xy) / max(reach, 0.5)));
            }
            // 尾聲閃爍：每顆各自的節奏，合起來是細碎的星火而不是整朵一起閃。
            float strobe = hash21(float2(i, floor(age * 22.0 + rnd.y * 7.0)));
            float late = smoothstep(0.48, 0.75, p) * (kind == KIND_WILLOW || kind == KIND_JET ? 0.55 : 0.9);
            light *= mix(1.0, strobe > 0.55 ? 1.9 : 0.12, late);
            if (kind == KIND_CRACKLE) light = (strobe > 0.5 ? 2.4 : 0.1) * (1 - p) * (1 - step);
            light *= 1 + (kind == KIND_JET ? 0.0 : 1.3) * exp(-age / 0.10);
            bool inner = (kind == KIND_PEONY && fmod(i, 4.0) == 3.0) || (kind == KIND_RING && fmod(i, 5.0) == 4.0)
                || (kind == KIND_CROSSETTE && age > life * 0.20);
            // 金屬鹽的顏色再推純一點，淺色桌布上才有對比。
            color = pow(inner ? b.second.rgb : b.first.rgb, 1.3);
            color = mix(color, float3(1), 0.7 * saturate(0.42 - luma(color)));
            // 頭幾格是熾熱的，接著是金屬鹽的顏色，最後往暗的餘燼退。
            color = mix(color, mix(color, float3(1), 0.32), exp(-age / 0.13));
            if (kind == KIND_WILLOW || kind == KIND_PALM) color = mix(color, color * float3(1.0, 0.72, 0.5), smoothstep(0.3, 1.0, p + 0.3 * step));
            light *= 1.05 + 0.60 * b.look.z;
            if (kind == KIND_CROSSETTE && t < life * 0.20) light *= 0.45;
        }
        return spark_ribbon(at, ahead, color, light, width, vid, view);
    }

    fragment float4 city_spark_fragment(SparkOut in [[stage_in]]) {
        float d = in.across / in.color.a;
        float3 c = in.color.rgb * exp(-0.5 * d * d);
        return float4(c, 0);
    }
    """
}
