/// 張力與爆點的 MSL：霧漫上來、山隱去；一筆橫掃，墨化成霧，山由近而遠重新染出來。
/// 只有 `surging` 的那一組 pipeline 會用到，平常的畫面不經過這裡。
enum InkDropShaders {
    static let source = """
    constant float2 inkStrokeSpan = float2(0.085, 0.885);

    // 筆尖走到哪裡（0 起筆…1 收筆）：落筆就快，到轉折處才煞住。爆點那一幀已經寫出一截。
    inline float ink_head(constant InkUniforms &u) {
        float k = saturate((u.veil.y + 0.045) / 0.295);
        return 1.02 * (1 - pow(1 - k, 1.55));
    }

    // 一處的墨退去多少（0 平常…1 只剩淡影）與正在暈開的濕邊。k 是遠近：0 最近的山…4 最遠。
    inline float2 ink_calm(thread const InkScene &s, float2 p, float k) {
        constant InkUniforms &u = s.u;
        if (u.veil.z <= 0) return float2(u.veil.x, 0);
        float x = p.x / s.aspect, t = (x - inkStrokeSpan.x) / (inkStrokeSpan.y - inkStrokeSpan.x);
        // 筆掃過的地方，舊的畫被帶走。
        float swept = smoothstep(-0.01, 0.10, ink_head(u) - t);
        float calm = max(u.veil.x, 0.96 * swept);
        // 新的一層從一處落筆，水分帶著顏色往兩側走；紙的纖維讓前緣參差。
        float begin = 0.36 + 0.21 * k, go = (u.veil.y - begin) / 0.70;
        if (go <= 0) return float2(calm, 0);
        float from = fract(u.veil.w * 3.7 + k * 0.382);
        float cloud = s.noise.sample(inkTiled, float2(p.x * 0.55 + k * 0.29, p.y * 0.55 + k * 0.17), level(0)).r;
        float order = abs(x - from) * 0.95 + (cloud - 0.5) * 1.1 + 0.10, front = go * 1.55;
        float wet = max(smoothstep(order, order + 0.22, front), smoothstep(0.85, 1.0, go));
        float rim = exp(-pow((front - order - 0.05) / 0.06, 2)) * (1 - smoothstep(0.7, 1.0, go));
        return float2(calm * (1 - wet), rim);
    }

    // 橫掃的一筆。x 墨的濃度、y 化成的霧、z 濕潤（礦物顏料滲進來的地方）。
    float3 ink_stroke(thread const InkScene &s, float2 p, float grain) {
        constant InkUniforms &u = s.u;
        float age = u.veil.y, seed = u.veil.w;
        if (u.veil.z <= 0 || age > 2.3) return 0;
        float length_ = (inkStrokeSpan.y - inkStrokeSpan.x) * s.aspect, t = (p.x / s.aspect - inkStrokeSpan.x) / (inkStrokeSpan.y - inkStrokeSpan.x), on = saturate(t);
        float4 k = u.path;
        float y = k.x + k.y * on + k.z * sin(PI * on) + k.w * sin(TAU * on);
        float slope = (k.y + k.z * PI * cos(PI * on) + k.w * TAU * cos(TAU * on)) / length_;
        float off = (p.y - y) / sqrt(1 + slope * slope), over = (t - on) * length_;
        if (abs(off) > 0.36) return 0;
        float cloud = s.noise.sample(inkTiled, float2(p.x * 0.42 + seed, p.y * 0.9 - age * 0.05), level(0)).r;
        // 由起筆處開始散：墨先裂開、變寬，再變成霧。
        float gone = smoothstep(0.0, 1.0, (age - 0.56 - 0.34 * on) / 0.78);
        // 重按起筆、中段提筆疾行、收筆再按下去。
        float press = 1.06 - 0.50 * smoothstep(0.02, 0.58, t) + 0.52 * smoothstep(0.66, 0.98, t);
        float half_ = 0.118 * press * (0.82 + 0.18 * u.veil.z) * (0.92 + 0.32 * (cloud - 0.35)) * (1 + 0.55 * gone);
        // 兩端是筆腹壓出來的圓；筆毛的紋路照樣一直線通到頭。
        float v = off / half_, tip = abs(over) / (half_ * 0.72);
        if (abs(v) > 3.2 || tip > 2.4) return 0;
        // 筆毛：每一束的墨量不同，順著筆勢拉得很長。
        float lane = ink_tap(s, float2(p.x * 0.060 + seed * 5, v * 0.21 + seed * 3), 0.21 / half_).g;
        float hair = ink_tap(s, float2(p.x * 0.150 + seed * 2, v * 0.62 + seed * 7), 0.62 / half_).g;
        float load = saturate((mix(lane, hair, 0.42) - 0.5) * 3.3 + 0.5);
        // 每一束毛離紙的地方不同，兩端不會是一條直線。
        float end = min(tip * (over < 0 ? 1.20 - 0.45 * load : 1.55 - 1.1 * load), 1.0), side = max(abs(v) / sqrt(max(1 - end * end, 0.01)), end * end * 1.1);
        float dry = 0.10 + 0.17 * smoothstep(0.02, 0.16, t) + 0.38 * smoothstep(0.22, 0.60, t) * (1 - smoothstep(0.78, 0.96, t)) + 0.22 * smoothstep(0.40, 1.0, side);
        float bristle = smoothstep(dry - 0.13, dry + 0.13, load * 0.80 + grain * 0.24);
        float body = smoothstep(1.03, 0.86, side + (hair - 0.5) * (0.55 + 0.5 * smoothstep(0.1, 0.4, t)) + (grain - 0.5) * 0.10);
        // 筆鋒的前緣也是一束一束的。
        float reached = smoothstep(0.0, 0.035, ink_head(u) - t + (load - 0.5) * 0.10 * step(t, 0.97));
        // 側鋒：上緣含墨多，下緣淡。
        float density = body * bristle * (0.95 - 0.40 * v) * (0.42 + 1.05 * load) * (0.72 + 0.56 * cloud);
        // 水往外滲出淡淡一圈。
        float soak = 0.020 * (1 - exp(-age / 0.25));
        density += 0.24 * exp(-max(side - 0.95, 0.0) * half_ / max(soak, 0.002)) * (1 - body) * smoothstep(0.0, 0.2, age) * (1 - 0.8 * dry);
        // 墨化開：濃淡不勻地先後退掉。
        density *= reached * smoothstep(gone * 1.4 - 0.4, gone * 1.4, 1.35 * mix(cloud, load, 0.16) - 0.05) * (1 - gone * gone);
        float mist = reached * gone * (1 - smoothstep(1.35, 2.10, age)) * exp(-v * v * 0.34) * saturate(0.30 + 1.9 * (cloud - 0.25)) * smoothstep(2.3, 0.3, tip);
        return float3(density, mist, 0.55 * smoothstep(0.55, 1.0, t) + 0.25 * smoothstep(0.3, 1.0, side));
    }

    // 把這一筆畫上去：先是霧，再是墨，最後收筆處積墨往外長出羽狀的細絲。
    inline float3 ink_paint_stroke(thread const InkScene &s, float3 painted, float2 p, float3 paper, float grain, float hair, texture2d<float> arrival) {
        constant InkUniforms &u = s.u;
        if (u.veil.z <= 0) return painted;
        float3 mark = ink_stroke(s, p, grain);
        painted = mix(painted, mix(paper, u.mist.rgb, s.indigo ? 0.62 : 0.72), mark.y * 0.78);
        painted = ink_apply(painted, mix(u.ink.rgb, u.mineral[1].rgb, mark.z * (s.indigo ? 0.22 : 0.30)), mark.x * (0.85 + 0.30 * grain) * (s.indigo ? 1.25 : 1.15), s.indigo);
        float since = u.veil.y - 0.19;
        if (since > 0) {
            float2 pool = ink_bloom(p, float4(inkStrokeSpan.y, u.path.x + u.path.y, 0.30 * (0.85 + 0.15 * u.veil.z), since), float4(1.30, floor(u.veil.w * 3.99), u.veil.w * TAU, 0), arrival, s.aspect, hair);
            painted = ink_apply(painted, mix(u.ink.rgb, u.mineral[0].rgb, (s.indigo ? 0.25 : 0.50) * pool.y), pool.x * (1 - smoothstep(1.3, 2.1, since)) * (s.indigo ? 1.35 : 1.1), s.indigo);
        }
        return painted;
    }
    """
}
