/// 雲層：升空與返航各穿過一次。由遠到近五片，越近捲得越快、拖得越長；遠的在火箭後面，近的在前面，火焰從裡面把它照亮。
enum RocketDeckShaders {
    static let source = """
    // 雲層在這個高度的濃度（世界 y）。
    inline float rocket_cover(float y) { return smoothstep(9.0, 19.0, y) * (1 - smoothstep(41.0, 51.0, y)); }

    // 火焰照在雲上：芯附近帶金，越遠越紅。
    inline float3 rocket_deck_fire(float r2) { return mix(float3(1.0, 0.30, 0.07), float3(1.0, 0.56, 0.22), 1 / (1 + r2 * 0.5)) / (1 + r2 * 0.085); }

    // 一片雲：near 是視差（1 和火箭同樣遠近），回傳還沒乘 alpha 的顏色與 alpha。
    inline float4 rocket_bank(float2 s, float2 toFire, float near, float seed, float full, constant RocketView &v, texture3d<float> solid) {
        float2 at = float2(s.x + seed * 17.0, s.y - 3.9 + v.deck.y * near);
        float3 q = float3(at * float2(0.056, 0.070), seed);
        // 快門時間裡捲過的距離：取三個樣本平均，慢的遠景仍然清楚。
        float smear = v.camera.w * near * 0.070 * 0.33;
        float n = 0, e = 0;
        for (int k = -1; k <= 1; k++) {
            float3 o = float3(0, k * smear, 0);
            n += solid.sample(rocketSolid, q + o).r;
            e += solid.sample(rocketSolid, (q + o) * 2.6 + 0.37).g;
        }
        n = n / 3;
        e = e / 3;
        float body = n + (e - 0.5) * 0.46;
        // 雲頂與雲底都是一團一團的；越遠要起伏越多，畫面上才看得見。
        // 鏡頭進了雲裡，往下看就一直是雲。
        float height = v.deck.y + (s.y - 3.9 + (body - 0.5) * 1.5) / near + (body - 0.5) * 6.0;
        float cover = rocket_cover(max(height, min(v.deck.y, 30.0))) * v.deck.x;
        float d = smoothstep(1 - full, 1.24 - full, body) * cover;
        if (d < 0.004) return 0;
        float r2 = dot(toFire, toFire);
        float2 to = toFire / sqrt(r2 + 0.05);
        float shade = solid.sample(rocketSolid, q + float3(to * 0.042, 0.02)).r, above = solid.sample(rocketSolid, q + float3(-0.02, 0.055, 0.02)).r;
        float relief = saturate(0.50 + (n - shade) * 2.3 + (e - 0.5) * 1.1), top = saturate(0.34 + (n - above) * 2.2 + (e - 0.5) * 1.0);
        // 天光只留在火光照不到的地方，兩種顏色才不會攪成一片。
        float3 c = (v.night.rgb * 0.7 + (v.night.rgb * 2.6 + v.tone[1].rgb * 0.17) * top * top) / (1 + 5.0 * v.deck.w * exp(-r2 * 0.035));
        // 迎著火的一面亮，薄的地方被光穿透。
        c += rocket_deck_fire(r2 * (1.25 - 0.45 * near)) * v.deck.w * (0.16 + 1.45 * relief * relief + 0.35 * (1 - d) * exp(-r2 * 0.05));
        return float4(c, d);
    }

    inline void rocket_deck(float2 s, constant RocketView &v, texture3d<float> solid, thread float4 &back, thread float4 &front) {
        // 離火焰最近的一點，在畫面上量。
        float2 top = rocket_unworld(float2(v.fire.x, v.fire.y), v), tip = rocket_unworld(float2(v.fire.x, v.deck.z), v);
        float2 toFire = float2(top.x, clamp(s.y, tip.y, max(top.y, tip.y))) - s;
        float r2 = dot(toFire, toFire), inside = rocket_cover(v.deck.y) * v.deck.x;
        // 雲裡的霧光，加上從火焰射出去的幾道光束。
        float2 ray = float2(s.x - top.x, s.y - mix(top.y, tip.y, 0.25));
        float2 way = ray / max(0.2, length(ray));
        float shaft = solid.sample(rocketSolid, float3(way * 0.42 + 0.2, v.deck.y * 0.004)).r * 0.6 + solid.sample(rocketSolid, float3(way * 1.1, 0.6)).r * 0.4;
        shaft = smoothstep(0.30, 0.72, shaft);
        float3 mist = v.night.rgb * 1.2 + v.tone[1].rgb * 0.016 + rocket_deck_fire(r2) * v.deck.w * (0.10 + 0.34 * shaft * exp(-r2 * 0.012));
        back = float4(mist, 1) * 0.90 * inside;
        const float4 banks[3] = { float4(0.10, 0.13, 1.08, 1), float4(0.26, 0.47, 0.66, 1), float4(0.62, 0.79, 0.52, 1) };
        for (int k = 0; k < 3; k++) {
            float4 c = rocket_bank(s, toFire, banks[k].x, banks[k].y, banks[k].z, v, solid);
            back = float4(c.rgb * c.a, c.a) + back * (1 - c.a);
        }
        back.rgb += rocket_deck_fire(r2) * v.deck.w * inside * 0.16 * shaft * exp(-r2 * 0.03);

        // 擦過鏡頭的雲絲：拉得很長，讓開火箭與火焰。
        float clear = 1 - 0.80 * exp(-toFire.x * toFire.x * 0.55);
        for (int k = 0; k < 2; k++) {
            float near = k == 0 ? 1.5 : 2.9;
            float2 at = float2(s.x * (k == 0 ? 0.120 : 0.075) + 0.31 * k, (s.y + v.deck.y * near) * (k == 0 ? 0.022 : 0.009));
            float n = solid.sample(rocketSolid, float3(at, 0.22 + 0.4 * k)).r, m = solid.sample(rocketSolid, float3(at * float2(3.1, 2.0), 0.7)).g;
            float a = smoothstep(0.50, 0.86, n + (m - 0.5) * 0.45) * inside * clear * (k == 0 ? 0.62 : 0.42);
            float3 c = v.night.rgb * 1.6 + v.tone[1].rgb * 0.06 * m + rocket_deck_fire(r2 * 0.8) * v.deck.w * (0.20 + 0.95 * m * m);
            front = float4(c, 1) * a + front * (1 - a);
        }
        // 冰晶：每格一顆，跟著雲往下飛成細線。
        for (int k = 0; k < 2; k++) {
            float2 cell = k == 0 ? float2(0.62, 2.6) : float2(0.36, 1.7), at = float2(s.x, s.y + v.deck.y * (k == 0 ? 0.82 : 0.45)) / cell;
            float2 id = floor(at), h = hash22(id + 17.0 * k), f = (at - id - float2(0.15 + 0.7 * h.x, 0.25 + 0.5 * hash21(id + 31.0))) * cell;
            float long_ = 0.05 + min(0.42, abs(v.camera.w) * 0.16) * (0.5 + 0.5 * h.y), wide = k == 0 ? 0.021 : 0.015;
            float ice = step(0.74, hash21(id + 5.0 + k)) * exp(-f.x * f.x / (wide * wide)) * exp(-f.y * f.y / (long_ * long_)) * (0.3 + 0.7 * h.y);
            float3 c = (v.tone[1].rgb * 0.35 + 0.18 + rocket_deck_fire(r2 * 0.6) * v.deck.w * 2.4) * ice * inside;
            front += float4(c, min(1.0, max(c.r, c.b)));
        }
    }

    """
}
