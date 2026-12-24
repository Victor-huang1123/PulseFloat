/// 書本身：攤開的兩頁、一疊紙的切口、布面的封底，以及爆點時翻過整個視窗的那一張紙。
enum PopupBookShaders {
    static let source = """
    constant int BOOK_COLS = 40;

    struct PopupBookOut {
        float4 position [[position]];
        float3 world, normal;
        float2 q;               // 頁面上的位置：x 離書背的長度（左頁為負）、y 是 z
        int part [[flat]];
    };

    // 0/1 左右頁面、2/3 前切口、4/5 外側切口、6 封底、7 封底前緣。
    vertex PopupBookOut popup_book_vertex(uint vid [[vertex_id]], uint part [[instance_id]], constant PopupScene &s [[buffer(1)]]) {
        float a = float(vid / 2) / float(BOOK_COLS), b = float(vid & 1);
        float side = part & 1 ? 1.0 : -1.0;
        PopupBookOut out;
        out.part = int(part);
        float3 p, n = float3(0, 1, 0);
        if (part < 4) {
            float x = side * PAGE_L * (part & 1 ? a : 1 - a), h = page_height(x);
            if (part < 2) {
                const float e = 0.03;
                p = float3(x, h, mix(-PAGE_D, PAGE_D, b));
                // 上面還蓋著翻動的那張紙時讓開一點點，兩張才不會打架。
                if (s.turn.w > (part & 1 ? 0.0 : 0.75)) p.y -= 0.012;
                n = normalize(float3(page_height(x - e * side) - page_height(x + e * side), 2 * e * side, 0) * side);
                out.q = float2(x, p.z);
            } else {
                p = float3(x, mix(BLOCK, h, b), PAGE_D);
                n = float3(0, 0, 1);
                out.q = float2(x, b);
            }
        } else if (part < 6) {
            p = float3(side * PAGE_L, mix(BLOCK, page_height(PAGE_L), b), mix(PAGE_D, -PAGE_D, a));
            n = float3(side, 0, 0);
            out.q = float2(p.z, b);
        } else {
            float x = (a * 2 - 1) * (PAGE_L + 0.10), z = PAGE_D + 0.085;
            p = part == 6 ? float3(x, BLOCK - 0.004, mix(-z, z, b)) : float3(x, mix(BLOCK - 0.075, BLOCK - 0.004, b), z);
            n = part == 6 ? float3(0, 1, 0) : float3(0, 0, 1);
            out.q = float2(x, part == 6 ? p.z : b);
        }
        out.world = p;
        out.normal = n;
        out.position = popup_project(p, s);
        return out;
    }

    inline float ink_line(float d, float half_) { return saturate(0.5 - (abs(d) - half_) / max(fwidth(d), 1e-4)); }
    inline float ink_area(float d) { return saturate(0.5 - d / max(fwidth(d), 1e-4)); }

    // 頁面上的印刷；q 是頁面上的位置（x 由書背往外都是正的），chapter 0 城市、1 森林、2 海、3 太空。
    inline float3 page_print(float2 q, bool isRight, int chapter, constant PopupScene &u) {
        float3 paper = u.pages[chapter].rgb, c = paper;
        float3 dark = mix(paper, u.papers[4].rgb, 0.55), soft = mix(paper, chapter == 3 ? u.papers[1].rgb : u.papers[2].rgb, 0.45);
        float x = isRight ? q.x : -q.x, z = q.y;
        if (chapter == 0) {
            // 街廓：巷子把地面切成一塊塊，前面是電車軌道。
            float2 cell = float2(x * 1.25 + 0.2 * z, (z + 1.7) * 1.55), f = abs(fract(cell) - 0.5);
            float block = ink_area(max(f.x, f.y) - 0.43);
            c = mix(c, soft, block * (0.35 + 0.65 * step(0.45, hash21(floor(cell)))) * step(z, 0.62));
            float road = ink_area(abs(z - 0.90) - 0.17);
            c = mix(c, dark, road * 0.8);
            c = mix(c, u.papers[0].rgb, (ink_line(z - 0.86, 0.010) + ink_line(z - 0.95, 0.010)) * 0.75);
        } else if (chapter == 1) {
            float w = vnoise(float2(x, z) * 1.7 + 9.0);
            c = mix(c, soft, ink_area(0.52 - w) * 0.8);
            float stream = z - 0.55 - 0.20 * sin(x * 1.1 + 0.6);
            c = mix(c, u.papers[5].rgb, ink_area(abs(stream) - 0.09) * (isRight ? 1.0 : 0.0));
            float2 cell = float2(x, z) * 5.5, id = floor(cell), at = fract(cell) - 0.5 - (hash22(id) - 0.5) * 0.6;
            c = mix(c, dark, ink_area(length(at * float2(2.4, 1)) - 0.17) * step(0.55, hash21(id + 3.0)) * 0.7);
        } else if (chapter == 2) {
            // 等深線。
            float d = (z + 1.8) * 2.2 + 0.34 * sin(x * 1.5 + 0.5 * z) + 0.16 * sin(x * 3.4 + 1.3), band = floor(d);
            c = mix(c, soft, fract(band * 0.5) > 0.25 ? 0.75 : 0.15);
            c = mix(c, u.papers[0].rgb, ink_line(fract(d) - 0.5, 0.035) * 0.55);
        } else {
            float2 cell = float2(x, z) * 1.15 + 40.0, id = floor(cell), h = hash22(id), at = fract(cell) - 0.5 - (h - 0.5) * 0.45;
            float r = 0.13 + 0.20 * hash21(id + 9.0);
            c = mix(c, soft, ink_area(length(at) - r) * 0.75);
            c = mix(c, dark, ink_area(length(at - float2(0.03, 0.04)) - r * 0.74) * 0.65);
            c = mix(c, u.papers[5].rgb, ink_line(length(float2(x * 0.52, z + 0.2)) - 1.35, 0.008) * 0.8);
        }
        // 頁緣的框線與故事的兩行字。
        float frame = max(abs(q.x - PAGE_L * 0.5) - PAGE_L * 0.5 + 0.13, abs(z) - PAGE_D + 0.11);
        c = mix(c, u.papers[chapter == 3 ? 7 : 4].rgb, ink_line(frame, 0.009) * 0.7 * u.fine.y);
        c = mix(c, paper, ink_area(-frame - 0.02));
        float2 t = float2(PAGE_L - 0.35 - q.x, z - 1.26);
        float2 word = float2(t.x * 10.0, t.y / 0.105);
        float row = floor(word.y);
        if (row >= 0 && row < 2 && t.x > 0 && t.x < (row < 1 ? 1.9 : 1.5) && u.fine.y > 0) {
            float glyph = step(0.20, fract(word.x * 0.5 + hash11(floor(word.x * 0.5) + row * 7) * 0.25)) * smoothstep(0.30, 0.18, abs(fract(word.y) - 0.5));
            c = mix(c, mix(paper, u.papers[4].rgb, 0.8), glyph * 0.75);
        }
        return c;
    }

    inline float3 page_grain(float3 c, float2 q, texture2d<float> fibre, constant PopupScene &u) {
        float3 grain = fibre.sample(linearRepeat, q * 0.55).rgb;
        return c * (0.94 + 0.09 * grain.x + (0.07 * (grain.y - 0.5) + 0.03 * (grain.z - 0.5)) * u.fine.y);
    }

    fragment float4 popup_book_fragment(PopupBookOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PopupScene &u [[buffer(1)]],
                                        texture2d<float> fibre [[texture(1)]], depth2d<float> shadows [[texture(2)]],
                                        depth2d<float> heroShadows [[texture(3)]]) {
        float3 color;
        float3 n = normalize(in.normal);
        float open = 1;
        if (in.part < 2) {
            bool isRight = in.part == 1;
            color = page_grain(page_print(float2(abs(in.q.x), in.q.y), isRight, int(isRight ? u.prints.y : u.prints.x), u), in.q, fibre, u);
            open = 0.35 + 0.65 * smoothstep(0.0, 0.34, abs(in.q.x));
        } else if (in.part < 6) {
            // 一疊紙的切口：細細的橫線，靠近書背往下彎。
            float y = in.q.y * 13, line = fract(y + 0.15 * vnoise(float2(in.q.x * 2.0, y)));
            color = u.papers[0].rgb * (0.80 + 0.20 * smoothstep(0.0, 0.5, abs(line - 0.5) * 2) * u.fine.y - 0.10 * vnoise(float2(in.q.x * 30, y * 0.7)) * u.fine.y);
            open = 0.55 + 0.45 * in.q.y;
        } else {
            // 布面的封底，邊上一道燙金線。
            float weave = hash21(floor(in.world.xz * 60)) * 0.12 + 0.94;
            color = mix(u.papers[4].rgb, u.papers[1].rgb, 0.35) * weave;
            open = in.part == 7 ? 0.75 : 0.60;
        }
        float3 lit = popup_lit(color, in.world, n, open, 0, in.position.xy, u, shadows, heroShadows);
        if (in.part == 7) lit = mix(lit, popup_foil(in.world, n, normalize(u.eye.xyz - in.world), 0.2, 0, u), ink_line(in.q.y - 0.55, 0.16) * 0.8);
        float m = popup_edge(in.position.xy, audio);
        return float4(popup_print(lit) * m, m);
    }

    // 書在桌面上的影子：很淡，只在封底周圍一圈。
    struct PopupDeskOut { float4 position [[position]]; float2 q; };

    vertex PopupDeskOut popup_desk_vertex(uint vid [[vertex_id]], constant PopupScene &s [[buffer(1)]]) {
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
        PopupDeskOut out;
        out.q = c * float2(PAGE_L + 0.9, PAGE_D + 0.9);
        out.position = popup_project(float3(out.q.x + 0.12, BLOCK - 0.08, out.q.y), s);
        return out;
    }

    fragment float4 popup_desk_fragment(PopupDeskOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]]) {
        float d = sdBox(in.q, float2(PAGE_L + 0.1, PAGE_D + 0.06), 0.1);
        float a = 0.42 * pow(saturate(1 - d / 0.62), 2.2);
        return float4(0, 0, 0, a * popup_edge(in.position.xy, audio));
    }

    // MARK: 翻動的那一張紙
    constant int SHEET_COLS = 40, SHEET_ROWS = 10;

    inline float2 sheet_corner(uint vid) {
        uint quad = vid / 6, c = (vid % 6) < 5 ? (0x1A4u >> ((vid % 6) * 2)) & 3 : 3;
        float2 at = float2(quad % uint(SHEET_COLS), quad / uint(SHEET_COLS)) + float2(c & 1, c >> 1);
        return at / float2(SHEET_COLS, SHEET_ROWS) * float2(PAGE_L, 2 * PAGE_D) - float2(0, PAGE_D);
    }

    vertex PopupBookOut popup_sheet_vertex(uint vid [[vertex_id]], constant PopupScene &s [[buffer(1)]]) {
        float2 q = sheet_corner(vid);
        const float e = 0.03, lift = 0;
        PopupBookOut out;
        out.world = sheet_point(q.x, q.y, lift, s);
        out.normal = normalize(cross(sheet_point(q.x, q.y + e, lift, s) - sheet_point(q.x, q.y - e, lift, s),
                                     sheet_point(q.x + e, q.y, lift, s) - sheet_point(max(0.0, q.x - e), q.y, lift, s)) + 1e-9);
        out.position = popup_project(out.world, s);
        out.q = q;
        out.part = 8;
        return out;
    }

    fragment float4 popup_sheet_fragment(PopupBookOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PopupScene &u [[buffer(1)]],
                                         texture2d<float> fibre [[texture(1)]], depth2d<float> shadows [[texture(2)]],
                                        depth2d<float> heroShadows [[texture(3)]]) {
        float3 v = normalize(u.eye.xyz - in.world), n = normalize(in.normal);
        bool isFront = dot(n, v) >= 0;
        if (!isFront) n = -n;
        // 正面是舊的一章的右頁；背面是新的一章的左頁。
        float3 color = page_print(in.q, isFront, int(isFront ? u.prints.z : u.prints.w), u);
        float3 other = page_print(in.q, !isFront, int(isFront ? u.prints.w : u.prints.z), u);
        // 背光時另一面的印刷透出來。
        float back = saturate(-dot(n, u.lightDir.xyz) * 3);
        color = page_grain(mix(color, color * sqrt(max(other, 0.02)) * 1.25, back * 0.7), in.q * float2(isFront ? 1 : -1, 1), fibre, u);
        float open = 0.35 + 0.65 * smoothstep(0.0, 0.34, in.q.x);
        float3 lit = popup_lit(color, in.world, n, open, 1.15, in.position.xy, u, shadows, heroShadows);
        float rim = min(PAGE_L - in.q.x, PAGE_D - abs(in.q.y));
        lit = mix(lit, float3(0.86, 0.82, 0.74) * (0.35 + 0.65 * u.lamp.x), ink_area(rim - 0.012) * 0.8 * saturate(u.turn.w * 2));
        float m = popup_edge(in.position.xy, audio);
        return float4(popup_print(lit) * m, m);
    }

    vertex float4 popup_sheet_shadow_vertex(uint vid [[vertex_id]], constant PopupScene &s [[buffer(1)]]) {
        float2 q = sheet_corner(vid);
        return popup_light(sheet_point(q.x, q.y, 0, s), s);
    }

    """
}
