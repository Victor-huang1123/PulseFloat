/// 只畫一次的東西：煙霧的噪聲、布景與觀眾的剪影。
enum ConcertBakeShaders {
    static let source = """
    // 可無縫拼接的噪聲；r、g 是兩種尺度的煙霧，b、a 給氣柱與火焰。
    inline float concert_tile(float2 p, float period, float salt) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6 - 15) + 10);
        float2 a = fmod(i + period, period), b = fmod(i + 1 + period, period);
        return mix(mix(hash21(a + salt), hash21(float2(b.x, a.y) + salt), f.x), mix(hash21(float2(a.x, b.y) + salt), hash21(b + salt), f.x), f.y);
    }
    inline float concert_tiles(float2 uv, float period, float salt) {
        float sum = 0, amp = 0.55;
        for (int i = 0; i < 4; i++) { sum += amp * concert_tile(uv * period, period, salt + float(i) * 7.3); period *= 2; amp *= 0.48; }
        return saturate((sum - 0.52) * 1.7 + 0.5);
    }
    fragment float4 concert_noise_fragment(FullscreenOut in [[stage_in]]) {
        return float4(concert_tiles(in.uv, 4, 11), concert_tiles(in.uv, 7, 31), concert_tiles(in.uv, 6, 53), concert_tiles(in.uv, 9, 71));
    }

    // 布景：r 金屬與面板的明度、g 舞台地板、a 覆蓋。單位 pt，原點在舞台中線。
    fragment float4 concert_set_fragment(FullscreenOut in [[stage_in]], constant ConcertView &v [[buffer(0)]]) {
        float px = v.frame.z;
        float2 p = in.position.xy / px - float2(v.cam.x, v.frame.y);
        float x = abs(p.x);
        float4 c = float4(0);
        #define COVER(d) saturate(0.5 - (d) * px)
        #define PUT(a, shade) { float k = (a); c = mix(c, float4(shade, 0, 0, 1), k); }

        // 舞台：地板是梯形，前緣有一道厚度。
        float t = (p.y - 101.8) / 8.7, half_width = mix(99.0, 131.0, saturate(t));
        PUT(COVER(max(x - 131.5, max(110.4 - p.y, p.y - 131))) * 1.0, 0.035 + 0.02 * step(0.5, fract(p.x / 13.1)))
        float deck = COVER(max(x - half_width, max(101.8 - p.y, p.y - 110.5)));
        c = mix(c, float4(0.07, 1, 0, 1), deck);

        // 側塔與弧形桁架：兩根主弦加斜撐。
        float mast = x - 131, mast_y = clamp(p.y, 22.0, 106.0);
        float lattice = abs(fract(p.y / 9) * 2 - 1) * 5 - 2.5;
        float tower = min(abs(abs(mast) - 2.6) - 0.5, abs(mast - lattice) * 0.88 - 0.28);
        PUT(COVER(max(tower, abs(p.y - mast_y) - 0.1)), 0.42)
        float arch = p.y - (13.4 + 10.2 * pow(x / 131, 2.0));
        float brace = abs(fract(p.x / 8) * 2 - 1) * 4.8 - 2.4;
        float truss = min(abs(abs(arch) - 2.5) - 0.42, abs(arch - brace) * 0.85 - 0.26);
        PUT(COVER(max(truss, x - 134)), 0.5)

        // 線陣列喇叭：一節節往內彎。
        float hang = clamp(p.y, 24.0, 60.0), curve = 74.2 - 2.8 * pow((hang - 24) / 36, 2.0);
        float box = max(abs(x - curve) - 2.6, abs(p.y - 42) - 18);
        PUT(COVER(box), 0.12 + 0.2 * smoothstep(0.25, 0.05, abs(fract((p.y - 24) / 4) - 0.5) * 2 - 0.0) + 0.1 * step(0.86, fract((p.y - 24) / 4)))
        PUT(COVER(max(abs(x - 74) - 0.35, max(14 - p.y, p.y - 24))), 0.3)

        // 螢幕：深色面板與金屬框。
        float wall = sdBox(p - float2(0, 64.5), float2(70, 38), 1.2);
        PUT(COVER(wall), 0.34)
        PUT(COVER(wall + 1.1), 0.02)
        float slant = (x - 79) / 45.7, top = mix(48.8, 47.5, slant), bottom = mix(91.2, 92.0, slant);
        float side = max(max(78 - x, x - 126.2), max(top - 1.4 - p.y, p.y - bottom - 1.4));
        PUT(COVER(side), 0.3)
        PUT(COVER(side + 1), 0.02)

        // 地上的監聽喇叭與掛在桁架下的燈體。
        float wedge = abs(fract(x / 26 + 0.5) - 0.5) * 26;
        PUT(COVER(max(max(wedge - 3.2, abs(x - 52) - 42), max(107.4 - p.y - (3.2 - wedge) * 0.25, p.y - 110.6))), 0.1)
        for (int i = 0; i < 7; i++) {
            float u = (float(i) * 2 + 1) / 13;
            float2 lamp = float2(u * 119.6, 75 - 10.4 * (5.95 - u * u));
            PUT(COVER(min(sdBox(float2(x, p.y) - lamp + float2(0, 0.4), float2(1.5, 1.9), 0.9), abs(x - lamp.x) - 0.4 + max(0.0, abs(p.y - lamp.y + 2.5) - 1.5) * 4)), 0.2)
        }
        return c;
    }

    // 觀眾的剪影：8 個姿勢一字排開，每格 1.3 × 2 公尺，原點是頭的中心；存成距離場（±0.12 公尺），放大也銳利。
    inline float concert_limb(float2 p, float2 a, float2 b, float ra, float rb) {
        float2 pa = p - a, ba = b - a;
        float h = saturate(dot(pa, ba) / dot(ba, ba));
        return length(pa - ba * h) - mix(ra, rb, h);
    }
    inline float concert_arm(float2 p, float2 shoulder, float2 elbow, float2 hand) {
        float d = min(concert_limb(p, shoulder, elbow, 0.062, 0.047), concert_limb(p, elbow, hand, 0.046, 0.032));
        return smin(d, length((p - hand) * float2(1, 0.8)) - 0.046, 0.03);
    }
    fragment float4 concert_people_fragment(FullscreenOut in [[stage_in]]) {
        int pose = int(in.uv.x * 8);
        float2 p = float2(fract(in.uv.x * 8) * 1.3 - 0.65, 0.95 - in.uv.y * 2);
        float2 head = p;
        // 頭微微側向一邊，體態才不會全部一樣。
        head.x -= (pose == 1 || pose == 5 ? 0.02 : pose == 6 ? -0.02 : 0.0);
        float d = length(head * float2(1.22, 1)) - 0.128;
        if (pose == 3) d = smin(d, sdBox(p - float2(0, -0.12), float2(0.125, 0.17), 0.1), 0.05);
        if (pose == 4) d = smin(d, length(p - float2(0.02, 0.15)) - 0.052, 0.03);
        if (pose == 7) d = min(d, max(length((p - float2(0, 0.045)) * float2(0.92, 1.25)) - 0.128, 0.02 - p.y));
        if (pose == 7) d = min(d, concert_limb(p, float2(0.05, 0.045), float2(0.2, 0.03), 0.022, 0.012));
        d = smin(d, concert_limb(p, float2(0, -0.1), float2(0, -0.25), 0.06, 0.09), 0.07);
        float slope = pose == 3 || pose == 4 ? 0.165 : 0.185;
        d = smin(d, concert_limb(p, float2(-slope, -0.33), float2(slope, -0.33), 0.085, 0.085), 0.14);
        d = smin(d, sdBox(p - float2(0, -0.86), float2(0.275, 0.56), 0.1), 0.06);
        float2 l = float2(-0.22, -0.27), r = float2(0.22, -0.27);
        if (pose == 0) d = smin(d, min(concert_arm(p, r, float2(0.335, 0.10), float2(0.36, 0.47)), concert_arm(p, l, float2(-0.36, 0.06), float2(-0.31, 0.42))), 0.03);
        if (pose == 1) d = smin(d, concert_arm(p, r, float2(0.29, 0.13), float2(0.22, 0.52)), 0.03);
        if (pose == 2) d = smin(d, min(concert_arm(p, r, float2(0.30, 0.08), float2(0.075, 0.38)), concert_arm(p, l, float2(-0.30, 0.08), float2(-0.075, 0.38))), 0.03);
        if (pose == 2) d = min(d, sdBox(p - float2(0, 0.47), float2(0.115, 0.066), 0.012));
        if (pose == 3) d = smin(d, min(concert_arm(p, r, float2(0.36, 0.08), float2(0.05, 0.42)), concert_arm(p, l, float2(-0.36, 0.08), float2(-0.05, 0.42))), 0.03);
        if (pose == 5) d = smin(d, min(concert_arm(p, r, float2(0.40, 0.02), float2(0.31, 0.35)), concert_arm(p, l, float2(-0.42, -0.10), float2(-0.40, 0.24))), 0.03);
        if (pose == 6) d = smin(d, concert_arm(p, l, float2(-0.33, 0.12), float2(-0.30, 0.50)), 0.03);
        return float4(saturate(0.5 - d / 0.24));
    }
    """
}
