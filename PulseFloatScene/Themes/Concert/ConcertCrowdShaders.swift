/// 觀眾：五排剪影（被舞台的光勾邊）與手燈、手機。
enum ConcertCrowdShaders {
    static let source = """
    struct ConcertPerson { float4 place, look; };
    struct ConcertStick { float4 place, look, hand; };

    // 身上某一點（相對於頭的中心，公尺）在場館裡的位置；跳躍與左右搖擺對人和他手上的燈是同一個函數。
    inline float3 crowd_point(constant ConcertView &v, constant GPUAudio &audio, float4 place, float2 local, float phase, float depth) {
        float jump = stage_jump(audio, depth * 0.045 + phase * 0.02) * v.crowd.z * (0.7 + 0.6 * phase);
        float lean = v.crowd.x * cos(phase * 1.6) + v.crowd.y * sin(phase * 1.6);
        float high = max(0.0, local.y + 1);
        return float3(place.x + local.x * place.w + lean * 0.055 * high * high, place.y + local.y * place.w + jump, place.z);
    }

    struct PersonOut {
        float4 position [[position]];
        float2 uv, still;          // 姿勢與散場時的姿勢
        float2 pt;
        float3 light [[flat]];
        float depth [[flat]];
        float fine [[flat]];       // 一個像素在距離場裡是多少
    };
    vertex PersonOut concert_person_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                           device const ConcertPerson *people [[buffer(2)]], texture2d<float> glow [[texture(0)]]) {
        ConcertPerson p = people[i];
        float2 k = float2(id & 1, id >> 1);
        // 剪影圖只到腰，下面的身體是最後一列往下延伸。
        k.y *= 1.75;
        float2 local = float2(k.x * 1.3 - 0.65, 0.95 - k.y * 2);
        float3 s = stage_project(v, crowd_point(v, audio, p.place, local, p.look.y, p.look.w));
        PersonOut out;
        out.position = stage_clip(v, audio, s.xy);
        float pose = abs(p.look.x) - 1;
        float u = p.look.x < 0 ? 1 - k.x : k.x;
        out.uv = float2((pose + u) / 16, k.y);
        out.still = float2((p.look.z + u) / 16, k.y);
        out.pt = s.xy;
        float3 head = stage_project(v, p.place.xyz);
        out.light = stage_tone(glow.sample(linearZero, stage_uv(v, audio, float2(head.x, mix(97.0, 88.0, p.look.w))), level(0)).rgb * 1.5) * mix(0.45, 1.15, fract(p.look.y * 7.7));
        out.depth = p.look.w;
        out.fine = 1 / (0.24 * v.cam.z / s.z * p.place.w * v.frame.z);
        return out;
    }
    fragment float4 concert_person_fragment(PersonOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            texture2d<float> people [[texture(0)]]) {
        float up = 0.022;
        float d = people.sample(linearClamp, in.uv).r, above = people.sample(linearClamp, in.uv - float2(0, up)).r;
        if (v.mood.w < 1) {
            // 比燈光早一點放下手：輪廓很利，最後歸零的那一小步也看得出來。
            float pose = saturate((v.mood.w - 0.02) / 0.98);
            d = mix(people.sample(linearClamp, in.still).r, d, pose);
            above = mix(people.sample(linearClamp, in.still - float2(0, up)).r, above, pose);
        }
        float a = saturate((d - 0.5) / in.fine + 0.5);
        if (a <= 0) discard_fragment();
        // 頭頂與手臂上緣的勾邊光。
        float rim = saturate((d - above) * 7.5) * smoothstep(mix(0.84, 0.66, in.depth), 0.52, d);
        // 肩膀以下被前後的人擋住：只有頭與舉起的手勾邊，剪影才會連成一片。
        float open = smoothstep(0.64, 0.53, in.uv.y);
        rim *= open;
        float3 c = v.dark.rgb * mix(0.95, 0.22, in.depth) + in.light * (rim * mix(0.3, 0.85, in.depth) + 0.5 * pow(1 - in.depth, 1.5) * (0.1 + 0.9 * open));
        float2 frame = audio.view.xy / v.frame.z;
        float fade = saturate(stage_body(v, in.pt, 0.5) * 2.6) * edge_mask(in.position.xy / v.frame.z, frame, 12);
        return float4(min(c, 1.0), 1) * a * fade * 0.97;
    }

    struct StickOut {
        float4 position [[position]];
        float2 at;                // 相對於燈管中心（pt），y 沿著燈管
        float2 size [[flat]];     // 半徑、半長
        float3 color [[flat]];
        float phone [[flat]];
    };
    vertex StickOut concert_stick_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                         device const ConcertStick *sticks [[buffer(2)]]) {
        ConcertStick k = sticks[i];
        float phase = k.look.x, seed = k.look.y, kind = k.look.w, show = v.mood.w;
        StickOut out;
        out.position = float4(2, 2, 0, 1);
        // 散場後只剩幾根還亮著，垂在手邊。
        float left = step(fract(seed * 7.3), 0.17) * 0.42;
        float power = mix(left, 1.0, show);
        if (power < 0.01) return out;
        float2 hand = k.hand.xy + float2(0, 0.17 * v.crowd.w - 0.42 * (1 - show));
        float3 base = stage_project(v, crowd_point(v, audio, k.place, hand, phase, k.hand.w));
        float unit = v.cam.z / base.z * k.place.w;
        float swing = (v.crowd.x * cos(phase * 1.9) + v.crowd.y * sin(phase * 1.9)) * 0.62 * k.hand.z + (phase - 0.5) * 0.35 * (1 - v.mood.z);
        float2 axis = float2(sin(swing), -cos(swing));
        bool phone = kind > 0.5 && kind < 1.5;
        float2 half_size = phone ? float2(0.045, 0.085) * unit : float2(max(0.021 * unit, 0.5 / v.frame.z), (kind > 1.5 ? 0.06 : 0.17) * unit);
        if (phone) axis = float2(1, 0);
        float2 center = base.xy + (phone ? float2(0) : axis * half_size.y);
        float pad = max(half_size.x * 5.5, 1.6 / v.frame.z);
        float2 corner = float2(id & 1 ? 1 : -1, id & 2 ? 1 : -1) * (half_size + pad);
        out.at = corner;
        out.size = half_size;
        float2 at = center + axis * corner.y + float2(-axis.y, axis.x) * corner.x;
        out.position = stage_clip(v, audio, at);
        float hue = k.look.z;
        float3 tone = hue < 0.66 ? v.tone[0].rgb : hue < 0.88 ? v.tone[2].rgb : v.tone[3].rgb;
        if (phone) tone = mix(v.tone[3].rgb, float3(0.8, 0.88, 1), 0.5) * 0.36;
        float spark = step(0.90, hash21(float2(seed * 91, floor(audio.clock.x * 16)))) * audio.beat.w * v.mood.y * show;
        float beat = 0.62 + 0.34 * v.cell.y * v.mood.y + 0.3 * v.crowd.w + 0.9 * spark;
        float2 frame = audio.view.xy / v.frame.z, screen = center + float2(0, v.frame.y);
        float fade = smoothstep(0.04, 0.35, stage_body(v, center, 0.5)) * edge_mask(screen, frame, 14);
        out.color = tone * power * (kind > 1.5 ? 0.3 + 0.35 * seed : 0.9) * beat * fade;
        out.phone = phone;
        return out;
    }
    fragment float4 concert_stick_fragment(StickOut in [[stage_in]], constant ConcertView &v [[buffer(0)]]) {
        float px = 1 / v.frame.z;
        float2 q = abs(in.at) - in.size;
        float d = in.phone > 0.5 ? length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) : length(float2(in.at.x, max(0.0, abs(in.at.y) - in.size.y + in.size.x))) - in.size.x;
        float core = saturate(0.5 - d / px);
        float reach = max(in.size.x * 5.5, 1.6 * px);
        float halo = pow(saturate(1 - max(d, 0.0) / reach), 3.0) * (in.phone > 0.5 ? 0.12 : 0.42);
        float3 c = in.color * (core * 1.25 + halo);
        c += luma(in.color) * 0.35 * core;
        c = stage_tone(c * 1.5);
        return float4(c, max(c.r, max(c.g, c.b)));
    }
    """
}
