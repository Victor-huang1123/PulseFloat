/// 花窗的作圖：圓規與直尺畫出的石窗櫺、鉛條與玻璃分格，每個尺寸只畫一次。
/// 貼圖 0：編號 + 1、離鉛條中線的距離、石材覆蓋率、整體覆蓋率。貼圖 1：法線 xy、石材的固定受光或玻璃的氣泡、玻璃的流紋。
enum RoseBakeShaders {
    static let text = """
    constant float2 ROSE = float2(0, \(RoseLayout.roseY));
    constant float RR = \(RoseLayout.roseRadius);
    constant float LX = \(RoseLayout.lancetX), LP = \(RoseLayout.lancetPitch), LH = \(RoseLayout.lancetHalf);
    constant float LA = \(RoseLayout.lancetApex), LS = \(RoseLayout.lancetStep), LB = \(RoseLayout.lancetBottom), LM = \(RoseLayout.medallion);
    constant float2 QUARRY = float2(\(RoseLayout.quarry.x), \(RoseLayout.quarry.y));
    constant float RISE = 0.1247;      // 起拱線到尖端：等邊尖拱
    constant float LEAD = 0.0036;      // 鉛條的半寬
    constant float S12 = TAU / 12, S24 = TAU / 24;

    inline float2 polar(float r, float a) { return r * float2(sin(a), cos(a)); }

    // 玫瑰窗的開口（玫瑰半徑為 1）：正值在石材裡，負值在玻璃裡。
    static float rose_open(float2 p) {
        float r = length(p), a = atan2(p.x, -p.y);
        float u = abs(a - round(a / S12) * S12);
        float2 q = polar(r, u);
        float d = r - 0.150;
        d = min(d, min(max(max(dot(q, float2(0.96593, -0.25882)) + 0.017, 0.205 - r), q.y - 0.47), length(q - float2(0, 0.47)) - 0.1046));
        float2 e = float2(0.25882, 0.96593), c = q - e * 0.640;
        float2 f = abs(float2(dot(c, float2(e.y, -e.x)), dot(c, e)));
        if (f.x < f.y) f = f.yx;
        d = min(d, length(f - float2(0.045, 0)) - 0.046);
        d = min(d, length(q - float2(0, 0.655)) - 0.042);
        float2 b = polar(r, abs(u - S24 / 2));
        d = min(d, min(max(max(dot(b, float2(0.99144, -0.13053)) + 0.015, 0.752 - r), b.y - 0.845), length(b - float2(0, 0.845)) - 0.0953));
        return min(d, length(b - float2(0.1240, 0.9419)) - 0.021);
    }

    struct Bay { float x, y, spring; int k; };
    static Bay bay_at(float2 p) {
        Bay b;
        b.k = int(clamp(round((abs(p.x) - LX) / LP), 0.0, 3.0));
        b.x = abs(p.x) - (LX + LP * b.k);
        b.y = p.y;
        b.spring = LA + LS * b.k + RISE;
        return b;
    }
    inline float arch(float x, float y, float spring) { return y < spring ? length(float2(abs(x) + LH, y - spring)) - 2 * LH : abs(x) - LH; }
    // 三葉形的拱頂：兩側圓瓣加上方一瓣，再用尖拱收住。
    static float bay_open(Bay b) {
        float x = abs(b.x), base = b.spring - 0.018;
        float lobes = min(min(length(float2(x - 0.026, b.y - base)) - 0.0465, length(float2(x, b.y - (b.spring - 0.070))) - 0.040), base - b.y);
        return max(max(arch(b.x, b.y, b.spring), b.y - LB), lobes);
    }
    static float spandrel_open(float2 p) {
        return max(max(RR + 0.020 - length(p - ROSE), p.y - 0.362), max(abs(p.x) - 0.440, 0.06 - p.y));
    }
    static float open_at(float2 p) {
        return min(min(rose_open((p - ROSE) / RR) * RR, bay_open(bay_at(p))), spandrel_open(p));
    }

    // 整座石框的外形：負值在裡面。
    static float outline(float2 p) {
        float ax = abs(p.x);
        float d = length(p - ROSE) - RR;
        d = min(d, sdBox(p - float2(0, 0.4070), float2(1.186, 0.021), 0.002));
        d = min(d, sdBox(p - float2(0, 0.4300), float2(1.204, 0.011), 0.003));
        d = min(d, sdBox(p - float2(0, 0.215), float2(0.468, 0.200), 0.0));
        float k = clamp(round((ax - LX) / LP), 0.0, 3.0);
        for (int i = 0; i < 2; i++) {
            float n = max(0.0, k - float(i)), x = ax - (LX + LP * n), top = LA + LS * n;
            d = min(d, max(arch(x, p.y, top + RISE) - 0.0225, p.y - 0.41));
            // 尖端的花飾：細頸、兩片葉與一顆芽。
            float2 f = float2(abs(x), p.y - (top - 0.022));
            d = min(d, sdSegment(f, float2(0, 0.006), float2(0, -0.034)) - 0.0042);
            d = min(d, length(f - float2(0.0100, -0.024)) - 0.0062);
            d = min(d, length((f - float2(0, -0.043)) * float2(1.25, 0.8)) - 0.0078);
        }
        return d;
    }

    // 到一條放射線的距離；背面那一半不算。
    inline float spoke(float t, float line, float m) { return cos(t - line) > 0 ? abs(sin(t - line)) * m : 1.0; }

    // 玻璃的編號與離最近一條分格線的距離；不在開口裡時編號為 -1。
    static float2 cell_at(float2 p) {
        float2 w = (p - ROSE) / RR;
        float r = length(w);
        if (r < 1) {
            float a = atan2(w.x, -w.y), t = a < 0 ? a + TAU : a;
            if (r < 0.150) {
                if (r < 0.062) return float2(0, (0.062 - r) * RR);
                float s = t / (TAU / 6), f = fract(s);
                return float2(1 + min(5.0, floor(s)), min(r - 0.062, r * sin(min(f, 1 - f) * TAU / 6)) * RR);
            }
            float k = round(a / S12), la = a - k * S12;
            float2 q = polar(r, la);
            k = k < 0 ? k + 12 : k;
            float side = q.x > 0 ? 1 : 0;
            if (q.y < 0.60 && r > 0.2 && abs(la) < S12 / 2 && (r < 0.47 || length(q - float2(0, 0.47)) < 0.11)) {
                float base = \(RoseLayout.petals) + k * 6, m = length(q - float2(0, 0.475));
                if (m < 0.058) return float2(base + 3, (0.058 - m) * RR);
                float d = m - 0.058;
                if (r < 0.335) return float2(base, min(d, 0.335 - r) * RR);
                d = min(min(d, abs(q.x)), r - 0.335);
                return q.y < 0.415 ? float2(base + 1 + side, min(d, 0.415 - q.y) * RR) : float2(base + 4 + side, min(d, q.y - 0.415) * RR);
            }
            if (length(q - float2(0, 0.655)) < 0.046) return float2(\(RoseLayout.circles) + k, 1);
            float h = min(11.0, floor(t / S12)), lh = t - (h + 0.5) * S12;
            float2 c = polar(r, lh) - float2(0, 0.640);
            if (r < 0.742) {
                float m = length(c), base = \(RoseLayout.quatrefoils) + h * 5;
                if (m < 0.027) return float2(base, (0.027 - m) * RR);
                float lobe = abs(c.x) > abs(c.y) ? (c.x > 0 ? 0 : 2) : (c.y > 0 ? 1 : 3);
                return float2(base + 1 + lobe, min(m - 0.027, abs(abs(c.x) - abs(c.y)) * 0.7071) * RR);
            }
            float n = min(23.0, floor(t / S24)), ln = t - (n + 0.5) * S24;
            float2 b = polar(r, ln);
            if (length(float2(abs(b.x), b.y) - float2(0.1240, 0.9419)) < 0.028) {
                float e = round(t / S24);
                return float2(\(RoseLayout.eyelets) + (e > 23 ? 0 : e), 1);
            }
            float base = \(RoseLayout.outers) + n * 4, m = length(b - float2(0, 0.856));
            if (m < 0.046) return float2(base, (0.046 - m) * RR);
            float d = m - 0.046;
            if (b.y < 0.806) return float2(base + 1, min(d, 0.806 - b.y) * RR);
            return float2(base + 2 + (b.x > 0 ? 1 : 0), min(min(d, abs(b.x)), b.y - 0.806) * RR);
        }
        if (abs(p.x) < 0.45) {
            float side = p.x < 0 ? 0 : 4;
            float2 q = float2(abs(p.x), p.y) - float2(0.394, 0.322);
            float m = length(q), base = \(RoseLayout.spandrels) + side;
            if (m < 0.026) return float2(base, 0.026 - m);
            // 三條鉛條由小圓片接到三邊。
            float t = atan2(q.x, -q.y), d = m - 0.026;
            d = min(d, min(spoke(t, -0.90, m), min(spoke(t, PI / 2, m), spoke(t, PI, m))));
            return float2(base + (t > -0.90 && t < PI / 2 ? 1 : (t >= PI / 2 ? 3 : 2)), d);
        }
        Bay b = bay_at(p);
        float order = p.x < 0 ? 3 - b.k : 4 + b.k;
        float x = p.x < 0 ? -b.x : b.x;
        float base = \(RoseLayout.lancets) + order * \(RoseLayout.lancetSlots);
        float2 m = float2(x, p.y - (b.spring + LB) / 2);
        float ml = length(m);
        if (ml < LM) {
            if (ml < 0.024) return float2(base, 0.024 - ml);
            float lobe = abs(m.x) > abs(m.y) ? (m.x > 0 ? 1 : 3) : (m.y < 0 ? 0 : 2);
            return float2(base + 1 + lobe, min(min(ml - 0.024, LM - ml), abs(abs(m.x) - abs(m.y)) * 0.7071));
        }
        float2 g = float2(x, LB - p.y) / QUARRY;
        float s = g.x + g.y, t = g.x - g.y, i = floor(s), j = floor(t);
        float c = i + j + 1, e = i - j;
        float slope = length(1 / QUARRY);
        float d = min(min(s - i, i + 1 - s), min(t - j, j + 1 - t)) / slope;
        if (abs(c) > 2) return float2(-1, 0);
        return float2(base + 5 + (e + 1) * 5 + c + 2, min(d, ml - LM));
    }

    // 玻璃片內離邊界的距離（鉛條中線與石縫取近的）。
    inline float pane_at(float2 p) { return min(cell_at(p).y, max(0.0, -open_at(p))); }

    // 石材的高度：外緣倒角、內側兩段線腳。
    static float relief(float2 p) {
        float o = max(0.0, open_at(p)), s = max(0.0, -outline(p));
        float t = saturate(o / 0.0085), e = saturate(s / 0.0100);
        float h = 0.0075 * sqrt(t * (2 - t)) + 0.0040 * smoothstep(0.0100, 0.0130, o);
        return min(h, 0.0115 * sqrt(e * (2 - e)));
    }

    struct RoseView { float4 view; };    // 寬、高、每單位像素數、每 pt 像素數
    struct RoseMaps { float4 shape [[color(0)]]; float4 surface [[color(1)]]; };

    fragment RoseMaps rose_bake(FullscreenOut in [[stage_in]], constant RoseView &v [[buffer(0)]]) {
        float unit = v.view.z, e = 0.7 / unit;
        float2 p = (in.position.xy - v.view.xy * 0.5) / unit;
        RoseMaps out;
        float sil = outline(p), open = open_at(p);
        float body = saturate(0.5 - sil * unit), stone = saturate(0.5 + open * unit);
        float2 cell = open < 1.5 / unit && body > 0 ? cell_at(p) : float2(-1, 0);
        float pane = max(0.0, min(cell.y, -open));
        out.shape = float4(cell.x + 1, pane, stone, body);
        float grain = fbm(p * 70 + 9, 3), fine = hash21(floor(in.position.xy / max(1.0, v.view.w * 0.5)));
        if (stone > 0.5) {
            float h = relief(p);
            float2 slope = float2(relief(p + float2(e, 0)) - h, relief(p + float2(0, e)) - h) / e;
            // 鑿痕：只在平面上看得到。
            slope += (float2(vnoise(p * 150), vnoise(p * 150 + 40)) - 0.5) * 0.13;
            float3 n = normalize(float3(-slope, 1.0));
            float3 key = normalize(float3(-0.52, -0.72, 0.62));
            float lit = 0.30 + 0.80 * saturate(dot(n, key));
            // 石縫：拱石一塊塊接起來。
            float2 w = p - ROSE;
            float r = length(w) / RR, joint = 1;
            if (r > 0.965 && r < 1.0) { float t = atan2(w.x, -w.y) / S24 + 0.5; joint = smoothstep(0.0, 1.0, abs(t - round(t)) * S24 * RR * unit); }
            else if (r > 1.0 && p.y > 0.385) { float t = p.x / 0.117 + (p.y > 0.419 ? 0.5 : 0.0); joint = smoothstep(0.0, 1.0, abs(t - round(t)) * 0.117 * unit); }
            else if (abs(p.x) > 0.455) { float t = p.y / 0.083; joint = smoothstep(0.0, 1.0, abs(t - round(t)) * 0.083 * unit); }
            lit *= (0.78 + 0.34 * grain + 0.05 * (fine - 0.5)) * mix(1.0, mix(0.62, 1.0, joint), saturate((unit - 90) / 160));
            out.surface = float4(n.xy * 0.5 + 0.5, saturate(lit), grain);
            return out;
        }
        float2 slope = float2(pane_at(p + float2(e, 0)) - pane, pane_at(p + float2(0, e)) - pane) / e;
        if (pane < LEAD) {
            // 鉛條是圓的：中線最高，兩側斜下去。
            out.surface = float4(slope * (pane / LEAD) * 0.5 + 0.5, 0.5, 0.5);
            return out;
        }
        // 手工玻璃：每片的流紋方向不同，夾著細小的氣泡。
        float seed = hash11(cell.x + 3), turn = (seed - 0.5) * 1.5;
        float2 l = float2(p.x * cos(turn) - p.y * sin(turn), p.x * sin(turn) + p.y * cos(turn)) + seed * 13;
        float2 wave = float2(vnoise(l * float2(34, 11)), vnoise(l * float2(34, 11) + 31)) - 0.5;
        float streak = fbm(l * float2(92, 13) + wave * 1.6, 3);
        float cloud = vnoise(l * 21 + 5);
        float2 cellSize = floor(l * 62), at = fract(l * 62) - 0.5 - (hash22(cellSize) - 0.5) * 0.6;
        float seedling = hash21(cellSize + 7) > 0.80 ? smoothstep(0.17, 0.05, abs(length(at) - 0.13)) : 0;
        out.surface = float4(wave * 0.8 + 0.5, seedling, saturate(0.12 + 0.72 * streak + 0.36 * cloud));
        return out;
    }
    """
}
