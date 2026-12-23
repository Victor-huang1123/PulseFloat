/// 時空隧道的 MSL（自動接在 `GPUShaders.common` 後面）。
///
/// 單位：隧道半高為 1，鏡頭在原點看向 +z；截面是圓角矩形，沿 z 有平滑的彎曲 C(z) = z²(a + b z)。
/// 牆面切成面板（環 × 頻道），每塊面板依頻段往內凸出；射線先跳到凸起範圍，再細步進找到真正的交點，遮蔽才正確。
enum TunnelShaders {
    static let source = GPUShader("""
    constant int LANES = \(TunnelMotion.lanes);
    constant int ROWS = \(TunnelMotion.rows);

    // 與 Swift 的 TunnelUniforms 逐位元相同。
    struct TunnelUniforms {
        float4 shape;   // 截面半寬、半高、圓角半徑
        float4 bend;    // C(z) 的 a.xy、b.xy
        float4 look;    // 視線偏移 xy、視野推近量、環長
        float4 depth;   // 最近一環的相位（0…環長）、出口距離、最大凸起、亮度 0…1
        float4 light;   // 出口閃亮、最近一環閃亮、每像素的視角斜率、邊緣淡出 pt
        float4 portal;  // 出口的光（sRGB）；w 最近一環的環號（取餘數）
        float4 deep;    // 深色薄紗（sRGB）
        // 以下只有張力與爆點（staged）使用。
        float4 warp;    // 躍遷 0…1、張力 0…1、截面變形 0…1、飛行距離（取 128 的餘數）
        float4 form;    // 變形的截面：角數、外半徑、內半徑、每單位深度的扭轉
        float4 stage;   // 炸開的光的深度（負值沒有）、一幀飛過的距離、閃亮、色散裡真正光譜的比例
    };

    struct TunnelHit {
        float z, s, row, lane, height;   // 深度、周長座標 0…1、環號、頻道 0…LANES-1（帶左右）、凸起高度
        float side;                      // 0 右、1 左
        float inside;                    // 到牆面的有號距離（空中為負）
        float face;                      // 0 面板正面、1 面向觀者的端面、2 側面
        float2 q, normal;                // 截面座標、朝內的法線
    };

    inline float2 path_at(constant TunnelUniforms &u, float z) { return z * z * (u.bend.xy + u.bend.zw * z); }

    \(TunnelDropShader.source)

    // 周長座標：0 是地板中央（低音），1 是天花板中央（高音），左右對稱。
    inline float perimeter(float2 q, float2 core, float r, thread float2 &normal) {
        float x = abs(q.x), side = q.x < 0 ? -1.0 : 1.0, quarter = r * PI * 0.5;
        float total = 2.0 * (core.x + core.y + quarter);
        float2 over = float2(x, abs(q.y)) - core;
        if (over.x > 0 && over.y > 0) {
            float angle = atan2(over.y, over.x) * r;
            normal = -normalize(float2(over.x * side, q.y < 0 ? -over.y : over.y));
            return (q.y > 0 ? core.x + quarter - angle : core.x + quarter + 2.0 * core.y + angle) / total;
        }
        if (over.y > over.x) {
            normal = float2(0, q.y > 0 ? -1 : 1);
            return (q.y > 0 ? x : total - x) / total;
        }
        normal = float2(-side, 0);
        return (core.x + quarter + core.y - q.y) / total;
    }

    inline float2 cell_at(constant float2 *cells, float row, float lane, float side) {
        return cells[(int(clamp(row, 0.0, float(ROWS - 1))) * 2 + int(side)) * LANES + int(clamp(lane, 0.0, float(LANES - 1)))];
    }

    // 沿射線在 z 的位置；回傳 > 0 表示已經進到牆或面板裡。
    template <bool staged> inline float probe(constant TunnelUniforms &u, constant float2 *cells, float2 p, float z, thread TunnelHit &h) {
        h.z = z;
        h.q = p * z - path_at(u, z);
        if (staged) h.q = morphed(u, h.q, z);
        float2 core = u.shape.xy - u.shape.z;
        h.inside = sdBox(h.q, u.shape.xy, u.shape.z);
        h.s = perimeter(h.q, core, u.shape.z, h.normal);
        h.lane = floor(h.s * float(LANES));
        h.side = h.q.x < 0 ? 1 : 0;
        h.row = floor((z + u.depth.x) / u.look.w);
        h.height = cell_at(cells, h.row, h.lane, h.side).x;
        return h.inside + h.height;
    }

    // 兩次取樣之間跨過面板邊界時，射線可能已經打中途中那一塊的角落：在邊界上補算，否則稜線會有鋸齒缺口。
    // 回傳邊界前的 z（打中時），否則 -1。平面上周長座標與距離對 z 都是線性，補算是精確的。
    inline float clipped_corner(constant TunnelUniforms &u, constant float2 *cells, thread const TunnelHit &from, thread const TunnelHit &to) {
        if (from.inside < -u.depth.z * 1.6) return -1;
        bool rows = from.row != to.row, lanes = from.lane != to.lane && from.side == to.side;
        if (!rows && !lanes) return -1;
        float byRow = rows ? ((from.row + 1.0) * u.look.w - u.depth.x - from.z) / (to.z - from.z) : 1.0;
        float edge = (max(from.lane, to.lane)) / float(LANES);
        float byLane = lanes ? saturate((edge - from.s) / (to.s - from.s)) : 1.0;
        float first = min(byRow, byLane), second = max(byRow, byLane), at = -1;
        if (mix(from.inside, to.inside, first) + from.height > 0) {
            at = first;
        } else if (rows && lanes) {
            float2 between = byRow < byLane ? cell_at(cells, to.row, from.lane, from.side) : cell_at(cells, from.row, to.lane, from.side);
            if (mix(from.inside, to.inside, second) + between.x > 0) at = second;
        }
        return at < 0 ? -1 : mix(from.z, to.z, at) - 1e-4;
    }

    // 盒形覆蓋率：半寬 w 的線落在寬 e 的像素裡的比例。
    inline float coverage(float d, float w, float e) {
        return saturate((min(d + e * 0.5, w) - max(d - e * 0.5, -w)) / max(e, 1e-5));
    }

    struct TunnelColor { float4 color; float3 glow; };

    // staged：張力或爆點。分成兩支，平常的畫面與成本才完全不變。
    template <bool staged> inline TunnelColor shade(float2 p, constant TunnelUniforms &u, constant GPUAudio &audio, constant float2 *cells, float stepSize, bool spill) {
        float exit = u.depth.y, bright = u.depth.w, amount = audio.clock.w;
        TunnelHit h, last;
        h.normal = float2(0, 1); h.s = 0; h.row = 0; h.side = 0; h.face = 0;
        // 先跳到凸起範圍的內緣（比圓角再縮一點，一定還在空中）。
        float2 room = max(u.shape.xy - u.depth.z - u.shape.z * 0.32, 0.08);
        float strict = 1;
        if (staged && u.warp.z > 0) {
            // 變形後的距離在窄的方向會高估：起點與步伐都保守一點。
            room = min(room, float2(max(0.2, (u.form.z - u.depth.z) * 0.62)));
            strict = 1 - 0.42 * u.warp.z;
        }
        float2 rate = abs(p) + 1e-4;
        float z = min(min(room.x / rate.x, room.y / rate.y), exit) * 0.55;
        float before = z, g = probe<staged>(u, cells, p, z, h);
        last = h;
        int i = 0;
        while (g <= 0 && z < exit && i < 44) {
            before = z;
            last = h;
            float speed = max(length(p - z * (2.0 * u.bend.xy + 3.0 * u.bend.zw * z)), 0.02);
            float reach = -h.inside - u.depth.z;
            z = min(exit, z + min(max(stepSize, reach * 0.94 * strict) / speed, 0.22 + 0.05 * z));
            g = probe<staged>(u, cells, p, z, h);
            if (g <= 0) {
                float corner = clipped_corner(u, cells, last, h);
                if (corner > before) { z = corner; g = max(probe<staged>(u, cells, p, z, h), 1e-5); }
            }
            i++;
        }

        float3 hazeColor = u.portal.rgb;
        TunnelColor out;
        if (g <= 0) {
            // 出口：柔和的光面，邊緣稍暗，讓它像一個開口而不是貼上去的方塊。
            float edge = -sdBox(h.q, u.shape.xy, u.shape.z);
            float core = exp(-dot(h.q / u.shape.xy, h.q / u.shape.xy) * 1.5) * smoothstep(0.0, 0.5, edge);
            float3 c = hazeColor * (0.86 + 0.14 * core + 0.30 * u.light.x);
            c = softClip(mix(c, float3(1), 0.80 * core)) * (0.90 + 0.10 * bright);
            if (staged) c = softClip(mix(c, u.deep.rgb * 0.8 + hazeColor * 0.10, 0.94 * u.warp.y) + warp_star(p - path_at(u, exit) / exit, u, audio));
            out.color = float4(c, 1);
            out.glow = c * (0.55 + 0.6 * u.light.x);
            return out;
        }
        float a = before, b = z;
        i = 0;
        while (i < 8) {
            float m = (a + b) * 0.5;
            TunnelHit t = h;
            if (probe<staged>(u, cells, p, m, t) > 0) { b = m; h = t; } else { a = m; last = t; }
            i++;
        }
        z = h.z;
        // 相鄰面板一樣高時沒有端面；只看環號會在接縫上留下鋸齒點。
        bool step = h.height - last.height > 0.010;
        h.face = !step ? 0.0 : (h.row != last.row ? 1.0 : 2.0);

        float2 cell = cell_at(cells, h.row, h.lane, h.side);
        float level = cell.y;
        float tone = (h.lane + 0.5) / float(LANES);
        float3 hue = palette3(audio.color, tone);
        float total = 2.0 * (u.shape.x + u.shape.y) + (PI - 4.0) * u.shape.z;
        float laneSize = total / float(LANES), rowSize = u.look.w;
        float footS = u.light.z * z;
        float footZ = footS * z / max(0.12, dot(-h.normal, h.q));
        // 躍遷時快門拖出的模糊：橫向的接縫化開，只留下往前延伸的線。
        if (staged) footZ += u.stage.y;
        float fs = h.s * float(LANES) - h.lane;
        float fz = (z + u.depth.x) / rowSize - h.row;
        float toS = min(fs, 1.0 - fs) * laneSize, toZ = min(fz, 1.0 - fz) * rowSize;

        // 遠處的細節化進霧裡，不留下閃爍的細線。
        float fog = 1.0 - exp(-pow(z / (exit * 0.62), 2.2));
        float3 light = 0;
        float seed = hash21(float2(fmod(h.row + u.portal.w, 4096.0), h.lane + h.side * 31.0 + 7.0));
        float gap = 0.0;
        if (staged && u.warp.x > 0) {
            // 配色沿著牆往鏡頭奔跑。
            float run = fract(tone * 0.5 + (z + u.warp.w) / 32.0);
            float3 paint = mix(palette3(audio.color, abs(run * 2 - 1)), warp_shift(u, audio, 0.98 - z * 0.20), 0.85);
            hue = mix(hue, paint, 0.9 * smoothstep(0.0, 0.6, u.warp.x));
            seed = mix(seed, 0.5, smoothstep(0.0, 0.4, u.warp.x));
        }

        float2 toPortal = -h.q;
        float away = exit - z + 0.4;
        float distance2 = dot(toPortal, toPortal) + away * away;
        if (h.face == 0) {
            // 面板之間是深色的縫，邊框內側一圈細光；少數面板中央橫嵌一條燈（與放射狀的星芒垂直，不會混淆）。
            gap = max(coverage(toS, 0.014, footS), coverage(toZ, 0.014, footZ));
            float inS = toS - 0.034, inZ = toZ - 0.034;
            float rimS = coverage(inS, 0.010, footS) * smoothstep(-footZ, footZ, inZ + 0.01);
            float rimZ = coverage(inZ, 0.010, footZ) * smoothstep(-footS, footS, inS + 0.01);
            float inner = max(min(inS, inZ), 0.0);
            light += hue * max(rimS, rimZ) * (0.16 + 1.10 * level);
            light += hue * exp(-inner / 0.055) * (0.02 + 0.26 * level) * (1.0 - gap);
            light += hue * level * (0.05 + 0.32 * level) * (1.0 - gap);
            if (seed > 0.80) {
                float bar = coverage(abs(fz - 0.5) * rowSize, 0.020, footZ) * smoothstep(0.24 * laneSize - footS, 0.24 * laneSize + footS, toS);
                float spread = exp(-abs(fz - 0.5) * rowSize / 0.09) * smoothstep(0.08, 0.36, toS / laneSize);
                light += mix(hue, hazeColor, 0.55) * (bar * (0.42 + 1.1 * level) + spread * (0.05 + 0.25 * level));
            }
            // 出口灑在牆上的光：漫射加上掠射時的鏡面反射。
            float diffuse = saturate(dot(h.normal, toPortal)) / (distance2 * sqrt(distance2)) * 5.0;
            float3 ray = normalize(float3(p, 1));
            float3 mirrored = reflect(ray, float3(h.normal, 0));
            float shine = pow(saturate(dot(mirrored, normalize(float3(toPortal, away)))), 26.0);
            light += hazeColor * (diffuse * 0.35 + shine * 0.26) * (1.0 + 0.6 * u.light.x);
            if (spill) {
                // 比自己高的鄰居，側面的光會落在這塊面板的邊上。
                float2 beside = cell_at(cells, h.row, h.lane + (fs < 0.5 ? -1.0 : 1.0), h.side);
                float2 behind = cell_at(cells, h.row + 1.0, h.lane, h.side);
                light += hue * beside.y * saturate((beside.x - h.height) * 7.0) * exp(-toS / 0.09) * 0.55;
                light += hue * behind.y * saturate((behind.x - h.height) * 7.0) * exp(-(1.0 - fz) * rowSize / 0.12) * 0.65;
            }
        } else {
            // 光從接縫裡漏出來：端面越靠近牆底越亮，頂緣一條細邊。
            float top = max(0.0, h.height + sdBox(h.q, u.shape.xy, u.shape.z));
            float down = saturate(top / max(h.height, 0.02));
            float rim = coverage(top, 0.010, footS);
            float body = h.face == 1 ? 1.0 : 0.62;
            light += mix(hue, hazeColor, 0.5 * down * down * level) * (0.06 + 1.15 * level) * body * (0.14 + 0.86 * down * sqrt(down)) + hue * rim * (0.16 + 0.8 * level);
        }

        // 大鼓：一圈光從出口衝到鏡頭。端面只在光圈已經通過（光在觀者這一側）時被照亮。
        i = 0;
        while (i < 6) {
            float strength = audio.kicks[i].y, t = audio.kicks[i].x / 0.42;
            if (strength > 0 && t < 1.35) {
                float at = exit * pow(0.62 / exit, t);
                float width = 0.03 + 0.055 * at, d = (z - at) / width;
                float front = exp(-d * d), tail = d > 0 ? exp(-d * 0.30) : exp(d * 2.2);
                float facing = h.face == 0 ? front + 0.30 * tail * (1.0 - 0.6 * gap) : 0.8 * front + (d > 0 ? 0.80 * tail : 0.0);
                float force = strength * strength * min(amount, 1.3) * smoothstep(1.35, 1.0, t);
                // 躍遷時光框已經很亮：大鼓的光圈收窄、不留大片餘光，靠近鏡頭才不會洗成一片白。
                if (staged) { facing = mix(facing, front, u.warp.x); force *= 1 - 0.55 * u.warp.x * smoothstep(5.0, 1.5, at); }
                light += (mix(hue, hazeColor, 0.75) * front * 1.25 + mix(hue, hazeColor, 0.25) * (facing - front * 0.6)) * force;
            }
            i++;
        }
        // 最近的一環在打下的瞬間就亮。
        float near = exp(-pow((z - 1.75) / 0.42, 2.0));
        light += hue * near * u.light.y * (h.face == 0 ? 0.20 + 1.3 * exp(-min(toS, toZ) / 0.05) : 0.75);

        float dim = 1;
        if (staged) {
            // 張力：牆退進黑暗，只留面板的輪廓；光都收進盡頭那一點。
            dim = 1 - 0.80 * u.warp.y;
            light *= 1 - 0.55 * u.warp.y;
            if (u.warp.x > 0) {
                light *= 1 - 0.62 * smoothstep(0.0, 0.5, u.warp.x);
                light += mix(hue, float3(1), 0.25) * warp_tracks(u, h.s, h.side, z, footS / total) * u.warp.x * 1.2;
                float2 frame = warp_frame(u, h.q, z, footS);
                light += (mix(hue, hazeColor, 0.22) * frame.x * (0.55 + 0.75 * smoothstep(1.0, 4.0, z)) * smoothstep(0.1, 0.6, u.warp.x) + mix(hue, float3(1), 0.45) * frame.y * 0.95) * max(u.warp.z, 0.0);
            }
            if (u.stage.x > 0) {
                // 炸開的光：波前掃過整條隧道，後面拖著一大段餘光。
                float d = (z - u.stage.x) / (0.10 + 0.16 * u.stage.x);
                light += mix(hue, hazeColor, 0.7) * (d > 0 ? exp(-d * 0.35) : exp(d * 2.5)) * u.stage.z * 1.6;
            }
        }
        light *= (0.72 + 0.28 * bright) * (1.0 - 0.75 * gap);
        float3 veil = (u.deep.rgb * (h.face == 0 ? 1.0 : 0.7) + hue * 0.02) * (1.0 - 0.6 * gap) * (0.75 + 0.5 * seed);
        float veilAlpha = mix(0.76, 0.97, fog);
        float3 haze = hazeColor * mix(0.10, 0.62, smoothstep(0.35, 1.0, fog)) * (0.62 + 0.38 * bright + 0.35 * u.light.x);
        if (staged) haze *= dim;
        float3 lit = light * (1.0 - fog);
        float3 c = veil * veilAlpha * (1.0 - fog) + haze * fog + lit;
        // 空氣中的光：出口周圍的柔光隨視線距離散開。
        float2 off = p - path_at(u, exit) / exit;
        float beam = (exp(-length(off * float2(0.75, 1.0)) * 6.0) + 0.30 * exp(-abs(off.y) * 16.0 - abs(off.x) * 1.5)) * smoothstep(1.0, exit, z);
        if (staged) {
            beam *= dim + 0.9 * u.stage.z;
            c += warp_star(off, u, audio);
        }
        c += hazeColor * beam * (0.50 + 0.18 * bright + 0.45 * u.light.x);
        c = softClip(c);
        out.color = float4(c, max(veilAlpha, max(c.r, max(c.g, c.b))));
        out.glow = lit * 0.85 + haze * fog * 0.30;
        return out;
    }

    struct TunnelOut {
        float4 color [[color(0)]];
        float4 glow [[color(1)]];
    };

    inline float2 slope_at(float2 pixel, constant TunnelUniforms &u, constant GPUAudio &audio) {
        return (pixel - audio.view.xy * 0.5) * u.light.z * (1.0 - u.look.z) + u.look.xy;
    }

    inline float mouth(float2 pixel, constant TunnelUniforms &u, constant GPUAudio &audio) {
        return edge_mask(pixel / audio.view.z, audio.view.xy / audio.view.z, u.light.w);
    }

    fragment TunnelOut tunnel_high(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                                   constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        TunnelColor a = shade<false>(slope_at(in.position.xy + float2(-0.25, -0.2), u, audio), u, audio, cells, 0.036, true);
        TunnelColor b = shade<false>(slope_at(in.position.xy + float2(0.25, 0.2), u, audio), u, audio, cells, 0.036, true);
        float mask = mouth(in.position.xy, u, audio);
        TunnelOut out;
        out.color = dither((a.color + b.color) * 0.5 * mask, in.position.xy);
        out.glow = float4((a.glow + b.glow) * 0.5 * mask, 0);
        return out;
    }

    fragment TunnelOut tunnel_medium(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                                     constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        TunnelColor a = shade<false>(slope_at(in.position.xy, u, audio), u, audio, cells, 0.040, true);
        float mask = mouth(in.position.xy, u, audio);
        TunnelOut out;
        out.color = dither(a.color * mask, in.position.xy);
        out.glow = float4(a.glow * mask, 0);
        return out;
    }

    fragment float4 tunnel_low(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                               constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        TunnelColor a = shade<false>(slope_at(in.position.xy, u, audio), u, audio, cells, 0.05, false);
        return dither(a.color * mouth(in.position.xy, u, audio), in.position.xy);
    }

    // MARK: 躍遷：同樣三種畫質，多了變形、光軌與空中的星芒。

    inline float4 warped(float4 color, float3 stars) {
        float3 c = color.rgb * (1 - 0.5 * saturate(max(stars.r, max(stars.g, stars.b)))) + stars;
        c = softClip(c);
        return float4(c, max(color.a, max(c.r, max(c.g, c.b))));
    }

    fragment TunnelOut tunnel_high_warp(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                                        constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        TunnelColor a = shade<true>(slope_at(in.position.xy + float2(-0.25, -0.2), u, audio), u, audio, cells, 0.036, true);
        TunnelColor b = shade<true>(slope_at(in.position.xy + float2(0.25, 0.2), u, audio), u, audio, cells, 0.036, true);
        float3 stars = warp_stars(slope_at(in.position.xy, u, audio), u, audio);
        float mask = mouth(in.position.xy, u, audio);
        TunnelOut out;
        out.color = dither(warped((a.color + b.color) * 0.5, stars) * mask, in.position.xy);
        out.glow = float4(((a.glow + b.glow) * 0.5 + stars * 0.8) * mask, 0);
        return out;
    }

    fragment TunnelOut tunnel_medium_warp(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                                          constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        float2 p = slope_at(in.position.xy, u, audio);
        TunnelColor a = shade<true>(p, u, audio, cells, 0.040, true);
        float3 stars = warp_stars(p, u, audio);
        float mask = mouth(in.position.xy, u, audio);
        TunnelOut out;
        out.color = dither(warped(a.color, stars) * mask, in.position.xy);
        out.glow = float4((a.glow + stars * 0.8) * mask, 0);
        return out;
    }

    fragment float4 tunnel_low_warp(FullscreenOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]],
                                    constant GPUAudio &audio [[buffer(1)]], constant float2 *cells [[buffer(2)]]) {
        float2 p = slope_at(in.position.xy, u, audio);
        TunnelColor a = shade<true>(p, u, audio, cells, 0.05, false);
        return dither(warped(a.color, warp_stars(p, u, audio)) * mouth(in.position.xy, u, audio), in.position.xy);
    }

    // MARK: 星芒流線

    struct StreakOut {
        float4 position [[position]];
        float2 along;                    // x 橫向 −1…1、y 頭 0 → 尾 1
        float alpha;
    };

    vertex StreakOut streak_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant TunnelUniforms &u [[buffer(0)]],
                                   constant GPUAudio &audio [[buffer(1)]], constant float4 *streaks [[buffer(2)]]) {
        float4 s = streaks[instance];            // 截面位置 xy、深度、亮度
        float along = float(id >> 1), across = float(id & 1) * 2.0 - 1.0;
        float head = max(0.35, s.z), tail = head * 1.75 + 0.5;
        float2 a = (s.xy + path_at(u, head)) / head, b = (s.xy + path_at(u, tail)) / tail;
        float scale = 1.0 / (u.light.z * (1.0 - u.look.z));
        a = (a - u.look.xy) * scale;
        b = (b - u.look.xy) * scale;
        float2 dir = (a - b) / max(length(a - b), 1e-3);
        float half_width = audio.view.z * clamp(1.1 / sqrt(head), 0.45, 1.2) + 0.5;
        float2 at = mix(a, b, along) + float2(-dir.y, dir.x) * across * half_width;
        StreakOut out;
        out.position = float4(at / (audio.view.xy * 0.5) * float2(1, -1), 0, 1);
        out.along = float2(across, along);
        out.alpha = s.w;
        return out;
    }

    inline float4 streak_color(StreakOut in, constant TunnelUniforms &u, constant GPUAudio &audio) {
        float body = (1.0 - in.along.x * in.along.x) * pow(1.0 - in.along.y, 1.3) * smoothstep(0.0, 0.04, in.along.y);
        float a = body * in.alpha * mouth(in.position.xy, u, audio);
        return float4(mix(u.portal.rgb, float3(1), 0.35 * (1.0 - in.along.y)) * a, a);
    }

    fragment TunnelOut streak_fragment(StreakOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        float4 c = streak_color(in, u, audio);
        TunnelOut out;
        out.color = c;
        out.glow = float4(c.rgb * 0.7, 0);
        return out;
    }

    fragment float4 streak_flat(StreakOut in [[stage_in]], constant TunnelUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        return streak_color(in, u, audio);
    }
    """)
}
