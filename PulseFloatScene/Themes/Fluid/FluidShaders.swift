/// 流體極光的 MSL（compute 模擬＋fragment 著色）。`GPUShaders.common` 會自動接在前面。
///
/// 座標：p 以畫面高為 1、y 向下、原點左上，x 為 0…寬高比；速度單位是「畫面高／秒」。
/// 染料貼圖四個通道：x 濃度、y 濃度 × 配色位置（0 低頻色…1 高頻色）、z 熱度（鼓點剛滴下的亮芯，很快冷卻）、w 簾幕（極光下緣的光源）。
/// 存「配色位置」而不是 RGB：兩股墨混在一起時永遠落在配色的漸層上，不會變成泥色，換配色也立即生效。
enum FluidShaders {
    static let source = GPUShader("""
    struct FluidUniforms {
        float4 grid;     // 速度格寬、高，染料格寬、高
        float4 space;    // 寬高比、步長（秒）、音訊時鐘（秒）、live（1 模擬…0 靜態極光）
        float4 bands;    // bass、mid、treble、energy
        float4 flow;     // 平衡、立體聲寬度、動態強度、保留
        float4 emitter;  // 中心 x、半寬、基準 y、墨滴數
        float4 light;    // 尚未模擬的餘數（秒）、細節等級 0…2、保留 ×2
        float4 tint;     // 配色裡最飽和的顏色（近白色的墨用它當邊緣的深色）
        float4 color[3];
        float4 ripple[4]; // 沿光簾下緣傳開的波：x 中心、y 半徑、z 強度
    };
    struct FluidDrop {
        float4 place;    // x、y、半徑、這一步的強度 0…1
        float4 ink;      // 配色位置、低頻成分、種子、壽命進度 0…1
    };
    constant int EMITTER_COLUMNS = 96;

    // fast math 會把 isfinite 最佳化掉，所以直接看位元。
    inline float4 finite4(float4 v) { return select(v, float4(0), (as_type<uint4>(v) & 0x7F800000u) == 0x7F800000u); }
    inline float2 finite2(float2 v) { return select(v, float2(0), (as_type<uint2>(v) & 0x7F800000u) == 0x7F800000u); }

    inline float2 toUV(float2 p, constant FluidUniforms &u) { return p / float2(u.space.x, 1); }

    // 離視窗邊緣的柔和遮罩：0 在邊緣、1 在內部。左右淡得比上下長，水流貼著邊緣走也看不出直線。
    inline float edgeMask(float2 p, float aspect, float inner) {
        float2 d = 0.5 * float2(aspect, 1) - abs(p - 0.5 * float2(aspect, 1));
        float2 m = smoothstep(float2(0.012), float2(min(inner * 1.7, 0.45 * aspect), inner), d);
        return m.x * m.y;
    }
    inline float erf_(float x) { float q = x * x, a = 0.147 * q; return sign(x) * sqrt(max(0.0, 1.0 - exp(-q * (1.27324 + a) / (1.0 + a)))); }
    // 高斯線在 a…b 之間的平均值：這一步裡流過發射線的水都要沾到墨，否則快速的水流會留下一格一格的橫紋。
    inline float sweptLine(float a, float b, float width) {
        float span = b - a;
        if (abs(span) < width * 0.2) return exp(-pow((a + b) * 0.5 / width, 2.0));
        return (erf_(b / width) - erf_(a / width)) * width * 0.886227 / span;
    }

    // Catmull-Rom 內插（9 次雙線性取樣），再夾在最近四格的範圍內：保留細絲又不產生過衝。
    inline float4 sampleCubic(texture2d<float> tex, float2 uv, float2 size, bool limited) {
        float2 pos = uv * size, c = floor(pos - 0.5) + 0.5, f = pos - c;
        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
        float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
        float2 w3 = f * f * (-0.5 + 0.5 * f);
        float2 w12 = w1 + w2;
        float2 t0 = (c - 1.0) / size, t12 = (c + w2 / w12) / size, t3 = (c + 2.0) / size;
        float4 v = tex.sample(linearClamp, float2(t0.x, t0.y)) * w0.x * w0.y + tex.sample(linearClamp, float2(t12.x, t0.y)) * w12.x * w0.y
                 + tex.sample(linearClamp, float2(t3.x, t0.y)) * w3.x * w0.y + tex.sample(linearClamp, float2(t0.x, t12.y)) * w0.x * w12.y
                 + tex.sample(linearClamp, float2(t12.x, t12.y)) * w12.x * w12.y + tex.sample(linearClamp, float2(t3.x, t12.y)) * w3.x * w12.y
                 + tex.sample(linearClamp, float2(t0.x, t3.y)) * w0.x * w3.y + tex.sample(linearClamp, float2(t12.x, t3.y)) * w12.x * w3.y
                 + tex.sample(linearClamp, float2(t3.x, t3.y)) * w3.x * w3.y;
        if (!limited) return v;
        constexpr sampler nearestClamp(filter::nearest, address::clamp_to_edge);
        float4 a = tex.sample(nearestClamp, c / size), b = tex.sample(nearestClamp, (c + float2(1, 0)) / size);
        float4 d = tex.sample(nearestClamp, (c + float2(0, 1)) / size), e = tex.sample(nearestClamp, (c + 1.0) / size);
        return min(max(v, min(min(a, b), min(d, e))), max(max(a, b), max(d, e)));
    }
    // B-spline 內插（4 次雙線性取樣）：平滑，用來求法線。
    inline float4 sampleSmooth(texture2d<float> tex, float2 uv, float2 size) {
        float2 pos = uv * size - 0.5, i = floor(pos), f = pos - i;
        float2 f2 = f * f, f3 = f2 * f;
        float2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0, w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
        float2 w3 = f3 / 6.0, w2 = 1.0 - w0 - w1 - w3;
        float2 g0 = w0 + w1, g1 = w2 + w3;
        float2 h0 = (i - 0.5 + w1 / g0) / size, h1 = (i + 1.5 + w3 / g1) / size;
        return (tex.sample(linearClamp, float2(h0.x, h0.y)) * g0.x + tex.sample(linearClamp, float2(h1.x, h0.y)) * g1.x) * g0.y
             + (tex.sample(linearClamp, float2(h0.x, h1.y)) * g0.x + tex.sample(linearClamp, float2(h1.x, h1.y)) * g1.x) * g1.y;
    }

    // MARK: 發射曲線：頻譜沿著一條慢慢起伏的弧線送出染料與上升力
    // 鼓點落下後，波峰從落點往兩側跑過光簾的下緣。
    inline float rippleCrest(float x, constant FluidUniforms &u) {
        float crest = 0;
        for (int i = 0; i < 4; i++) {
            float d = (x - u.ripple[i].x) / 0.13, r = u.ripple[i].y / 0.13;
            // 左右兩個波峰相加再正規化：剛落下時重疊成一個，中央不會有尖角。
            crest += u.ripple[i].z * (exp(-(d - r) * (d - r)) + exp(-(d + r) * (d + r))) / (1.0 + exp(-4.0 * r * r));
        }
        return crest;
    }
    // 頻譜欄位的二次 B-spline 內插：斜率連續，光絲不會有折角。
    inline float columnLevel(float s, constant float *columns) {
        float x = saturate(s) * float(EMITTER_COLUMNS - 1);
        int i = int(x + 0.5);
        float f = x + 0.5 - float(i);
        float level = columns[max(i - 1, 0)] * 0.5 * (1 - f) * (1 - f) + columns[i] * (0.5 + f * (1 - f)) + columns[min(i + 1, EMITTER_COLUMNS - 1)] * 0.5 * f * f;
        return level * smoothstep(-0.02, 0.22, s) * smoothstep(1.02, 0.74, s);
    }
    struct Emission { float level; float t; float dy; float stream; float strand; };
    inline float emitterCurve(float x, constant FluidUniforms &u) {
        float t = u.space.z;
        return u.emitter.z + 0.085 * sin(x * 2.1 + t * 0.31) + 0.045 * sin(x * 4.7 - t * 0.47 + 1.7) + 0.018 * sin(x * 10.3 + t * 0.9 + 4.0);
    }
    inline Emission emission(float2 p, constant FluidUniforms &u, constant float *columns) {
        Emission e;
        float s = (p.x - u.emitter.x) / (2 * u.emitter.y) + 0.5;
        e.t = saturate(s);
        e.level = columnLevel(s, columns);
        float crest = rippleCrest(p.x, u);
        e.level *= 1.0 + 0.9 * crest;
        e.dy = p.y - emitterCurve(p.x, u) + 0.055 * crest;
        // 一股一股的細流，慢慢左右漂移；各自的速度不同，剪切之後就捲成絲。
        float t = u.space.z;
        e.stream = smoothstep(0.25, 0.80, vnoise(float2(p.x * 7.0 - t * 0.22, t * 0.45)));
        float fine = vnoise(float2(p.x * 34.0 + t * 0.30, t * 0.7 + 40.0));
        float hair = vnoise(float2(p.x * 83.0 - t * 0.55, t * 0.9 + 9.0));
        e.strand = smoothstep(0.20, 0.90, fine * 0.62 + hair * 0.38);
        return e;
    }

    // MARK: 速度
    kernel void fluid_advect_velocity(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                      constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        float2 p = (float2(id) + 0.5) / u.grid.y;
        float dt = u.space.y;
        float2 v = velocity.sample(linearClamp, toUV(p, u)).xy;
        v = velocity.sample(linearClamp, toUV(p - v * dt * 0.5, u)).xy;
        // 一半雙線性：留住大渦，讓格子大小的細碎抖動自己退掉，動作才會像絲綢。
        float2 from = toUV(p - v * dt, u);
        float2 r = mix(velocity.sample(linearClamp, from).xy, sampleCubic(velocity, from, u.grid.xy, true).xy, 0.55);
        out.write(float4(finite2(r), 0, 0), id);
    }

    kernel void fluid_curl(texture2d<float> velocity [[texture(0)]], device float *curl_ [[buffer(1)]],
                           constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy), i = int2(id);
        float r = velocity.read(uint2(min(i.x + 1, size.x - 1), i.y)).y, l = velocity.read(uint2(max(i.x - 1, 0), i.y)).y;
        float b = velocity.read(uint2(i.x, min(i.y + 1, size.y - 1))).x, t = velocity.read(uint2(i.x, max(i.y - 1, 0))).x;
        curl_[i.y * size.x + i.x] = ((r - l) - (b - t)) * 0.5 * u.grid.y;
    }

    // 渦度限制、浮力、頻譜的上升流、低頻的大渦流、鼓點噴流、左右平衡與阻尼。
    kernel void fluid_forces(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                             texture2d<float> dye [[texture(2)]], constant FluidUniforms &u [[buffer(0)]], device const float *curl_ [[buffer(1)]],
                             constant float *columns [[buffer(2)]], constant FluidDrop *drops [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy), i = int2(id);
        float2 p = (float2(id) + 0.5) / u.grid.y;
        float dt = u.space.y, t = u.space.z, live = u.space.w, amount = u.flow.z;
        float2 v = velocity.read(id).xy;
        float4 ink = dye.sample(linearClamp, toUV(p, u));

        int row = i.y * size.x;
        float c = curl_[row + i.x];
        float2 gradient = float2(abs(curl_[row + min(i.x + 1, size.x - 1)]) - abs(curl_[row + max(i.x - 1, 0)]),
                                 abs(curl_[min(i.y + 1, size.y - 1) * size.x + i.x]) - abs(curl_[max(i.y - 1, 0) * size.x + i.x]));
        float2 n = gradient / (length(gradient) + 0.5);
        float2 force = float2(n.y, -n.x) * clamp(c, -40.0, 40.0) * (0.009 + 0.008 * u.bands.y);

        // 熱而濃的墨往上浮。
        force.y -= (0.55 * ink.z + 0.10 * ink.x) * (0.6 + 0.4 * amount);

        Emission e = emission(p, u, columns);
        float lift = exp(-pow((e.dy + 0.03) / 0.075, 2.0));
        force.y -= lift * e.level * (0.20 + 1.5 * e.stream) * (1.6 + 1.2 * amount);
        force.x += lift * e.level * (vnoise(float2(p.x * 7.0, t * 0.6)) - 0.5) * 2.2;

        // 幾個會漂移的大渦（流函數的旋度，本身無散度），強度跟著低頻。
        float2 k1 = float2(2.3, 3.6), k2 = float2(4.1, 5.2);
        float a1 = p.x * k1.x + t * 0.23, b1 = p.y * k1.y - t * 0.11, a2 = p.x * k2.x - t * 0.31 + 2.0, b2 = p.y * k2.y + t * 0.19;
        float2 roll = float2(sin(a1) * cos(b1) * k1.y, -cos(a1) * sin(b1) * k1.x) * 0.24 + float2(sin(a2) * cos(b2) * k2.y, -cos(a2) * sin(b2) * k2.x) * 0.10;
        force += roll * (0.10 + 1.25 * u.bands.x) * (0.7 + 0.3 * amount);

        // 左右平衡整體推；立體聲寬度從中央往兩側拉開。
        float side = clamp((p.x - u.emitter.x) / max(0.2, u.emitter.y), -1.0, 1.0);
        force.x += u.flow.x * 0.9 + side * u.flow.y * 0.45 * u.bands.w;
        v += force * dt * live;

        int count = int(u.emitter.w), k = 0;
        while (k < count) {
            constant FluidDrop &drop = drops[k];
            float2 q = p - drop.place.xy;
            float r = length(q), radius = drop.place.z;
            if (r < radius * 4.0) {
                float2 dir = q / max(r, 1e-4);
                // 圓周上強弱不規則的指狀擾動：膨脹的墨殼會沿著它裂開、各自捲成小蘑菇。
                float fingers = 1.5 * (vnoise(dir * 1.35 + drop.ink.z * 61.0) - 0.45) + 0.95 * (vnoise(dir * 3.4 + drop.ink.z * 23.0) - 0.5);
                float ring = exp(-pow((r - radius * 0.85) / (radius * 0.45), 2.0));
                v += dir * ring * fingers * drop.place.w * mix(8.0, 21.0, drop.ink.y) * radius * amount;
                // 一股朝上（帶點隨機傾斜）的噴流，把中央捲成蘑菇頭。
                float lean = (fract(drop.ink.z * 9.7) - 0.5) * 2.6;
                v += float2(sin(lean), -cos(lean)) * exp(-pow(r / (radius * 0.62), 2.0)) * drop.place.w * mix(0.12, 1.05, drop.ink.y) * amount;
            }
            k += 1;
        }

        float damping = mix(5.0, 0.55, live) + (1.0 - edgeMask(p, u.space.x, 0.16)) * 5.0;
        v *= exp(-dt * damping);
        float speed = length(v);
        v *= min(1.0, 4.5 / max(speed, 1e-4));
        out.write(float4(finite2(v), 0, 0), id);
    }

    // MARK: 壓力（紅黑 SOR，保留上一步的解當起點）
    kernel void fluid_divergence(texture2d<float> velocity [[texture(0)]], device float *rhs [[buffer(1)]], constant FluidUniforms &u [[buffer(0)]],
                                 constant FluidDrop *drops [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy), i = int2(id);
        float h = 1.0 / u.grid.y;
        float r = velocity.read(uint2(min(i.x + 1, size.x - 1), i.y)).x, l = velocity.read(uint2(max(i.x - 1, 0), i.y)).x;
        float b = velocity.read(uint2(i.x, min(i.y + 1, size.y - 1))).y, t = velocity.read(uint2(i.x, max(i.y - 1, 0))).y;
        float divergence = ((r - l) + (b - t)) * 0.5 * u.grid.y;
        // 鼓點的膨脹：指定散度，投影之後就是向外推開的一圈。
        float2 p = (float2(id) + 0.5) * h;
        int count = int(u.emitter.w), k = 0;
        while (k < count) {
            float2 q = (p - drops[k].place.xy) / drops[k].place.z;
            divergence -= exp(-dot(q, q)) * drops[k].place.w * mix(16.0, 74.0, drops[k].ink.y) * (0.35 + 0.65 * u.flow.z);
            k += 1;
        }
        rhs[i.y * size.x + i.x] = divergence * h * h;
    }

    kernel void fluid_pressure(device float *pressure [[buffer(1)]], device const float *rhs [[buffer(2)]], constant FluidUniforms &u [[buffer(0)]],
                               constant uint &parity [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy);
        int2 i = int2(int(id.x) * 2 + int((id.y + parity) & 1u), int(id.y));
        if (i.x >= size.x) return;
        int at = i.y * size.x + i.x;
        // 邊界外壓力為 0：開放水域，膨脹的水可以流出畫面。
        float l = i.x > 0 ? pressure[at - 1] : 0.0, r = i.x < size.x - 1 ? pressure[at + 1] : 0.0;
        float t = i.y > 0 ? pressure[at - size.x] : 0.0, b = i.y < size.y - 1 ? pressure[at + size.x] : 0.0;
        float next = (l + r + t + b - rhs[at]) * 0.25;
        float value = mix(pressure[at], next, 1.72);
        pressure[at] = (as_type<uint>(value) & 0x7F800000u) == 0x7F800000u ? 0.0 : value;
    }

    kernel void fluid_project(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                              device const float *pressure [[buffer(1)]], constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy), i = int2(id);
        int at = i.y * size.x + i.x;
        float l = i.x > 0 ? pressure[at - 1] : 0.0, r = i.x < size.x - 1 ? pressure[at + 1] : 0.0;
        float t = i.y > 0 ? pressure[at - size.x] : 0.0, b = i.y < size.y - 1 ? pressure[at + size.x] : 0.0;
        float2 v = velocity.read(id).xy - float2(r - l, b - t) * 0.5 * u.grid.y;
        out.write(float4(finite2(v), 0, 0), id);
    }

    // MARK: 染料
    kernel void fluid_advect_dye(texture2d<float> dye [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                 texture2d<float> velocity [[texture(2)]], constant FluidUniforms &u [[buffer(0)]],
                                 constant float *columns [[buffer(2)]], constant FluidDrop *drops [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        float2 uv = (float2(id) + 0.5) / u.grid.zw, p = uv * float2(u.space.x, 1);
        float dt = u.space.y, amount = u.flow.z;
        float2 v = velocity.sample(linearClamp, uv).xy;
        v = velocity.sample(linearClamp, toUV(p - v * dt * 0.5, u)).xy;
        float4 c = sampleCubic(dye, toUV(p - v * dt, u), u.grid.zw, true);

        // 越濃退得越快，長時間大聲也不會糊成一片。
        // 沉澱時退得慢：舊的墨留到靜態極光浮現，中間不會暗一下。
        float live = u.space.w;
        float keep = exp(-dt / mix(6.0, 1.45, live)) / (1.0 + dt * 0.8 * c.x * live);
        c.xy *= keep;
        c.z *= exp(-dt / mix(0.60, 0.30, live));
        c.w *= exp(-dt / mix(0.90, 0.17, live));

        float below = p.y - emitterCurve(p.x, u);
        if (abs(below) < 0.34) {
            Emission e = emission(p, u, columns);
            float2 from = p - v * dt;
            float before = e.dy + (from.y - emitterCurve(from.x, u)) - below;
            float line = sweptLine(e.dy, before, 0.011);
            // 下緣之上疊著一層層平行的細絲，被水流拉開之後就是絲綢的紋理。
            float silk = 0;
            for (int i = 0; i < 3; i++) {
                float d = mix(e.dy, before, (float(i) + 0.5) / 3.0);
                float sheet = d < 0 ? exp(d / 0.042) : exp(-pow(d / 0.008, 2.0));
                silk += sheet * smoothstep(0.42, 0.88, vnoise(float2(p.x * 2.4 + u.space.z * 0.13, d * 58.0 + u.space.z * 0.35)));
            }
            // 已經很濃的地方少加一點：留在渦裡的墨不會越積越實。
            float room = 1.0 / (1.0 + 0.9 * c.x * c.x);
            float ink = e.level * (line * (2.4 + 3.6 * e.strand) + silk * 1.9) * room * dt;
            c.x += ink;
            c.y += ink * e.t;
            c.z += e.level * e.level * (0.3 + 0.7 * e.strand) * line * 5.5 * dt;
            c.w += e.level * (0.35 + 0.85 * e.level) * (0.08 + 0.92 * e.strand * e.strand) * line * 30.0 * dt;
        }

        int count = int(u.emitter.w), k = 0;
        while (k < count) {
            constant FluidDrop &drop = drops[k];
            float2 q = p - drop.place.xy;
            float r = length(q), radius = drop.place.z;
            if (r < radius * 3.0) {
                float2 dir = q / max(r, 1e-4);
                // 頭兩步放下一圈厚薄不均的薄殼，之後只有水在推：殼被撐開、起皺、捲成蘑菇。小水珠則是實心的。
                float n = vnoise(dir * 1.8 + drop.ink.z * 40.0) * 0.8 + vnoise(q / radius * 2.5 + drop.ink.z * 17.0) * 0.4;
                float early = saturate(1.0 - drop.ink.w * 3.2);
                float shell = exp(-pow((r - radius * (0.92 + 0.16 * (n - 0.6))) / (radius * (0.07 + 0.09 * n)), 2.0)) * (0.10 + 1.7 * n * n) * 2.6 * early;
                float inner = vnoise(q / radius * 2.6 + drop.ink.z * 31.0);
                float veil = exp(-pow(r / (radius * 0.75), 2.0)) * inner * inner * 0.60;
                float bead = exp(-pow(r / (radius * 0.55), 2.0)) * drop.place.w;
                float add = mix(bead, (shell + veil * drop.place.w) * (0.6 + 0.4 * drop.ink.y), saturate(drop.ink.y * 4.0)) * (0.62 + 0.38 * amount);
                c.x += add * 0.80;
                c.y += add * 0.80 * drop.ink.x;
                c.z += add * 0.80 * (0.5 + 0.5 * amount);
            }
            k += 1;
        }
        float mask = edgeMask(p, u.space.x, 0.20);
        c *= exp(-dt * 7.0 * (1.0 - mask));
        c = min(max(finite4(c), 0.0), float4(6.0, 6.0, 4.0, 4.0));
        c.y = min(c.y, c.x);
        out.write(c, id);
    }

    // MARK: 靜態極光（尺寸的純函數，換尺寸時才算一次）
    // 一串正反相間的渦把水平的絲帶捲起來，與真正的流體是同一種形狀。
    inline float2 ribbonWarp(float2 q, float aspect) {
        int count = int(clamp(round(aspect * 2.0), 2.0, 12.0)), i = 0;
        while (i < count) {
            float3 h = hash31(float(i) * 3.7 + 5.0);
            float2 at = float2((float(i) + 0.3 + 0.4 * h.x) / float(count) * aspect, 0.56 + (h.y - 0.5) * 0.24);
            float radius = 0.15 + 0.10 * h.z;
            float2 d = q - at;
            float angle = (i % 2 == 0 ? 1.0 : -1.0) * (0.75 + 0.9 * h.y) * exp(-dot(d, d) / (radius * radius));
            float ca = cos(angle), sa = sin(angle);
            q = at + float2x2(ca, sa, -sa, ca) * d;
            i += 1;
        }
        return q + (float2(vnoise(q * 2.3 + 3.1), vnoise(q * 2.3 + 19.7)) - 0.5) * 0.14;
    }
    inline float ribbonOffset(float2 q, float fk) {
        return q.y - (0.66 - 0.075 * fk + 0.055 * sin(q.x * (2.0 + 0.35 * fk) + 0.8 + fk * 1.7) + 0.022 * sin(q.x * 5.1 + fk * 2.3));
    }
    kernel void fluid_ribbon(texture2d<float, access::write> out [[texture(0)]], constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        float aspect = u.space.x;
        float2 uv = (float2(id) + 0.5) / u.grid.zw, p = uv * float2(aspect, 1);
        float2 q = ribbonWarp(p, aspect), below = ribbonWarp(p + float2(0, 0.004), aspect);
        float4 c = 0;
        int k = 0;
        while (k < 4) {
            float fk = float(k);
            float d = ribbonOffset(q, fk);
            // 絲帶接近垂直的地方，同一欄會重複累積光簾；用斜率把它減回來。
            float flatness = saturate((ribbonOffset(below, fk) - d) / 0.004);
            // 下緣俐落、往上散開的一片絲。
            float sheet = d > 0 ? exp(-pow(d / 0.008, 2.0)) : exp(d / (0.050 + 0.02 * fk));
            float strand = 0.16 + 0.84 * smoothstep(0.30, 0.85, 0.6 * vnoise(float2(q.x * 2.2 + fk * 7.0, d * 48.0)) + 0.4 * vnoise(float2(q.x * 4.0 + fk * 3.0, d * 140.0)));
            float along = smoothstep(0.10, 0.70, vnoise(float2(q.x * 2.0 + fk * 13.0, 3.0 + fk)));
            float ink = sheet * strand * along * (0.95 - 0.17 * fk);
            c.x += ink;
            c.y += ink * saturate(q.x / aspect + (fk - 1.0) * 0.09);
            float hem = exp(-pow(d / 0.0065, 2.0)) * along;
            c.z += hem * (0.34 - 0.06 * fk);
            float hair = vnoise(float2(q.x * 34.0, fk)) * 0.62 + vnoise(float2(q.x * 83.0, fk + 9.0)) * 0.38;
            c.w += hem * smoothstep(0.20, 0.90, hair) * flatness * (3.0 - 0.6 * fk);
            k += 1;
        }
        c *= edgeMask(p, aspect, 0.26);
        c.y = min(c.y, c.x);
        out.write(finite4(c), id);
    }

    // 尺寸改變時把舊內容搬到新的格子，不會閃一下。
    kernel void fluid_resample(texture2d<float> source [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
        out.write(source.sample(linearClamp, (float2(id) + 0.5) / float2(out.get_width(), out.get_height())), id);
    }

    kernel void fluid_still(texture2d<float, access::write> out [[texture(1)]], uint2 id [[thread_position_in_grid]]) { out.write(float4(0), id); }
    kernel void fluid_clear(device float *buffer_ [[buffer(1)]], uint id [[thread_position_in_grid]]) { buffer_[id] = 0; }

    // 模擬與靜態極光的混合（只有甦醒與沉澱時需要）。
    kernel void fluid_settle(texture2d<float> dye [[texture(0)]], texture2d<float> ribbon [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                             constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        // 靜態極光比模擬早一點浮現，交接的中途才不會暗下去。
        out.write(ribbon.read(id) * smoothstep(0.0, 0.7, 1.0 - u.space.w) + dye.read(id) * smoothstep(0.0, 1.0, u.space.w), id);
    }

    // 極光的光簾：每一欄由下往上累積簾幕光源，指數衰減。x 光量、y 光量 × 配色位置、z 光量 × 離光源的距離、w 往下的倒影。
    inline float rayX(float column, float y, float aspect) { return aspect * 0.5 + (column - aspect * 0.5) * (1.0 + 0.16 * (0.62 - y)); }
    kernel void fluid_rays(texture2d<float> dye [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                           constant FluidUniforms &u [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        int height = min(int(out.get_height()), 192), y = height - 1;
        float4 rows[192]; // FluidSimulation 保證光簾貼圖不超過 192 列
        float column = (float(id) + 0.5) / float(out.get_width()) * u.space.x, h = 1.0 / float(height);
        float keep = exp(-h / 0.20);
        float3 sum = 0;
        while (y >= 0) {
            float py = (float(y) + 0.5) * h;
            float2 uv = float2(rayX(column, py, u.space.x) / u.space.x, py);
            float4 c = dye.sample(linearZero, uv, level(0));
            sum.z = (sum.z + sum.x * h) * keep;
            sum.xy *= keep;
            sum.xy += min(c.w, 3.0) * float2(1, c.y / max(c.x, 1e-3)) * h * 14.0;
            rows[y] = float4(sum, 0);
            y -= 1;
        }
        // 水面下的倒影：由上往下累積，短而淡。
        float down = 0, fade = exp(-h / 0.095);
        y = 0;
        while (y < height) {
            float py = (float(y) + 0.5) * h;
            down = down * fade + dye.sample(linearZero, float2(rayX(column, py, u.space.x) / u.space.x, py), level(0)).w * h * 14.0;
            out.write(float4(rows[y].xyz, down), uint2(id, uint(y)));
            y += 1;
        }
    }

    // MARK: 著色
    // 配色位置 → 發光色：太暗的配色（石墨、抹茶的最後一色）提亮到看得見。
    inline float3 luminous(constant FluidUniforms &u, float t) {
        float3 c = palette3(u.color, t);
        float m = max(c.r, max(c.g, c.b));
        return c * max(1.0, 0.62 / max(m, 0.05));
    }
    // 邊緣的深色：同色相、更飽和、更暗。
    // 近白色的墨沒有色相可以加深，改借配色裡最飽和的那個顏色。
    inline float3 deepened(float3 c, constant FluidUniforms &u) {
        float high = max(c.r, max(c.g, c.b)), low = min(c.r, min(c.g, c.b));
        float3 hue = mix(u.tint.rgb, c / max(high, 0.05), smoothstep(0.12, 0.45, (high - low) / max(high, 0.05)));
        float g = luma(hue);
        // 越亮的顏色邊緣壓得越深：白、灰、淡黃的墨在淺色桌布上才有輪廓。
        return max(mix(float3(g), hue, 1.35), 0.0) * mix(0.56, 0.20, smoothstep(0.50, 0.95, g));
    }
    // 1 表示這個顏色在淺色桌布上幾乎看不見（又亮又不飽和）。
    inline float paleness(float3 c) { float high = max(c.r, max(c.g, c.b)); return smoothstep(0.45, 0.10, (high - min(c.r, min(c.g, c.b))) / max(high, 0.05)); }

    inline float3 lifted3(float3 c, float k) { return c + (1.0 - c) * k; }

    struct Surface { float cover; float t; float heat; float3 normal; float2 slope; };
    inline float heightOf(float d) { return 1.0 - exp(-1.5 * d); }
    inline Surface surfaceAt(texture2d<float> dye, float2 uv, constant FluidUniforms &u) {
        Surface s;
        float2 size = u.grid.zw, e = 1.5 / size;
        float4 c = sampleSmooth(dye, uv, size) * 0.35 + dye.sample(linearClamp, uv) * 0.65;
        s.cover = heightOf(c.x);
        s.t = c.y / max(c.x, 1e-3);
        s.heat = c.z;
        float2 fine = float2(heightOf(sampleSmooth(dye, uv + float2(e.x, 0), size).x) - heightOf(sampleSmooth(dye, uv - float2(e.x, 0), size).x),
                             heightOf(sampleSmooth(dye, uv + float2(0, e.y), size).x) - heightOf(sampleSmooth(dye, uv - float2(0, e.y), size).x)) * size / float2(u.space.x, 1) / 3.0;
        float w = 0.022;
        float2 b = float2(w / u.space.x, w);
        float2 broad = float2(heightOf(dye.sample(linearClamp, uv + float2(b.x, 0)).x) - heightOf(dye.sample(linearClamp, uv - float2(b.x, 0)).x),
                              heightOf(dye.sample(linearClamp, uv + float2(0, b.y)).x) - heightOf(dye.sample(linearClamp, uv - float2(0, b.y)).x)) / (2.0 * w);
        s.slope = fine * 0.55 + broad * 0.45;
        s.normal = normalize(float3(-s.slope * 0.11, 1.0));
        return s;
    }

    // 藍紫色在同樣數值下看起來暗得多；光簾依色相補一點亮度，左右兩側才平衡。
    inline float hueGain(float3 c) { return 1.0 + 0.55 * saturate(0.75 - luma(c)); }

    // 發射線本身：三股互相纏繞的光絲，跟著頻譜變亮、變粗，鼓點的波沿著它跑。x 光量、y 外圍的暈、z 配色位置。
    inline float3 hemThread(float2 p, constant FluidUniforms &u, constant float *columns) {
        if (u.space.w <= 0) return float3(0);
        float s = (p.x - u.emitter.x) / (2 * u.emitter.y) + 0.5, t = u.space.z;
        float dy = p.y - emitterCurve(p.x, u);
        if (abs(dy) > 0.24) return float3(0);
        float crest = rippleCrest(p.x, u);
        float level = columnLevel(s, columns) * (1.0 + 0.9 * crest);
        dy += 0.060 * crest;
        float light = 0;
        for (int k = 0; k < 3; k++) {
            float fk = float(k);
            float twist = (0.007 + 0.011 * level) * sin(p.x * (5.3 + 1.9 * fk) + t * (0.7 + 0.35 * fk) + fk * 2.1);
            float width = (0.0030 + 0.0046 * level) * (1.0 - 0.18 * fk);
            float glint = 0.25 + 1.05 * vnoise(float2(p.x * (9.0 + 4.0 * fk) - t * (0.8 + 0.3 * fk), t * 0.5 + 70.0 + fk * 9.0));
            light += exp(-pow((dy - twist) / width, 2.0)) * glint * (1.0 - 0.22 * fk);
        }
        float halo = exp(-pow(dy / (0.020 + 0.014 * level), 2.0));
        return float3(light * level, halo * level, saturate(s)) * float3(u.space.w, u.space.w, 1);
    }

    // 光暈的來源：只有亮芯、反光與光簾下緣。
    fragment float4 fluid_emit(FullscreenOut in [[stage_in]], texture2d<float> dye [[texture(0)]], texture2d<float> velocity [[texture(2)]], constant FluidUniforms &u [[buffer(0)]], constant float *columns [[buffer(1)]]) {
        float2 p = in.uv * float2(u.space.x, 1);
        float2 uv = u.light.x > 0 ? toUV(p - velocity.sample(linearClamp, in.uv).xy * u.light.x, u) : in.uv;
        float4 c = dye.sample(linearClamp, uv);
        float cover = heightOf(c.x), t = c.y / max(c.x, 1e-3);
        float3 base = luminous(u, t);
        float3 glow = base * (cover * cover * 0.30 + c.z * 0.85 + c.w * 0.42);
        float3 hem = hemThread(p, u, columns);
        glow += luminous(u, hem.z) * hem.x * 1.2;
        return float4(glow, cover) * edgeMask(p, u.space.x, 0.20);
    }

    fragment float4 fluid_shade(FullscreenOut in [[stage_in]], texture2d<float> dye [[texture(0)]], texture2d<float> rays [[texture(1)]],
                                texture2d<float> velocity [[texture(2)]], texture2d<float> bloom [[texture(3)]], constant FluidUniforms &u [[buffer(0)]],
                                constant float *columns [[buffer(1)]]) {
        float aspect = u.space.x, amount = u.flow.z;
        float2 p = in.uv * float2(aspect, 1);
        // 模擬固定 60 步／秒；用餘下的時間沿速度外插，任何更新率都平順。
        float2 uv = u.light.x > 0 ? toUV(p - velocity.sample(linearClamp, in.uv).xy * u.light.x, u) : in.uv;
        Surface s = surfaceAt(dye, uv, u);

        // 往光源方向（左上）累積濃度：墨自己的陰影。
        float2 toLight = normalize(float2(-0.55, -0.83));
        float blocked = 0;
        int taps = u.light.y > 1.5 ? 9 : u.light.y > 0.5 ? 6 : 3, i = 0;
        while (i < taps) {
            float reach = 0.010 + 0.085 * (float(i) + 0.5) / float(taps);
            blocked += dye.sample(linearZero, uv + toLight * reach / float2(aspect, 1)).x;
            i += 1;
        }
        float shadow = exp(-1.05 * blocked / float(taps));

        float3 L = normalize(float3(toLight, 0.75));
        float diffuse = saturate(dot(s.normal, L));
        float3 H = normalize(L + float3(0, 0, 1));
        float sheen = pow(saturate(dot(s.normal, H)), 46.0);
        // 沿著坡面在相鄰兩色之間偏移：絲綢般的雙色光澤，不離開配色。
        float t = saturate(s.t + 0.16 * dot(s.normal.xy, float2(0.8, -0.6)));
        float3 base = luminous(u, t), deep = deepened(base, u);

        float pale = paleness(base), body = smoothstep(0.05 + 0.15 * pale, 0.85 + 0.10 * pale, s.cover);
        float3 ink = mix(deep, base, body * mix(0.35 + 0.65 * shadow, 0.10 + 0.90 * shadow, pale));
        ink *= 0.62 + 0.62 * diffuse;
        ink = mix(ink, lifted3(base, 0.45), saturate(s.heat * 0.75) * 0.8);
        ink += lifted3(base, 0.6) * sheen * s.cover * (0.16 + 0.22 * shadow);
        ink += base * s.heat * 0.35;
        float inkAlpha = saturate(s.cover * (0.75 + 0.60 * s.cover)) * 0.96;

        // 光簾在墨的後面。
        float2 rp = float2(aspect * 0.5 + (p.x - aspect * 0.5) / (1.0 + 0.16 * (0.62 - p.y)), p.y);
        float4 r = rays.sample(linearClamp, rp / float2(aspect, 1));
        float curtain = 1.0 - exp(-r.x * 2.4);
        float far = r.z / max(r.x, 1e-3);
        float3 rayColor = luminous(u, saturate(r.y / max(r.x, 1e-3) + 0.12 + far * 1.4));
        float rayAlpha = curtain * 0.86;
        float3 rayLight = mix(deepened(rayColor, u), rayColor, mix(0.45, 0.25, paleness(rayColor)) + 0.55 * curtain) * curtain * 0.90 * hueGain(rayColor);

        float mirror = (1.0 - exp(-r.w * 2.6)) * (1 - curtain) * 0.62;
        float3 mirrorColor = luminous(u, (p.x - u.emitter.x) / (2 * u.emitter.y) + 0.5);
        rayLight += mix(deepened(mirrorColor, u), mirrorColor, 0.35 * mirror) * mirror;
        rayAlpha += mirror * 0.8;
        // 簾幕的下緣是一條最亮的線。
        float hem = 1.0 - exp(-dye.sample(linearClamp, uv).w * 0.55);
        rayLight += lifted3(luminous(u, s.t), 0.25) * hem * 0.55;
        rayAlpha = saturate(rayAlpha + hem * 0.6);

        float3 wire = hemThread(p, u, columns);
        float3 wireColor = luminous(u, wire.z);
        float wireHalo = saturate(wire.y) * mix(0.40, 0.85, paleness(wireColor)), wireAlpha = saturate(1.0 - exp(-wire.x * 1.7)) * 0.94;
        rayLight = rayLight * (1 - wireHalo * 0.5) + deepened(wireColor, u) * wireHalo;
        rayAlpha += wireHalo * (1 - rayAlpha);
        rayLight = rayLight * (1 - wireAlpha * 0.7) + lifted3(wireColor, 0.30 * wireAlpha) * wireAlpha;
        rayAlpha += wireAlpha * (1 - rayAlpha);

        float mask = edgeMask(p, aspect, 0.17);
        float3 rgb = (ink * inkAlpha + rayLight * (1 - inkAlpha)) * mask;
        float alpha = (inkAlpha + rayAlpha * (1 - inkAlpha)) * mask;

        float4 g = bloom.sample(linearClamp, in.uv);
        float3 glow = 1.0 - exp(-g.rgb * (0.55 + 0.35 * amount));
        float haze = saturate(max(glow.r, max(glow.g, glow.b))) * 0.42;
        rgb += glow * mask * (1.0 - 0.5 * alpha);
        alpha += haze * mask * (1 - alpha);
        // 墨周圍一層很淡的深水：淺色桌布上把亮墨襯出來。
        float water = saturate(g.a * 0.5) * 0.12 * mask * (1 - alpha);
        rgb += deepened(luminous(u, in.uv.x), u) * 0.35 * water;
        alpha += water;
        rgb = softClip(rgb);
        return dither(float4(rgb, saturate(alpha)), in.position.xy);
    }
    """)
}
