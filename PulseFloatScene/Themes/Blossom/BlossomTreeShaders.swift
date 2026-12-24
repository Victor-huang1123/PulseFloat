/// 畫進「樹」貼圖的東西：枝幹、岸、垂枝的細枝、花、空中與水面的花瓣、露珠的亮點。
enum BlossomTreeShaders {
    static let source = """
    // MARK: 花

    struct BlossomOut {
        float4 position [[position]];
        float2 uv;
        float2 loose;               // 單片花瓣的圖集座標
        float3 tone [[flat]];       // 主色
        float4 light [[flat]];      // 受光、透光、單片的比例、不透明度
        float2 heart [[flat]];
        float far [[flat]];
    };

    inline float2 atlasUV(float sprite, float2 corner) {
        return (float2(fmod(sprite, 4.0), floor(sprite / 4)) + 0.5 + corner * 0.463) / 4;
    }

    vertex BlossomOut blossom_vertex(uint v [[vertex_id]], uint id [[instance_id]],
                                     constant BlossomFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                     constant Blossom *blossoms [[buffer(2)]], device const float4 *nodes [[buffer(3)]],
                                     constant uint4 &range [[buffer(4)]]) {
        constant Blossom &b = blossoms[range.x + id * range.y];
        int strand = int(b.seat.x);
        float4 info = nodes[strand * strandStride + 17];
        float2 seat = seatAt(nodes, b, b.seat.y), at = seat;
        float lean = onStrand(nodes, strand, b.seat.y).z;
        float size = b.look.x, angle = b.look.y - lean * 0.8, loose = 0, depth = b.more.x;
        float2 flip = 1, heart = 0;

        // 頻段的光由枝頭往下，一直亮到它的音量；前緣最亮。
        float reach = (seat.y - 0.09) / 0.70, level = info.x;
        float lit = smoothstep(level + 0.05, level - 0.10, reach) * smoothstep(0.02, 0.10, level);
        float lead = exp(-pow((reach - level + 0.03) / 0.055, 2.0)) * smoothstep(0.03, 0.14, level);
        float lamps = lampAt(seat) * f.state.x;
        // 亮起來的枝條光在花叢裡面：中間亮、兩側與前面的花是透光的瓣。
        float core = 1 - abs(b.more.z);
        float glow = 0.12 + 0.11 * (1 - f.state.z) * f.state.x + 0.12 * (fract(info.z * 37.7 + info.y * 11.3) - 0.5) * (0.4 + lit) + 0.50 * lamps * (0.55 + 0.6 * smoothstep(0.1, 0.65, seat.y)) * (0.72 + 0.28 * b.more.z * sign(1.45 - seat.x)) + lit * (0.20 + 0.30 * core) + lead * 0.22;
        // 大鼓：一道光跟著陣風的前緣由樹幹往兩側走。
        float away = shockAway(seat), wave = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            float front = 0.06 + k.x * 4.0;
            wave += k.y * k.y * exp(-pow((away - front) / (0.13 + 0.10 * k.x), 2.0)) * exp(-k.x * 2.4);
        }
        glow += min(1.0, wave) * 0.60 * audio.clock.w;
        if (audio.drop.y > 0) {
            // 震波的前緣最亮，掃過之後的花還亮著一會兒；整片樹冠是由內往外點亮，不是同時閃一下。
            float gap = shockFront(audio.drop.x) - away;
            float shock = (exp(-gap * gap / 0.012) + 0.55 * smoothstep(0.0, 0.08, gap) * exp(-max(gap, 0.0) / 0.7)) * exp(-audio.drop.x / 0.30) * audio.drop.y;
            glow += 0.62 * shock * min(1.3, audio.clock.w);
            size *= 1 + 0.30 * shock;
        }
        float spark = 0;
        for (int i = 0; i < 8; i++) {
            float2 d = seat - f.flash[i].xy;
            spark += f.flash[i].z * exp(-dot(d, d) / (f.flash[i].w * f.flash[i].w));
        }
        glow += min(spark, 1.2) * 0.75;
        size *= 1 + 0.16 * min(spark, 1.0);
        // 前面的亮、後面的沉進花叢裡。
        glow *= 0.76 + 0.24 * depth + 0.36 * (b.look.w - 0.5);

        // 亮處收斂，花瓣的層次才留得住。
        glow = glow < 0.55 ? glow : 0.55 + 0.34 * (1 - exp(-(glow - 0.55) / 0.34));

        // 屏息：花在枝頭鬆動、微微往上浮。
        float hush = f.state.y;
        at += float2(b.more.y - 0.5, -b.look.w) * 0.020 * hush * hush;

        if (audio.drop.y > 0) {
            Flight flight = blossomFlight(b, nodes, info, at, audio.drop.x, audio.drop.y);
            at = flight.at; size = mix(size, flight.size, flight.loose); angle = flight.angle - lean * 0.8 * (1 - flight.loose); flip = flight.flip;
            loose = flight.loose; heart = flight.heart;
            glow = mix(glow, flight.light, loose);
            depth = mix(depth, 0.5, loose);
            // 遠層分兩次畫：還在枝上的在樹幹後面，飛起來的要在前面。
            if ((range.z == 1 && loose > 0) || (range.z == 2 && loose <= 0)) size = 0;
        }

        float2 corner = float2(v & 1, v >> 1) * 2 - 1;
        float2 px = corner * size * 0.54 * f.place.z * f.view.z * flip;
        float c = cos(angle), s = sin(angle);
        BlossomOut out;
        out.position = toClip(f, toPixel(f, at) + float2(px.x * c - px.y * s, px.x * s + px.y * c));
        out.uv = atlasUV(b.look.z, corner);
        out.loose = atlasUV(14, corner);
        out.tone = bodyTone(f, mix(at.x / 2.6, 0.35, 0.35) + 0.10 * (b.look.w - 0.5));
        float back = 0.16 + 0.34 * lamps * 0.5 + 0.55 * lit + 0.3 * wave + spark * 0.5;
        out.light = float4(glow, mix(back, 0.55, loose), loose, nearEdge(f, toPixel(f, at), mix(0.05, 0.16, loose)));
        out.heart = heart;
        out.far = info.w < 0.5 ? 1 - loose : 0;
        return out;
    }

    fragment float4 blossom_fragment(BlossomOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]], texture2d<float> atlas [[texture(0)]]) {
        float4 s = in.light.z < 1 ? atlas.sample(mipClamp, in.uv, bias(in.far * 1.2 - 0.6)) : 0;
        if (in.light.z > 0) s = mix(s, atlas.sample(mipClamp, in.loose, bias(-0.6)), in.light.z);
        if (s.a < 0.004) return 0;
        float3 m = s.rgb / s.a;
        float light = in.light.x * (0.42 + 0.82 * m.r) + in.light.y * m.g * 0.30 * in.light.x;
        // 遠的一層沉進夜色裡，反差也小。
        light = mix(light, light * 0.62 + 0.05, in.far);
        float3 c = petalRamp(f, in.tone, light);
        float stamen = m.b * (1 - smoothstep(0.0, 0.35, m.g));
        float red = saturate(m.b - stamen + in.heart.x);
        float3 heart = f.heart.rgb * (0.30 + 0.85 * light);
        c = mix(c, heart, red * 0.62);
        c = mix(c, f.gold.rgb * (0.35 + 0.80 * light), max(stamen * 0.9, in.heart.y));
        float leaf = (1 - smoothstep(0.02, 0.10, m.g)) * (1 - smoothstep(0.02, 0.10, m.b));
        c = mix(c, f.moss.rgb * (0.5 + 1.7 * light), leaf);
        c = mix(c, mix(f.night.rgb, c, 0.80), in.far);
        return float4(softClip(c), 1) * s.a * in.light.w;
    }

    // MARK: 垂枝的細枝

    struct TwigOut { float4 position [[position]]; float side; float light [[flat]]; float width; };
    vertex TwigOut blossom_twig_vertex(uint v [[vertex_id]], uint id [[instance_id]],
                                       constant BlossomFrame &f [[buffer(0)]], device const float4 *nodes [[buffer(3)]],
                                       constant uint2 &range [[buffer(4)]]) {
        int strand = int(range.x + id), i = int(v >> 1);
        float4 n = nodes[strand * strandStride + i], info = nodes[strand * strandStride + 17];
        float side = float(v & 1) * 2 - 1, t = float(i) / 16;
        float width = max(0.55, mix(0.0032, 0.0011, t) * f.view.z) + 0.6;
        TwigOut out;
        out.position = toClip(f, toPixel(f, n.xy) + float2(cos(n.z), -sin(n.z)) * side * width);
        out.side = side * width;
        out.width = width;
        out.light = (0.12 + 0.30 * lampAt(n.xy) * f.state.x) * (info.w < 0.5 ? 0.6 : 1.0);
        return out;
    }
    fragment float4 blossom_twig(TwigOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]]) {
        float a = saturate(in.width - abs(in.side));
        return float4(f.bark.rgb * (0.35 + in.light * 1.6), 1) * a;
    }

    // MARK: 老幹

    struct BarkOut { float4 position [[position]]; float2 surface; float2 normal; float2 shape [[flat]]; float2 at; };
    struct BarkVertex { float4 place, shape; };
    vertex BarkOut blossom_bark_vertex(uint v [[vertex_id]], constant BlossomFrame &f [[buffer(0)]], constant BarkVertex *mesh [[buffer(2)]]) {
        BarkVertex m = mesh[v];
        float grow = 1 + 0.7 / max(0.6, m.shape.z * f.view.z);
        float2 at = m.place.xy + m.shape.xy * m.place.z * m.shape.z * (grow - 1);
        BarkOut out;
        out.position = toClip(f, toPixel(f, at));
        out.surface = float2(m.place.z * grow, m.place.w);
        out.normal = m.shape.xy;
        out.shape = m.shape.zw;
        out.at = at;
        return out;
    }
    fragment float4 blossom_bark(BarkOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        float x = in.surface.x, u = in.surface.y, r = in.shape.x, seed = in.shape.y;
        float a = smoothstep(1 + 0.8 / max(0.6, r * f.view.z), 1 - 0.8 / max(0.6, r * f.view.z), abs(x));
        // 樹根埋在岸裡，水線以下不畫。
        a *= smoothstep(waterline + 0.004, waterline, in.at.y);
        x = clamp(x, -1.0, 1.0);
        float around = asin(x * 0.98);
        // 樹皮：沿著枝幹扭轉的深溝，溝與溝之間再裂成塊。
        float2 q = float2(around * 2.6 + u * 5.5 + seed, u * 9);
        float warp = fbm(q * float2(1.0, 1.6) + seed, 3) - 0.5;
        float ridge = abs(sin((q.x + warp * 2.2) * 2.1));
        float crack = fbm(float2(q.x * 2.3, u * 34 + warp * 3), 3);
        float height = ridge * 0.65 + crack * 0.55;
        float slope = (ridge - 0.55) * 0.8;
        float3 n = normalize(float3(x + slope * 0.5, (crack - 0.45) * 0.9, sqrt(max(0.05, 1 - x * x))));
        float2 across = in.normal, along = float2(in.normal.y, -in.normal.x);
        float3 world = normalize(float3(across * n.x + along * n.y, n.z));
        // 三個光：左下的地燈、右下補光、上緣的月光。
        float lamp = f.state.x * lampAt(in.at) * 0.62;
        float left = max(0.0, dot(world, normalize(float3(-0.72, 0.42, 0.52)))), right = max(0.0, dot(world, normalize(float3(0.9, 0.25, 0.15))));
        float shade = 0.35 + 0.85 * smoothstep(0.2, 0.9, height);
        float3 c = f.bark.rgb * (0.20 + 2.6 * lamp * left) * shade + f.bark.rgb * f.lamp.rgb * 0.9 * lamp * pow(right, 2.0) * shade;
        c += f.body[1].rgb * 0.10 * pow(max(0.0, -world.y), 2.0) * shade;
        float moss = smoothstep(0.45, 0.75, fbm(float2(u * 13, around * 1.7) + seed * 3, 3) + 0.35 * -world.y) * smoothstep(0.010, 0.03, r);
        c = mix(c, f.moss.rgb * (0.20 + 1.1 * lamp * (left + 0.4 * right)) * (0.6 + 0.6 * crack), moss * 0.75);
        // 屏息與爆點時，樹幹裡還留著一點光。
        float ember = exp(-pow(distance(in.at, trunkHeart + float2(0.03, 0.06)) / 0.17, 2.0)) * saturate(1 - f.state.x);
        float3 inner = mix(f.lamp.rgb, f.body[1].rgb, 0.55);
        c += inner * ember * (0.05 + 0.75 * pow(saturate(1 - ridge), 4.0));
        // 爆點：光從樹皮的裂縫裡迸出來，命中的那一幀最亮。
        c += mix(inner, f.pale.rgb, 0.45) * audio.drop.y * exp(-audio.drop.x / 0.13) * (0.04 + 1.7 * pow(saturate(1 - ridge), 2.6) + 0.45 * left * shade) * exp(-pow(distance(in.at, trunkHeart) / 0.34, 2.0));
        c += inner * audio.beat.x * (0.04 + 0.40 * left + 0.25 * right) * shade * exp(-pow(distance(in.at, trunkHeart) / 0.28, 2.0)) * audio.clock.w;
        return float4(softClip(c), 1) * a;
    }

    // MARK: 岸

    fragment float4 blossom_bank(FullscreenOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        float2 p = toUnit(f, in.uv * f.view.xy);
        if (p.y < 0.70 || p.y > 0.84 || p.x < 1.0 || p.x > 2.5) return 0;
        float x = (p.x - 1.76) / 0.56;
        float hill = 0.055 * pow(max(0.0, 1 - x * x), 0.8) + 0.010 * (fbm(float2(p.x * 9, 1), 3) - 0.4) * smoothstep(1.0, 0.7, abs(x));
        // 草與苔的茸邊。
        float blade = hash21(float2(floor(p.x * 260), 3)) * 0.013 * smoothstep(1.0, 0.75, abs(x));
        float top = waterline + 0.004 - hill, pixel = 1 / f.view.z;
        float a = smoothstep(top - blade - pixel, top - blade + pixel * 1.5, p.y) * smoothstep(1.0, 0.94, abs(x));
        float foot = waterline + 0.006 + 0.006 * fbm(float2(p.x * 14, 7), 2);
        a *= smoothstep(foot + pixel, foot - pixel, p.y);
        if (a <= 0) return 0;
        float grain = fbm(p * float2(60, 110), 3), light = f.state.x * lampAt(p) * 0.55;
        float up = saturate((top + 0.03 - p.y) / 0.03);
        float3 c = f.moss.rgb * (0.16 + (0.30 + 0.60 * up) * light + (0.40 + 0.5 * audio.beat.x) * exp(-pow((p.x - 1.40) / 0.09, 2.0)) * f.state.x) * (0.45 + 1.1 * grain);
        c = mix(c, f.bark.rgb * 0.28, smoothstep(foot - 0.012, foot, p.y));
        return float4(c, 1) * a;
    }

    // MARK: 花瓣與亮點

    struct FlakeOut { float4 position [[position]]; float2 uv; float4 tone [[flat]]; float light [[flat]]; };
    struct Flake { float4 place, pose; };
    vertex FlakeOut blossom_flake_vertex(uint v [[vertex_id]], uint id [[instance_id]], constant BlossomFrame &f [[buffer(0)]],
                                         constant Flake *flakes [[buffer(2)]]) {
        Flake p = flakes[id];
        float2 corner = float2(v & 1, v >> 1) * 2 - 1;
        bool afloat = p.pose.y == 9;
        // 空中的花瓣繞兩個軸翻；浮在水上的攤平，只剩透視壓扁。
        float2 flip = afloat ? float2(1) : float2(0.28 + 0.72 * abs(cos(p.pose.x)), 0.45 + 0.55 * abs(sin(p.pose.y)));
        float2 px = corner * flip * p.place.z * f.view.z * (p.place.w > 0.5 ? 1.0 : 0.85);
        float c = cos(p.pose.z), s = sin(p.pose.z);
        px = float2(px.x * c - px.y * s, px.x * s + px.y * c) * float2(1, afloat ? 0.34 : 1);
        FlakeOut out;
        out.position = toClip(f, toPixel(f, p.place.xy) + px);
        out.uv = atlasUV(p.place.w > 0.5 ? 15 : 14, corner);
        float turn = afloat ? 0.55 : 0.42 + 0.45 * abs(cos(p.pose.x + 0.7));
        out.light = turn * (0.45 + 0.42 * f.state.x * min(1.4, lampAt(p.place.xy))) + (p.place.w > 0.5 ? 0.02 : 0.12);
        out.tone = float4(bodyTone(f, p.place.x / 2.6), p.pose.w * (p.place.w > 0.5 ? 0.34 : 1.0) * nearEdge(f, toPixel(f, p.place.xy), 0.09));
        return out;
    }
    fragment float4 blossom_flake(FlakeOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]], texture2d<float> atlas [[texture(0)]]) {
        float4 s = atlas.sample(mipClamp, in.uv, bias(-0.6));
        if (s.a < 0.004) return 0;
        float3 m = s.rgb / s.a;
        float light = in.light * (0.55 + 0.75 * m.r);
        float3 c = mix(petalRamp(f, in.tone.rgb, light), f.heart.rgb * light, m.b * 0.5);
        return float4(softClip(c), 1) * s.a * in.tone.a;
    }

    struct DewOut { float4 position [[position]]; float2 p; float4 tone [[flat]]; };
    vertex DewOut blossom_dew_vertex(uint v [[vertex_id]], uint id [[instance_id]], constant BlossomFrame &f [[buffer(0)]],
                                     constant GPUAudio &audio [[buffer(1)]], constant Blossom *blossoms [[buffer(2)]],
                                     device const float4 *nodes [[buffer(3)]], constant uint2 &range [[buffer(4)]]) {
        float4 snap = audio.snaps[id % 6];
        float3 h = hash31(snap.w * 917.0 + float(id) * 1.7);
        float2 corner = float2(v & 1, v >> 1) * 2 - 1, at;
        if ((id / 6) % 3 == 2) at = float2(0.2 + 2.2 * h.x, 0.815 + 0.12 * h.y);
        else {
            constant Blossom &b = blossoms[range.x + uint(h.x * float(range.y - range.x))];
            at = seatAt(nodes, b, b.seat.y) + float2(0, b.look.x * 0.3);
        }
        float power = snap.y > 0 ? (0.35 + 0.65 * snap.y) * exp(-snap.x / 0.07) * (1 - f.state.y) * audio.clock.w : 0;
        if (audio.drop.y > 0) power *= smoothstep(1.9, 2.4, audio.drop.x);
        float size = power > 0.02 ? (0.011 + 0.016 * h.z) * f.view.z * (0.7 + 0.3 * power) : 0;
        DewOut out;
        out.position = toClip(f, toPixel(f, at) + corner * size);
        out.p = corner;
        out.tone = float4(mix(f.pale.rgb, bodyTone(f, at.x / 2.6), 0.25), min(1.0, power));
        return out;
    }
    fragment float4 blossom_dew(DewOut in [[stage_in]]) {
        float2 q = abs(in.p);
        float r = length(in.p);
        float star = exp(-r * r * 22) + 0.55 * exp(-min(q.x, q.y) * 16) * pow(saturate(1 - r), 2.0);
        float a = saturate(star) * in.tone.a;
        return float4(in.tone.rgb, 1) * a;
    }
    """
}
