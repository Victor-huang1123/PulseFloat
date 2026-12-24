/// 聖誕節才有的東西：樹下的禮物、門上的花圈、雪橇抖落的金粉（落下、排成一行字、最後變回雪）。
extension SnowShaders {
    static let season = """

    // MARK: 禮物與花圈
    struct GiftOut { float4 position [[position]]; float2 p; float4 place [[flat]]; float4 look [[flat]]; };
    // place：底部中心 x、y，半寬、高；look：種類（0 禮物、1 花圈）、紙的顏色、花紋、側面的寬度
    vertex GiftOut snow_gift_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant float4 *gifts [[buffer(0)]], constant SnowView &V [[buffer(1)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        GiftOut out;
        out.place = gifts[iid * 2]; out.look = gifts[iid * 2 + 1];
        float2 half_size = float2(out.place.z * 1.7 + 1.5, out.place.w * 1.6 + 2);
        out.p = float2((c.x * 2 - 1) * half_size.x, c.y * half_size.y - 1.6);
        out.position = scene_position(out.place.xy + out.p * float2(1, -1), V);
        return out;
    }

    fragment float4 snow_gift_fragment(GiftOut in [[stage_in]], constant SnowView &V [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]], texture2d<float> soft [[texture(0)]]) {
        float2 p = in.p; float e = 0.75 / V.frame.w, w = in.place.z, h = in.place.w;
        float2 world = in.place.xy + p * float2(1, -1);
        float2 uv = (world + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z);
        float3 glow = 1 - exp(-soft.sample(linearZero, uv).rgb * 1.6);
        float3 c = 0; float a = 0;
        #define PAINT(d, col) { float k = smoothstep(e, -e, (d)); c = mix(c, (col), k); a = max(a, k); }
        if (in.look.x > 0.5) {
            // 花圈：一圈冷杉枝、幾顆紅果子、下方的紅緞帶蝴蝶結。
            float2 q = p - float2(0, h * 0.5 + 0.8); float r = length(q), turn = atan2(q.y, q.x);
            float leaf = abs(r - w) - w * (0.34 + 0.10 * sin(turn * 17 + sin(turn * 5) * 2));
            PAINT(leaf, float3(0.035, 0.15, 0.085) + float3(0.09, 0.22, 0.12) * saturate(0.5 + 0.5 * sin(turn * 23)) + V.gold.rgb * 0.10);
            float slot = TAU / 7, near = (fract(turn / slot) - 0.5) * slot;
            PAINT(length(float2(r - w, near * w)) - w * 0.17, float3(0.92, 0.12, 0.10));
            float2 b = q + float2(0, w * 1.02); b.x = abs(b.x);
            PAINT(length((b - float2(w * 0.40, w * 0.04)) * float2(0.8, 1.35)) - w * 0.36, float3(0.86, 0.07, 0.09) * (1.05 - 0.5 * b.x / w));
            PAINT(sdSegment(b, float2(0.0), float2(w * 0.34, -w * 0.62)) - w * 0.12, float3(0.66, 0.045, 0.07));
            PAINT(length(b) - w * 0.17, float3(1.0, 0.24, 0.20));
            return float4(min(c, 1.0) * a, a) * vignette(world, V);
        }
        float side = in.look.w, tall = h * 0.80;
        float3 classic[4] = { float3(0.70, 0.055, 0.085), float3(0.045, 0.30, 0.17), V.tones[1].rgb * 0.62, float3(0.80, 0.80, 0.86) };
        int pick = int(in.look.y) & 3;
        float3 paper = classic[pick], ribbon = pick == 3 ? float3(0.80, 0.08, 0.10) : V.gold.rgb * float3(1.0, 0.90, 0.72);
        float mark = in.look.z < 0.5 ? step(0.5, fract((p.x + p.y) * 0.36)) * 0.16 : in.look.z < 1.5 ? smoothstep(0.42, 0.30, length(fract(p * 0.42) - 0.5)) * 0.24 : 0.0;
        // 樹上的燈由上方照下來：頂面最亮、側面最暗。
        float beat = 1 + 0.35 * audio.beat.x * audio.beat.x;
        float3 light = (float3(0.38, 0.42, 0.58) + V.gold.rgb * 0.52 * beat) * (0.72 + 0.40 * saturate(p.y / h)) + glow * 0.45;
        float2 b = p - float2(0, tall * 0.5);
        // 腳下的影子。
        float shadow = exp(-dot((p - float2(0.8, -0.1)) / float2(w * 1.45, 1.5), (p - float2(0.8, -0.1)) / float2(w * 1.45, 1.5)) * 1.6) * 0.42;
        PAINT(sdBox(b - float2(w * 0.86, 0.35), float2(side, tall * 0.5), 0.25), paper * 0.42 * light);
        PAINT(sdBox(b - float2(w * 0.86, 0.35), float2(w * 0.10, tall * 0.5), 0.05), ribbon * 0.45 * light);
        PAINT(sdBox(b, float2(w * 0.86, tall * 0.5), 0.3), (paper + mark) * light);
        PAINT(max(abs(b.x) - w * 0.15, abs(b.y) - tall * 0.5), ribbon * light * (0.86 + 0.25 * step(0.0, b.x)));
        // 盒蓋與上緣的光。
        float lid = sdBox(p - float2(side * 0.35, h * 0.86), float2(w * 0.98 + side * 0.35, h * 0.115), 0.3);
        PAINT(lid, (paper + mark) * light * (1.12 + 0.28 * smoothstep(h * 0.90, h * 0.97, p.y)));
        PAINT(max(abs(p.x) - w * 0.17, abs(p.y - h * 0.86) - h * 0.115), ribbon * light * 1.12);
        // 蝴蝶結：兩個耳朵、兩條垂帶、中間的結。
        float2 q = p - float2(0, h * 1.03); q.x = abs(q.x);
        float2 ear = q - float2(w * 0.34, h * 0.11); ear = float2(ear.x * 0.90 + ear.y * 0.42, ear.y * 0.90 - ear.x * 0.42);
        float loop = length(ear * float2(0.72, 1.55)) - w * 0.25;
        PAINT(loop, ribbon * light * (1.25 - 0.55 * smoothstep(-w * 0.10, -w * 0.22, loop)));
        PAINT(length(q) - w * 0.125, ribbon * light * 1.35);
        #undef PAINT
        a = max(a, shadow * step(p.y, 1.2)); 
        float fade = vignette(world, V);
        return float4(softClip(c) * smoothstep(0.0, 0.5, a), a) * fade;
    }

    // MARK: 金粉
    struct DustCall {
        float4 clock;   // 起飛後的秒數、開始散去後的秒數（還沒是 −1）、排字的顆數、種類（0 大場面、1 月亮前）
        float4 text;    // 中心 x、上緣 y、字高、航程的秒數
    };
    struct DustOut { float4 position [[position]]; float2 uv; float4 color [[flat]]; float2 look [[flat]]; };
    constant int DUST_TRACK = 64;

    inline float3 track_at(constant float4 *track, float t) {
        float x = saturate(t) * (DUST_TRACK - 1); int i = min(DUST_TRACK - 2, int(x));
        return mix(track[i].xyz, track[i + 1].xyz, x - i);
    }

    // mark：字上的位置 x、y（以字高為 1）、離開雪橇的秒數、種子。
    vertex DustOut snow_dust_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant float4 *marks [[buffer(0)]], constant SnowView &V [[buffer(1)]],
                                    constant DustCall &call [[buffer(2)]], constant float4 *track [[buffer(3)]], constant GPUAudio &audio [[buffer(4)]]) {
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        DustOut out; out.position = float4(0, 0, -2, 1); out.uv = corner; out.color = 0; out.look = 0;
        bool letter = float(iid) < call.clock.z, tiny = call.clock.w > 0.5;
        float3 h = hash31(float(iid) * 1.31 + 7.0), g = hash31(float(iid) * 2.17 + 401.0);
        float born = letter ? marks[iid].z : call.text.w * (0.03 + 0.90 * h.z), age = call.clock.x - born;
        if (age <= 0) return out;
        float3 from = track_at(track, born / call.text.w);
        // 有重量的金粉：先被雪橇帶著往後拋，再越落越快到終端速度。
        float s = clamp(from.z, 0.10, 1.1), t = age;
        float2 at = from.xy + (h.xy - 0.5) * float2(30, 13) * s + float2(-9, 7) * s;
        float slow = (1 - exp(-2.6 * t)) / 2.6;
        at += float2((g.x - 0.72) * 58, (g.y - 0.68) * 40) * s * slow + float2(0, 34 * (0.35 + 0.65 * s)) * (t - slow);
        at.x += 1.4 * sin(t * 3.1 + g.z * TAU);
        float bright = 1, size = mix(0.34, 0.74, g.z * g.z) * (0.62 + 0.38 * s), cool = 0, glint = 0;
        float twinkle = 0.62 + 0.55 * sin(call.clock.x * (5 + 7 * h.y) + g.x * TAU);
        if (letter) {
            float2 goal = float2(call.text.x, call.text.y) + marks[iid].xy * call.text.z;
            float k = saturate((t - 0.16 - 0.22 * h.x) / (0.72 + 0.35 * h.y)); k = k * k * k * (k * (k * 6 - 15) + 10);
            // 繞一個小弧落到筆畫上。
            float2 way = goal - at; at = mix(at, goal, k) + float2(-way.y, way.x) * 0.22 * (h.z - 0.5) * sin(PI * k);
            size = mix(size, mix(0.30, 0.50, g.z * g.z), k);
            bright = mix(0.9, 0.86 + 0.42 * twinkle, k);
            for (int i = 0; i < 6; i++) {
                float4 snap = audio.snaps[i];
                if (snap.y > 0 && fract(h.z * 7.0 + snap.w * 5.3) < 0.05 + 0.09 * snap.y) glint = max(glint, k * snap.y * exp(-snap.x / 0.13));
            }
            if (call.clock.y >= 0) {
                // 一顆顆鬆開，變回往下飄的雪。
                float left = call.clock.y - 0.55 * h.x - 0.35 * saturate(marks[iid].x * 0.14 + 0.5);
                if (left > 0) {
                    float fall = (1 - exp(-1.8 * left)) / 1.8;
                    at += float2(7 * sin(left * 1.7 + g.x * TAU) * left * 0.6, 24 * (0.6 + 0.8 * g.y) * (left - fall) + 3 * left);
                    cool = smoothstep(0.0, 0.7, left); bright *= 1 - smoothstep(0.55, 1.45, left); glint *= 1 - cool;
                }
            }
        } else {
            float life = tiny ? 1.5 + g.x : 0.75 + 1.05 * g.x;
            bright = (1 - smoothstep(0.35, 1.0, t / life)) * (0.55 + 0.75 * twinkle);
            if (tiny) { size = 0.26; bright *= 0.75; }
            if (call.clock.y >= 0) bright *= saturate(1 - call.clock.y / 1.4);
        }
        bright *= smoothstep(0.0, 0.05, t) * vignette(at, V) * mix(0.75, 1.0, saturate(V.mood.y));
        if (bright <= 0.01) return out;
        float px = size * V.frame.w, grow = max(1.0, 0.70 / max(px, 1e-3)), reach = 2.6 + 5.0 * glint;
        out.position = scene_position(at + corner * size * grow * reach, V);
        // 字的上緣是亮金、下緣是深一點的橘金，像真的金箔。
        float3 gold = mix(V.gold.rgb * float3(1.0, 0.84, 0.58), float3(1.0, 0.95, 0.80), letter ? 0.62 - 0.55 * saturate(marks[iid].y) + 0.12 * h.x : 0.25 + 0.35 * h.x);
        out.color = float4(mix(gold, float3(0.74, 0.84, 1.0), cool), bright / (grow * grow));
        out.look = float2(reach, glint);
        return out;
    }

    fragment float4 snow_dust_fragment(DustOut in [[stage_in]]) {
        float2 q = in.uv * in.look.x; float r = length(q), edge = smoothstep(1.0, 0.7, length(in.uv));
        float core = smoothstep(1.15, 0.45, r), halo = 0.26 * exp(-r * r * 0.55) * edge;
        float2 b = abs(q); float rays = (exp(-b.y * 3.4) * exp(-b.x * 0.62) + exp(-b.x * 3.4) * exp(-b.y * 0.62)) * in.look.y * edge;
        return glowing(mix(in.color.rgb, float3(1, 0.98, 0.92), saturate(0.30 * core + 0.6 * rays)) * (core + halo + rays) * in.color.a);
    }
    """
}
