/// 爆點：CO₂ 氣柱、火焰、紙花與彩帶。全部是爆點經過秒數的函數，2.4 秒時剛好全部消失。
enum ConcertDropShaders {
    static let source = """
    struct JetOut {
        float4 position [[position]];
        float2 at;                  // 相對於噴口（公尺）
        float age [[flat]], seed [[flat]], power [[flat]];
        float4 shape [[flat]];      // 氣柱：高度、粗細、噴多久（秒）、散得多快
        float3 light [[flat]];
        float2 pt;
    };
    // 8 支氣柱（舞台前緣，由左到右依序噴）或 8 道火焰（舞台後方，由中間往外）。
    vertex JetOut concert_jet_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                     constant int &fire [[buffer(3)]], texture2d<float> glow [[texture(0)]]) {
        float2 k = float2(id & 1 ? 1 : -1, id >> 1);
        float n = float(i) / 7 * 2 - 1, seed = hash11(float(i) * 3.7 + v.drop.z * 41 + float(fire) * 17);
        float g = hash11(seed * 57 + float(i)), outer = smoothstep(0.1, 0.9, abs(n));
        // 火焰與氣柱都讓出中央的封面。氣柱越外面越高、越粗、噴得越久，稍微往外倒；沒有兩支一樣。
        float3 base = fire ? float3(sign(n) * (3.3 + 6.4 * abs(n)), 0, -2.2) : float3(sign(n) * (2.9 + 8.4 * abs(n)) + (g - 0.5) * 0.5, 0, 3.6);
        float delay = fire ? 0.10 + 0.17 * abs(n) : float(i) * 0.040 + 0.05 * g;
        float lean = fire ? 0.0 : n * 0.13 + sign(n) * 0.05 + (seed - 0.5) * 0.09;
        float2 local = fire ? float2(k.x * 2.1, k.y * 8.2) : float2(k.x * 3.4, k.y * 10.4);
        float3 s = stage_project(v, base + float3(local.x + lean * local.y, local.y, 0));
        JetOut out;
        out.shape = float4(mix(5.0, 8.0, outer) * (0.80 + 0.42 * seed), mix(0.72, 1.05, outer) * (0.8 + 0.45 * g), mix(0.30, 0.56, outer) + 0.10 * seed, mix(1.55, 1.0, outer));
        out.age = v.drop.x - delay;
        out.position = out.age > 0 ? stage_clip(v, audio, s.xy) : float4(2, 2, 0, 1);
        out.at = local;
        out.seed = seed;
        out.power = v.drop.y;
        out.pt = s.xy;
        float3 middle = stage_project(v, base + float3(0, 4.5, 0));
        out.light = fire ? float3(0) : stage_tone(glow.sample(linearZero, stage_uv(v, audio, middle.xy), level(0)).rgb * 1.8);
        return out;
    }
    // 氣體的濃度：一衝就到頂、頭部翻滾膨脹，關掉以後由下往上散開。
    inline float jet_density(texture2d<float> noise, float2 p, float age, float seed, float4 shape) {
        float front = shape.x * (1 - exp(-age * 7.5)) + 1.1 * age;
        float tail = (age - shape.z) * 7.5 - 1.2;
        float rise = 11 * (1 - exp(-age * 2.2));
        // 整支慢慢扭動，頭部一團團往兩側翻。
        p.x += 0.22 * sin(p.y * 0.9 - age * 5 + seed * 20) * smoothstep(0.5, 5.0, p.y);
        float2 q = float2(p.x * 0.23 + seed * 5, (p.y - rise) * 0.17);
        float n = noise.sample(linearRepeat, q).b, m = noise.sample(linearRepeat, q * 2.6 + 0.31).a;
        float warp = (n - 0.5) * 1.7 + (m - 0.5) * 0.8;
        float old = max(0.0, age - shape.z * 0.7) * shape.w;
        float head = smoothstep(front - 0.42 * shape.x, front - 0.4, p.y);
        float wide = (0.17 + 0.115 * p.y + 1.15 * head) * shape.y + min(old, 1.0) * (0.3 + 0.10 * p.y);
        float d = 1 - smoothstep(0.30, 1.0, (abs(p.x) - warp * (0.10 + 0.10 * p.y)) / wide);
        d *= 1 - smoothstep(front - 0.9, front + 0.15, p.y + warp * 1.3);
        d *= smoothstep(tail - 1.6, tail + 1.2, p.y);
        // 開始散開後先從薄的地方破洞。
        return d * mix(1.0, smoothstep(0.04 + 0.22 * min(old, 1.0), 0.80, n * 0.75 + m * 0.3), saturate(0.10 + 0.12 * head + old * 1.4));
    }
    fragment float4 concert_jet_fragment(JetOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]], texture2d<float> noise [[texture(0)]],
                                       texture2d<float> glow [[texture(1)]]) {
        float d = jet_density(noise, in.at, in.age, in.seed, in.shape);
        if (d < 0.004) discard_fragment();
        // 上方較薄的地方被光照亮，厚的地方有陰影。
        float over = jet_density(noise, in.at + float2(0.22, 0.5), in.age, in.seed, in.shape);
        float shade = saturate(0.62 + (d - over) * 0.9);
        // 背後的大螢幕與光束把煙染成同一個顏色，薄的地方透得過去。
        float3 behind = stage_tone(glow.sample(linearZero, in.position.xy / audio.view.xy).rgb * 1.6), lamp = in.light + behind + 0.12;
        float3 white = mix(float3(0.90, 0.93, 0.97), v.tone[3].rgb, 0.4) * mix(float3(1), lamp / max(lamp.r, max(lamp.g, lamp.b)), 0.32);
        float3 c = white * mix(0.56, 0.96, shade) + (in.light * 0.15 + behind * 0.45) * (1 - 0.6 * d);
        c /= max(1.0, max(c.r, max(c.g, c.b)));
        float a = d * in.power * (1 - smoothstep(0.6, 1.6, in.age * in.shape.w)) * mix(0.66, 0.84, d);
        a *= edge_mask(in.position.xy / v.frame.z, audio.view.xy / v.frame.z, 14);
        return float4(c * a, a);
    }
    fragment float4 concert_fire_fragment(JetOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
        float life = in.age / 0.85;
        if (life > 1) discard_fragment();
        float2 p = in.at;
        float high = 7.0 * (1 - exp(-in.age * 11)) * (0.8 + 0.4 * in.seed) * (1 - 0.5 * life * life);
        float h = p.y / max(high, 0.05);
        float n = noise.sample(linearRepeat, float2(p.x * 0.28 + in.seed * 3, p.y * 0.13 - in.age * 1.5)).b;
        float m = noise.sample(linearRepeat, float2(p.x * 0.6 + in.seed, p.y * 0.30 - in.age * 2.6)).a;
        float x = p.x + (n - 0.5) * 1.4 * h;
        float wide = (0.34 + 0.85 * sqrt(saturate(h))) * (1.15 - h * 0.9);
        float body = saturate(1 - abs(x) / max(wide, 0.02)) * smoothstep(1.05, 0.5, h + (m - 0.5) * 1.1) * smoothstep(-0.05, 0.55, n * 0.6 + m * 0.5 + 0.2 - h * 0.45);
        body *= smoothstep(life * 1.3 - 0.35, life * 1.3 - 0.05, h + 0.3 + (n - 0.5) * 0.3);
        float hot = smoothstep(0.1, 0.9, body * (0.55 + m));
        float3 c = mix(v.tone[2].rgb, v.tone[0].rgb, saturate(h * 1.2)) * body * (0.9 + 1.4 * m) + v.tone[3].rgb * hot * hot * 1.7;
        return float4(c * (1 - smoothstep(0.6, 1.0, life)) * in.power, 0);
    }

    // 有空氣阻力的拋射：先衝再飄。
    inline float3 confetti_path(float3 from, float3 speed, float drag, float fall, float t) {
        float k = (1 - exp(-drag * t)) / drag;
        return from + speed * k - float3(0, fall * (t - k), 0);
    }
    struct PaperOut {
        float4 position [[position]];
        float2 at;
        float4 color;
    };
    inline float3 paper_tone(constant ConcertView &v, float h) {
        return h < 0.34 ? v.tone[0].rgb : h < 0.62 ? v.tone[2].rgb : h < 0.82 ? v.tone[1].rgb : v.tone[3].rgb;
    }
    vertex PaperOut concert_paper_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                         texture2d<float> glow [[texture(0)]]) {
        float3 h = hash31(float(i) * 1.37 + v.drop.z * 311), g = hash31(float(i) * 2.11 + 77);
        float side = i & 1 ? 1 : -1, t = v.drop.x - 0.05 - 0.22 * g.z * g.z;
        PaperOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = float2(id & 1 ? 1 : -1, id & 2 ? 1 : -1);
        out.color = float4(0);
        if (t <= 0) return out;
        float3 from = float3(side * ((g.y < 0.42 ? 5.5 : 12.6) + h.y), 0.2, 4 + 7 * h.x);
        float angle = mix(0.72, 1.45, h.x), push = mix(14.0, 46.0, sqrt(h.z));
        float3 speed = float3(-side * cos(angle) * push * 1.05, sin(angle) * push * 0.86, (g.x - 0.42) * 13);
        float fall = mix(2.2, 4.2, g.y);
        float3 p = confetti_path(from, speed, 3.3, fall, t);
        float settle = saturate(t * 1.6);
        p.x += sin(t * (3 + 3 * h.y) + h.x * TAU) * 0.35 * settle;
        // 翻滾：一面亮、一面暗，側面時幾乎看不見。
        float spin = t * (7 + 9 * h.x) + h.y * TAU, turn = t * (2 + 4 * g.x) + g.y * TAU;
        float face = cos(spin);
        float2 across = float2(cos(turn), sin(turn)), along = float2(-across.y, across.x) * max(abs(face), 0.1);
        float size = mix(0.066, 0.125, g.x);
        // 剛射出時拖成一條線。
        float3 before = confetti_path(from, speed, 3.3, fall, max(0.0, t - 0.018));
        float3 s = stage_project(v, p), last = stage_project(v, before);
        float unit = v.cam.z / s.z;
        float2 streak = (s.xy - last.xy) * 0.5 * exp(-t * 4);
        float2 corner = (across * out.at.x * 0.62 + along * out.at.y) * size * unit * (0.55 + 0.45 * smoothstep(0.05, 0.35, t));
        corner += streak * (dot(corner, streak) > 0 ? 1 : -1);
        out.position = stage_clip(v, audio, s.xy + corner);
        float gone = 1 - smoothstep(1.7 + 0.4 * h.z, 2.02 + 0.36 * h.z, v.drop.x);
        float3 light = stage_tone(glow.sample(linearZero, stage_uv(v, audio, s.xy), level(0)).rgb * 1.6);
        float3 tone = paper_tone(v, g.z);
        float flash = pow(saturate(abs(cos(spin + 0.5))), 14.0);
        float3 c = tone * ((face > 0 ? 0.62 : 0.38) + 0.45 * max(light.r, max(light.g, light.b))) + 0.55 * flash * v.tone[3].rgb;
        float edge = edge_mask(s.xy + float2(0, v.frame.y), audio.view.xy / v.frame.z, 14);
        float a = gone * edge * min(1.0, v.drop.y * 1.4) * mix(1.0, 0.72, saturate(length(streak) / 6));
        out.color = float4(min(c, 1.0), 1) * a;
        return out;
    }
    fragment float4 concert_paper_fragment(PaperOut in [[stage_in]]) {
        float2 e = abs(in.at), w = fwidth(in.at) + 1e-4;
        return in.color * saturate((1 - e.x) / w.x + 0.35) * saturate((1 - e.y) / w.y + 0.35);
    }

    // 彩帶：前端照拋射飛，後面的部分是幾格以前的位置，越後面捲得越厲害。
    vertex PaperOut concert_streamer_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            texture2d<float> glow [[texture(0)]]) {
        float3 h = hash31(float(i) * 5.3 + v.drop.z * 173 + 9), g = hash31(float(i) * 3.9 + 5);
        float side = i & 1 ? 1 : -1, s = float(id >> 1) / 35, across = id & 1 ? 1 : -1;
        float age = v.drop.x - 0.02 - 0.12 * g.z;
        float angle = mix(0.62, 1.32, h.x), push = mix(30.0, 52.0, h.z);
        float3 from = float3(side * 12.8, 0.2, 3 + 4 * g.y);
        float3 speed = float3(-side * cos(angle) * push, sin(angle) * push * 0.82, (g.x - 0.6) * 9);
        float open = saturate(age * 1.4);
        float t = max(0.0, age - s * mix(0.16, 0.85, open));
        float3 p = confetti_path(from, speed, 3.0, 2.7 + g.y, t);
        float curl = s * 13 + age * 5 + h.y * TAU, loose = open * smoothstep(0.0, 0.25, s) * 0.6;
        p += float3(sin(curl), 0.6 * cos(curl * 1.1), 0.5 * cos(curl)) * loose;
        float3 q = stage_project(v, p);
        float unit = v.cam.z / q.z, twist = cos(curl * 0.8 + 0.6);
        PaperOut out;
        out.at = float2(across, 0);
        float width = max(0.055 * unit * max(abs(twist), 0.22), 0.55 / v.frame.z);
        // 緞帶的寬度方向大致垂直於飛行的方向。
        float2 lean = normalize(float2(sin(angle), side * cos(angle)) + 0.6 * float2(sin(curl), cos(curl)) * open + 1e-3);
        out.position = stage_clip(v, audio, q.xy + lean * across * width);
        float3 light = stage_tone(glow.sample(linearZero, stage_uv(v, audio, q.xy), level(0)).rgb * 1.6);
        float3 c = paper_tone(v, h.y) * (0.42 + 0.3 * step(0.0, twist) + 0.4 * max(light.r, max(light.g, light.b))) + 0.4 * v.tone[3].rgb * pow(abs(twist), 12.0);
        float gone = 1 - smoothstep(1.6, 2.25, v.drop.x + s * 0.15);
        float edge = edge_mask(q.xy + float2(0, v.frame.y), audio.view.xy / v.frame.z, 14);
        out.color = float4(min(c, 1.0), 1) * gone * edge * min(1.0, v.drop.y * 1.4) * step(0.001, age) * step(0.0005, t) * smoothstep(0.0, 0.06, 1 - s);
        return out;
    }
    """
}
