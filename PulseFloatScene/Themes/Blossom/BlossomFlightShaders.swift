/// 爆點「花吹雪」：每一朵花都有一條只由爆點經過秒數決定的路徑——枝頭、風暴、巨大櫻花裡的位置、再飛回枝頭。
/// 0…0.45 秒離枝，0.62…1.05 聚成花，1.42 起散開，2.32 前全部回到枝上。
enum BlossomFlightShaders {
    static let source = """
    struct Flight {
        float2 at;     // 版面座標
        float size;    // 直徑（版面單位）
        float angle;
        float loose;   // 0 在枝上、1 單片花瓣
        float light;   // 在空中的受光
        float2 heart;  // 花心色、花蕊
        float2 flip;   // 兩個軸的縮放（翻轉）
    };

    // 垂枝上 t 處的位置與角度。
    inline float3 onStrand(device const float4 *nodes, int strand, float t) {
        float x = saturate(t) * 15.999;
        int i = strand * strandStride + int(x);
        return mix(nodes[i].xyz, nodes[i + 1].xyz, fract(x));
    }
    inline float2 seatAt(device const float4 *nodes, constant Blossom &b, float t) {
        float3 n = onStrand(nodes, int(b.seat.x), t);
        float c = cos(n.z), s = sin(n.z);
        return n.xy + b.seat.z * float2(c, -s) + b.seat.w * float2(s, c);
    }

    // 巨大櫻花的姿態：緩緩轉動、略微後仰，聚攏時由半開到全開。回傳 xy 與深度。
    inline float3 giantAt(constant Blossom &b, float age) {
        float open = smoothstep(0.72, 1.22, age), leave = smoothstep(1.46, 2.0, age);
        float spin = 0.30 + 0.42 * (age - 1.2), c = cos(spin), s = sin(spin);
        float2 q = float2(b.form.x * c - b.form.y * s, b.form.x * s + b.form.y * c);
        // 還沒全開時花瓣往觀眾合起來。
        float r = length(q), bowl = mix(1.05, 0.0, open);
        float3 p = float3(q * mix(1.0, 0.45, saturate(bowl * r)), b.form.z + bowl * r * 0.7);
        float tilt = 0.42 + 0.10 * sin(age * 1.7), yaw = -0.30 + 0.30 * (age - 1.0);
        p.yz = float2(p.y * cos(tilt) - p.z * sin(tilt), p.y * sin(tilt) + p.z * cos(tilt));
        p.xz = float2(p.x * cos(yaw) + p.z * sin(yaw), -p.x * sin(yaw) + p.z * cos(yaw));
        float near = 1 / (1 - 0.24 * p.z);
        float grow = 0.450 * (1 + 0.03 * sin((age - 0.9) * 2.6)) * (1 + 0.10 * leave);
        return float3(float2(1.30, 0.505) + p.xy * grow * near, p.z);
    }

    // 橫貫畫面的三臂漩渦，靠近鏡頭的一側比較大、比較亮。
    inline float3 stormAt(constant Blossom &b, float age) {
        float s1 = b.look.w, s2 = b.more.y, s3 = fract(s1 * 7.31 + s2 * 3.17);
        float wide = 0.10 + 1.12 * pow(s2, 0.6);
        float spread = fract(s1 * 3) - 0.5;
        float arm = floor(s1 * 3) / 3 * TAU + spread * (0.22 + 3.4 * spread * spread);
        float turn = arm - wide * 3.4 + 6.6 * age - 1.4 * age * age + 1.0 * age / (0.35 + wide);
        float grow = 0.55 + 0.45 * smoothstep(0.0, 0.45, age);
        float x = cos(turn) * wide * grow * 1.12, z = sin(turn) * wide * grow;
        float near = 1 / (1 - 0.34 * z);
        float y = z * 0.25 + (s3 - 0.5) * (0.07 + 0.11 * wide) - x * 0.21 + 0.05 * sin(turn * 2 + s3 * 6);
        return float3(1.30 + x * near, 0.46 + y * near, z);
    }

    Flight blossomFlight(constant Blossom &b, device const float4 *nodes, float4 info, float2 seat, float age, float power) {
        float t = b.seat.y, seed = b.look.w, other = b.more.y;
        float leave = 0.015 + 0.15 * info.y + 0.05 * (1 - t) + 0.07 * other;
        float away = smoothstep(leave, leave + 0.34, age);
        float gather = 0.58 + 0.20 * seed, formed = smoothstep(gather, gather + 0.42, age);
        // 巨大的花由瓣尖往花心一層層散開；枝上由樹幹往枝梢重新開花。
        float start = 1.42 + 0.17 * info.y + 0.20 * (1 - saturate(length(b.form.xy))) + 0.06 * t + 0.04 * other;
        float back = saturate((age - start) / 0.40);
        float3 storm = stormAt(b, age), giant = giantAt(b, age);
        // 震波掃到的那一刻花先被炸離枝頭，接著才被風暴捲走。
        float since = age - (shockAway(seat) - 0.17) / 6.6 - 0.035 * other;
        float blown = since > 0 ? (1 - exp(-(since + 0.012) / 0.075)) * power : 0.0;
        float2 outward = normalize((seat - trunkHeart + float2(0, 0.10)) * float2(1, 0.8) + (float2(fract(seed * 9.1), fract(other * 13.7)) - 0.5) * 0.35);
        float2 p = mix(seat + outward * blown * (0.05 + 0.24 * other * other), storm.xy, away);
        float2 swirl = giant.xy - storm.xy;
        p = mix(p, giant.xy, formed) + float2(-swirl.y, swirl.x) * 0.45 * formed * (1 - formed);
        // 先飛到枝頭，再順著枝條滑到自己的位置。
        float toRoot = smoothstep(0.0, 0.72, back), down = smoothstep(0.30, 1.0, back);
        float2 home = seatAt(nodes, b, t * mix(0.12, 1.0, down));
        home = back >= 1 ? seat : home;
        float2 road = home - giant.xy;
        float bend = sin(PI * toRoot) * (0.20 + 0.10 * sin(info.z * 19));
        p = mix(p, home, toRoot) + float2(road.y, -abs(road.x) * 0.6) * bend;

        Flight f;
        f.at = p;
        f.loose = away * (1 - smoothstep(0.70, 1.0, back));
        float inForm = formed * (1 - smoothstep(0.0, 0.5, back));
        float stormSize = (0.0105 + 0.016 * other * other * other) / (1 - 0.40 * storm.z);
        float tumbling = (1 - inForm) * f.loose;
        float roll = age * (5 + 6 * seed) + seed * TAU;
        // 風暴裡的花瓣順著氣流拉長，看得出往哪裡捲。
        float2 wind = stormAt(b, age + 0.02).xy - storm.xy;
        float rush = tumbling * away * smoothstep(0.30, 0.0, back);
        f.size = mix(mix(b.look.x, stormSize, smoothstep(0.0, 0.6, away)), b.tone.w * 0.450 / (1 - 0.24 * giant.z), inForm);
        f.size = mix(f.size, b.look.x, smoothstep(0.55, 1.0, back));
        float spin = 0.30 + 0.42 * (age - 1.2);
        f.angle = mix(b.look.y + tumbling * roll * 0.5, b.form.w + spin, inForm);
        f.angle += blown * (seed - 0.5) * 5 * (1 - formed) * (1 - away);
        f.angle = mix(f.angle, atan2(wind.y, wind.x) + PI / 2, rush * 0.8);
        f.flip = mix(float2(1), float2(0.35 + 0.65 * abs(cos(roll)), 0.55 + 0.45 * abs(sin(roll * 0.7 + other * 6))), tumbling);
        // 花蕊的絲拉成細長條，接起來是一根一根的線。
        float filament = inForm * step(0.3, b.tone.z) * step(b.tone.z, 0.7);
        f.flip *= mix(float2(1), float2(0.55, 1.9), filament);
        f.flip.y *= 1 + 0.75 * rush * smoothstep(0.02, 0.06, length(wind));
        float stormLight = 0.46 + 0.26 * storm.z + 0.24 * (fract(other * 9.7) - 0.3);
        // 光從花的背後透過來：瓣緣最亮，隨花轉動慢慢移動。
        float formLight = b.tone.x * 0.95 + 0.10 * dot(normalize(b.form.xy + 1e-4), float2(cos(age), -0.8)) + 0.10 * smoothstep(1.3, 1.6, age);
        f.light = mix(stormLight, formLight, inForm);
        f.heart = b.tone.yz * inForm;
        return f;
    }
    """
}
