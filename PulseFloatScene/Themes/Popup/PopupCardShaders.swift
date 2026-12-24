/// 剪紙卡片：一張格狀網格，沿著真正的摺線摺起來；外形由距離場切出，四個取樣點各自判斷，邊緣在任何大小都銳利。
enum PopupCardShaders {
    static let source = """
    // 寬的紙片（PopupTheme.wideCard 以上）橫向切得比較細，翻頁時才貼得住彎曲的書頁。
    constant int CARD_ROWS = 12;
    inline uint card_cols(PopupCard c) { return c.right.w > 1.4 ? 16 : 4; }

    struct PopupCardOut {
        float4 position [[position]];
        float3 world, normal, along;
        float2 uv, local;           // 圖集座標；local 是卡片上的位置（-0.5…0.5、0…1）
        float4 rect [[flat]];
        float4 look [[flat]];
        float4 more [[flat]];
        float2 size [[flat]];
        float creases [[flat]];
        float base;                 // 離摺線多遠（接觸陰影）
        float crease;               // 在第幾段，整數處是平行摺的摺線
    };

    // u -0.5…0.5、v 0…1 是露在書頁上面的部分。
    inline float3 card_point(PopupCard c, float u, float v, constant PopupScene &s) {
        float slide = c.origin.w, height = c.up.w - slide, creases = max(1.0, c.fold.y);
        float k = v * creases, f = fract(k * 0.5) * 2, zig = f < 1 ? f : 2 - f;
        float angle = c.fold.x, panel = height / creases, bend = c.fold.w * v * v;
        float y = v * height * cos(angle) * (1 - 0.5 * c.fold.w * c.fold.w * v * v), z = zig * panel * sin(angle) + bend * height;
        float x = u * c.right.w, open = c.fold.z;
        z -= abs(x) * sin(open);
        x *= cos(open);
        float3 n = cross(c.right.xyz, c.up.xyz);
        float3 p = c.origin.xyz + c.right.xyz * x + c.up.xyz * y + n * z;
        // 摺平之後貼著書頁的弧度，靠近書背才不會架空。
        p.y += (page_height(p.x) - page_height(c.origin.x)) * smoothstep(1.2, 1.5, angle);
        return popup_ride(p, c.more.x, s);
    }

    inline float2 card_corner(uint vid, uint cols, thread float2 &middle) {
        uint quad = vid / 6, col = quad % cols, row = quad / cols;
        const uint corners = 0x1A4; // 0,1,2 / 2,1,3，每個頂點兩個位元
        uint c = (vid % 6) < 5 ? (corners >> ((vid % 6) * 2)) & 3 : 3;
        float2 grid = float2(cols, CARD_ROWS), at = float2(col, row);
        middle = (at + 0.5) / grid;
        return (at + float2(c & 1, c >> 1)) / grid;
    }

    vertex PopupCardOut popup_card_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device PopupCard *cards [[buffer(0)]],
                                          constant PopupScene &s [[buffer(1)]]) {
        PopupCard c = cards[iid];
        float2 middle, at = card_corner(vid, card_cols(c), middle);
        // 法線往這一格的中央偏一點取：摺線兩側各有自己的朝向，彎曲處仍然平滑。
        float2 q = mix(at, middle, 0.08);
        const float e = 0.012;
        float3 du = card_point(c, q.x - 0.5 + e, q.y, s) - card_point(c, q.x - 0.5 - e, q.y, s);
        float3 dv = card_point(c, q.x - 0.5, q.y + e, s) - card_point(c, q.x - 0.5, q.y - e, s);
        PopupCardOut out;
        out.world = card_point(c, at.x - 0.5, at.y, s);
        out.position = popup_project(out.world, s);
        out.normal = normalize(cross(du, dv) + 1e-9);
        out.along = normalize(du + 1e-9);
        float slide = c.origin.w / c.up.w, v = slide + at.y * (1 - slide);
        float across = c.more.w < 0 ? 1 - at.x : at.x;
        out.uv = float2(c.rect.x + across * c.rect.z, c.rect.y + (1 - v) * c.rect.w);
        out.local = float2(at.x - 0.5, v);
        out.rect = c.rect; out.look = c.look; out.more = c.more;
        out.size = float2(c.right.w, c.up.w);
        out.base = at.y * (c.up.w - c.origin.w);
        out.crease = at.y * c.fold.y;
        out.creases = c.fold.y;
        return out;
    }

    // MSAA 四個取樣點的位置（像素中心為原點）；e 在 0.5 以下是紙。
    inline uint card_mask(float e) {
        float x = dfdx(e), y = dfdy(e), d = e - 0.5;
        uint m = 0;
        m |= d + x * -0.125 + y * -0.375 < 0 ? 1u : 0u;
        m |= d + x * 0.375 + y * -0.125 < 0 ? 2u : 0u;
        m |= d + x * -0.375 + y * 0.125 < 0 ? 4u : 0u;
        m |= d + x * 0.125 + y * 0.375 < 0 ? 8u : 0u;
        return m;
    }

    inline float card_ink(float e) { return saturate(0.5 - (e - 0.5) / max(fwidth(e), 1e-4)); }

    fragment PopupPixel popup_card_fragment(PopupCardOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PopupScene &u [[buffer(1)]],
                                            texture2d<float> atlas [[texture(0)]], texture2d<float> fibre [[texture(1)]], depth2d<float> shadows [[texture(2)]],
                                        depth2d<float> heroShadows [[texture(3)]]) {
        constexpr sampler art(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
        float3 v = normalize(u.eye.xyz - in.world), n = normalize(in.normal);
        bool isFront = dot(n, v) >= 0;
        float flip = in.more.w < 0 ? -1.0 : 1.0;
        float2 scale = float2(flip * in.rect.z / in.size.x, -in.rect.w / in.size.y);
        float4 ink = atlas.sample(art, in.uv);
        // 往內縮的疊層：同一張圖稿剪小一圈。
        float cut = ink.r;
        if (in.look.y > 0) { float d = popup_decode(cut) + in.look.y; cut = d / (abs(d) + SDF_K) * 0.5 + 0.5; }
        // 紙有厚度：背面那一層外形往視線方向錯開，露出白色的切邊。
        float edge = cut;
        if (u.fine.y > 0) {
            float3 t = in.along, b = cross(n, t);
            float2 shift = float2(dot(v, t), dot(v, b)) / max(abs(dot(v, n)), 0.22) * (isFront ? -1.0 : 1.0) * u.fine.w;
            edge = atlas.sample(art, in.uv - shift * scale).r;
            if (in.look.y > 0) { float d = popup_decode(edge) + in.look.y; edge = d / (abs(d) + SDF_K) * 0.5 + 0.5; }
        }
        float all_ = min(cut, edge);
        PopupPixel out;
        out.mask = card_mask(all_);
        float face = card_ink(cut);
        if (out.mask == 0) discard_fragment();

        int packed = int(in.look.x);
        int4 paper = int4(packed % 10, packed / 10 % 10, packed / 100 % 10, packed / 1000);
        float seed = in.look.w;
        float3 grain = fibre.sample(linearRepeat, in.local * in.size * 0.62 + seed * 7.3).rgb;
        float3 color = u.papers[paper.x].rgb;
        float foil = paper.x == 7 ? 1.0 : 0.0;
        if (isFront || abs(in.more.w) > 1.5) {
            // 套印差一點點：印刷層往右下錯開，邊上漏出底紙。
            float4 print = u.fine.y > 0 ? atlas.sample(art, in.uv - float2(0.0050, -0.0045) * scale) : ink;
            float a = card_ink(print.g), b = card_ink(print.b);
            color = mix(color, u.papers[paper.y].rgb, a);
            foil = mix(foil, paper.y == 7 ? 1.0 : 0.0, a);
            color = mix(color, u.papers[paper.z].rgb, b);
            foil = mix(foil, paper.z == 7 ? 1.0 : 0.0, b);
            float mark = card_ink(ink.a) * 0.78;
            color = mix(color, u.papers[paper.w].rgb, mark);
            foil *= 1 - mark;
        } else {
            color = mix(color, u.papers[0].rgb, 0.55); // 沒印刷的背面
        }
        float open = 1, cell = floor(in.local.y * 13) * 5 + floor(in.local.x * 3);
        if (in.look.z > 0) {
            // 摺扇：褶子兩側一明一暗。
            float2 q = float2(in.local.x * in.size.x, (in.local.y - 0.5) * in.size.y);
            float turn = atan2(q.y, q.x) / TAU * in.look.z, saw = fract(turn), up = abs(saw - 0.5) * 2;
            float r = length(q) / (in.size.y * 0.5);
            cell = floor(turn);
            float2 across = normalize(float2(-q.y, q.x) + 1e-6);
            float tilt = (saw < 0.5 ? 1.0 : -1.0) * 0.62 * smoothstep(0.02, 0.2, r);
            n = normalize(n + (in.along * across.x + cross(n, in.along) * across.y) * tilt * (isFront ? 1.0 : -1.0));
            open *= mix(1.0, 0.62 + 0.38 * smoothstep(0.0, 0.55, up), smoothstep(0.02, 0.25, r));
        }
        // 片狀交叉的立體：越靠近軸心越照不到光。
        if (in.look.z < 0) open *= 0.48 + 0.52 * smoothstep(0.0, 0.34, abs(in.local.x));
        if (!isFront) n = -n;
        color *= 0.93 + 0.10 * grain.x + (0.075 * (grain.y - 0.5) + 0.03 * (grain.z - 0.5)) * u.fine.y;
        // 摺線：一道壓痕，下緣暗、上緣亮。
        float span = max(fwidth(in.crease), 1e-4), near = (fract(in.crease + 0.5) - 0.5) / span;
        if (in.crease > 0.5 && in.crease + 0.5 < in.creases) color *= 1 + u.fine.y * (0.10 * exp(-(near - 1.0) * (near - 1.0)) - 0.16 * exp(-near * near));
        // 切邊是紙芯的白。
        color = mix(mix(u.papers[0].rgb, float3(0.95), 0.35), color, face);
        foil *= face;
        open *= in.more.z * mix(1.0, 0.42 + 0.58 * smoothstep(0.0, 0.26, in.base), saturate(in.more.y));
        float3 lit = popup_lit(color, in.world, n, open, 1, in.position.xy, u, shadows, heroShadows) * mix(1.0, in.more.z, 0.5);
        if (foil > 0) lit = mix(lit, popup_foil(in.world, n, v, seed, cell, u) * (0.55 + 0.45 * open), foil);
        float m = popup_edge(in.position.xy, audio);
        out.color = float4(popup_print(lit) * m, m);
        return out;
    }

    // MARK: 陰影貼圖
    struct PopupShadowOut { float4 position [[position]]; float2 uv; float inset [[flat]]; };

    vertex PopupShadowOut popup_card_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device PopupCard *cards [[buffer(0)]],
                                                   constant PopupScene &s [[buffer(1)]]) {
        PopupCard c = cards[iid];
        float2 middle, at = card_corner(vid, card_cols(c), middle);
        PopupShadowOut out;
        out.position = popup_light(card_point(c, at.x - 0.5, at.y, s), s);
        float slide = c.origin.w / c.up.w, v = slide + at.y * (1 - slide), across = c.more.w < 0 ? 1 - at.x : at.x;
        out.uv = float2(c.rect.x + across * c.rect.z, c.rect.y + (1 - v) * c.rect.w);
        out.inset = c.look.y;
        return out;
    }

    fragment void popup_card_shadow_fragment(PopupShadowOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        if (popup_decode(atlas.sample(mipClamp, in.uv).r) + in.inset > 0) discard_fragment();
    }

    // MARK: 摺線與書頁相接處的接觸陰影
    struct PopupContactOut { float4 position [[position]]; float2 q; float strength [[flat]]; };

    vertex PopupContactOut popup_contact_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device PopupCard *cards [[buffer(0)]],
                                                constant PopupScene &s [[buffer(1)]]) {
        PopupCard c = cards[iid];
        // 橫向切 6 段，跨過書背與弧面時才貼得住。
        float x = float(vid / 2) / 6 * 2 - 1, z = float(vid & 1) * 2 - 1;
        float half_ = c.right.w * 0.5 * cos(c.fold.z) + 0.03;
        float2 p = c.origin.xz + c.right.xz * (x * half_) + float2(0.03, -0.02);
        PopupContactOut out;
        out.q = float2((half_ - abs(x) * half_) / 0.14, z);
        float3 w = float3(p.x, page_height(p.x) + 0.006, p.y + z * 0.17 - abs(x * half_) * sin(c.fold.z) * c.right.x);
        out.position = c.more.y > 0 ? popup_project(popup_ride(w, c.more.x, s), s) : float4(-9, -9, 0, 1);
        out.strength = c.more.y;
        return out;
    }

    fragment float4 popup_contact_fragment(PopupContactOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]]) {
        float a = exp(-in.q.y * in.q.y * 11) * smoothstep(0.0, 1.0, in.q.x) * in.strength * 0.36;
        return float4(0, 0, 0, a * popup_edge(in.position.xy, audio));
    }

    """
}
