/// 天空、富士山、畫題、船、飛沫、鋪滿畫面的白沫，以及最後把顏色壓進和紙的 MSL。
enum UkiyoSceneShaders {
    static let scene = """
    // MARK: 天空與遠景

    // 富士山的輪廓：山頂平、山腳長長地張開。x 以半寬為 1，回傳 0…1 的高度。
    inline float uk_fuji(float x) {
        float a = abs(x - 0.02 * sin(x * 9));
        float slope = pow(saturate(1 - a), 1.62);
        return min(slope, 0.835 + 0.012 * sin(x * 70));
    }
    // 畫裡的橫霞：圓頭的長條疊在一起。
    inline float uk_mist(float2 p, float2 at, float reach, float r) { return sdSegment(p, at - float2(reach, 0), at + float2(reach, 0)) - r; }

    fragment float4 ukiyo_backdrop_fragment(FullscreenOut in [[stage_in]], constant UkView &v [[buffer(0)]], texture2d<float> title [[texture(0)]]) {
        float2 size = v.frame.xy, p = in.uv * size;
        float px = 1 / v.frame.z, lift = size.y - 155, horizon = v.sea.x;
        float3 paper = v.ink[0].rgb, key = v.ink[1].rgb, mid = v.ink[3].rgb, pale = v.ink[4].rgb;

        // 暈染：天頂的顏色用濕刷子往下抹開，天際一抹暖色。
        float brush = (vnoise(float2(p.x * 0.012, p.y * 0.9)) - 0.5) * 0.09 + (vnoise(float2(p.x * 0.05, p.y * 2.3) + 40) - 0.5) * 0.05;
        float reach = mix(46, 100, v.mood.z) + lift * 0.7, down = saturate((p.y - 4) / reach + brush);
        float3 c = mix(paper, v.ink[9].rgb, smoothstep(horizon - 46, horizon + 2, p.y) * 0.85);
        c = mix(c, v.ink[8].rgb, (0.92 + 0.08 * v.mood.z) * pow(1 - down, 1.7));

        // 橫霞留白。
        float mist = min(uk_mist(p, float2(size.x * 0.40, 47 + lift * 0.7), 44, 2.6), uk_mist(p, float2(size.x * 0.47, 52 + lift * 0.7), 40, 2.6));
        mist = min(mist, min(uk_mist(p, float2(size.x * 0.74, 62 + lift * 0.8), 36, 2.0), uk_mist(p, float2(size.x * 0.69, 66 + lift * 0.8), 24, 2.0)));
        c = mix(c, mix(paper, v.ink[7].rgb, 0.45), saturate(0.5 - mist / px) * 0.9);

        // 富士山：黃金比例處，小而低。
        float2 at = float2(size.x * 0.618, horizon), extent = float2(50, 41);
        float x = (p.x - at.x) / extent.x, h = uk_fuji(x) * extent.y, y = at.y - p.y;
        if (abs(x) < 1.05 && y > -2) {
            float slope = 1 + 1.3 * abs(uk_fuji(x + 0.01) - uk_fuji(x - 0.01)) / 0.02 * extent.y / extent.x;
            float d = (h - y) / slope, body = saturate(0.5 + d / px);
            float up = saturate(y / extent.y);
            float3 rock = mix(mix(pale, v.ink[9].rgb, 0.35), mix(v.ink[2].rgb, mid, 0.45), smoothstep(0.05, 0.62, up));
            // 雪沿著山脊往下伸出長短不一的尖齒。
            float ridge = x * 17, cell = floor(ridge), k = abs(fract(ridge) - 0.5) * 2;
            float snow = 0.60 - (1 - k) * (0.10 + 0.20 * hash11(cell + 3)) + 0.10 * abs(x) * 4 * 0.2;
            rock = mix(rock, v.ink[7].rgb, saturate(0.5 + (up - snow) * extent.y / 2.2 / px));
            c = mix(c, rock, body);
            c = mix(c, key, saturate(0.5 + (uk_line(0.32, v) - abs(d)) / px) * step(1.0, h) * 0.9);
        }

        // 畫題與朱印。
        if (v.drop.w < 0.5) {
            float2 q = p - float2(size.x - 27, 34.5);
            float box = sdBox(q, float2(7.6, 17.6), 0.6);
            c = mix(c, mix(v.ink[5].rgb, paper, 0.35), saturate(0.5 - box / px));
            c = mix(c, key, saturate(0.5 + (uk_line(0.3, v) - abs(box)) / px));
            c = mix(c, key, saturate(0.5 + (uk_line(0.12, v) - abs(box + 1.3)) / px) * 0.8);
            float2 uv = (q / float2(13.2, 28.6)) + 0.5;
            if (all(uv > 0) && all(uv < 1)) {
                float worn = (vnoise(p * 2.6) - 0.5) * 0.30 + (vnoise(p * float2(0.7, 7)) - 0.5) * 0.16;
                float g = title.sample(mipClamp, uv, bias(-0.6)).r;
                c = mix(c, key, smoothstep(0.34, 0.62, g + worn * smoothstep(0.02, 0.5, g)));
            }
            // 朱印：方框裡三層青海波。
            float2 s = p - float2(size.x - 27, 59.5);
            float seal = sdBox(s, float2(4.6), 1.0) + (vnoise(p * 1.7) - 0.5) * 0.6;
            float2 w = s + float2(0, 0.4); w.y += 4; float line = 9;
            for (int i = 0; i < 3; i++) {
                float2 o = float2(i % 2 == 0 ? 0.0 : 2.3, 2.4 + i * 2.2);
                float2 a = float2(abs(fract((w.x - o.x) / 4.6 + 0.5) - 0.5) * 4.6, w.y - o.y);
                if (a.y < 0.2) line = min(line, min(abs(length(a) - 2.1), abs(length(a) - 1.0)));
            }
            float carved = saturate(0.5 + (0.26 - line) / px) * step(seal, -0.9);
            c = mix(c, v.ink[6].rgb, saturate(0.5 - seal / px) * (1 - carved * 0.85) * 0.96);
        }

        // 遠海：海平面以下平塗，疊上收尖的橫線。
        float sea = p.y - horizon;
        if (sea > -1) {
            float3 water = mix(pale, mid, saturate(sea / 34) * 0.75);
            float rowY = sqrt(max(sea, 0.0)) * 1.9, cell = floor(rowY), shift = hash11(cell + 2) * 60;
            float u = (p.x + shift) / (22 + 9 * cell), piece = floor(u), g = hash11(piece * 3.3 + cell * 17);
            float taper = sin(saturate((fract(u) - 0.08 - 0.3 * g) / 0.6) * PI);
            float w = 0.17 * taper, a = saturate(0.5 + (w - abs(fract(rowY) - 0.5)) / max(fwidth(rowY), 1e-4));
            water = mix(water, g > 0.45 ? mix(v.ink[2].rgb, mid, 0.4) : v.ink[7].rgb, a * step(0.02, w));
            c = mix(c, water, saturate(0.5 + sea / px));
            c = mix(c, key, saturate(0.5 + (uk_line(0.28, v) - abs(sea)) / px) * 0.85);
        }

        // 紙邊與畫框的細線。
        float edge = sdBox(p - size * 0.5, size * 0.5 - UK_PICTURE + (vnoise(p * 0.09) - 0.5) * 0.5, 1.2);
        c = mix(c, paper, saturate(0.5 + edge / px));
        c = mix(c, key, saturate(0.5 + (uk_line(0.34, v) - abs(edge)) / px) * (0.72 + 0.28 * vnoise(p * 0.5)));
        return float4(c, 1);
    }

    // MARK: 船

    struct UkStroke { float4 ab; float4 cd; float4 widths; float4 style; };
    struct UkInkOut { float4 position [[position]]; float2 p; float2 st; float3 ink [[flat]]; };

    vertex UkInkOut ukiyo_stroke_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant UkView &v [[buffer(0)]],
                                        device const UkStroke *strokes [[buffer(4)]], device const float4 *boats [[buffer(5)]], constant int &count [[buffer(6)]]) {
        device const UkStroke &k = strokes[iid % count];
        float4 boat = boats[iid / count];
        float q = min(float(vid / 2) / 12.0, 1.0), side = vid % 2 == 0 ? -1 : 1, r = 1 - q;
        float2 a = k.ab.xy, b = k.ab.zw, c = k.cd.xy, d = k.cd.zw;
        // 划槳：每一支慢半拍，靜止時槳停在水裡。
        if (k.style.y >= 0) {
            float swing = 1.7 * sin(v.sea.y / 12 * 2.6 + k.style.y) * v.sea.z;
            c.x += swing * 0.6; d.x += swing * 1.6;
        }
        float2 centre = r * r * r * a + 3 * r * r * q * b + 3 * r * q * q * c + q * q * q * d;
        float2 dir = normalize(r * r * (b - a) + 2 * r * q * (c - b) + q * q * (d - c) + float2(1e-4, 0));
        float wide = 0.5 * (r < 0.5 ? mix(k.widths.y, k.widths.z, (q - 0.5) * 2) : mix(k.widths.x, k.widths.y, smoothstep(0.0, 1.0, q * 2)));
        float line = uk_line(k.widths.w * 0.75, v) * k.style.z / boat.w;
        // 兩端多一圈，外框才包得住。
        centre += dir * ((q > 0.99 ? 1.0 : 0.0) - (q < 0.01 ? 1.0 : 0.0)) * (line + wide * 0.35);
        wide = (q > 0.99 || q < 0.01) ? wide * 0.55 + line * 0.6 : wide + line;
        if (k.style.z < 0.5 && k.widths.w <= 0) wide = max(wide, 0.4 / v.frame.z / boat.w);
        float2 p = (centre + float2(-dir.y, dir.x) * side * wide) * boat.w;
        float co = cos(boat.z), si = sin(boat.z);
        p = float2(co * p.x + si * p.y, -si * p.x + co * p.y) + boat.xy;
        UkInkOut out;
        out.p = p;
        out.st = float2(q, side);
        out.ink = v.ink[int(k.style.x)].rgb;
        out.position = uk_place(p, v);
        return out;
    }

    fragment float4 ukiyo_stroke_fragment(UkInkOut in [[stage_in]], constant UkView &v [[buffer(0)]]) {
        return float4(in.ink, 1) * uk_picture(in.p, v);
    }

    // MARK: 飛沫：白點，外面一圈墨線

    struct UkDotOut { float4 position [[position]]; float2 p; float2 uv; float radius [[flat]]; };

    vertex UkDotOut ukiyo_dot_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant UkView &v [[buffer(0)]], device const float4 *drops [[buffer(1)]]) {
        float4 d = drops[iid];
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float reach = d.z + 1.2;
        UkDotOut out;
        out.radius = d.z;
        out.uv = corner * reach;
        out.p = d.xy + out.uv;
        out.position = uk_place(out.p, v);
        return out;
    }

    fragment float4 ukiyo_dot_fragment(UkDotOut in [[stage_in]], constant UkView &v [[buffer(0)]]) {
        float d = length(in.uv) - in.radius, px = 1 / v.frame.z;
        float line = uk_line(0.38, v) * saturate(in.radius * 2);
        float cover = saturate(0.5 - (d - line) / px) * saturate(in.radius * 4);
        return float4(mix(v.ink[1].rgb, v.ink[7].rgb, saturate(0.5 - d / px)), 1) * cover * uk_picture(in.p, v);
    }

    // MARK: 巨浪砸下來的白沫

    fragment float4 ukiyo_foam_fragment(FullscreenOut in [[stage_in]], constant UkView &v [[buffer(0)]]) {
        float2 size = v.frame.xy, p = in.uv * size;
        float age = v.drop.x, px = 1 / v.frame.z, lift = size.y - 155;
        float hit = smoothstep(1.02, 1.42, age), away = saturate((age - 1.46) / 0.88);
        // 由左往右鋪過去的前緣，邊緣是一團團的圓沫。
        float2 q = p + float2(-34 * away * away, -12 * away);
        float2 warp = float2(vnoise(q * 0.045 + 7), vnoise(q * 0.045 + 31)) - 0.5;
        float2 g = (q + warp * 22) / float2(17, 12.5), cell = floor(g), f = g - cell;
        float near = 9, second = 9, id = 0;
        for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) {
            float2 o = float2(i, j), h = hash22(cell + o + 5);
            float d = length(o + 0.15 + 0.7 * h - f);
            if (d < near) { second = near; near = d; id = hash21(cell + o); } else second = min(second, d);
        }
        float front = mix(-60, size.x + 60, hit) - (p.y - lift - 60) * 0.35;
        float cover = (front - p.x) / 12.5 - near * 1.7 + 0.8;
        // 洞由小變大，最後只剩蕾絲般的細絲，再斷開。
        float start = 0.02 + 0.30 * id + 0.22 * saturate(1 - (p.y - lift) / 155) * -1 + 0.2;
        float open = smoothstep(start, start + 0.62, away);
        float lace = mix(0.85, -0.12, open) - (1 - (second - near) * 1.5) * -1 - 1;
        float hole = (second - near) - mix(1.6, -0.05, pow(open, 0.55));
        float field = min(cover, -hole) * 12.5;
        (void)lace;
        float w = uk_line(0.6, v), a = saturate(0.5 + (field + w) / px);
        if (a <= 0) return float4(0);
        float3 c = mix(v.ink[1].rgb, v.ink[7].rgb, saturate(0.5 + (field - w * 0.4) / px));
        // 沫裡的淡線：跟著每一團的輪廓。
        float ring = abs((second - near) * 12.5 - 2.2 - 2.5 * id) - 0.42;
        c = mix(c, mix(v.ink[3].rgb, v.ink[4].rgb, 0.55), saturate(0.5 - ring / px) * step(w * 2, field) * step(0.3, fract(id * 7 + near)));
        float sheet = saturate(0.5 - sdBox(p - size * 0.5, size * 0.5 - UK_SHEET, 1.5) / px);
        return float4(c, 1) * a * sheet;
    }

    // MARK: 和紙

    fragment float4 ukiyo_washi_fragment(FullscreenOut in [[stage_in]], constant UkView &v [[buffer(0)]]) {
        float2 size = v.frame.xy, p = in.uv * size;
        // 長纖維：方向慢慢轉的細線。
        float fibre = 0;
        for (int i = 0; i < 5; i++) {
            float2 q = p / (11 + 4 * i) + i * 13.7, cell = floor(q);
            float2 h = hash22(cell + i * 7), e = hash22(cell + i * 7 + 50);
            float angle = h.x * TAU + (vnoise(p * 0.25 + i) - 0.5) * 1.6, reach = 0.16 + 0.2 * e.x;
            float2 d = (0.3 + 0.4 * h) - fract(q), t = float2(cos(angle), sin(angle));
            float line = abs(dot(d, float2(-t.y, t.x))) * (11 + 4 * i), along = abs(dot(d, t)) / reach;
            fibre += smoothstep(0.26, 0.05, line) * saturate(1.2 - along) * (e.y - 0.35);
        }
        float tone = 0.5 + (fbm(p * 0.035, 4) - 0.47) * 0.55 + (vnoise(p * 1.9) - 0.5) * 0.10 + (hash21(floor(in.position.xy)) - 0.5) * 0.10 - fibre * 0.30;
        // 版木的木紋：橫向拉長、偶爾有節。
        float knot = fbm(p * float2(0.010, 0.05) + 9, 3) * 7;
        float ring = fract((p.y * 0.34 + knot * 1.4)), grain = 0.5 + (smoothstep(0.0, 0.8, ring) - smoothstep(0.82, 1.0, ring) - 0.35) * 0.5;
        grain = mix(grain, vnoise(p * float2(0.35, 4.5)), 0.45) * 0.75 + vnoise(p * 2.7) * 0.25;
        // 手抄紙的毛邊。
        float ragged = (fbm(p * 0.28, 3) - 0.45) * 1.7 + (vnoise(p * 1.7) - 0.5) * 0.5;
        float d = sdBox(p - size * 0.5, size * 0.5 - UK_SHEET, 1.5) + ragged;
        float sheet = saturate(0.5 - d * v.frame.z * 0.8);
        float shadow = smoothstep(2.0, -0.6, sdBox(p - size * 0.5 - float2(0.15, 0.35), size * 0.5 - UK_SHEET, 2.2)) * smoothstep(0.0, 0.8, -sdBox(p - size * 0.5, size * 0.5, 3.0));
        return float4(saturate(tone), saturate(grain), sheet, shadow);
    }

    fragment float4 ukiyo_paper_fragment(FullscreenOut in [[stage_in]], constant UkView &v [[buffer(0)]],
                                         texture2d<float> print [[texture(0)]], texture2d<float> washi [[texture(1)]]) {
        uint2 at = uint2(in.position.xy);
        float3 c = print.read(at).rgb, paper = v.ink[0].rgb;
        float4 w = washi.read(at);
        // 墨的厚薄：越深的色版越看得到木紋；紙的明暗透過每一塊顏色。
        float amount = saturate(distance(c, paper) * 1.5);
        float density = 1 + (w.g - 0.5) * 0.46 * amount;
        float3 ink = pow(clamp(c / max(paper, 0.02), 0.01, 6.0), float3(density));
        float3 lit = paper * ink * (1 + (w.r - 0.5) * 0.17);
        float alpha = 0.975 * w.b, shade = 0.30 * w.a * (1 - w.b);
        return dither(float4(saturate(lit) * alpha, alpha + shade), in.position.xy);
    }
    """
}
