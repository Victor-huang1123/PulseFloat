/// 天空、富士山、畫題、船、飛沫、鋪滿畫面的白沫，以及最後把顏色壓進和紙的 MSL。
enum UkiyoSceneShaders {
    static let scene = """
    // MARK: 天空與遠景

    // 富士山的輪廓：山頂平、山腳長長地張開。x 以半寬為 1，回傳 0…1 的高度。
    inline float uk_fuji(float x) {
        float a = abs(x - 0.02 * sin(x * 9));
        float slope = pow(saturate(1 - a), 1.62);
        return min(slope, 0.835 + 0.011 * sin(x * 31 + 1) + 0.008 * sin(x * 67));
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
        float2 at = float2(size.x * 0.618, horizon), extent = float2(44, 33);
        float x = (p.x - at.x) / extent.x, h = uk_fuji(x) * extent.y, y = at.y - p.y;
        if (abs(x) < 1.05 && y > -2) {
            float slope = 1 + 1.3 * abs(uk_fuji(x + 0.01) - uk_fuji(x - 0.01)) / 0.02 * extent.y / extent.x;
            float d = (h - y) / slope, body = saturate(0.5 + d / px);
            float up = saturate(y / extent.y);
            float3 rock = mix(mix(pale, v.ink[9].rgb, 0.35), mix(v.ink[2].rgb, mid, 0.45), smoothstep(0.05, 0.62, up));
            // 雪沿著山脊往下伸出長短不一的尖齒。
            float ridge = x / (1.25 - 0.95 * up) * 7 + 0.35, cell = floor(ridge), k = abs(fract(ridge) - 0.5) * 2;
            float snow = 0.66 - pow(1 - k, 1.35) * (0.10 + 0.32 * hash11(cell + 5));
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
                float worn = (vnoise(p * 1.3) - 0.5) * 0.24 + (vnoise(p * float2(0.4, 2.6)) - 0.5) * 0.18;
                float g = title.sample(mipClamp, uv, bias(-0.4)).r;
                c = mix(c, key, smoothstep(0.24, 0.60, g + worn * smoothstep(0.02, 0.5, g)));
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
        // 格數每 720 格回到 0，擺動取整數圈才接得上。
        float turn = v.sea.y / 720 * TAU;
        // 划槳：每一支慢半拍，靜止時槳停在水裡。
        if (k.style.y >= 0) {
            float swing = 1.7 * sin(turn * 25 + k.style.y) * v.sea.z;
            c.x += swing * 0.6; d.x += swing * 1.6;
        }
        // 海鳥的翅膀：靜止時停在滑翔的姿勢。
        c.y -= k.style.w * 0.7 * sin(turn * 67 + boat.x) * v.sea.z;
        d.y -= k.style.w * 2.2 * sin(turn * 67 + boat.x - 0.5) * v.sea.z;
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
        float age = v.drop.x, px = 1 / v.frame.z, lift = size.y - 155, w = uk_line(0.55, v);
        float sheet = saturate(0.5 - sdBox(p - size * 0.5, size * 0.5 - UK_SHEET, 1.5) / px);
        float hit = saturate((age - 1.10) / 0.36), away = saturate((age - 1.48) / 0.82);
        float front = mix(-70, size.x + 90, hit * (1.25 - 0.25 * hit)) - abs(p.y - lift - 95) * 0.25;
        float2 q = p - float2(40 * away, 16 * away * away + 34 * pow(max(0.0, away - 0.4), 2.0));

        // 一團團圓沫像魚鱗一樣疊著，前面的蓋住後面的；前緣掃到哪裡就鼓到哪裡。
        float2 pitch = float2(19, 9.5), g = q / pitch, cell = floor(g), f = g - cell;
        float best = -1e5, edge = -9, gap = -9, turn = 0, id = 0;
        for (int j = -1; j <= 2; j++) for (int i = -1; i <= 1; i++) {
            float2 o = float2(i, j), h = hash22(cell + o + 5);
            float2 at = o + 0.5 + (h - 0.5) * 0.8, away2 = (f - at) * pitch;
            float x = (cell.x + at.x) * pitch.x, grow = smoothstep(-6.0, 26.0, front - x), size1 = fract(h.x * 13 + h.y * 7);
            // 每一團的外緣是幾個大小不一的圓齒，不是正圓。
            float angle = atan2(away2.y, away2.x), lobes = 5 + floor(h.y * 4), tooth = abs(sin(angle * lobes * 0.5 + h.x * 9 + 0.35 * sin(angle * 2 + h.y * 6)));
            float r = (8 + 8 * size1 * size1) * grow, d = r * (0.80 + 0.24 * mix(0.8, tooth, grow * grow)) - length(away2 * float2(0.92, 1.05));
            if (grow > 0.05) gap = max(gap, d);
            if (d > -w * grow && grow > 0.05 && cell.y + at.y > best) { best = cell.y + at.y; edge = d; turn = dot(normalize(away2 + 1e-3), float2(-0.55, -0.83)) * step(8.6, r); id = h.x; }
        }
        if (best < -1e4) edge = min(gap, -w);
        // 退去：圓洞由上往下打開、連成一片蕾絲。
        float2 lace = float2(23, 15), k = (q + (float2(vnoise(q * 0.06), vnoise(q * 0.06 + 9)) - 0.5) * 9) / lace, home = floor(k), u = k - home;
        float3 holes[9];
        float hole = 12;
        float2 soft = 0;
        // 洞的半徑比兩列的高度還大：上下各看兩列，邊緣才不會沿著格線切平。
        for (int j = -2; j <= 2; j++) for (int i = -1; i <= 1; i++) {
            float2 o = float2(i, j), h = hash22(home + o + 60), at = o + 0.5 + (h - 0.5) * 0.6;
            float late = 0.20 * h.x + 0.34 * smoothstep(20.0, 110.0, (home.y + o.y) * lace.y - lift), open = saturate((away - late) / 0.44);
            float d = length((u - at) * lace) - 23 * sqrt(open) + 1.5 - 5 * smoothstep(0.35, 0.8, open);
            if (abs(j) < 2) holes[(j + 1) * 3 + i + 1] = float3(at, open);
            hole = smin(hole, d, 6.0);
            soft += float2(1, open) * exp(-max(d, -30.0) / 5);
        }
        // 快退完時輪廓化開，洞與洞之間剩下的白沫收成大小不一的圓團、再收成圓點，不會像撕破的紙。
        float melt = smoothstep(0.20, 0.44, soft.y / soft.x);
        if (melt > 0) {
            float3 knots[4];
            float rest = -99;
            for (int c = 0; c < 4; c++) {
                int n = (c >> 1) * 3 + (c & 1);
                knots[c] = (holes[n] + holes[n + 1] + holes[n + 3] + holes[n + 4]) * 0.25;
                float2 e = hash22(home + float2(c & 1, c >> 1) + 31), away2 = (u - knots[c].xy) * lace + (e.yx - 0.5) * 6;
                float t = saturate((knots[c].z - 0.16) / (0.36 + 0.3 * e.x)), angle = atan2(away2.y, away2.x);
                // 飄在天上的小一點。
                float size = home.y + (c >> 1) > v.sea.x / lace.y - 0.5 ? 1 : 0.55;
                float r = (3 + 6 * e.y * e.y) * size * pow(1 - t, 1.5) + 1.3 * e.x - 3.5 * smoothstep(0.85, 1.0, t);
                rest = max(rest, r * (1 - 0.22 * (1 - abs(sin(angle * 2.5 + e.x * 9))) * (1 - t)) - length(away2));
            }
            // 海面上幾條細線，由一端縮回去。
            for (int c = 0; c < 2 && home.y * lace.y > v.sea.x; c++) {
                float g = hash21(home + float2(0, c) + 47), t = saturate((0.5 * (knots[c * 2].z + knots[c * 2 + 1].z) - 0.30) / 0.36);
                float2 from = knots[c * 2].xy * lace, to = mix(from, knots[c * 2 + 1].xy * lace, 1 - t * t);
                if (g < 0.4 && t < 1) rest = max(rest, 0.35 * (1 - t * t) - sdSegment(u * lace, from, to));
            }
            hole = mix(hole, rest, melt);
        }
        edge += 9 * melt;
        hole /= clamp(length(float2(dfdx(hole), dfdy(hole))) * v.frame.z, 0.3, 1.2);
        float field = min(edge, hole);
        if (melt > 0) {
            // 留在海面上的小白點，各自縮小消失。
            float2 spot = floor(q / 9), e = hash22(spot + 21);
            float start = 0.12 * e.x + 0.34 * smoothstep(20.0, 110.0, spot.y * 9 - lift), gone = saturate((away - start) / 0.5);
            float r = (0.8 + 1.0 * e.y * e.y) * smoothstep(0.30, 0.45, gone) - 3 * smoothstep(0.55 + 0.25 * e.x, 1.0, gone);
            if (fract(e.x * 9.7) > 0.72 && r > 0 && spot.y * 9 > v.sea.x) field = max(field, r - length(q - (spot + 0.25 + 0.5 * e) * 9));
        }
        float a = saturate(0.5 + (field + w) / px);
        if (a <= 0) return float4(0);
        float3 line = v.ink[1].rgb, wash = mix(v.ink[3].rgb, v.ink[4].rgb, 0.55), white = v.ink[7].rgb;
        // 幾團印上淡藍，白沫才有前後。
        white = mix(white, v.ink[4].rgb, 0.62 * step(0.76, fract(id * 5.3)) * smoothstep(0.4, 0.3, melt));
        float3 c = mix(line, white, saturate(0.5 + (field - w * 0.25) / px));
        // 每一團裡面一兩道跟著輪廓的淡色弧線，只在受光的一側。
        float arc = smoothstep(0.15, 0.75, turn) * (1 - melt), inside = step(w * 1.6, field);
        c = mix(c, wash, saturate(0.5 + (0.55 * arc - abs(edge - 2.3)) / px) * inside * step(0.02, arc));
        c = mix(c, wash, saturate(0.5 + (0.38 * arc - abs(edge - 4.6 - id)) / px) * inside * step(0.45, id) * step(0.02, arc));
        c = mix(c, wash, saturate(0.5 + (0.32 * (1 - melt) - abs(hole - 1.9)) / px) * inside * step(0.02, away) * step(melt, 0.6));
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
        float3 c = print.sample(linearClamp, in.uv).rgb, paper = v.ink[0].rgb;
        float4 w = washi.read(at);
        // 墨的厚薄：越深的色版越看得到木紋；紙的明暗透過每一塊顏色。
        float amount = saturate(distance(c, paper) * 1.5);
        float density = 1 + (w.g - 0.5) * 0.46 * amount;
        float3 ink = pow(clamp(c / max(paper, 0.02), 0.01, 14.0), float3(density));
        float3 lit = paper * ink * (1 + (w.r - 0.5) * 0.17);
        float alpha = 0.975 * w.b, shade = 0.30 * w.a * (1 - w.b);
        return dither(float4(saturate(lit) * alpha, alpha + shade), in.position.xy);
    }
    """
}
