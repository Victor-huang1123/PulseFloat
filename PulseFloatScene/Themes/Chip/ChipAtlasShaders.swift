/// 矽面的俯視貼圖：晶粒邊框、標準元件列、各種巨集。只在建立時畫一次，之後靠 mipmap 與異向取樣，鏡頭移動不會閃爍。
/// 通道：r 結構亮度、g 活動度（熱圖點亮的先後）、b 正反器、a 金屬線。
enum ChipAtlasShaders {
    static let source = """
    struct Tile { float4 rect; float4 info; }; // info：種類、種子、1 表示反向排列的列、正反器
    struct TileOut { float4 position [[position]]; float2 p; float2 local; float2 size [[flat]]; float4 info [[flat]]; };
    vertex TileOut chip_tile_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Tile *tiles [[buffer(0)]]) {
        const device Tile &t = tiles[iid];
        float2 q = float2(vid & 1, vid >> 1), p = mix(t.rect.xy, t.rect.zw, q);
        TileOut out;
        out.position = float4(p.x / 80, -p.y / 33, 0, 1);
        out.p = p; out.size = t.rect.zw - t.rect.xy; out.local = q * out.size; out.info = t.info;
        return out;
    }
    // x 落在以 pitch 重複、寬 duty 的條紋內。
    inline float stripes(float x, float pitch, float duty) { return smoothstep(duty + 0.10, duty - 0.10, abs(fract(x / pitch) - 0.5) * 2); }
    inline float inRange(float x, float a, float b) { return step(a, x) * step(x, b); }
    inline float octagon(float2 p) { p = abs(p); return max(max(p.x, p.y), (p.x + p.y) * 0.70711); }

    inline float4 dieFrame(float2 p) {
        float2 e = float2(80, 33) - abs(p);
        float d = min(e.x, e.y);
        // 封環兩圈，角落切成 45 度。
        float seal = min(d, (e.x + e.y - 2.4) * 0.70711);
        float line = inRange(seal, 0.55, 0.95) + 0.6 * inRange(seal, 1.35, 1.6);
        // 核心電源環：VDD、VSS 各一圈。
        float2 r = float2(74.6, 27.6) - abs(p);
        float ring = min(r.x, r.y);
        line += 0.75 * inRange(ring, 0.0, 0.40) + 0.55 * inRange(ring, 0.70, 1.10);
        float io = step(ring, -0.2) * step(1.9, seal);
        float slots = io * stripes(e.x < e.y ? p.y + 2.5 : p.x + 2.5, 5.0, 0.86);
        return float4(0.05 + 0.14 * slots, 0.15, 0, line * 0.8);
    }
    inline float4 cell(TileOut in, bool filler) {
        float2 q = in.local;
        float y = in.info.z > 0.5 ? 2 - q.y : q.y;
        float seed = in.info.y;
        float rail = step(q.y, 0.17) + step(1.83, q.y);
        float gap = step(q.x, 0.07);
        if (filler) return float4(0.12 * (1 - gap), 0.10, 0, rail * 0.42);
        // p 型擴散區比 n 型寬；閘極是固定間距的直條。
        float diffusion = inRange(y, 0.34, 0.95) + inRange(y, 1.22, 1.62);
        float gate = stripes(q.x + 0.2, 0.4, 0.34) * inRange(y, 0.26, 1.74);
        float pinBar = inRange(y, 0.98, 1.16) * inRange(q.x, 0.25, in.size.x - 0.25) * step(0.45, seed);
        float r = 0.17 + 0.16 * fract(seed * 7.3) + 0.20 * diffusion + 0.16 * gate + 0.22 * pinBar;
        r = mix(r, 0.03, gap);
        return float4(r, 0.12 + 0.88 * fract(seed * 13.7), in.info.w * (1 - gap) * (0.55 + 0.45 * diffusion), rail * 0.42);
    }
    inline float4 sram(TileOut in) {
        float2 q = in.local, s = in.size;
        float2 e = min(q, s - q);
        float edge = min(e.x, e.y);
        if (edge < 0.45) return float4(0.10, 0.3, 0, inRange(edge, 0.12, 0.34) * 0.75);
        // 中央是列解碼器，靠觀者一側是感測放大器與 IO。
        float centre = abs(q.x - s.x * 0.5);
        if (centre < 1.1) return float4(0.20 + 0.34 * stripes(q.y, 0.8, 0.6), 0.75, 0, centre < 0.14 ? 0.6 : 0.0);
        if (q.y > s.y - 2.3) return float4(0.18 + 0.34 * stripes(q.x, 1.0, 0.62) * inRange(q.y, s.y - 1.9, s.y - 0.75), 0.9, 0, inRange(q.y, s.y - 2.3, s.y - 2.12) * 0.55);
        // 位元格 0.5 × 0.4；每 16 條字線斷開一次。
        float block = floor(q.y / 6.4), bank = step(s.x * 0.5, q.x);
        float seam = step(fract(q.y / 6.4), 0.045);
        float2 bit = float2(centre / 0.5, q.y / 0.4);
        float body = stripes(bit.x + 0.5, 1.0, 0.56) * stripes(bit.y + 0.5, 1.0, 0.62);
        float wordline = hash21(float2(floor(bit.y / 4) + block * 31, bank + floor(in.info.y * 91)));
        return float4(mix(0.13 + 0.36 * body, 0.05, seam), 0.25 + 0.75 * wordline, 0, 0.10 * stripes(bit.x, 4.0, 0.12));
    }
    inline float4 pll(TileOut in) {
        float2 q = in.local, s = in.size;
        float2 e = min(q, s - q);
        float edge = min(e.x, e.y);
        if (edge < 1.0) return float4(0.12, 0.4, 0, inRange(edge, 0.20, 0.45) * 0.8 + inRange(edge, 0.70, 0.85) * 0.4);
        // LC 振盪器的八角形電感，下方是電容陣列與除頻器。
        float2 c = q - float2(s.x * 0.5, 5.2);
        float r = octagon(c);
        float turns = inRange(r, 1.55, 4.15) * stripes(r - 1.55, 0.86, 0.60);
        float feed = inRange(abs(c.x), 0.18, 0.55) * inRange(c.y, 1.6, 5.0);
        float coil = max(turns * (1 - feed), feed * step(3.9, c.y));
        if (r < 4.6) return float4(0.09, 0.8, 0, coil);
        float2 bank = fract((q - float2(1.2, 9.5)) / 0.96);
        float caps = inRange(q.y, 9.5, 11.4) * inRange(bank.x, 0.16, 0.84) * inRange(bank.y, 0.16, 0.84);
        return float4(0.10 + 0.42 * caps, 0.6, 0, 0);
    }
    inline float4 analog(TileOut in) {
        float2 q = in.local, s = in.size;
        float2 e = min(q, s - q);
        float edge = min(e.x, e.y);
        if (edge < 0.8) return float4(0.12, 0.2, 0, inRange(edge, 0.25, 0.55) * 0.7);
        float split = s.x * 0.52;
        if (abs(q.x - split) < 0.3 || abs(q.y - s.y * 0.5) < 0.25) return float4(0.06, 0.2, 0, 0);
        bool right = q.x > split, lower = q.y > s.y * 0.5;
        if (!right && !lower) {
            // 指叉電容：手指交錯接到上下兩條匯流線。
            float comb = stripes(q.x, 0.8, 0.5) * inRange(q.y, 1.5, s.y * 0.5 - 0.9);
            float bus = inRange(q.y, 1.05, 1.4) + inRange(q.y, s.y * 0.5 - 0.85, s.y * 0.5 - 0.5);
            return float4(0.12 + 0.12 * comb, 0.45, 0, 0.65 * max(comb, bus));
        }
        if (right && !lower) {
            // 多指電晶體。
            float2 g = q - float2(split + 0.8, 1.4);
            float finger = inRange(fract(g.y / 2.6), 0.08, 0.80);
            return float4(0.12 + finger * (0.24 + 0.26 * stripes(g.x, 0.62, 0.45)), 0.35 + 0.5 * hash11(floor(g.y / 2.6)), 0, 0);
        }
        if (!right) {
            // 蛇形電阻：直條上下輪流相連。
            float pitch = 1.1, column = floor(q.x / pitch), x = fract(q.x / pitch), top = s.y * 0.5 + 0.9, low = s.y - 1.3;
            float bar = inRange(x, 0.30, 0.68) * inRange(q.y, top, low);
            float even = step(0.5, fract(column * 0.5) * 2);
            float link = even > 0.5 ? inRange(q.y, top, top + 0.4) : inRange(q.y, low - 0.4, low);
            float joined = link * step(0.30, x);
            float before = (even > 0.5 ? inRange(q.y, low - 0.4, low) : inRange(q.y, top, top + 0.4)) * step(x, 0.68);
            return float4(0.11 + 0.40 * max(bar, max(joined, before)), 0.6, 0, 0);
        }
        // 共質心的電容方陣。
        float2 cap = fract((q - float2(split + 0.7, s.y * 0.5 + 0.6)) / 1.45);
        float unit = inRange(cap.x, 0.12, 0.88) * inRange(cap.y, 0.12, 0.88);
        return float4(0.11 + 0.24 * unit, 0.5, 0, 0.35 * unit * (1 - inRange(cap.x, 0.24, 0.76) * inRange(cap.y, 0.24, 0.76)));
    }
    inline float4 rom(TileOut in) {
        float2 q = in.local, s = in.size;
        float2 e = min(q, s - q);
        float edge = min(e.x, e.y);
        if (edge < 0.45) return float4(0.10, 0.3, 0, inRange(edge, 0.12, 0.34) * 0.75);
        if (q.x < 2.2) return float4(0.18 + 0.32 * stripes(q.y, 0.7, 0.55), 0.8, 0, 0);
        // 內容由有沒有接觸孔決定。
        float2 bit = q / float2(0.46, 0.46);
        float coded = step(0.45, hash21(floor(bit) + 9.0)) * stripes(bit.x + 0.5, 1.0, 0.7) * stripes(bit.y + 0.5, 1.0, 0.7);
        return float4(0.13 + 0.36 * coded, 0.2 + 0.8 * hash11(floor(bit.x / 4) + 5.0), 0, 0.18 * stripes(bit.x, 8.0, 0.10));
    }
    fragment float4 chip_tile_fragment(TileOut in [[stage_in]]) {
        int kind = int(in.info.x + 0.5);
        switch (kind) {
            case 0: return saturate(dieFrame(in.p));
            case 1: return saturate(cell(in, false));
            case 2: return saturate(cell(in, true));
            case 3: return saturate(sram(in));
            case 4: return saturate(pll(in));
            case 5: return saturate(analog(in));
            default: return saturate(rom(in));
        }
    }
    """
}
