/// 地平線上的線框山脈：三層低多邊形的稜線，高度是頻譜（前面是現在，後面是剛才）。
enum OutrunRidgeShaders {
    static let text = """
    constant int outrunColumns = 72;
    constant int outrunRows = 4;
    struct OutrunRidgeOut {
        float4 position [[position]];
        float3 edge;
        float4 look [[flat]];    // 受光、前後層、x、這一格的頻段
        float2 at;               // 天空座標
        float ridge;             // 1 在稜線上
    };

    // 第 row 排（0 是稜線）第 column 個頂點的天空座標。
    inline float2 outrun_peak(int column, int row, int range, device const float *bands, constant OutrunScene &S) {
        float span = S.frame.x + 0.5, seed = float(range) * 31.0;
        float n = hash21(float2(column + 3, row * 7 + 1) + seed), m = hash21(float2(column + 11, row * 5 + 2) + seed);
        float x = (float(column) + 0.5 * float(row & 1) + 0.7 * (n - 0.5)) / float(outrunColumns - 1);
        float band = bands[range * outrunColumns + clamp(column, 0, outrunColumns - 1)];
        // 沒有音樂時的山形：兩個尺度的起伏，往夕陽的方向低下去。
        float wave = 0.5 + 0.5 * sin(x * 17.0 + seed * 1.7) * sin(x * 7.3 + seed);
        float valley = 0.45 + 0.55 * smoothstep(0.05, 0.36, abs(x - 0.5));
        float still = (0.022 + 0.048 * wave * valley + 0.036 * m * valley) * (1.0 + 0.40 * float(range));
        float loud = pow(band, 1.3) * (0.165 + 0.022 * float(range)) * (0.66 + 0.55 * m) * (0.70 + 0.30 * smoothstep(0.02, 0.20, abs(x - 0.53)));
        // 爆點裡山脈跟著迴圈一起跳：大鼓由夕陽往兩側把稜線頂起來。
        float height = (still + loud * (1 + S.drop.z * (0.15 + 0.55 * S.body.w))) * (1 - 0.35 * S.mood.x);
        float fall = row == 0 ? 1.0 : row == 1 ? 0.62 + 0.18 * (m - 0.5) : row == 2 ? 0.27 + 0.12 * (m - 0.5) : 0.0;
        return float2((x - 0.5) * span + (0.5 - 0.53) * S.frame.x, height * fall - 0.004);
    }

    vertex OutrunRidgeOut outrun_ridge_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OutrunScene &S [[buffer(0)]],
                                              device const float *bands [[buffer(1)]], constant float4 &P [[buffer(2)]]) {
        int range = 2 - int(instance), cell = int(id) / 6, corner = int(id) % 6;
        int column = cell % (outrunColumns - 1), row = cell / (outrunColumns - 1);
        bool flip = ((column + row) & 1) == 1, second = corner >= 3;
        const int2 a[2] = { int2(0, 0), int2(1, 1) };
        int2 k0 = flip ? (second ? int2(1, 0) : int2(0, 0)) : (second ? a[1] : a[0]);
        int2 k1 = flip ? (second ? int2(1, 1) : int2(1, 0)) : (second ? int2(0, 1) : int2(1, 0));
        int2 k2 = flip ? int2(0, 1) : (second ? int2(0, 0) : int2(1, 1));
        float2 p0 = outrun_peak(column + k0.x, row + k0.y, range, bands, S), p1 = outrun_peak(column + k1.x, row + k1.y, range, bands, S);
        float2 p2 = outrun_peak(column + k2.x, row + k2.y, range, bands, S);
        int pick = corner % 3, line = row + (pick == 0 ? k0.y : pick == 1 ? k1.y : k2.y);
        float2 s = pick == 0 ? p0 : pick == 1 ? p1 : p2;
        // 每一面的斜率決定它朝著夕陽還是背光。
        float2 mid = (p0 + p1 + p2) / 3;
        float lean = dot(normalize(float2(p1.y - p0.y + p2.y - p0.y, 0.03)), normalize(float2(S.sun.x - mid.x, 0.25)));
        OutrunRidgeOut out;
        if (P.x > 0.5) {
            float2 uv = outrun_mirror_uv(s);
            out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0.5, 1);
        } else {
            float3 d = float3(s / outrunLens, 1);
            float4 c = outrun_clip(float3(dot(d, S.right.xyz), dot(d, S.up.xyz), dot(d, S.forward.xyz)), S, outrun_size(S));
            out.position = float4(c.xy, (0.9990 + 0.0003 * float(range)) * c.w, c.w);
        }
        out.edge = float3(pick == 0, pick == 1, pick == 2);
        out.look = float4(0.5 + 0.5 * lean + 0.25 * (hash21(float2(cell, second)) - 0.5), float(range), mid.x, bands[range * outrunColumns + column]);
        out.at = s;
        out.ridge = line == 0 ? 1.0 : 0.0;
        return out;
    }

    fragment float4 outrun_ridge_fragment(OutrunRidgeOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]]) {
        float depth = in.look.y, sun = exp(-abs(in.look.z) * 1.3);
        float3 w = fwidth(in.edge), e = smoothstep(float3(0), w * 1.15, in.edge);
        float wire = 1 - min(e.x, min(e.y, e.z));
        float crest = smoothstep(fwidth(in.ridge) * 2.0, 0.0, 1 - in.ridge);
        float3 body = mix(S.color[0].rgb * 0.30, S.color[1].rgb * 0.34, saturate(in.look.x) * 0.8) + S.color[4].rgb * 0.05 * sun * saturate(in.look.x);
        // 越遠的層越融進黃昏的空氣，山腳也有一層霧。
        float3 air = S.color[2].rgb * 0.34 * (0.35 + 0.65 * sun) * (1 - 0.7 * S.mood.x);
        body = mix(body, air, 0.20 + 0.26 * depth);
        body = mix(body, air, 0.6 * exp(-max(in.at.y, 0.0) / 0.022));
        float quiet = (1 - 0.6 * S.mood.x) * (1 - S.drop.z * (0.25 - 1.1 * S.body.w)), level = in.look.w;
        float3 c = body + S.color[5].rgb * wire * (0.06 + 0.40 * level) * quiet / (1 + 1.4 * depth);
        c = mix(c, S.color[6].rgb * (0.62 + 1.7 * level) * quiet / (1 + 1.2 * depth), crest * (0.95 - 0.2 * depth));
        if (P.x > 0.5) { return float4(c, 1); }
        float a = 0.95 * outrun_mask(in.position.xy, S);
        return float4(c * a, a);
    }
    """
}
