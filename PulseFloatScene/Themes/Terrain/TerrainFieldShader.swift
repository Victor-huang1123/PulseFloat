/// 大地的高度貼圖：x 高度、y 掃過的光、z 大鼓留下的記號、w 音樂的分量（決定峰頂多熱）。
enum TerrainFieldShader {
    static let source = """
    // 深度方向每 period 格重複的噪聲：列數折回時山的紋理接得起來。
    inline float land_noise(float2 p, float period) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = i.y - period * floor(i.y / period), b = i.y + 1.0 - period * floor((i.y + 1.0) / period);
        return mix(mix(hash21(float2(i.x, a)), hash21(float2(i.x + 1.0, a)), f.x), mix(hash21(float2(i.x, b)), hash21(float2(i.x + 1.0, b)), f.x), f.y);
    }
    // 折起來的噪聲：尖的稜線、平緩的谷地；高的地方細節比較多。
    inline float land_ridge(float2 p, float period, int octaves) {
        float sum = 0.0, amp = 0.56, weight = 1.0;
        for (int i = 0; i < octaves; i++) {
            float r = 1.0 - abs(2.0 * land_noise(p, period) - 1.0);
            r *= r;
            sum += amp * r * weight;
            weight = saturate(r * 1.7);
            amp *= 0.5;
            p = p * 2.0 + float2(37.0, 0.0);
            period *= 2.0;
        }
        return sum;
    }
    inline float2 land_cell(constant float2 *cells, constant Land &L, uint head, int column, int row) {
        int columns = int(L.grid.x), rows = int(L.flow.w);
        if (row >= rows - 1) return float2(0.0);
        int slot = (int(head) - max(row, 0) + rows) % rows;
        return cells[slot * (columns + 1) + column];
    }
    inline float4 land_weights(float t) {
        float a = 1.0 - t, t2 = t * t, t3 = t2 * t;
        return float4(a * a * a, 3.0 * t3 - 6.0 * t2 + 4.0, -3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0, t3) / 6.0;
    }
    // 頻譜歷史：兩個方向都是三次曲線，取樣再密也沒有折角。
    inline float2 land_history(constant float2 *cells, constant Land &L, uint head, float u, float row) {
        float x = u * (L.grid.x - 1.0), i = floor(x), j = floor(row);
        float4 a = land_weights(x - i), b = land_weights(row - j);
        float2 sum = float2(0.0);
        for (int n = 0; n < 4; n++) {
            float2 line = float2(0.0);
            for (int m = 0; m < 4; m++) line += a[m] * land_cell(cells, L, head, clamp(int(i) + m - 1, 0, int(L.grid.x) - 1), int(j) + n - 1);
            sum += b[n] * line;
        }
        return sum;
    }
    // 飛行穿過的縱谷；算式和 `TerrainFilm.path` 相同。
    inline float land_path(constant Land &L, float D) { return 0.95 * sin(D * 0.62 + L.film.z) + 0.45 * sin(D * 0.29 + 1.7); }
    // 爆點升起的山脈：兩壁夾著一條縱谷，盡頭一道隘口，過了之後整片展開。
    inline float land_range(constant Land &L, float2 p, int octaves) {
        float gap = abs(p.x - land_path(L, p.y)), open = smoothstep(12.0, 14.5, p.y);
        float wall = smoothstep(0.22, 1.7, gap), mass = land_ridge(p * float2(0.42, 0.5) + 11.0, 512.0, octaves);
        float tall = (0.35 + 2.3 * mass) * wall * mix(1.0, 0.62, open);
        float pass = 1.15 * exp(-(p.y - 11.8) * (p.y - 11.8) / 1.1);
        return 0.03 + tall + pass * (0.55 + 0.45 * wall);
    }

    fragment float4 terrain_field(FullscreenOut in [[stage_in]], constant Land &L [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                  constant float2 *cells [[buffer(2)]], constant uint &head [[buffer(3)]]) {
        float2 at = (in.position.xy - 0.5) / (float2(L.detail.x, L.grid.w) - 1.0);
        float d = land_distance(L, at.y), D = d + L.place.y, x = L.place.x + (at.x * 2.0 - 1.0) * land_half(L, d);
        bool block = L.place.z > 0.0;
        float u = land_frequency(L, x, D), across = (u - 0.5) * L.place.w, amp = L.shape.x, power = L.shape.w;
        int octaves = int(L.detail.y);

        // 音樂：退到這裡的那一列頻譜，長成山。
        float back = max(D, 0.0) * L.flow.z, row = back + 1.0 - L.flow.y, um = block ? saturate(u) : land_mirror(u);
        float2 data = land_history(cells, L, head, um, row);
        float now = smoothstep(0.35, 0.0, D);
        float line = um * (L.grid.x - 1.0), lower = floor(line);
        float live = mix(land_cell(cells, L, head, int(lower), 0).x, land_cell(cells, L, head, min(int(lower) + 1, int(L.grid.x) - 1), 0).x, line - lower);
        float music = mix(data.x, live, now) * L.mood.y;
        float aged = block ? 1.0 : smoothstep(L.shape.z, L.shape.z * 0.82, D);
        float presence = land_cell(cells, L, head, int(L.grid.x), int(row)).x * L.mood.y;
        float slice = L.flow.x - back, period = 4608.0 / (0.9 * L.flow.z);
        float rough = land_ridge(float2(across / 0.9 + 40.0, slice / (0.9 * L.flow.z)), period, octaves);
        float deep = smoothstep(0.0, 1.6, D);
        // 前緣低一點，看得過去；越往裡走越高，遠處的山才站得出地平線。
        float stature = block ? 1.0 : mix(0.66, 1.0, smoothstep(0.0, 5.0, D)) * (1.0 + 0.05 * D);
        float height = pow(music, mix(1.9, 1.4, smoothstep(0.0, 3.0, D))) * mix(0.96 + 0.08 * rough, 0.42 + 1.15 * rough, deep) * aged * amp * stature;

        // 沒有音樂的地方是平緩的沙丘。
        float dune = 1.0 - abs(2.0 * vnoise(float2(across * 0.34 + D * 0.16 + 3.0, D * 0.42 + 0.35 * sin(across * 0.8))) - 1.0);
        dune = dune * dune * (3.0 - 2.0 * dune);
        float drift = vnoise(float2(across * 0.95 + 0.6 * D, D * 1.05 + across * 0.3));
        height += (0.03 + mix(0.24, 0.36, smoothstep(0.0, 3.0, D)) * dune * (0.72 + 0.4 * drift) * (1.0 + 0.05 * D)) * (1.0 - presence * aged);

        // 最遠的一道山，月亮在它後面；月亮前面低一點。
        if (!block) {
            float far = smoothstep(L.shape.z * 0.78, L.shape.z * 1.02, D) * smoothstep(L.shape.z * 1.24, L.shape.z * 1.06, D);
            float notch = (x / max(d, 1.0) - L.sun.x / max(-L.sun.z, 0.2)) / 0.13;
            height += far * (0.75 + 2.1 * land_ridge(float2(across * 0.62 + 5.0, 9.4), 64.0, octaves)) * (1.0 - 0.38 * exp(-notch * notch)) * (1.0 + 0.16 * L.mood.w);
        }

        // 張力把大地壓平；爆點的波前走到哪裡，新的山脈就從哪裡站起來。
        float light = 0.0, risen = 0.0;
        if (L.film.y > 0.0) {
            float lag = L.film.x - D;
            risen = smoothstep(0.0, 1.6 + 0.12 * D, lag);
            float surge = 1.0 + 0.45 * exp(-(lag - 1.3) * (lag - 1.3) / 1.2);
            float range = land_range(L, float2(x, D), octaves) * surge * (0.82 + 0.35 * music) * (block ? 0.58 : 1.0);
            height = mix(height, range, risen * L.film.y);
            light += 2.2 * exp(-lag * lag / (0.35 + 0.05 * D)) * L.film.y * smoothstep(26.0, 12.0, D);
            // 飛行時兩壁上一道道的光，從隘口迎面掃過來。
            float gate = pow(0.5 + 0.5 * cos(D * 1.65 + L.gates.x), 14.0);
            light += L.gates.y * gate * risen * smoothstep(0.1, 0.9, range) * smoothstep(17.0, 10.0, D);
        }
        height *= 1.0 - 0.95 * L.mood.x * (1.0 - risen);

        // 大鼓：一道浪由前緣滾到地平線。
        for (int i = 0; i < 6; i++) {
            float4 kick = audio.kicks[i];
            if (kick.y <= 0.0) continue;
            float reach = (block ? 1.7 : 3.0) * (exp(kick.x * 1.55) - 1.0), wide = 0.42 + 0.10 * reach, away = (D - reach) / wide;
            float body = exp(-away * away * (away < 0.0 ? 0.55 : 1.6)), fade = 1.0 - smoothstep(0.5, 1.6, kick.x);
            float push = pow(kick.y, 1.4) * power * fade * (1.0 - 0.6 * L.film.y) * (1.0 - 0.8 * L.mood.x);
            height += body * push * (0.24 + 0.34 * min(height, 1.6)) * (block ? 0.75 : 1.0) * (0.8 + 0.4 * vnoise(float2(across * 1.3 + kick.w * 50.0, 2.0)));
            light += push * exp(-away * away * 5.0) * 1.5;
        }

        // 碰到：手底下隆起一座山丘；按下的漣漪往外傳。大小隨距離放大，在畫面上看起來都一樣。
        if (L.touch.z != 0.0 || L.touch.w != 0.0) {
            float reach = 0.17 * (L.touch.y - L.place.y);
            float2 off = float2(x - L.touch.x, (D - L.touch.y) * 0.8) / reach;
            float hill = exp(-dot(off, off) * 1.1);
            height += L.touch.z * hill * reach * mix(1.15, 0.75, L.mood.y);
            light += L.touch.w * hill * hill * 0.8;
        }
        for (int i = 0; i < 3; i++) {
            float4 ring = L.rings[i];
            if (ring.w == 0.0) continue;
            float reach = 0.17 * (ring.y - L.place.y), away = length(float2(x - ring.x, (D - ring.y) * 0.8)) / reach, front = ring.z * 5.2;
            float fade = exp(-ring.z * 2.4) * abs(ring.w) * smoothstep(1.35, 0.9, ring.z);
            float wave = exp(-(away - front) * (away - front) * 2.2);
            height += step(0.0, ring.w) * reach * fade * (wave * cos((away - front) * 3.4) * 0.95 - 0.5 * exp(-away * away * 2.0) * exp(-ring.z * 6.0));
            light += fade * wave * 1.7;
        }
        return float4(max(height, 0.0), light, data.y * aged * presence, saturate(music * 1.25) * aged + risen * L.film.y * 0.6);
    }
    """
}
