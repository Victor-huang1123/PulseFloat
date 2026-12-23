/// 示波器的 MSL（自動接在 `GPUShaders.common` 後面）：共用結構與磁場、電子束的座標與亮度；磷光與玻璃在 `ScopeScreenShaders`。
enum ScopeShaders {
    static let source = GPUShader(beam + ScopeScreenShaders.text)

    private static let beam = """
    // 與 Swift 的 ScopeTheme.Uniforms 逐位元相同；長度單位除了註明都是 px。
    struct ScopeUniforms {
        float4 view;      // 寬、高、每 pt 像素數、U（半個高度，線框與磁場的長度單位）
        float4 trace;     // 半寬、每單位聲音的高度、亮度、光點半徑
        float4 sweep;     // 起點樣本、樣本數、顫抖的相位、張力
        float4 knot;      // XY 圖形中心 x、y、大小（U）、亮度
        float4 embed;     // 有波形的程度、轉角
        float4 coil;      // 彎曲、粗細、張開進度、取代波形的程度
        float4 turn;      // 自轉、傾斜、側傾、過曝
        float4 ring;      // 環的半徑（U）、線圈半徑（U）、繞幾匝、環繞幾圈
        float4 bundle;    // 絲數、散開的高度、相位、波形的上限高度
        float4 ripple[2]; // 磁場擾動：中心 x、經過秒數、幅度、亂數
        float4 count;     // 波形點數、圖形點數、頻段標記數、細節（0 縮圖、1 低、2 中、3 高）
        float4 decay;     // 快、慢磷光這一幀剩下的比例、慢磷光的亮度、1 表示靜止
        float4 fastA, slowA, fastB, slowB; // 波形與 XY 圖形的兩種磷光
        float4 harmonic[5]; // 聲音的諧波：中央聲道、左右差的複數振幅
        float4 glass;     // 玻璃底色、不透明度
    };

    // 大鼓的磁場把影像推歪：由敲擊點往外的波，第一幀就看得到。
    inline float2 magnet(float2 p, constant ScopeUniforms &u) {
        float2 shift = 0;
        for (int i = 0; i < 2; i++) {
            float4 r = u.ripple[i];
            if (r.z <= 0.01) continue;
            float2 d = (p - float2(r.x, u.view.y * 0.5)) / u.view.w;
            float far = length(d);
            float swing = sin(far * 3.4 - r.y * 30.0 + 1.9) * exp(-far * 0.55) * smoothstep(0.0, 0.5, far);
            float2 dir = d / max(far, 1e-3);
            shift += (dir * 0.8 + float2(-dir.y, dir.x) * (r.w > 0.5 ? 0.6 : -0.6)) * swing * r.z;
        }
        return shift;
    }
    constant float SCOPE_BULGE = 0.012;
    // 管面的弧度：中央略微放大。q 是相對畫面中心的平面座標。
    inline float2 bulge(float2 q, float unit) { return q * (1.0 - SCOPE_BULGE * dot(q, q) / (unit * unit)); }
    inline float2 flatten(float2 q, float unit) { return q * (1.0 + SCOPE_BULGE * dot(q, q) / (unit * unit)); }

    // Catmull-Rom：很陡的地方也是平滑的曲線，不是折線。
    inline float3 soundAt(const device float4 *wave, float t) {
        t = clamp(t, 0.0, 2046.99);
        int i = int(t);
        float f = t - i;
        float3 a = wave[max(i - 1, 0)].xyz, b = wave[i].xyz, c = wave[i + 1].xyz, d = wave[min(i + 2, 2047)].xyz;
        return b + 0.5 * f * (c - a + f * (2 * a - 5 * b + 4 * c - d + f * (3 * (b - c) + d - a)));
    }
    inline float2x2 turned(float a) { float s = sin(a), c = cos(a); return float2x2(c, s, -s, c); }

    // 每點輸出：xy 位置、z 亮度倍率、w 色相（0 波形的磷光、1 圖形的磷光）；線框越遠越偏向 1，也越失焦。
    kernel void scope_points(uint id [[thread_position_in_grid]], constant ScopeUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                             const device float4 *wave [[buffer(2)]], const device float4 *bands [[buffer(3)]], device float4 *out [[buffer(4)]]) {
        float U = u.view.w;
        uint count = uint(u.count.x);
        float2 p;
        float bright = 1, hue = 1;
        if (id < count) {
            float s = float(id) / float(count - 1);
            float3 sound = soundAt(wave, u.sweep.x + s * u.sweep.y);
            float tension = u.sweep.w;
            // 波形：掃過整個寬度，經過 XY 圖形時收小，讓圖形站在線上。
            float x = (s * 2 - 1) * u.trace.x * (1 - 0.60 * tension * (2 - tension));
            float gap = (x + u.view.x * 0.5 - u.knot.x) / (0.62 * U);
            float swing = sound.x * u.trace.y * (1 - 0.84 * tension) * (1 - 0.74 * exp(-gap * gap * gap * gap) * (1 - tension) * saturate(u.knot.w));
            float y = u.bundle.w * tanh(swing / u.bundle.w);
            y += tension * tension * U * 0.022 * sin(s * 61 + u.sweep.z) * sin(s * 23 - u.sweep.z * 1.7);
            p = float2(x, y);
            bright = smoothstep(0.0, 0.05, s) * (1 - smoothstep(0.95, 1.0, s));
            bright *= 1 + 1.7 * tension;
            hue = 0.35 * smoothstep(0.3, 1.0, s) * (1 - tension);

            if (u.coil.w > 0) {
                // 線框：同一條線捲成彈簧，再彎成閉合的環；b = 0、r = 0 時就是一條直線。
                float b = u.coil.x, side = s * 2 - 1;
                float open = smoothstep(0.0, 0.30, u.coil.z * 1.30 - abs(side));
                // 頻段之間要內插，否則線圈上會有缺口。
                float place = abs(side) * 45.99;
                uint low = uint(place);
                float tone = mix(bands[low / 4][low % 4], bands[(low + 1) / 4][(low + 1) % 4], smoothstep(0.0, 1.0, place - low));
                float girth = u.ring.y * u.coil.y * open * (0.86 + 0.40 * tone + 0.30 * tanh(soundAt(wave, s * 2046).z * u.trace.y / U));
                for (int k = 0; k < 6; k++) {
                    float4 hit = audio.kicks[k];
                    if (hit.y <= 0 || hit.x > 0.8) continue;
                    float d = (abs(side) - hit.x * 1.5) / 0.13;
                    girth *= 1 + 0.38 * hit.y * exp(-d * d - hit.x * 2.0);
                }
                float total = TAU * u.ring.w * b;
                float span = mix(2 * u.trace.x / U, TAU * u.ring.w * u.ring.x, b);
                float a = (s - 0.5) * total;
                float radius = total > 0.02 ? span / total : 0;
                float3 centre = total > 0.02 ? float3(sin(a), 0, 1 - cos(a)) * radius : float3((s - 0.5) * span, 0, 0);
                centre.z -= total > 0.02 ? radius * (1 - sin(total * 0.5) / (total * 0.5)) : 0.0;
                float wind = TAU * u.ring.z * s + u.turn.x * 5.0;
                float3 q = centre + girth * (cos(wind) * float3(-sin(a), 0, cos(a)) + sin(wind) * float3(0, 1, 0));
                q.xz = turned(u.turn.x * b) * q.xz;
                q.yz = turned(u.turn.y) * q.yz;
                q.xy = turned(u.turn.z) * q.xy;
                float lens = 7.5 / (7.5 + q.z);
                float2 solid = (q.xy * lens - float2(0, 0.52 * u.turn.y)) * U;
                float depth = saturate(0.5 - q.z / (2 * (u.ring.x + u.ring.y)));
                p = mix(p, solid, u.coil.w);
                float shade = mix(0.30, 0.98, depth * depth) + 1.1 * u.turn.w;
                bright = mix(bright * (1 + 1.5 * u.turn.w), shade, u.coil.w);
                hue = mix(hue, 1 - smoothstep(0.15, 0.80, depth), u.coil.w);
            }
        } else {
            // XY 圖形：x 是聲音、y 是四分之一個週期之後、z 是半個週期之後，左右差推開水平方向；慢慢轉動，看得出是立體的結。
            float s = float(id - count) / float(uint(u.count.y) - 1), angle = s * TAU;
            float3 q = 0;
            for (int h = 0; h < 5; h++) {
                float4 tone = u.harmonic[h];
                float at = angle * float(h + 1), quarter = 0.5 * PI * float(h + 1);
                float2 wide = tone.xy + tone.zw * 0.8;
                q += float3(wide.x * cos(at) - wide.y * sin(at), tone.x * cos(at + quarter) - tone.y * sin(at + quarter),
                            0.7 * (tone.x * cos(at + 2 * quarter) - tone.y * sin(at + 2 * quarter)) + 0.5 * tone.z * sin(at));
            }
            // 尖的波形也留在刻度內。
            q *= u.knot.z * u.embed.x / (1 + 0.16 * dot(q, q));
            q.xz = turned(u.embed.y) * q.xz;
            q.yz = turned(0.35) * q.yz;
            // 沒有聲音時停在一個 3:2 的李沙育圖形。
            q += float3(1.25 * sin(angle * 2), sin(angle * 3), 0.5 * cos(angle)) * 0.36 * (1 - u.sweep.w) * (1 - u.embed.x);
            float lens = 4.0 / (4.0 + q.z);
            p = q.xy * lens * U + u.knot.xy - u.view.xy * 0.5;
            bright = 0.95 - 0.55 * clamp(q.z, -0.9, 0.9);
        }
        p = bulge(p, U) + u.view.xy * 0.5;
        out[id] = float4(p + magnet(p, u), bright, hue);
    }

    // MARK: 電子束
    struct BeamOut {
        float4 position [[position]];
        float2 at;                 // 沿線段、垂直線段（以光點半徑為單位）
        float reach [[flat]];      // 線段長度（同上）
        float2 energy [[flat]];
    };
    vertex BeamOut scope_beam_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant ScopeUniforms &u [[buffer(0)]],
                                     const device float4 *points [[buffer(1)]]) {
        uint main = uint(u.count.x) - 1, segments = main + uint(u.count.y);
        uint strand = id / segments, index = id % segments;
        bool isMain = index < main;
        BeamOut out;
        out.position = float4(-2, -2, 0, 1);
        out.at = 0; out.reach = 0; out.energy = 0;
        // 兩條線之間沒有線段；細絲只有波形有。
        if (index == main || (!isMain && strand > 0)) return out;
        float4 a = points[index], b = points[index + 1];
        float share = 1;
        if (u.bundle.x > 1 && isMain) {
            // 小鼓：光束散成一束細絲，在幾個節點仍然收在一起，像撥動的弦。
            float lane = strand == 0 ? 0 : (float((strand + 1) / 2) * (strand % 2 == 0 ? 1 : -1)) / ((u.bundle.x - 1) * 0.5);
            float s = float(index) / float(main);
            float2 node = float2(sin((s * 3.5 + u.bundle.z) * PI), sin(((s + 1.0 / float(main)) * 3.5 + u.bundle.z) * PI));
            a.y += lane * u.bundle.y * node.x;
            b.y += lane * u.bundle.y * node.y;
            share = strand == 0 ? 1 : mix(0.42, 0.14, u.coil.w);
        }
        float hue = 0.5 * (a.w + b.w);
        float sigma = u.trace.w * (isMain ? mix(0.95, 1.20, hue * u.coil.w) : 1.0);
        float2 along = b.xy - a.xy;
        float length_ = max(length(along), 1e-4);
        along /= length_;
        float reach = max(length_, 0.05 * sigma);
        const float pad = 3.0;
        float2 corner = float2(vid & 1, vid >> 1);
        out.at = float2(mix(-pad, reach / sigma + pad, corner.x), mix(-pad, pad, corner.y));
        out.reach = reach / sigma;
        float2 p = a.xy + (along * out.at.x + float2(-along.y, along.x) * out.at.y) * sigma;
        out.position = float4(p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        // 能量守恆：走得越快每個像素越暗。完全照物理時陡的地方看不見，所以只取一部分。
        float slow = isMain ? 2 * u.trace.x / float(main) : 0.011 * u.view.w;
        float rate = isMain ? mix(0.42, 0.80, u.coil.w) : 0.55;
        if (isMain) slow = mix(slow, 0.030 * u.view.w, u.coil.w);
        float energy = 0.5 * (a.z + b.z) * share * pow(slow / max(slow * 0.35, length_), 1 - rate) * length_ / reach;
        energy *= isMain ? u.trace.z : u.knot.w;
        out.energy = energy * float2(1 - hue, hue);
        return out;
    }
    inline float erf_(float x) {
        float s = sign(x), a = abs(x);
        x = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
        x *= x;
        return s - s / (x * x);
    }
    // 高斯光點沿線段等速移動的精確積分：接頭處剛好相加成連續的線，轉折處自然變亮。
    fragment float2 scope_beam(BeamOut in [[stage_in]]) {
        float along = 0.5 * (erf_(in.at.x * 0.70710678) - erf_((in.at.x - in.reach) * 0.70710678));
        return in.energy * max(0.0, along) * exp(-0.5 * in.at.y * in.at.y);
    }
    """
}
