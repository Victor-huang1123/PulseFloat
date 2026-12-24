/// 流體極光的 MSL（compute 模擬＋fragment 著色）。`GPUShaders.common` 會自動接在前面。
///
/// 座標：p 以畫面高為 1、y 向下、原點左上，x 為 0…寬高比；速度單位是「畫面高／秒」。
/// 染料貼圖四個通道：x 濃度、y 濃度 × 配色位置（0 低頻色…1 高頻色）、z 熱度（鼓點剛推出來的亮芯，很快冷卻）、w 簾幕（極光下緣的光源）。
/// 存「配色位置」而不是 RGB：兩股墨混在一起時永遠落在配色的漸層上，不會變成泥色，換配色也立即生效。
///
/// 大而慢的渦＋細絲，是二維流體最好看的樣子：速度有黏性、只由大尺度的力推動，細節全部來自染料自己被拉長。
enum FluidShaders {
    static let source = GPUShader("""
    struct FluidUniforms {
        float4 grid;     // 速度格寬、高，染料格寬、高
        float4 space;    // 寬高比、步長（秒）、音訊時鐘（秒）、live（1 模擬…0 靜態極光）
        float4 bands;    // bass、mid、treble、energy
        float4 flow;     // 平衡、立體聲寬度、跳動力度、sway（1 光帶隨音樂起伏…0 停在靜止的曲線）
        float4 light;    // 尚未模擬的餘數（秒）、細節等級 0…2、一個像素的高度、中性配色 0…1
        float4 color[3]; // 墨色（淡色端已加深飽和度，淺色桌布上才看得出色相）
        float4 count;    // 墨柱數、讓位（剛推出一股墨 1…0），其餘保留
        // 張力與爆點；平常全是 0。
        float4 stage;    // 張力收攏、大場面的程度、種子
        float4 orbit;    // 漩渦離中心的位移 x、y，核心半徑、轉速
        float4 vortexInk; // 漩渦的墨、熱度，兩個漩渦的配色位置
        float4 jet[2];    // 兩對渦偶極（先飛遠的大頭、慢半拍的小頭）：離中心的距離、軸的傾斜、半徑、力道
        float4 jetInk[2]; // 前進速度、墨、熱度
    };
    // 鼓點從光帶推出來的一股墨。
    struct FluidPlume {
        float4 nozzle;   // 出口 x、y、半寬、傾斜（弧度，正往右）
        float4 feed;     // 這一步增加的速度、濃度、熱度；配色位置
        float4 grain;    // 種子、偏旋（兩個渦的強弱差，正往右彎）、細絲的對比 0…1
    };
    // 光帶：從視窗左緣到右緣的取樣點，由 CPU 每幀算好。x 亮度、y 高度、z 高頻打擊的閃光、w 配色位置。
    constant int RIBBON_POINTS = 128;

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
    inline float4 sampleCubic(texture2d<float> tex, float2 uv, float2 size) {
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

    // MARK: 光帶：頻譜沿著一條長波送出染料與上升力
    // 二次 B-spline 內插：斜率連續，光絲不會有折角。
    inline float4 ribbonAt(float x, constant FluidUniforms &u, constant float4 *ribbon) {
        float at = saturate(x / u.space.x) * float(RIBBON_POINTS - 1);
        int i = int(at + 0.5);
        float f = at + 0.5 - float(i);
        return ribbon[max(i - 1, 0)] * 0.5 * (1 - f) * (1 - f) + ribbon[i] * (0.5 + f * (1 - f)) + ribbon[min(i + 1, RIBBON_POINTS - 1)] * 0.5 * f * f;
    }
    // 一股一股的細流，慢慢左右漂移；各自的速度不同，剪切之後就捲成絲。
    inline float strandAt(float x, float t) {
        float fine = vnoise(float2(x * 34.0 + t * 0.30, t * 0.7 + 40.0)), hair = vnoise(float2(x * 83.0 - t * 0.55, t * 0.9 + 9.0));
        return smoothstep(0.20, 0.90, fine * 0.62 + hair * 0.38);
    }

    """ + FluidDropShader.source + """
    // MARK: 速度
    kernel void fluid_advect_velocity(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                      constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        float2 p = (float2(id) + 0.5) / u.grid.y;
        float dt = u.space.y;
        float2 v = velocity.sample(linearClamp, toUV(p, u)).xy;
        v = velocity.sample(linearClamp, toUV(p - v * dt * 0.5, u)).xy;
        // 一半雙線性：留住大渦，讓格子大小的細碎抖動自己退掉，動作才會像絲綢。
        float2 from = toUV(p - v * dt, u);
        float2 r = mix(velocity.sample(linearClamp, from).xy, sampleCubic(velocity, from, u.grid.xy).xy, 0.55);
        out.write(float4(finite2(r), 0, 0), id);
    }

    // 墨柱的推力：出口兩側一對反向的渦（Lamb–Oseen）。中央往前噴、外側回流，本身沒有散度，不會像爆炸那樣往四面八方撐開；
    // 餵幾步之後前端自己捲成蘑菇。偏旋讓其中一個渦強一點，整股墨就會彎成一道長弧。
    inline float2 plumePush(float2 p, constant FluidPlume &k) {
        float2 axis = float2(sin(k.nozzle.w), -cos(k.nozzle.w)), side = float2(-axis.y, axis.x);
        float width = k.nozzle.z;
        float2 q = p - k.nozzle.xy - axis * width * 0.6, l = q + side * width * 0.8, r = q - side * width * 0.8;
        float core = width * width * 0.72, dl = max(dot(l, l), 1e-7), dr = max(dot(r, r), 1e-7);
        float2 swirl = float2(l.y, -l.x) * (1.0 - exp(-dl / core)) / dl * (1.0 - k.grain.y)
                     - float2(r.y, -r.x) * (1.0 - exp(-dr / core)) / dr * (1.0 + k.grain.y);
        return swirl * width * 0.68 * k.feed.x;
    }

    // 黏性、浮力、頻譜的上升流、低頻的大渦流、風、鼓點的墨柱與阻尼。
    // STAGED 為 true 時才算張力與爆點；平常的 kernel 編譯出來的指令和沒有這個場面時相同，模擬才會逐像素一致。
    template <bool STAGED>
    inline void forces(texture2d<float> velocity, texture2d<float, access::write> out, texture2d<float> dye, constant FluidUniforms &u,
                       constant float4 *ribbon, constant FluidPlume *plumes, uint2 id) {
        int2 size = int2(u.grid.xy), i = int2(id);
        float2 p = (float2(id) + 0.5) / u.grid.y;
        float dt = u.space.y, t = u.space.z, live = u.space.w, amount = u.flow.z;
        float2 around = velocity.read(uint2(max(i.x - 1, 0), i.y)).xy + velocity.read(uint2(min(i.x + 1, size.x - 1), i.y)).xy
                      + velocity.read(uint2(i.x, max(i.y - 1, 0))).xy + velocity.read(uint2(i.x, min(i.y + 1, size.y - 1))).xy;
        // 換算成與格子粗細無關的黏性：畫質不同，渦的大小仍相同。
        float2 v = mix(velocity.read(id).xy, around * 0.25, min(0.8, 4.0 * 1.6e-4 * dt * u.grid.y * u.grid.y));
        float4 ink = dye.sample(linearClamp, toUV(p, u));

        // 熱而濃的墨往上浮。
        float2 force = float2(0, -(0.55 * ink.z + 0.10 * ink.x) * (0.6 + 0.4 * amount));

        // 頻譜的上升流：幾股寬寬的氣流，不是一格一格的噴口。
        float4 hem = ribbonAt(p.x, u, ribbon);
        float lift = exp(-pow((p.y - hem.y + 0.03) / 0.075, 2.0)) * hem.x;
        force.y -= lift * (0.35 + 1.1 * smoothstep(0.25, 0.80, vnoise(float2(p.x * 3.4 - t * 0.16, t * 0.30)))) * (1.4 + 1.0 * amount);
        force.x += lift * (vnoise(float2(p.x * 3.4, t * 0.5)) - 0.5) * 1.6;

        // 幾個會漂移的大渦（流函數的旋度，本身無散度），強度跟著低頻。
        float2 k1 = float2(2.3, 3.6), k2 = float2(4.1, 5.2);
        float a1 = p.x * k1.x + t * 0.23, b1 = p.y * k1.y - t * 0.11, a2 = p.x * k2.x - t * 0.31 + 2.0, b2 = p.y * k2.y + t * 0.19;
        float2 roll = float2(sin(a1) * cos(b1) * k1.y, -cos(a1) * sin(b1) * k1.x) * 0.24 + float2(sin(a2) * cos(b2) * k2.y, -cos(a2) * sin(b2) * k2.x) * 0.07;
        force += roll * (0.10 + 1.0 * u.bands.x) * (0.7 + 0.3 * amount);

        // 左右平衡整體推、立體聲寬度從中央往兩側拉開；到了視窗邊緣就停，墨才不會被擠出畫面。
        float across = p.x / u.space.x * 6.28318;
        force.x += u.flow.x * 0.8 * sin(across * 0.5) - sin(across) * u.flow.y * 0.45 * u.bands.w;
        if (STAGED) force *= 1.0 - max(0.80 * u.stage.x, 0.85 * u.stage.y);
        v += force * dt * live;

        int count = int(u.count.x), k = 0;
        while (k < count) { v += plumePush(p, plumes[k]); k += 1; }

        // 光帶以下是深而靜的水：渦落在上面會沿著它散開，不會穿到底下打轉。
        float damping = mix(5.0, 0.55, live) + (1.0 - edgeMask(p, u.space.x, 0.16)) * 2.5 + 5.0 * smoothstep(0.0, 0.10, p.y - hem.y);
        if (STAGED) {
            damping -= max(u.stage.x, u.stage.y) * 5.0 * smoothstep(0.0, 0.10, p.y - hem.y);
            v = stageForce(p, v, dt * live, u);
        }
        v *= exp(-dt * damping);
        float speed = length(v);
        v *= min(1.0, 4.5 / max(speed, 1e-4));
        out.write(float4(finite2(v), 0, 0), id);
    }
    kernel void fluid_forces(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                             texture2d<float> dye [[texture(2)]], constant FluidUniforms &u [[buffer(0)]],
                             constant float4 *ribbon [[buffer(2)]], constant FluidPlume *plumes [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        forces<false>(velocity, out, dye, u, ribbon, plumes, id);
    }
    kernel void fluid_forces_staged(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                    texture2d<float> dye [[texture(2)]], constant FluidUniforms &u [[buffer(0)]],
                                    constant float4 *ribbon [[buffer(2)]], constant FluidPlume *plumes [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        forces<true>(velocity, out, dye, u, ribbon, plumes, id);
    }

    // MARK: 壓力（紅黑 SOR，保留上一步的解當起點）
    kernel void fluid_divergence(texture2d<float> velocity [[texture(0)]], device float *rhs [[buffer(1)]], constant FluidUniforms &u [[buffer(0)]],
                                 uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy), i = int2(id);
        float r = velocity.read(uint2(min(i.x + 1, size.x - 1), i.y)).x, l = velocity.read(uint2(max(i.x - 1, 0), i.y)).x;
        float b = velocity.read(uint2(i.x, min(i.y + 1, size.y - 1))).y, t = velocity.read(uint2(i.x, max(i.y - 1, 0))).y;
        rhs[i.y * size.x + i.x] = ((r - l) + (b - t)) * 0.5 / u.grid.y;
    }

    kernel void fluid_pressure(device float *pressure [[buffer(1)]], device const float *rhs [[buffer(2)]], constant FluidUniforms &u [[buffer(0)]],
                               constant uint &parity [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(u.grid.xy);
        int2 i = int2(int(id.x) * 2 + int((id.y + parity) & 1u), int(id.y));
        if (i.x >= size.x) return;
        int at = i.y * size.x + i.x;
        // 邊界外壓力為 0：開放水域，水可以流出畫面。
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
    // 墨從光帶裡被推出來：中央最濃、兩側漸淡；一縷一縷的濃淡拉長之後，就是柱身與渦捲裡的細絲。
    inline float4 plumeInk(float2 p, float2 v, float dt, constant FluidPlume &k) {
        float2 axis = float2(sin(k.nozzle.w), -cos(k.nozzle.w)), side = float2(-axis.y, axis.x), q = p - k.nozzle.xy;
        float width = k.nozzle.z;
        if (dot(q, q) > width * width * 16.0) return float4(0);
        // 噴流一步走的距離比墨口還長，沿著這一步的路徑累加，柱身才不會一節一節的。
        float3 sum = 0;
        for (int i = 0; i < 4; i++) {
            float2 r = q - v * dt * (float(i) + 0.5) * 0.25;
            float a = (dot(r, axis) - 0.022) / 0.034, b = dot(r, side) / width; // 墨口略高於光帶，根部才不會透到底下
            float body = exp(-a * a - b * b * 4.2);
            float n = vnoise(float2(b * 4.0 + k.grain.x * 91.0, 3.0)) * 0.45 + vnoise(float2(b * 10.0 + k.grain.x * 57.0, 8.0)) * 0.55;
            float ink = body * mix(1.2, 0.12 + 2.7 * smoothstep(0.30, 0.80, n), k.grain.z); // 前端圓而飽滿，之後才分出細絲
            sum += float3(ink, ink * saturate(k.feed.w + 0.13 * b), body * (0.55 + 0.45 * n));
        }
        return float4(sum.xy * k.feed.y, sum.z * k.feed.z, 0) * 0.25;
    }

    template <bool STAGED>
    inline void advectDye(texture2d<float> dye, texture2d<float, access::write> out, texture2d<float> velocity, constant FluidUniforms &u,
                          constant float4 *ribbon, constant FluidPlume *plumes, uint2 id) {
        float2 uv = (float2(id) + 0.5) / u.grid.zw, p = uv * float2(u.space.x, 1);
        float dt = u.space.y;
        float2 v = velocity.sample(linearClamp, uv).xy;
        v = velocity.sample(linearClamp, toUV(p - v * dt * 0.5, u)).xy;
        if (STAGED) v += stageDrift(p, u);
        float2 origin = toUV(p - v * dt, u);
        float4 c = mix(dye.sample(linearClamp, origin), sampleCubic(dye, origin, u.grid.zw), 0.75);

        // 越濃退得越快，長時間大聲也不會糊成一片；快要看不見的殘墨乾脆退乾淨，水才會是空的。
        // 沉澱時退得慢：舊的墨留到靜態極光浮現，中間不會暗一下。
        float live = u.space.w;
        float keep = exp(-dt / mix(6.0, 1.45, live)) / (1.0 + dt * live * (0.8 * c.x + 0.9 * exp(-c.x * 7.0)));
        // 新的一股墨推出來時，已經冷掉的舊墨退後一層：不論鼓點多密，畫面上都只有一個主角。
        c.xy *= keep * exp(-dt * live * 2.4 * u.count.y * exp(-c.z * 8.0));
        c.z *= exp(-dt / mix(0.60, 0.30, live));
        c.w *= exp(-dt / mix(0.90, 0.17, live));

        float4 hem = ribbonAt(p.x, u, ribbon);
        float dy = p.y - hem.y, level = hem.x;
        c *= exp(-dt * live * 14.0 * smoothstep(0.006, 0.07, dy)); // 沉到光帶底下的墨很快溶掉
        if (STAGED) {
            // 大場面可以蓋過光帶；張力時中央以外慢慢清空。
            c *= exp(dt * live * 13.0 * max(u.stage.x, u.stage.y) * smoothstep(0.006, 0.07, dy));
            c.xyz *= exp(-dt * live * 2.6 * u.stage.x * smoothstep(0.30, 0.75, length((p - stageCenter(u)) * float2(0.8, 1.2))));
            // 爆點的墨留得久一點，高潮的那一刻才是滿的。
            c *= exp(dt * live * u.stage.y * float4(0.75, 0.75, 1.6, 0));
            c += stageInk(p, v, dt * live, u);
        }
        if (abs(dy) < 0.34) {
            float2 from = p - v * dt;
            float before = from.y - ribbonAt(from.x, u, ribbon).y, strand = strandAt(p.x, u.space.z);
            float line = sweptLine(dy, before, 0.011);
            // 下緣之上疊著一層層平行的細絲，被水流拉開之後就是絲綢的紋理。
            float silk = 0;
            for (int i = 0; i < 3; i++) {
                float d = mix(dy, before, (float(i) + 0.5) / 3.0);
                float sheet = d < 0 ? exp(d / 0.042) : exp(-pow(d / 0.008, 2.0));
                float layer = 0.6 * vnoise(float2(p.x * 2.4 + u.space.z * 0.13, d * 43.0 + u.space.z * 0.35)) + 0.4 * vnoise(float2(p.x * 3.7, d * 101.0 - u.space.z * 0.2));
                silk += sheet * smoothstep(0.40, 0.80, layer);
            }
            // 已經很濃的地方少加一點：留在渦裡的墨不會越積越實。往下的水不帶墨，光帶的下緣才俐落。
            float room = smoothstep(0.16, -0.10, v.y) / (1.0 + 2.0 * c.x * c.x);
            float ink = level * (line * (0.8 + 6.0 * strand * strand) + silk * (0.6 + 2.2 * strand)) * room * dt * live;
            c.x += ink;
            c.y += ink * hem.w;
            c.z += level * level * (0.3 + 0.7 * strand) * line * 5.5 * dt * live;
            // 光簾一束一束的，束與束之間留白，才看得到後面流動的墨。
            float bundle = smoothstep(0.28, 0.72, vnoise(float2(p.x * 4.6 - u.space.z * 0.21, u.space.z * 0.24 + 80.0)));
            c.w += level * (0.55 * bundle * (0.6 + 0.6 * level) + 1.5 * hem.z) * (0.05 + 0.95 * strand * strand) * line * 30.0 * dt * live;
        }

        int count = int(u.count.x), k = 0;
        while (k < count) { c += plumeInk(p, v, dt, plumes[k]); k += 1; }

        float mask = edgeMask(p, u.space.x, 0.20);
        c *= exp(-dt * 9.0 * (1.0 - mask));
        c = min(max(finite4(c), 0.0), float4(6.0, 6.0, 4.0, 4.0));
        c.y = min(c.y, c.x);
        out.write(c, id);
    }
    kernel void fluid_advect_dye(texture2d<float> dye [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                 texture2d<float> velocity [[texture(2)]], constant FluidUniforms &u [[buffer(0)]],
                                 constant float4 *ribbon [[buffer(2)]], constant FluidPlume *plumes [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        advectDye<false>(dye, out, velocity, u, ribbon, plumes, id);
    }
    kernel void fluid_advect_dye_staged(texture2d<float> dye [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                                        texture2d<float> velocity [[texture(2)]], constant FluidUniforms &u [[buffer(0)]],
                                        constant float4 *ribbon [[buffer(2)]], constant FluidPlume *plumes [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
        advectDye<true>(dye, out, velocity, u, ribbon, plumes, id);
    }

    // MARK: 靜態極光（尺寸的純函數，換尺寸時才算一次）
    // 一道光帶與掛在上面的絲：絲線順著長波流動，spread 小的地方收成亮的一束，大的地方展成薄紗，往上慢慢溶進空氣裡。
    // x 濃度、y 離下緣的比例、z 簾幕光源。cell 是一格染料的高度：縮圖的格子很粗，下緣至少要有一格寬才不會成階梯。
    inline float3 drapeSheet(float2 p, float hem, float spread, float x, float seed, float cell) {
        float d = hem - p.y, q = d / spread;
        float body = d < 0 ? exp(-pow(d / max(0.006, cell * 1.2), 2.0)) : exp(-q * 1.9);
        float strand = 0.45 * vnoise(float2(x * 0.55 + seed, q * 5.0 + seed)) + 0.33 * vnoise(float2(x * 0.8 - seed, q * 14.0)) + 0.22 * vnoise(float2(x * 1.1 + seed, q * 37.0));
        strand = 0.10 + 1.25 * smoothstep(0.30, 0.74, strand);
        // 粗的起伏平順、細的條紋銳利：像一道道光，而不是一塊一塊的色帶。
        float fine = 0.55 * vnoise(float2(p.x * 31.0, 5.0 + seed)) + 0.45 * vnoise(float2(p.x * 79.0, 9.0 + seed));
        float pleat = (0.30 + 0.90 * vnoise(float2(p.x * 3.1 + seed, 2.0))) * (0.25 + 2.4 * fine * fine);
        return float3(body * strand * min(1.6, 0.16 / (spread + 0.04)), q, exp(-pow(d / max(0.010, cell), 2.0)) * pleat * 1.6);
    }
    kernel void fluid_drape(texture2d<float, access::write> out [[texture(0)]], constant FluidUniforms &u [[buffer(0)]],
                            constant float4 *ribbon [[buffer(2)]], uint2 id [[thread_position_in_grid]]) {
        float aspect = u.space.x, cell = 1.0 / u.grid.w;
        float2 uv = (float2(id) + 0.5) / u.grid.zw, p = uv * float2(aspect, 1);
        float4 hem = ribbonAt(p.x, u, ribbon);
        float x = p.x * max(1.0, 2.6 / aspect);
        float3 front = drapeSheet(p, hem.y, 0.20 - 0.13 * sin(x * 2.5 - 2.9), x, 3.0, cell);
        // 後面更遠的一道從左上往右下，與前面的光帶只交會一次。
        float3 back = drapeSheet(p, 0.605 - 0.125 * cos(x * 1.18 + 0.1), 0.16 + 0.08 * sin(x * 2.1 + 1.0), x, 11.0, cell) * float3(0.40, 1, 0.45);
        float4 c = 0;
        c.x = front.x + back.x;
        c.y = front.x * saturate(hem.w - 0.04 + 0.10 * front.y) + back.x * saturate(hem.w + 0.12 + 0.08 * back.y);
        c.w = front.z + back.z;
        c *= edgeMask(p, aspect, 0.26) * smoothstep(0.0, 0.32, hem.x);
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
    kernel void fluid_settle(texture2d<float> dye [[texture(0)]], texture2d<float> drape [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                             constant FluidUniforms &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        // 靜態極光比模擬早一點浮現，交接的中途才不會暗下去。
        out.write(drape.read(id) * smoothstep(0.0, 0.7, 1.0 - u.space.w) + dye.read(id) * smoothstep(0.0, 1.0, u.space.w), id);
    }

    // 極光的光簾：每一欄由下往上累積簾幕光源，指數衰減。x 光量、y 光量 × 離光源的距離、z 往下的倒影。
    // 一欄的中間結果放在 device 緩衝區：放在執行緒私有陣列裡，驅動程式會替整個行程多保留約 90 MB。
    inline float rayX(float column, float y, float aspect) { return aspect * 0.5 + (column - aspect * 0.5) * (1.0 + 0.16 * (0.62 - y)); }
    kernel void fluid_rays(texture2d<float> dye [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                           constant FluidUniforms &u [[buffer(0)]], device float2 *columns [[buffer(1)]], uint id [[thread_position_in_grid]]) {
        int height = int(out.get_height()), y = height - 1;
        device float2 *rows = columns + id * uint(height);
        float column = (float(id) + 0.5) / float(out.get_width()) * u.space.x, h = 1.0 / float(height);
        float keep = exp(-h / 0.20);
        float2 sum = 0;
        while (y >= 0) {
            float py = (float(y) + 0.5) * h;
            sum.y = (sum.y + sum.x * h) * keep;
            sum.x = sum.x * keep + min(dye.sample(linearZero, float2(rayX(column, py, u.space.x) / u.space.x, py), level(0)).w, 3.0) * h * 14.0;
            rows[y] = sum;
            y -= 1;
        }
        // 水面下的倒影：由上往下累積，短而淡。
        float down = 0, fade = exp(-h / 0.095);
        y = 0;
        while (y < height) {
            float py = (float(y) + 0.5) * h;
            down = down * fade + dye.sample(linearZero, float2(rayX(column, py, u.space.x) / u.space.x, py), level(0)).w * h * 14.0;
            out.write(float4(rows[y], down, 0), uint2(id, uint(y)));
            y += 1;
        }
    }

    // MARK: 著色
    // 淺色桌布上看到的是 rgb + (1 − alpha) × 桌布：alpha 等於最亮的通道時是乾淨的有色光，所以薄的墨、光簾、光暈都照這個比例；
    // 只有很濃的墨才讓 alpha 超過亮度，留下墨的深度。
    inline float3 inkColor(constant FluidUniforms &u, float t) { return palette3(u.color, t); }
    inline float peak(float3 c) { return max(c.r, max(c.g, c.b)); }
    inline float3 lifted3(float3 c, float k) { return c + (1.0 - c) * k; }
    // 同色相、更深更飽和（光穿過越厚的墨，次要的通道先被吸收）。
    inline float3 deepened(float3 c, float k) { float m = max(peak(c), 1e-3); return c * pow(c / m, k); }

    struct Surface { float cover; float t; float heat; float3 normal; };
    // 趾部壓低：若有似無的殘墨不顯示，細絲之間才有乾淨的水。
    inline float heightOf(float d) { return 1.0 - exp(-1.7 * d * d / (d + 0.10)); }
    inline Surface surfaceAt(texture2d<float> dye, float2 uv, constant FluidUniforms &u) {
        Surface s;
        float2 size = u.grid.zw, e = 2.2 / size;
        float4 c = mix(sampleSmooth(dye, uv, size), dye.sample(linearClamp, uv), 0.4);
        s.cover = heightOf(c.x);
        s.t = c.y / max(c.x, 1e-3);
        s.heat = c.z;
        float2 fine = float2(heightOf(sampleSmooth(dye, uv + float2(e.x, 0), size).x) - heightOf(sampleSmooth(dye, uv - float2(e.x, 0), size).x),
                             heightOf(sampleSmooth(dye, uv + float2(0, e.y), size).x) - heightOf(sampleSmooth(dye, uv - float2(0, e.y), size).x)) * size / float2(u.space.x, 1) / 4.4;
        float w = 0.022;
        float2 b = float2(w / u.space.x, w);
        float2 broad = float2(heightOf(dye.sample(linearClamp, uv + float2(b.x, 0)).x) - heightOf(dye.sample(linearClamp, uv - float2(b.x, 0)).x),
                              heightOf(dye.sample(linearClamp, uv + float2(0, b.y)).x) - heightOf(dye.sample(linearClamp, uv - float2(0, b.y)).x)) / (2.0 * w);
        s.normal = normalize(float3(-(fine * 0.45 + broad * 0.55) * 0.10, 1.0));
        return s;
    }

    // 光帶本身：三股互相纏繞的光絲，跟著頻譜變亮、變粗。x 光量、y 外圍的暈、z 配色位置。
    inline float3 hemThread(float2 p, constant FluidUniforms &u, constant float4 *ribbon) {
        float4 hem = ribbonAt(p.x, u, ribbon);
        float dy = p.y - hem.y, level = hem.x, t = u.space.z, sway = u.flow.w, light = 0;
        if (abs(dy) > 0.20) return float3(0);
        for (int k = 0; k < 3; k++) {
            float fk = float(k), phase = p.x * (5.3 + 1.9 * fk) + fk * 2.1;
            float twist = (0.007 + 0.011 * level) * mix(sin(phase), sin(phase + t * (0.7 + 0.35 * fk)), sway);
            float width = max((0.0030 + 0.0046 * level) * (1.0 - 0.18 * fk), 0.75 * u.light.z);
            float glint = mix(0.75, 0.25 + 1.05 * vnoise(float2(p.x * (9.0 + 4.0 * fk) - t * (0.8 + 0.3 * fk), t * 0.5 + 70.0 + fk * 9.0)), sway);
            light += exp(-pow((dy - twist) / width, 2.0)) * (glint + 1.4 * hem.z) * (1.0 - 0.22 * fk);
        }
        return float3(light * level, exp(-pow(dy / (0.020 + 0.014 * level), 2.0)) * level, hem.w);
    }

    // 光暈的來源：只有亮芯、反光與光帶。
    fragment float4 fluid_emit(FullscreenOut in [[stage_in]], texture2d<float> dye [[texture(0)]], texture2d<float> velocity [[texture(2)]], constant FluidUniforms &u [[buffer(0)]], constant float4 *ribbon [[buffer(1)]]) {
        float2 p = in.uv * float2(u.space.x, 1);
        float2 uv = u.light.x > 0 ? toUV(p - velocity.sample(linearClamp, in.uv).xy * u.light.x, u) : in.uv;
        float4 c = dye.sample(linearClamp, uv);
        float cover = heightOf(c.x), t = c.y / max(c.x, 1e-3);
        float3 glow = inkColor(u, t) * (cover * cover * 0.30 + c.z * 1.30 + c.w * 0.42);
        float3 hem = hemThread(p, u, ribbon);
        glow += inkColor(u, hem.z) * hem.x * 1.2;
        return float4(glow, cover) * edgeMask(p, u.space.x, 0.20);
    }

    fragment float4 fluid_shade(FullscreenOut in [[stage_in]], texture2d<float> dye [[texture(0)]], texture2d<float> rays [[texture(1)]],
                                texture2d<float> velocity [[texture(2)]], texture2d<float> bloom [[texture(3)]], constant FluidUniforms &u [[buffer(0)]],
                                constant float4 *ribbon [[buffer(1)]]) {
        // 中性配色在淺色桌布上沒有色相可以依靠：壓低一點亮度、多擋一點桌布，看起來才是銀灰色的墨，而不是消失。
        float aspect = u.space.x, amount = u.flow.z, silver = u.light.w, shade = 1.0 - 0.26 * silver;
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
        float shadow = exp(-0.85 * blocked / float(taps));

        float3 L = normalize(float3(toLight, 0.75));
        float diffuse = saturate(dot(s.normal, L));
        float sheen = pow(saturate(dot(s.normal, normalize(L + float3(0, 0, 1)))), 46.0);
        // 沿著坡面在相鄰兩色之間偏移：絲綢般的雙色光澤，不離開配色。
        float3 base = inkColor(u, saturate(s.t + 0.16 * dot(s.normal.xy, float2(0.8, -0.6))));

        // 立體感只給濃的墨；薄的地方是純粹的有色光。
        float dense = smoothstep(0.30, 0.95, s.cover);
        float relief = (0.58 + 0.62 * diffuse) * (0.45 + 0.55 * shadow);
        float3 ink = mix(base, deepened(base, 0.35 + 0.75 * (1.0 - shadow)) * relief, dense);
        ink = mix(ink, lifted3(base, 0.42), 1.0 - exp(-1.1 * s.heat));
        ink += lifted3(base, 0.6) * sheen * dense * (0.10 + 0.22 * shadow + 0.35 * saturate(s.heat));
        float inkAlpha = s.cover * mix(peak(base), 0.97, max(dense, silver));
        float3 inkLight = ink * s.cover * mix(1.0, 0.97, dense) * mix(shade, 1.0, saturate(s.heat));

        // 光簾在墨的後面；離光源越遠越散開，邊緣才像光而不像條碼。
        float4 hem = ribbonAt(p.x, u, ribbon);
        float2 rp = float2(aspect * 0.5 + (p.x - aspect * 0.5) / (1.0 + 0.16 * (0.62 - p.y)), p.y) / float2(aspect, 1);
        float soft = (0.007 + 0.030 * saturate(abs(hem.y - p.y))) / aspect;
        float3 r = rays.sample(linearClamp, rp).xyz * 0.36;
        r += (rays.sample(linearClamp, rp + float2(soft, 0)).xyz + rays.sample(linearClamp, rp - float2(soft, 0)).xyz) * 0.22;
        r += (rays.sample(linearClamp, rp + float2(soft * 2.2, 0)).xyz + rays.sample(linearClamp, rp - float2(soft * 2.2, 0)).xyz) * 0.10;
        float curtain = (1.0 - exp(-r.x * 2.4)) * mix(0.80, 0.62, u.space.w) * smoothstep(0.02, 0.45, p.y), far = r.y / max(r.x, 1e-3);
        float mirror = (1.0 - exp(-r.z * 2.6)) * (1.0 - curtain) * 0.30;
        float3 rayLight = (inkColor(u, saturate(hem.w + 0.08 + far * 1.2)) * curtain + inkColor(u, hem.w) * mirror) * shade;

        float rayAlpha = min(1.0, peak(rayLight) / shade);
        float3 rgb = inkLight + rayLight * (1.0 - inkAlpha);
        float alpha = inkAlpha + rayAlpha * (1.0 - inkAlpha);

        // 光帶在最前面：深一階的暈包著亮的絲，深淺桌布上都看得出一股一股。
        float3 wire = hemThread(p, u, ribbon);
        float3 wireColor = inkColor(u, wire.z);
        float wireHalo = saturate(wire.y) * 0.62, wireAlpha = saturate(1.0 - exp(-wire.x * 1.7)) * 0.96;
        rgb = mix(rgb, deepened(wireColor, 0.8) * 0.84 * shade, wireHalo);
        rgb = mix(rgb, lifted3(wireColor, 0.38 * wireAlpha), wireAlpha);
        alpha = 1.0 - (1.0 - alpha) * (1.0 - wireHalo) * (1.0 - wireAlpha);

        float3 glow = 1.0 - exp(-bloom.sample(linearClamp, in.uv).rgb * (0.50 + 0.35 * amount));
        rgb += glow * (1.0 - 0.72 * alpha);
        alpha += peak(glow) * (1.0 + 0.4 * silver) * (1.0 - alpha);
        float4 color = float4(softClip(rgb), saturate(alpha)) * edgeMask(p, aspect, 0.17);
        return dither(color, in.position.xy);
    }
    """)
}
