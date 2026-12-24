/// 一次性的烘焙：把圖稿的筆畫畫成距離場圖集，以及紙的纖維。
enum PopupBakeShaders {
    static let source = """
    struct PopupStroke { float4 a, b; };
    struct PopupCell { float4 rect, frame; };
    struct PopupBakeOut { float4 position [[position]]; float2 p; float2 span [[flat]]; float height [[flat]]; };

    // 距離存成 d / (|d| + k)：外形附近的精度最高，遠處也還有值（往內縮的疊層要用）。k 是圖稿高度的比例。
    constant float SDF_K = 0.05;
    inline float popup_decode(float e) { float x = e * 2 - 1; return SDF_K * x / max(1 - abs(x), 1e-3); }

    vertex PopupBakeOut popup_bake_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device PopupCell *cells [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        PopupCell cell = cells[iid];
        float2 pad = 2 / 2048.0, at = mix(cell.rect.xy - pad, cell.rect.xy + cell.rect.zw + pad, c);
        float2 q = (at - cell.rect.xy) / cell.rect.zw;
        PopupBakeOut out;
        out.position = float4(at * float2(2, -2) + float2(-1, 1), 0, 1);
        out.p = float2((q.x - 0.5) * cell.frame.x, (1 - q.y) * cell.frame.y);
        out.span = cell.frame.zw;
        out.height = cell.frame.y;
        return out;
    }

    inline float popup_stroke(float2 p, PopupStroke s, const device float2 *points) {
        int kind = int(s.b.x);
        if (kind == 0) {
            float2 q = p - s.a.xy;
            float k0 = length(q / s.a.zw), k1 = length(q / (s.a.zw * s.a.zw));
            return k0 < 1e-3 ? -min(s.a.z, s.a.w) : k0 * (k0 - 1) / max(k1, 1e-5);
        }
        if (kind == 1) return sdBox(p - s.a.xy, s.a.zw, min(s.b.w, min(s.a.z, s.a.w)));
        if (kind == 2) return sdSegment(p, s.a.xy, s.a.zw) - s.b.w;
        int first = int(s.a.x), count = int(s.a.y);
        float best = 1e6, side = 1;
        float2 b = points[first + count - 1];
        for (int i = 0; i < count; i++) {
            float2 a = points[first + i], e = b - a, w = p - a;
            float2 q = w - e * saturate(dot(w, e) / max(dot(e, e), 1e-9));
            best = min(best, dot(q, q));
            bool3 c = bool3(p.y >= a.y, p.y < b.y, e.x * w.y > e.y * w.x);
            if (all(c) || all(!c)) side = -side;
            b = a;
        }
        return side * sqrt(best) - s.b.w;
    }

    fragment float4 popup_bake_fragment(PopupBakeOut in [[stage_in]], const device PopupStroke *strokes [[buffer(0)]], const device float2 *points [[buffer(1)]]) {
        float4 d = float4(1e3);
        int first = int(in.span.x), count = int(in.span.y);
        for (int i = 0; i < count; i++) {
            PopupStroke s = strokes[first + i];
            float v = popup_stroke(in.p, s, points);
            int c = int(s.b.y);
            d[c] = s.b.z > 0 ? max(d[c], -v) : min(d[c], v);
        }
        d /= in.height;
        return d / (abs(d) + SDF_K) * 0.5 + 0.5;
    }

    // 紙的纖維（可以無縫重複）：x 雲狀的厚薄、y 細纖維、z 顆粒。
    inline float tiled(float2 p, float period) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float2 a = fmod(i, period), b = fmod(i + 1, period);
        return mix(mix(hash21(a), hash21(float2(b.x, a.y)), f.x), mix(hash21(float2(a.x, b.y)), hash21(b), f.x), f.y);
    }

    fragment float4 popup_fibre_fragment(FullscreenOut in [[stage_in]]) {
        float2 p = in.uv;
        float cloud = tiled(p * 8, 8) * 0.5 + tiled(p * 16 + 3, 16) * 0.3 + tiled(p * 40 + 7, 40) * 0.2;
        float a = tiled(float2(p.x * 24 + tiled(p * 10, 10) * 3, p.y * 160), 1e4), b = tiled(float2(p.x * 150, p.y * 20 + tiled(p * 9 + 5, 9) * 3), 1e4);
        float edge = smoothstep(0.0, 0.06, min(min(p.x, 1 - p.x), min(p.y, 1 - p.y)));
        float fibre = mix(0.5, max(a, b), edge);
        return float4(cloud, fibre, hash21(floor(p * 256)), 1);
    }

    """
}
