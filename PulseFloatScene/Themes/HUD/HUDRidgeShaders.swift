/// 瀑布與前景曲線：先用深度把前面的稜線當成擋板，後面的線才被真的遮住，桌布仍然透得過來。
enum HUDRidgeShaders {
    static let source = """
    // MARK: 稜線的身體（擋板）
    struct HudCurtainOut { float4 position [[position]]; float x; float below; float height; float fade; float heat; float level; };

    // count：總列數、第一台儀表的列數、每列畫幾份（2 是連頭頂的一起）。由遠到近畫；飛行時先畫第二台，第一台的歷史則重複，峽谷才夠長。
    inline float hud_order(constant HudU &u, uint id, float3 count, thread float &loop, thread int &row) {
        float n = count.x - 1 - float(id), first = count.y * count.z, k;
        if (n >= first) { loop = 1; k = n - first; }
        else { k = floor(n / count.z); loop = count.z > 1.5 && fract(n * 0.5) > 0.25 ? -1.0 : 0.0; }
        int rows = int(u.depth.z);
        row = (int(u.depth.w) - int(k) + rows * 4) % rows;
        return k + u.depth.y;
    }

    vertex HudCurtainOut hud_curtain_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant HudU &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            const device float *data [[buffer(2)]], constant float3 &count [[buffer(3)]]) {
        float loop; int row;
        float k = hud_order(u, iid, count, loop, row), x = float(vid / 2) / float(kColumns - 1);
        float v = hud_value(data, row, x);
        HudSpot s = hud_spot(u, audio, x, v, k, loop);
        float3 p = s.p;
        bool low = vid & 1;
        if (low) p.y = loop < 0 ? min(p.y, s.floor_) : max(p.y, s.floor_);
        p = hud_camera(u, p);
        HudCurtainOut out;
        out.position = hud_clip(u, p);
        out.x = x; out.level = v; out.heat = s.heat;
        out.height = max(loop < 0 ? s.p.y - s.floor_ : s.floor_ - s.p.y, 0.01);
        out.below = low ? out.height : 0.0;
        out.fade = hud_fade(u, k, x, p, loop);
        return out;
    }
    fragment float4 hud_curtain_fragment(HudCurtainOut in [[stage_in]], constant HudU &u [[buffer(0)]]) {
        float3 tint = palette3(u.color, in.x);
        float rim = exp(-in.below / 7.0), scan = hud_scan(u, in.x), dive = u.squash.w;
        // 飛在中間時，稜線的身體也看得到頻段的刻痕。
        float band = in.x * u.touch.z, line = max(fwidth(band), 1e-3);
        float groove = dive * saturate((abs(fract(band) - 0.5) - 0.5) / line + 1.0) * saturate(1.4 - line * 2.0) * exp(-in.below / 46.0);
        float light = in.fade * (0.05 + (0.26 + 0.5 * in.heat + 0.25 * scan) * rim + 0.42 * groove);
        float solid = mix(0.30, 0.86, dive) * in.fade;
        float3 c = u.deep.rgb * solid + tint * tint * light;
        return float4(c, max(solid, max(c.r, max(c.g, c.b))));
    }

    // MARK: 發光的線
    struct HudLineOut { float4 position [[position]]; float x; float side; float reach; float fade; float heat; float level; };

    // 前後各看一點算出畫面上的法線，線在任何角度都一樣粗。
    inline HudLineOut hud_ribbon(constant HudU &u, float3 before, float3 at, float3 after, float width, float side, float lean) {
        HudLineOut out;
        float4 c = hud_clip(u, at), a = hud_clip(u, before), b = hud_clip(u, after);
        float2 way = hud_screen(u, b) - hud_screen(u, a);
        float size = length(way);
        float2 normal = size > 1e-4 ? float2(-way.y, way.x) / size : float2(0, 1);
        float px = 1 / u.view.z, wide = width * 0.5 + px;
        c.xy += normal * side * wide / u.view.xy * float2(2, -2) * c.w;
        c.z -= lean * c.w;
        out.position = c;
        out.side = side * wide; out.reach = width * 0.5;
        return out;
    }

    vertex HudLineOut hud_ridge_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant HudU &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                       const device float *data [[buffer(2)]], constant float3 &count [[buffer(3)]]) {
        float loop; int row;
        float k = hud_order(u, iid, count, loop, row), step_ = 1.0 / float(kColumns - 1), x = float(vid / 2) * step_;
        float v = hud_value(data, row, x);
        HudSpot s = hud_spot(u, audio, x, v, k, loop);
        float3 p = hud_camera(u, s.p);
        float3 a = hud_camera(u, hud_spot(u, audio, x - step_, hud_value(data, row, x - step_), k, loop).p);
        float3 b = hud_camera(u, hud_spot(u, audio, x + step_, hud_value(data, row, x + step_), k, loop).p);
        float gap = max((u.eye.z - p.z) / u.eye.z, 0.05);
        HudLineOut out = hud_ribbon(u, a, p, b, clamp(1.15 / gap, 0.7, 2.6) * u.front.w, vid & 1 ? 1.0 : -1.0, 0.0022 / gap);
        out.x = x; out.level = v; out.heat = s.heat;
        out.fade = hud_fade(u, k, x, p, loop);
        return out;
    }
    inline float hud_cover(HudLineOut in, float px) { return saturate((in.reach - abs(in.side)) / px + 0.5); }

    fragment float4 hud_ridge_fragment(HudLineOut in [[stage_in]], constant HudU &u [[buffer(0)]]) {
        float3 tint = palette3(u.color, in.x);
        float scan = hud_scan(u, in.x);
        float bright = 0.50 + 0.35 * u.touch.w + 0.30 * in.level + 1.5 * in.heat + 0.8 * scan + 0.9 * u.squash.w;
        float a = saturate(in.fade * (0.62 + 0.38 * u.touch.w + 0.5 * in.heat + 0.5 * scan + 0.4 * u.squash.w)) * hud_cover(in, 1 / u.view.z);
        float3 c = mix(tint, float3(1), saturate(0.45 * in.heat + 0.2 * scan)) * bright;
        return float4(c * a, a);
    }

    // MARK: 往深處走的線：主要頻率與十字準線的那一個頻率
    struct HudRail { float x; float strength; };
    vertex HudLineOut hud_rail_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant HudU &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                      const device float *data [[buffer(2)]], const device HudRail *rails [[buffer(3)]]) {
        float x = rails[iid].x, n = float(vid / 2);
        int rows = int(u.depth.z);
        float3 spots[3];
        float here = 0, heat = 0;
        for (int i = 0; i < 3; i++) {
            float k = clamp(n + float(i - 1), 0.0, u.depth.z);
            // 第 0 點在前景，之後每一點落在一列稜線上。
            int row = k < 0.5 ? rows : (int(u.depth.w) - int(k) + 1 + rows * 2) % rows;
            HudSpot s = hud_spot(u, audio, x, hud_value(data, row, x), k < 0.5 ? 0.0 : k - 1 + u.depth.y, u.front.y);
            if (i == 1) { here = k < 0.5 ? 0.0 : k - 1 + u.depth.y; heat = s.heat; }
            spots[i] = hud_camera(u, s.p);
        }
        HudLineOut out = hud_ribbon(u, spots[0], spots[1], spots[2], 0.8, vid & 1 ? 1.0 : -1.0, 0.004);
        out.x = x; out.level = rails[iid].strength; out.heat = heat;
        out.fade = hud_fade(u, here, x, spots[1], u.front.y) * (u.front.y > 0.5 ? u.front.x : 1.0);
        return out;
    }
    fragment float4 hud_rail_fragment(HudLineOut in [[stage_in]], constant HudU &u [[buffer(0)]]) {
        float a = saturate(in.level * (1 + 1.6 * u.touch.w) * in.fade) * hud_cover(in, 1 / u.view.z);
        return float4(palette3(u.color, in.x) * (0.7 + 0.8 * in.level) * a, a);
    }

    // MARK: 前景：現在的頻譜
    vertex HudCurtainOut hud_glass_vertex(uint vid [[vertex_id]], constant HudU &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]], const device float *data [[buffer(2)]]) {
        float x = float(vid / 2) / float(kColumns - 1), v = hud_value(data, int(u.depth.z), x);
        HudSpot s = hud_spot(u, audio, x, v, 0, u.front.y);
        float3 p = s.p;
        if (vid & 1) p.y = max(p.y, s.floor_);
        HudCurtainOut out;
        out.position = hud_clip(u, hud_camera(u, p));
        // 寫下最近的深度：後面整張瀑布疊上來時會跳過玻璃蓋住的地方。
        out.position.z = 0;
        out.x = x; out.level = v; out.heat = s.heat; out.fade = u.front.x;
        out.below = vid & 1 ? max(s.floor_ - s.p.y, 0.0) : 0.0;
        out.height = max(s.floor_ - s.p.y, 0.01);
        return out;
    }
    fragment float4 hud_glass_fragment(HudCurtainOut in [[stage_in]], constant HudU &u [[buffer(0)]], texture2d<float> back [[texture(0)]]) {
        float2 pixel = in.position.xy, size = u.view.xy * u.view.z;
        float unit = u.view.y / 155.0, d = in.below / unit;
        // 玻璃越靠近斷面越厚，後面的稜線被折過去；坡度由導數得到。
        float2 slope = float2(dfdx(in.height), 0) * u.view.z * 0.5;
        float bend = (6.0 * exp(-d / 9.0) + 1.5) * u.front.x * u.view.z * unit;
        float4 behind = back.sample(linearClamp, (pixel + float2(-clamp(slope.x, -1.2, 1.2), -0.7) * bend) / size);
        float3 tint = palette3(u.color, in.x), pure = tint * tint;
        float top = exp(-d / 7.0), body = saturate(in.level * 5), scan = hud_scan(u, in.x);
        float inner = exp(-(d - 4.4) * (d - 4.4) / 0.5) * body;            // 玻璃的後緣
        float sheen = exp(-pow((in.x * 2.2 + d * 0.012 - fract(u.view.w + 0.35) * 3.4 + 0.5) * 5.0, 2.0));
        // 每個頻段刻一道細溝，像側邊打光的壓克力：光由曲線沿著刻痕往下傳。
        float band = in.x * u.touch.z, away = abs(fract(band) - 0.5), line = max(fwidth(band), 1e-3);
        float groove = saturate((away - 0.5) / line + 1.0) * saturate(1.6 - line * 3.0);
        float light = body * (0.07 + (0.30 + 0.6 * in.heat) * top + 0.12 * scan + 0.12 * sheen);
        light += body * groove * (0.10 + 0.34 * exp(-d / 26.0) + 0.5 * in.heat + 0.25 * scan) + 0.16 * exp(-(in.height - in.below) / (3.5 * unit));
        float3 c = (pure * 1.05 + tint * 0.15) * light + mix(tint, float3(1), 0.3) * inner * 0.22;
        float a = max(0.16 * body, max(c.r, max(c.g, c.b)));
        c += u.deep.rgb * 0.16 * body;
        // 淡出時剛好是沒有折射的原圖。
        float f = u.front.x;
        c *= f; a *= f;
        return float4(c + behind.rgb * (1 - a) * mix(1.0, 0.86, f * body), a + behind.a * (1 - a));
    }

    // 即時曲線（實例 0）與峰值保持線（實例 1）。
    vertex HudLineOut hud_live_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant HudU &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                      const device float *data [[buffer(2)]]) {
        bool peak = iid == 0;
        int row = int(u.depth.z) + (peak ? 1 : 0);
        float step_ = 1.0 / float(kColumns - 1), x = float(vid / 2) * step_, v = hud_value(data, row, x), live = hud_value(data, int(u.depth.z), x);
        HudSpot s = hud_spot(u, audio, x, v, 0, u.front.y);
        float3 a = hud_camera(u, hud_spot(u, audio, x - step_, hud_value(data, row, x - step_), 0, u.front.y).p);
        float3 b = hud_camera(u, hud_spot(u, audio, x + step_, hud_value(data, row, x + step_), 0, u.front.y).p);
        float width = peak ? 0.9 : 1.45 + 0.9 * s.heat + 2.2 * u.squash.z;
        HudLineOut out = hud_ribbon(u, a, hud_camera(u, s.p), b, width * u.front.w, vid & 1 ? 1.0 : -1.0, 0);
        out.x = x; out.level = peak ? -1.0 : v; out.heat = s.heat;
        out.fade = u.front.x * (peak ? 0.72 * smoothstep(1.2, 4.0, (v - live) * u.plot.w) * (1 - u.squash.x) : 1.0);
        return out;
    }
    fragment float4 hud_live_fragment(HudLineOut in [[stage_in]], constant HudU &u [[buffer(0)]]) {
        float3 tint = palette3(u.color, in.x);
        float a = hud_cover(in, 1 / u.view.z) * in.fade;
        if (in.level < 0) return float4(mix(tint, float3(1), 0.35) * 0.95 * a, a);
        float hot = saturate(0.42 + 0.35 * in.heat + 0.5 * u.squash.z);
        float power = 1.35 + 0.35 * in.level + 1.6 * in.heat + 0.8 * hud_scan(u, in.x) + 1.1 * u.squash.x + 2.4 * u.squash.z;
        return float4(mix(tint, float3(1), hot) * power * a, a);
    }

    """
}
