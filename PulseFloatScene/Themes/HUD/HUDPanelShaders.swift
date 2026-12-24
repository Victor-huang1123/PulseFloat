/// 玻璃片、記號（線、弧、字、表頭）與最後的合成。記號都是立體空間裡的平面：平常貼在畫面上，爆點時各自飛開也一樣銳利。
enum HUDPanelShaders {
    static let source = """
    struct HudLayer { float4 x, y, at, light; };     // 兩個軸、原點（w 是不透明度）、閃光
    struct HudItem { float4 a, b, color, kind; };    // kind：種類、所在的層、發光、保留
    struct HudItemOut {
        float4 position [[position]];
        float2 q;
        float4 a [[flat]]; float4 b [[flat]]; float4 color [[flat]]; float4 kind [[flat]];
        float2 light [[flat]];
    };

    inline float4 hud_place(constant HudU &u, HudLayer l, float2 q) { return hud_clip(u, l.x.xyz * q.x + l.y.xyz * q.y + l.at.xyz); }

    vertex HudItemOut hud_item_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant HudU &u [[buffer(0)]],
                                      const device HudItem *items [[buffer(1)]], constant HudLayer *layers [[buffer(2)]]) {
        HudItem item = items[iid];
        HudLayer layer = layers[int(item.kind.y)];
        float2 lo, hi;
        int kind = int(item.kind.x);
        if (kind == 1) {
            float pad = max(item.b.x, item.b.y) * 0.5 + 1.5;
            lo = min(item.a.xy, item.a.zw) - pad; hi = max(item.a.xy, item.a.zw) + pad;
        } else if (kind == 2 || kind == 4) {
            float r = item.a.z + (kind == 2 ? item.a.w * 0.5 + 1.5 : 0.0);
            lo = item.a.xy - r; hi = item.a.xy + r;
        } else {
            float pad = kind == 3 ? 0.0 : 1.5;
            lo = item.a.xy - pad; hi = item.a.xy + item.a.zw + pad;
        }
        HudItemOut out;
        out.q = mix(lo, hi, float2(vid & 1, vid >> 1));
        out.position = hud_place(u, layer, out.q);
        out.a = item.a; out.b = item.b; out.color = item.color; out.kind = item.kind;
        out.color.a *= layer.at.w;
        out.light = layer.light.xy;
        return out;
    }

    fragment float4 hud_item_fragment(HudItemOut in [[stage_in]], constant HudU &u [[buffer(0)]], texture2d<float> atlas [[texture(0)]]) {
        int kind = int(in.kind.x);
        float2 q = in.q;
        float3 c = in.color.rgb * (1 + in.kind.z);
        float a = in.color.a, d = 1e3, px = max(length(fwidth(q)) * 0.7, 1e-4);
        if (kind == 0) {
            float2 half_ = in.a.zw * 0.5;
            d = sdBox(q - in.a.xy - half_, half_, in.b.x);
            if (in.b.y > 0) d = abs(d + in.b.y * 0.5) - in.b.y * 0.5;
        } else if (kind == 1) {
            float2 ba = in.a.zw - in.a.xy, pa = q - in.a.xy;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
            d = length(pa - ba * t) - mix(in.b.x, in.b.y, t) * 0.5;
            a *= mix(in.b.z, 1.0, t);                                  // b.z：起點的濃淡
        } else if (kind == 2) {
            float2 p = q - in.a.xy;
            float turn = fract((atan2(p.y, p.x) - in.b.x) / TAU), span = in.b.y / TAU, r = length(p);
            d = abs(r - in.a.z) - in.a.w * 0.5;
            float soft = px / max(r, 1.0) / TAU;
            float inside = span >= 0.9999 ? 1.0 : smoothstep(-soft, soft, min(turn, span - turn));
            a *= inside * mix(in.b.z, 1.0, pow(saturate(turn / max(span, 1e-4)), 1.6));  // 彗星般的尾巴
        } else if (kind == 3) {
            float2 at = (q - in.a.xy) / in.a.zw, side = float2(atlas.get_width(), atlas.get_height());
            a *= atlas.sample(linearZero, mix(in.b.xy, in.b.zw, at) / side).r;
            d = -1e3;
        } else if (kind == 4) {
            float r = length(q - in.a.xy) / in.a.z;
            a *= exp(-r * r * 4.5) * smoothstep(1.0, 0.7, r);
            d = -1e3;
        } else {
            // 細長的表頭：由下往上的小格，b 是即時、峰值、張力。
            float2 at = (q - in.a.xy) / in.a.zw;
            float up = 1 - at.y, cells = floor(in.a.w / 3.0), cell = (floor(up * cells) + 0.5) / cells, gap = abs(fract(up * cells) - 0.5);
            if (any(at < 0) || any(at > 1)) return 0;
            float lit = saturate((in.b.x - cell) * cells + 0.5), hold = saturate(1 - abs(in.b.y - cell) * cells) * step(0.02, in.b.y);
            float hot = smoothstep(0.85, 0.88, cell);
            float3 tone = mix(mix(palette3(u.color, cell * 0.7), float3(1), 0.12), float3(1.0, 0.24, 0.16), hot);
            float on = max(lit, hold);
            c = tone * mix(0.42, 1.0 + 0.55 * hot + 0.35 * step(in.b.x - 1.0 / cells, cell) + 0.7 * in.b.z * hot, on);
            a *= mix(0.30, 1.0, on) * saturate((0.36 - gap) * in.a.w / cells / px + 0.5);
            d = -1e3;
        }
        a *= saturate(0.5 - d / px);
        c = mix(c, c * 1.6 + in.light.x, saturate(in.light.x));
        return float4(c * a, a);
    }

    // MARK: 燻黑的曲面玻璃
    struct HudPaneOut { float4 position [[position]]; float2 q; };
    vertex HudPaneOut hud_pane_vertex(uint vid [[vertex_id]], constant HudU &u [[buffer(0)]], constant HudLayer *layers [[buffer(2)]]) {
        HudPaneOut out;
        out.q = u.view.xy * float2(vid & 1, vid >> 1);
        out.position = hud_place(u, layers[0], out.q);
        return out;
    }
    // 兩側往觀眾彎過來：上下緣中間收、兩端張開。
    inline float hud_pane_edge(constant HudU &u, float2 q) {
        float2 c = u.view.xy * 0.5, p = q - c;
        float side = p.x / c.x, half_ = c.y - 2.5 - u.pane.z * (1 - side * side);
        p.y *= (c.y - 2.5) / max(half_, 1.0);
        return sdBox(p, c - 2.5, min(15.0, c.y * 0.35));
    }
    fragment float4 hud_pane_fragment(HudPaneOut in [[stage_in]], constant HudU &u [[buffer(0)]], constant HudLayer *layers [[buffer(2)]]) {
        float d = hud_pane_edge(u, in.q), px = max(length(fwidth(in.q)) * 0.7, 1e-4), inside = saturate(0.5 - d / px);
        float2 at = in.q / u.view.xy;
        float side = at.x * 2 - 1;
        // 曲面的反光：一道很淡的弧光貼著上緣，跟著眼睛慢慢移動。
        float arc = at.y - 0.16 - 0.10 * side * side, move = (u.eye.x / u.view.x - 0.5) * 3.0;
        float sheen = smoothstep(0.10, 0.0, arc) * (0.45 + 0.55 * exp(-pow(side - 0.35 - move, 2.0) * 3.0));
        float3 tint = palette3(u.color, at.x);
        float rim = exp(-abs(d + 0.9) / 0.55), falloff = exp(d / 9.0);
        float top = 0.5 - 0.5 * (at.y * 2 - 1);
        float a = 0.70 * inside;
        float3 c = u.deep.rgb * a + inside * tint * (0.045 * sheen + 0.06 * falloff * (0.4 + 0.6 * abs(side)));
        float edge = inside * rim * (0.24 + 0.30 * top + 0.35 * pow(abs(side), 6.0) + 0.9 * u.pane.y);
        c += mix(tint, float3(1), 0.25) * edge;
        a = max(a, edge);
        return float4(c, a) * layers[0].at.w * u.pane.x;
    }

    // 整張瀑布疊上來（被前景玻璃蓋住的地方由玻璃自己折射）。
    fragment float4 hud_back_fragment(FullscreenOut in [[stage_in]], texture2d<float> back [[texture(0)]]) { return back.sample(linearClamp, in.uv); }

    // 夠亮的地方才發光。
    fragment float4 hud_bright_fragment(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float4 s = scene.sample(linearClamp, in.uv);
        float high = max(s.r, max(s.g, s.b));
        float over = smoothstep(0.55, 1.5, high) * high;
        return float4(s.rgb / max(high, 1e-3) * min(over, 3.0), 1);
    }

    fragment float4 hud_finish_fragment(FullscreenOut in [[stage_in]], constant HudU &u [[buffer(0)]], texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float4 s = scene.sample(linearClamp, in.uv);
        float2 p = in.uv * u.view.xy;
        float edge = edge_mask(p, u.view.xy, 12);
        if (!is_null_texture(glow)) {
            float3 g = glow.sample(linearZero, in.uv).rgb;
            float high = max(max(g.r, max(g.g, g.b)), 1e-4), level = (1 - exp(-high * 0.42)) * edge;
            float3 tint = pow(g / high, 1.35);
            s.rgb += tint * level * (1 - 0.35 * saturate(max(s.r, max(s.g, s.b))));
            s.a = max(s.a, level * 0.92 + s.a * (1 - level * 0.92));
        }
        float peak = max(s.r, max(s.g, s.b));
        // 高光壓縮時帶色地往白走。
        if (peak > 0.85) {
            float t = 0.85 + 0.15 * (1 - exp(-(peak - 0.85) / 0.35));
            s.rgb = mix(s.rgb * (t / peak), float3(t), saturate((peak - 1.3) * 0.28));
        }
        s.a = saturate(max(s.a, max(s.r, max(s.g, s.b))));
        s *= mix(1.0, edge, u.pane.w);
        return dither(min(s, 1.0), in.position.xy);
    }

    """
}
