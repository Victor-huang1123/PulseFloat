/// 會發光的東西：琴弦、升起的音、雙螺旋之間的光橋、琴槌的火星與光裡的塵埃。
/// 同一組函式也畫進半解析度的發光貼圖，光暈由那裡來。
enum PianoLightShaders {
    static let source = """
    struct PianoWire {
        float4 ends;   // 起點 x、z，終點 x、z
        float4 look;   // 半徑、是否纏銅線、音高 0…1、所在的鍵
        float4 state;  // 亮度、低音弦盪開的幅度、大鼓掃過的光、正在響的音
    };
    struct PianoRibbon {
        float4 place;  // 根部中心 x、半寬、起點與終點的高度（畫面單位）；終點不設上限，花紋才會一直往上流
        float4 look;   // 音高、強度、是否還按著、亂數種子
    };
    struct PianoBeam {
        float4 from, to;   // xyz，w 是半寬
        float4 look;       // 音高、亮度
    };
    struct PianoLightOut {
        float4 position [[position]];
        float2 uv;
        float4 a [[flat]];
        float4 b [[flat]];
        float3 tone [[flat]];
        float voice [[flat]];
    };
    inline float2 piano_corner(uint vid) { return float2(vid & 1, vid >> 1) * 2 - 1; }

    // MARK: 琴弦
    vertex PianoLightOut piano_wire_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]],
                                           const device PianoWire *wires [[buffer(1)]]) {
        PianoWire w = wires[iid];
        float2 q = piano_corner(vid);
        float3 a = piano_project(float3(w.ends.x, 2.25, w.ends.y), f), b = piano_project(float3(w.ends.z, 2.25, w.ends.w), f);
        float2 dir = normalize(b.xy - a.xy), across = float2(-dir.y, dir.x);
        float swing = min(0.42, 0.02 + w.state.x * 0.15 + w.state.y * 0.30);
        float pixel = 1.0 / f.view.z, reach = swing + w.look.x + pixel * 1.5;
        PianoLightOut out;
        out.position = piano_clip(mix(a.xy, b.xy, q.y * 0.5 + 0.5) - across * q.x * reach, mix(a.z, b.z, q.y * 0.5 + 0.5), f);
        out.uv = float2(q.x * reach, q.y * 0.5 + 0.5);
        out.a = float4(w.look.x, w.look.y, swing, pixel);
        out.b = float4(w.state.xyz, w.ends.x);
        out.tone = piano_tone(w.look.z, f);
        out.voice = w.state.w;
        return out;
    }
    // touched：手指撥過的弦最後平順地收回靜止的樣子；平常的那一種一個算式也不多。
    template <bool touched> inline float4 piano_string(PianoLightOut in, constant PianoFrame &f, float glow) {
        float v = in.uv.y, x = abs(in.uv.x), radius = in.a.x, pixel = in.a.w;
        // 基音的弓形：兩端固定，中間盪開；殘影在兩側折返的地方最亮。
        float spread = in.a.z * sin(PI * saturate(v)) * smoothstep(0.0, 0.06, v) * (in.b.x + in.b.y > 0.004 ? 1.0 : 0.0);
        if (touched) spread *= smoothstep(0.004, 0.06, in.b.x + in.b.y);
        float wide = max(radius, pixel * 0.5) + spread;
        float inside = smoothstep(wide + pixel * 0.7, wide - pixel * 0.7, x);
        float turn = spread > pixel ? 0.42 + 0.58 * pow(saturate(x / wide), 4.0) : 1.0;
        float cover = inside * min(1.0, (max(radius, pixel * 0.5) * 2.2 + 0.03) / wide) * turn;
        // 縮圖裡一根弦比一個像素細得多，不能每根都佔滿一格。
        cover *= min(1.0, 0.15 / pixel);
        // 光從琴槌那一端往琴尾爬，越大聲爬得越高。
        float level = in.b.x, climb = 0.10 + 1.05 * level;
        float lit = smoothstep(climb + 0.12, climb - 0.22, v) * level;
        float dusk = piano_dusk(in.b.w, f.state.y) * (1 - 0.65 * f.state.z);
        // 弦自己亮的是燈下的銅與鋼，配色的光留給升起的音；大鼓掃過的光才是配色。
        float3 warm = mix(float3(1.0, 0.60, 0.22), float3(1.0, 0.36, 0.055), in.a.y);
        float3 power = (warm * lit * 0.95 * (1 - 0.92 * saturate(in.b.z * 1.6)) + in.tone * in.b.z * 1.5 * (1 - 0.4 * v)) * dusk;
        power += (warm * 0.75 + 0.18) * (lit * lit * 0.8 * (1 - saturate(in.b.z))) * exp(-v * 6) * dusk;
        // 正在響的那根弦整條亮成這隻手的顏色。
        power = mix(power, (in.tone * 1.5 + 0.35) * (1 - 0.45 * v) * dusk, in.voice * 0.85);
        if (glow > 0) return float4(power * cover * 0.9, 0);
        float light = 0.10 + 0.75 * exp(-pow((in.b.w + 9) / 15, 2.0)) * exp(-v * 1.1);
        float3 metal = mix(float3(0.62, 0.64, 0.68), float3(0.78, 0.36, 0.14), in.a.y) * light * (0.30 + 0.9 * smoothstep(0.6, -0.6, in.uv.x / max(radius, pixel)) ) * 0.62;
        float3 c = metal * dusk + power;
        // 靜止的弦是實體；振動的殘影是半透明的光。
        float solid = mix(0.92, 0.75, saturate(level * 3));
        float3 s = min(softClip(toSRGB(c)), 1.0);
        float a = saturate(max(cover * solid, max(s.r, max(s.g, s.b)) * cover));
        return float4(s * cover, a) * smoothstep(0.0, 0.02, v) * smoothstep(1.0, 0.985, v);
    }
    fragment float4 piano_wire(PianoLightOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float &glow [[buffer(4)]]) {
        return piano_string<false>(in, f, glow);
    }
    fragment float4 piano_wire_touch(PianoLightOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float &glow [[buffer(4)]]) {
        return piano_string<true>(in, f, glow);
    }

    // MARK: 升起的音
    vertex PianoLightOut piano_ribbon_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]],
                                             const device PianoRibbon *ribbons [[buffer(1)]]) {
        PianoRibbon r = ribbons[iid];
        float2 q = piano_corner(vid);
        float3 root = piano_project(float3(r.place.x, 0.35, 0.05), f);
        float pad = 0.45, low = r.place.z - (r.look.z > 0 ? 0.25 : pad), high = min(13.4, r.place.w) + pad;
        float y = mix(low, high, q.y * 0.5 + 0.5);
        PianoLightOut out;
        // 往上微微散開，像從鍵盤射出來。
        float2 at = float2(root.x * (1 + 0.006 * y) + q.x * r.place.y * 2.4, root.y + y);
        out.position = piano_clip(at, root.z, f);
        out.uv = float2(q.x * 2.4, y);
        out.a = float4(r.place.zw, r.look.y, r.look.z);
        out.b = float4(r.look.w, r.place.y, 0, 0);
        out.tone = piano_tone(r.look.x, f);
        return out;
    }
    fragment float4 piano_ribbon(PianoLightOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float &glow [[buffer(4)]]) {
        float x = abs(in.uv.x), y = in.uv.y, low = in.a.x, high = in.a.y, strength = in.a.z, held = in.a.w;
        float reach = 13.4 * (1 - 0.72 * f.state.y);
        float ends = smoothstep(high + 0.35, high - 0.45, y) * (held > 0 ? smoothstep(-0.2, 0.05, y) : smoothstep(low - 0.35, low + 0.45, y));
        float fade = pow(saturate(1 - y / reach), 0.80) * ends * (1 - f.state.z);
        if (fade <= 0.002) discard_fragment();
        // s 是起音後多久發出來的光；花紋跟著光一起往上走。
        float s = high - y;
        float flow = vnoise(float2(s * 0.9 + in.b.x * 40, in.uv.x * 0.7 + in.b.x * 9));
        float body = smoothstep(1.02, 0.90, x) * (0.40 + 0.55 * x * x * x) * (0.70 + 0.60 * flow);
        float core = exp(-x * x * 30) * (0.75 + 0.5 * flow);
        float halo = exp(-x * x * 0.95) * 0.13;
        float head = exp(-max(0.0, high - y) * 1.6) * smoothstep(1.0, 0.3, x);
        float root = held * exp(-max(0.0, y) * 0.85) * exp(-x * x * 2.2);
        // 光裡的塵：跟著光往上飄的細點。
        float2 grain = float2(in.uv.x * in.b.y + 9, s) * 2.1, cell = floor(grain), jitter = hash22(cell + in.b.x * 91);
        float dust = step(0.80, hash21(cell * 1.7 + in.b.x * 33)) * smoothstep(0.13, 0.02, length(grain - cell - 0.2 - 0.6 * jitter)) * smoothstep(2.3, 1.4, x) * f.look.x * 0.5;
        float3 hot = in.tone * 0.45 + 0.62;
        float3 c = in.tone * (body * 0.85 + halo + head * 0.45 + root * 1.1) + mix(in.tone, hot, 0.55) * (core * 0.95 + dust * 0.9) + hot * root * exp(-max(0.0, y) * 2.2) * 0.9;
        c *= fade * strength * piano_dusk(in.position.x / f.view.z - f.view.x * 0.5 / f.view.z, f.state.y);
        if (glow > 0) return float4(c * 0.8, 0);
        float4 light = piano_glow(c);
        // 光柱本身有一點厚度，壓得住後面的弦。
        light.a = max(light.a, 0.55 * smoothstep(1.0, 0.8, x) * fade * strength);
        return dither(light, in.position.xy) * edge_mask(in.position.xy / f.view.w, f.view.xy / f.view.w, 16);
    }

    // MARK: 雙螺旋的光橋
    vertex PianoLightOut piano_beam_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]],
                                           const device PianoBeam *beams [[buffer(1)]]) {
        PianoBeam b = beams[iid];
        float2 q = piano_corner(vid);
        float3 a = piano_project(b.from.xyz, f), c = piano_project(b.to.xyz, f);
        float2 dir = c.xy - a.xy, across = normalize(float2(-dir.y, dir.x) + float2(1e-4, 0));
        PianoLightOut out;
        float t = q.y * 0.5 + 0.5, away = mix(a.z, c.z, t);
        out.position = piano_clip(mix(a.xy, c.xy, t) + across * q.x * b.from.w * 2.4, away, f);
        out.uv = float2(q.x * 2.4, t);
        out.a = b.look;
        out.b = 0;
        out.tone = piano_tone(b.look.x, f);
        return out;
    }
    fragment float4 piano_beam(PianoLightOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float &glow [[buffer(4)]]) {
        float x = abs(in.uv.x), t = in.uv.y;
        float ends = exp(-t * 7) + exp(-(1 - t) * 7);
        float3 c = in.tone * (exp(-x * x * 1.6) * 0.42 + ends * exp(-x * x * 2) * 0.7) + (in.tone * 0.6 + 0.45) * exp(-x * x * 26) * 0.9;
        c *= in.a.y;
        if (glow > 0) return float4(c * 0.8, 0);
        return piano_glow(c);
    }

    // MARK: 火星與塵埃
    vertex PianoLightOut piano_mote_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]],
                                           constant float4 *field [[buffer(1)]]) {
        float2 q = piano_corner(vid);
        PianoLightOut out;
        out.uv = q; out.a = 0; out.b = 0; out.tone = 0;
        out.position = float4(2, 2, 0, 1);
        float2 at, streak = 0; float size, power; float3 tone;
        const uint sparks = 6 * 16;
        if (iid < sparks) {
            // 小鼓：琴槌敲在弦上濺起的火星。每一下集中在兩三處。
            float4 snap = f.snaps[iid / 16];
            uint n = iid % 16;
            if (snap.y < 0.3) return out;
            float3 h = hash31(float(n) * 7.13 + snap.w * 913.0), g = hash31(float(n % 3) * 3.7 + snap.w * 517.0);
            float life = 0.22 + 0.34 * h.z, t = snap.x / life;
            if (t >= 1) return out;
            float x = (g.x * 1.7 - 0.85) * 24 + (h.x - 0.5) * 0.8;
            float3 p = piano_project(float3(x, 2.4, -2.75), f);
            float speed = snap.y * f.state.w;
            at = p.xy + float2((h.x - 0.5) * 9, 5 + 11 * h.y) * speed * snap.x * (1 - 0.35 * t) + float2(0, -20) * snap.x * snap.x;
            size = (0.040 + 0.045 * h.y) * (1 - 0.4 * t);
            streak = (float2((h.x - 0.5) * 9, 5 + 11 * h.y) * speed + float2(0, -40) * snap.x) * 0.022;
            power = snap.y * snap.y * (1 - t) * 3.4;
            tone = float3(1.0, 0.42, 0.09);
        } else {
            // 塵埃：懸在琴弦上方，照到光才看得見；高頻打擊讓其中幾顆閃一下。
            float n = float(iid - sparks);
            float3 h = hash31(n * 1.37 + 5.0), g = hash31(n * 2.11 + 77.0);
            float x = (h.x * 2 - 1) * 25, y = 3.5 + 11.5 * h.y;
            at = float2(x + f.drift.x * 1.6 * (g.x - 0.5) + f.drift.y * 0.8 * (g.y - 0.5), y + f.drift.z * 1.2 * (g.z - 0.5) + f.drift.w * 0.7 * (g.x - 0.5));
            float lit = luma(piano_field(x, field)) * exp(-(y - 3) / 7);
            float cone = exp(-pow((x + 14 - (y - 3) * 0.55) / 5.5, 2.0));
            float twinkle = 0;
            for (int i = 0; i < 6; i++) twinkle += f.snaps[i].y * exp(-f.snaps[i].x / 0.09) * step(0.90, fract(h.z * 7.3 + f.snaps[i].w * 5.7));
            power = 0.10 * cone + min(1.0, lit) * 0.7 + twinkle * 2.2 * f.state.w * (0.3 + 0.7 * f.state.x);
            power *= 1 - 0.7 * f.state.y;
            size = 0.035 + 0.045 * g.z * g.z;
            tone = mix(f.lamp.rgb, piano_tone(saturate((x + 26) / 52), f), saturate(lit * 2 + twinkle));
        }
        if (power < 0.01) return out;
        size = max(size, 1.1 / f.view.z);
        out.position = piano_clip(at + q * size * (streak.y == 0 ? float2(2.2) : float2(1.25, 2.2)) + streak * q.y, 90, f);
        out.a = float4(power, 0, 0, 0);
        out.tone = tone;
        return out;
    }
    fragment float4 piano_mote(PianoLightOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float &glow [[buffer(4)]]) {
        float d = dot(in.uv, in.uv);
        float3 c = (in.tone * exp(-d * 3.2) + (in.tone * 0.6 + 0.3) * exp(-d * 14)) * in.a.x * smoothstep(1.0, 0.6, d);
        if (glow > 0) return float4(c * 0.7, 0);
        return piano_glow(c) * edge_mask(in.position.xy / f.view.w, f.view.xy / f.view.w, 16);
    }

    // MARK: 音名
    vertex NoteGlyphOut piano_name_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]], const device NoteGlyph *glyphs [[buffer(1)]]) {
        return note_glyph_place(vid, glyphs[iid], f.view.xy);
    }
    fragment float4 piano_name(NoteGlyphOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) { return note_glyph_ink(in, atlas); }
    """
}
