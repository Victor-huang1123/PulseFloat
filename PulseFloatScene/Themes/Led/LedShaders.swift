/// 點陣板的 MSL：每顆燈是一個小透鏡（熄著時是有反光的深色圓頂，看得見裡面的晶粒；亮的時候光由裡面出來），
/// 燈與燈之間是吃光的黑色面板，接得住鄰居漏出來的光。
enum LedShaders {
    static let source = GPUShader(VividPalette.msl + common + """
    // MARK: 燈與燈之間漏出來的光：每顆燈兩格的小貼圖
    fragment float4 led_spill_fragment(FullscreenOut in [[stage_in]], constant LedU &u [[buffer(0)]], const device LedLamp *lamps [[buffer(1)]]) {
        float2 g = float2(in.uv.x, 1 - in.uv.y) * u.cells.xy - 0.5;
        int2 home = int2(round(g)), most = int2(u.cells.xy) - 1;
        float3 sum = 0;
        for (int y = -3; y <= 3; y++) for (int x = -3; x <= 3; x++) {
            int2 c = home + int2(x, y);
            if (any(c < 0) || any(c > most)) continue;
            LedLamp lamp = lamps[c.y * int(u.cells.x) + c.x];
            float level = lamp.light.x;
            if (level <= 0) continue;
            float2 d = float2(c) - g;
            sum += vivid_pure(led_colour(u, lamp.light.z), 1.5) * level * level * (1 + 1.2 * lamp.light.y) * exp(-dot(d, d) * 0.62);
        }
        return float4(sum * 0.20, 1);
    }

    // MARK: 面板與燈（同一個實例串流，由遠到近）
    struct LedOut {
        float4 position [[position]];
        float2 q;                       // 面板：小板內的位置（px）；燈：以透鏡半徑為 1
        float2 wall;                    // 在整面牆上的位置（px）
        float4 light [[flat]]; float3 lean [[flat]];
        float3 sun [[flat]]; float3 eye [[flat]];
        float4 look [[flat]];           // 種類、不透明度、裂縫、是不是背面
        float2 half_ [[flat]];
    };

    vertex LedOut led_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LedU &u [[buffer(0)]], const device LedLamp *lamps [[buffer(1)]],
                             const device LedTile *tiles [[buffer(2)]], const device float4 *items [[buffer(3)]]) {
        float4 item = items[iid];       // 種類（0 面板、1 燈）、第幾塊小板、左／欄、下／列
        LedTile tile = tiles[int(item.y)];
        float2 side = float2(vid & 1, vid >> 1) * 2 - 1, middle = u.view.xy * 0.5;
        float pitch = u.grid.z;
        bool whole = u.look.x < 0.5, lamp = item.x > 0.5;
        // 小板在牆上的範圍（px）。
        float2 first = whole ? float2(0) : floor(float2(item.zw) / float2(6, 4)) * float2(6, 4);
        float2 span = whole ? u.cells.xy : min(float2(6, 4), u.cells.xy - first);
        float2 centre = u.grid.xy + float2(first.x + span.x * 0.5, u.cells.y - first.y - span.y * 0.5) * pitch;
        LedOut out;
        float2 local; float up = 0;
        out.light = 0; out.lean = 0; out.half_ = 0;
        float3 anchor;
        if (lamp) {
            LedLamp data = lamps[int(item.w * u.cells.x + item.z)];
            float2 at = u.grid.xy + float2(item.z + 0.5, u.cells.y - item.w - 0.5) * pitch;
            up = data.lean.x * pitch;
            float reach = 0.5 * pitch * 1.16;
            out.q = side * reach / u.grid.w;
            local = at - centre + side * reach;
            out.wall = at;
            out.light = data.light; out.lean = data.lean.xyz;
            anchor = tile.at.xyz + tile.x.xyz * (at - centre).x + tile.y.xyz * (at - centre).y;
        } else {
            // 最外圈的小板連著牆的外緣。
            float margin = u.look.y * (whole ? 1.0 : 1 - tile.y.w);
            float2 low = select(float2(0), float2(margin), first < 0.5), high = select(float2(0), float2(margin), first + span > u.cells.xy - 0.5);
            out.half_ = (span * pitch + low + high) * 0.5;
            out.q = side * (out.half_ + 2);
            local = out.q + float2(high.x - low.x, low.y - high.y) * 0.5;
            out.wall = centre + local;
            anchor = tile.at.xyz;
        }
        float3 p = tile.at.xyz + tile.x.xyz * local.x + tile.y.xyz * local.y + tile.z.xyz * up;
        float w = (u.view.w - p.z) / u.view.w;
        out.position = float4(p.xy / middle * float2(1, -1), 0.5 * w, w);
        // 光與眼睛換到小板自己的座標：板子翻動時反光跟著跑。
        float3 toSun = u.sun.xyz - anchor, toEye = float3(0, 0, u.view.w) - anchor;
        out.sun = normalize(float3(dot(toSun, tile.x.xyz), dot(toSun, tile.y.xyz), dot(toSun, tile.z.xyz)));
        out.eye = normalize(float3(dot(toEye, tile.x.xyz), dot(toEye, tile.y.xyz), dot(toEye, tile.z.xyz)));
        out.look = float4(item.x, tile.x.w, tile.y.w, out.eye.z < 0 ? 1.0 : 0.0);
        // 背對觀眾的燈不畫。
        if (lamp && out.eye.z < 0.02) out.position = float4(2, 2, 2, 1);
        return out;
    }

    inline float4 led_board(LedOut in, constant LedU &u, texture2d<float> spill) {
        float px = max(length(fwidth(in.q)) * 0.7, 1e-4), scale = u.view.z, crack = in.look.z;
        // 還貼在牆上時邊緣多留一點，相鄰的小板之間不會有縫。
        float d = sdBox(in.q, in.half_ + 0.8 * (1 - crack), crack * 2.5 * scale + (u.look.x < 0.5 ? u.look.z : 0.0));
        float2 c = u.view.xy * 0.5;
        float2 board = u.cells.xy * 0.5 * u.grid.z + u.look.y;
        float outer = sdBox(in.wall - c, board + 0.8, u.look.z);
        d = max(d, outer);
        float a = saturate(0.5 - d / px) * in.look.y;
        if (a <= 0) return 0;
        float3 tint = vivid(u.color, 0.55);
        if (in.look.w > 0.5) {
            // 背面：電路板，燈腳透著光，邊緣也有一圈。
            float2 cell = fract((in.q + in.half_) / u.grid.z) - 0.5;
            float pad = smoothstep(0.30, 0.08, length(cell));
            float3 back = u.deep.rgb * 1.2 + tint * (0.55 * pad * pad + 0.10 + 0.6 * exp(d / (1.4 * scale)));
            return float4(back, 1) * a;
        }
        float2 at = (in.wall - u.grid.xy) / (u.cells.xy * u.grid.z);
        float3 caught = spill.sample(linearClamp, at).rgb;
        // 緞面的黑：遠處的燈光在上面暈成一片，邊緣有一道細細的倒角。
        float pool = pow(saturate(in.sun.z), 1.5), bevel = max(exp(outer / (0.7 * scale)), crack * exp(d / (0.7 * scale)));
        float3 colour = u.deep.rgb * (0.75 + 0.7 * pool) + caught * 0.20;
        colour += (float3(0.10) + tint * 0.20) * bevel * (0.5 + 0.5 * saturate(-(in.wall.y - c.y) / board.y)) + tint * 0.7 * bevel * crack;
        return float4(colour, 1) * a;
    }

    inline float4 led_lens(LedOut in, constant LedU &u, texture2d<float> spill) {
        float r = length(in.q), px = max(length(fwidth(in.q)) * 0.7, 1e-4);
        float cover = saturate((1 - r) / px + 0.5), level = in.light.x, heat = saturate(in.light.y);
        float3 tint = led_colour(u, in.light.z), pure = vivid_pure(tint, 1.7);
        float2 out_ = in.q / max(r, 1e-3);
        float2 at = (in.wall - u.grid.xy) / (u.cells.xy * u.grid.z), step_ = 0.9 / u.cells.xy;
        // 圓頂的法線；被推歪的燈整顆歪過去。
        float dome = sqrt(saturate(1 - r * r));
        float3 n = normalize(float3(in.q * 0.92 + float2(in.lean.y, -in.lean.z) * 0.9, dome + 0.25));
        float3 half_ = normalize(in.sun + in.eye);
        float shine = pow(saturate(dot(n, half_)), 46.0), broad = pow(saturate(dot(n, half_)), 9.0);
        float fresnel = pow(1 - saturate(dot(n, in.eye)), 2.5);
        // 光穿過圓頂，在對面的內緣聚成一道月牙。
        float moon = pow(saturate(-dot(out_, in.sun.xy) / max(length(in.sun.xy), 0.15)), 2.0) * smoothstep(0.45, 0.85, r) * smoothstep(1.0, 0.88, r) * length(in.sun.xy);
        // 鄰居的光由那一側照進來。
        float3 around = spill.sample(linearClamp, at + out_ * step_ * float2(1, 1)).rgb;

        // 熄著的樣子：染色的深色玻璃、反射杯、中央的晶粒與一條金線（隨視角折射）。
        float3 glass = u.deep.rgb * 1.5 + pure * (0.045 + 0.05 * (1 - in.q.y) * 0.5) + float3(0.012);
        float cup = smoothstep(0.60, 0.52, r) * smoothstep(0.30, 0.42, r);
        float2 die = in.q * 1.05 + (in.eye.xy * 0.35 - float2(in.lean.y, -in.lean.z) * 0.6);
        float chip = saturate((0.17 - max(abs(die.x), abs(die.y))) / px + 0.5), wire = saturate((0.028 - abs(die.y + 0.10 * sin(die.x * 4.0))) / px + 0.5) * step(0.0, die.x) * step(die.x, 0.52);
        float3 dark = glass + float3(0.055, 0.050, 0.045) * cup + float3(0.30, 0.27, 0.20) * chip + float3(0.22, 0.17, 0.09) * wire;
        dark += tint * (0.42 * broad + 0.9 * moon) * 0.62 + around * (0.30 * smoothstep(0.35, 1.0, r) + 0.06) + fresnel * (0.10 + 0.12 * tint);

        // 亮著的樣子：白熱的芯、飽和的身體、更深的邊。
        float on = saturate(level * 1.6), core = exp(-r * r * mix(9.0, 4.2, saturate(level)));
        float3 body = mix(tint, pure, smoothstep(0.35, 1.0, r)) * mix(1.0, 0.34, r * r * r);
        float3 lit = body * level * 1.05 + vivid_hot(tint, 0.55 + 0.45 * heat) * core * level * (0.55 + 0.9 * heat + 0.35 * level);
        lit = mix(lit, vivid_hot(tint, heat) * level * 1.15, heat * 0.55 * smoothstep(1.1, 0.3, r));
        float3 colour = mix(dark, lit + dark * 0.35, on);
        // 鏡面的高光永遠在最上面；hi-hat 讓它整顆閃起來。
        float spark = in.light.w, star = spark * (exp(-r * r * 14.0) + 0.55 * exp(-abs(in.q.x) * 13.0 - in.q.y * in.q.y * 90.0) + 0.55 * exp(-abs(in.q.y) * 13.0 - in.q.x * in.q.x * 90.0));
        colour += (mix(tint, float3(1), 0.75)) * (shine * (1.05 + 0.6 * saturate(in.lean.x)) + 2.2 * star);
        float4 lens = float4(colour, 1) * cover;

        // 燈座：透鏡外一圈陰影，被推高的燈影子更寬；亮的時候這一圈反而映著光。
        float ring = saturate(1 - (r - 1) / (0.16 + 0.10 * saturate(in.lean.x)));
        float shade = ring * ring * (0.55 + 0.25 * saturate(in.lean.x)) * (1 - 0.7 * on);
        float3 halo = pure * level * level * ring * 0.30;
        float4 seat = float4(halo, max(shade, max(halo.r, max(halo.g, halo.b))));
        return (lens + seat * (1 - cover)) * in.look.y;
    }

    fragment float4 led_fragment(LedOut in [[stage_in]], constant LedU &u [[buffer(0)]], texture2d<float> spill [[texture(0)]]) {
        return in.look.x > 0.5 ? led_lens(in, u, spill) : led_board(in, u, spill);
    }

    // MARK: 合成
    fragment float4 led_bright_fragment(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float3 s = scene.sample(linearClamp, in.uv).rgb;
        float high = max(s.r, max(s.g, s.b));
        return float4(vivid_pure(s, 1.25) * smoothstep(0.55, 1.5, high) * min(1.0, 2.6 / max(high, 1.0)), 1);
    }
    fragment float4 led_finish_fragment(FullscreenOut in [[stage_in]], constant LedU &u [[buffer(0)]], texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float4 s = scene.sample(linearClamp, in.uv);
        float2 size = u.view.xy / u.view.z;
        float edge = edge_mask(in.uv * size, size, 12);
        if (!is_null_texture(glow)) {
            float4 g = vivid_light(glow.sample(linearZero, in.uv).rgb, u.look.w);
            g *= edge;
            s.rgb += g.rgb * (1 - 0.5 * saturate(max(s.r, max(s.g, s.b))));
            s.a = s.a + g.a * 0.95 * (1 - s.a);
        }
        float peak = max(s.r, max(s.g, s.b));
        if (peak > 0.85) {
            float t = 0.85 + 0.15 * (1 - exp(-(peak - 0.85) / 0.35));
            s.rgb = mix(s.rgb * (t / peak), float3(t), saturate((peak - 1.35) * 0.30));
        }
        s.a = saturate(max(s.a, max(s.r, max(s.g, s.b))));
        s *= mix(1.0, edge, u.cells.z);
        return dither(min(s, 1.0), in.position.xy);
    }
    """)

    private static let common = """
    struct LedU {
        float4 view;     // 寬、高 px、每 pt 像素數、眼睛到牆面的距離 px
        float4 grid;     // 第一格的左、上、間距、透鏡半徑（px）
        float4 cells;    // 欄、列、邊緣淡出
        float4 look;     // 拆開的程度、面板比燈多出多少、面板的圓角（px）、光暈的強度
        float4 sun;      // 那盞慢慢走的燈（px，原點在畫面中央）
        float4 deep;     // 面板的黑
        float4 color[5];
    };
    struct LedLamp { float4 light; float4 lean; };   // 亮度、白熱、配色位置、閃光；推高、歪 x、歪 y
    struct LedTile { float4 x, y, z, at; };          // 三個軸與位置；w 是不透明度、裂縫、閃光

    // 配色；超出 0…1 的部分轉到鄰近的色相。中性配色繞著灰軸轉，不會冒出顏色。
    inline float3 led_colour(constant LedU &u, float x) {
        float3 c = vivid(u.color, x);
        float turn = 1.25 * (max(x - 1.0, 0.0) + min(x, 0.0));
        if (turn == 0) return c;
        float3 axis = float3(0.57735);
        float high = max(c.r, max(c.g, c.b));
        c = max(c * cos(turn) + cross(axis, c) * sin(turn) + axis * dot(axis, c) * (1 - cos(turn)), 0.02);
        return c * max(high, 0.8) / max(c.r, max(c.g, c.b));
    }

    """
}
