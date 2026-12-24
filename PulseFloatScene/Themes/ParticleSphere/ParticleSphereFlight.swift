/// 粒子怎麼從一個形狀飛到下一個、張力時怎麼坍縮、爆點怎麼炸開；以及把每顆粒子算到畫面上的 compute。
enum ParticleSphereFlight {
    static let source = """
    // 算好的粒子：位置（裁切空間）、上一個快門的位置差（px）、半徑（px）、形狀（0 圓點、1 星芒、2 失焦的圓）。
    struct Mote { float4 clip; float2 tail; float size, kind; half4 color; float2 extra; };

    inline float ease5(float x) { x = saturate(x); return x * x * x * (x * (x * 6 - 15) + 10); }

    // 像椋鳥群一樣換形狀：同一段的粒子收成一股，一股接一股離隊、繞過畫面，再散開落定。
    inline float3 flock(Seed s, float3 from, float3 to, float phase, float seed) {
        float lane = floor(s.v * 12), order = mix(s.v, hash11(lane + 3.7 + seed * 91), 0.45);
        float own = saturate(phase * 1.95 - order * 0.95 + (s.r.w - 0.5) * 0.10 * (1 - phase) * phase * 4), e = ease5(own);
        float bell = sin(PI * own); bell *= bell;
        float w = phase * 0.62 + fract(s.v * 12) * 0.62 + seed, lead = hash11(lane + 17.0), around = TAU * (w * 0.80 + lead * 0.8);
        float3 heart = float3((1.25 + 0.95 * hash11(lane + 29.0)) * sin(around), 0.74 * sin(around * 1.5 + lead * 9), 0.95 * cos(around));
        float a = floor(s.u * 5) / 5 * TAU + w * 21 + lead * 6, girth = 0.022 + 0.035 * s.r.z * s.r.z + 0.030 * lead;
        heart += float3(cos(a) * 0.5, sin(a), cos(a + 1.2)) * girth;
        return mix(mix(from, to, e), heart, bell * 0.95);
    }

    // 坍縮：先被拉成吸積盤，繞著中心越轉越快，最後掉進一個點。
    inline float3 collapse(Seed s, float3 p, float pull, constant Sculpture &k) {
        if (pull <= 0) return p;
        float own = saturate(pull * 1.30 - s.r.w * 0.30), fall = own * own * (3 - 2 * own);
        float3 q = rotZ(rotX(p, -0.30), 0.12);
        float r = length(q.xz);
        q.y *= 1 - 0.94 * fall;
        q = rotY(q, fall * (2.2 + 1.8 / (0.35 + r)));
        q *= 1 - 0.965 * fall;
        // 一部分粒子留在盤上，沿著螺線不斷落進去。
        float stay = step(0.62, s.r.y) * smoothstep(0.35, 1.0, own);
        float depth = fract(s.u + k.flow.w / TAU * 2 * (1 + floor(s.r.z * 2))), ring = (0.04 + 1.30 * (1 - depth) * (1 - depth)) * (1.35 - 0.70 * pull);
        float arm = floor(s.r.x * 3) / 3 * TAU + s.g * 0.28 - 2.3 * log(ring) - k.flow.w * 2;
        q = mix(q, float3(ring * cos(arm), s.h * 0.012 * ring, ring * sin(arm)), stay);
        return rotX(rotZ(q, -0.12), 0.30);
    }

    // 超新星：衝擊殼飛過鏡頭、絲狀噴流、留在畫面裡打轉的雲。
    inline float3 burst(Seed s, float age, float seed) {
        float3 rnd = normalize(float3(s.g, s.h, s.r.y * 2 - 1) + 1e-3);
        if (s.r.x < 0.20) {
            float y = 1 - 2 * s.v, ring = sqrt(max(0.0, 1 - y * y)), a = s.u * TAU;
            float3 d = float3(ring * cos(a), y, ring * sin(a));
            float ripple = 0.88 + 0.24 * vnoise3(d * 3.2 + seed * 40);
            return d * (0.30 + 8.5 * (1 - exp(-age * 1.45))) * ripple;
        }
        float finger = floor(s.u * 46);
        float3 q = hash31(finger + 1 + floor(seed * 997)) * 2 - 1, axis = normalize(q * float3(1.5, 0.85, 1.0) + 1e-3);
        if (s.r.x < 0.78) {
            float reach = 0.15 + pow(s.r.y, 0.75) * (2.0 + 2.2 * hash11(finger + 5.0));
            float r = reach * (1 - exp(-age * (4.6 - 1.4 * s.r.y))) + age * 0.22 * reach;
            float3 bend = float3(axis.z, axis.x, -axis.y) * 0.20 * r * sin(r * 2.1 + finger);
            float3 p = axis * r + bend + rnd * r * (0.008 + 0.060 * s.r.z * s.r.z * s.r.z);
            return rotZ(rotY(p, age * 0.9 * exp(-r * 0.35)), age * 1.9 * exp(-r * 0.55)) * float3(1.12, 0.86, 1.0);
        }
        float r = (0.15 + 1.75 * s.r.z) * (1 - exp(-age * 3.4));
        float3 p = rnd * r * float3(1.35, 0.72, 1.0);
        p += (float3(vnoise3(p * 2.1 + 5), vnoise3(p * 2.1 + 19), vnoise3(p * 2.1 + 37)) - 0.5) * 0.9 * saturate(age * 2);
        return rotZ(rotY(p, age * 1.2 * exp(-r * 0.5)), age * 1.9 * exp(-r * 0.55));
    }

    // 從雲裡凝結：每顆自己的時刻，繞著進場，最後一起喀噠到位。1 還在雲裡，0 已經在形狀上。
    inline float cloud_left(Seed s, float age) {
        float start = 0.92 + 0.42 * mix(s.v, s.r.w, 0.4);
        return 1 - ease5((age - start) / 0.58);
    }

    struct Moment { float phase, age, pull; };

    inline float3 travel(Seed s, float3 from, float3 to, Moment m, constant Sculpture &k) {
        float3 p = k.stage.x == k.stage.y ? to : flock(s, from, to, m.phase, k.stage.w);
        p = collapse(s, p, m.pull, k);
        if (m.age >= 0) {
            float left = cloud_left(s, m.age) * k.film.y;
            if (left > 0) {
                float3 c = burst(s, m.age, k.film.w);
                float swirl = left * (1 - left) * 4;
                p = rotY(mix(p, c, left), swirl * 0.9);
            }
            // 整件雕塑轉一圈，和凝結同時停住；到位時輕輕過頭一下。
            float turn = 1 - ease5(m.age / 1.80), settle = max(0.0, m.age - 1.72);
            p = rotY(p, turn * TAU * k.film.y);
            p *= 1 + k.film.y * 0.13 * sin(settle * 17) * exp(-settle * 6.5) * step(1.72, m.age);
        }
        // 視窗被拖動：離中心越遠的越晚跟上。
        if (any(k.touch.zw != 0)) {
            float loose = 0.10 + 0.13 * min(dot(p, p), 5.0);
            p += k.right.xyz * k.touch.z * loose - k.up.xyz * k.touch.w * loose * 0.7;
            p = rotZ(p, -k.touch.z * 0.16);
        }
        return p;
    }

    inline float level_at(constant Sculpture &k, float t) {
        float x = saturate(t) * 47; int i = min(int(x), 46);
        return mix(k.bands[i >> 2][i & 3], k.bands[(i + 1) >> 2][(i + 1) & 3], x - float(i));
    }

    // 手：軌跡上的每一段都把粒子推開，往前帶一點，過後在兩側捲回來。回傳 px 位移；light 是被照亮多少。
    inline float2 hand(float2 at, constant Sculpture &k, thread float &light) {
        float2 sum = 0; float weight = 0; int count = int(k.touch.x);
        float reach = 36 * k.view.z;
        for (int j = 0; j < count; j++) {
            float4 a = k.trail[j], b = k.trail[min(j + 1, count - 1)];
            float2 path = b.xy - a.xy; float len2 = dot(path, path);
            float h = len2 > 1e-3 ? saturate(dot(at - a.xy, path) / len2) : 0.0;
            float2 off = at - a.xy - path * h; float d = length(off) + 1e-3;
            float power = mix(a.z, b.z, h), near = exp(-d * d / (reach * reach) * 1.6) * power;
            if (near < 0.0002) continue;
            float2 out = off / d, along = len2 > 1e-3 ? path / sqrt(len2) : float2(0);
            float side = sign(along.x * off.y - along.y * off.x), old = 1 - power;
            // 剛過去：讓出一條路；慢慢合攏時兩側各捲一個小漩渦。
            float2 push = out * reach * 0.62 * (0.35 + 0.65 * power) + along * reach * 0.30 * power
                        + float2(-out.y, out.x) * side * reach * 1.05 * sin(old * PI);
            sum += push * near * mix(a.w, b.w, h); weight += near;
        }
        light += min(1.0, weight) * 0.38;
        float2 move = sum / max(1.0, weight);
        for (int j = 0; j < int(k.touch.y); j++) {
            float4 w = k.press[j];
            float2 off = at - w.xy; float d = length(off) + 1e-3, front = (18 + w.z * 430) * k.view.z;
            float wall = exp(-pow((d - front) / (24 * k.view.z), 2.0)) * w.w, wake = exp(-d / (30 * k.view.z)) * w.w * exp(-w.z * 7);
            move += off / d * (wall * 15 + wake * 26) * k.view.z;
            light += wall * 0.9 + wake * 0.5;
        }
        return move;
    }

    kernel void particle_place(device Mote *out [[buffer(0)]], constant Sculpture &k [[buffer(1)]], const device float4 *paths [[buffer(2)]],
                               uint id [[thread_position_in_grid]]) {
        Seed s = seed_of(id);
        Mote m; m.clip = float4(0, 0, -1, 1); m.tail = 0; m.size = 0; m.kind = 0; m.color = 0; m.extra = 0;
        float2 screen = k.view.xy;
        float amount = k.beat.w;

        // 遠處的塵與鏡頭前失焦的光點：不屬於任何形狀。
        bool blurry = id < 12, dust = !blurry && unit(id * 2654435769u) > 0.988;
        if (blurry || dust) {
            if (k.ground.y > 0) { out[id] = m; return; }
            float drift = k.flow.w * (1 + floor(s.r.w * 2));
            float2 at = float2(s.u, s.v) * 2 - 1;
            at += float2(sin(drift + s.r.z * TAU), cos(drift + s.r.y * TAU)) * (blurry ? 0.10 : 0.03);
            float calm = 1 - 0.75 * k.film.z;
            m.clip = float4(at * 1.02, blurry ? 0.0 : 0.999, 1);
            m.size = (blurry ? 5.0 + 9.0 * s.r.y * s.r.y : 0.42 + 0.45 * s.r.z * s.r.z) * k.view.z * screen.y / k.view.z / 155;
            m.kind = blurry ? 2 : 0;
            float3 c = palette3(k.tint, saturate(at.x * 0.45 + 0.5 + (s.r.z - 0.5) * 0.3));
            float level = level_at(k, at.x * 0.5 + 0.5);
            float cover = blurry ? 0.035 + 0.05 * k.beat.y : (0.16 + 0.44 * s.r.y * s.r.y) * (1 + level);
            m.color = half4(half3(c * cover), cover) * half(calm);
            m.extra = float2(1, 0);
            out[id] = m; return;
        }

        int from = int(k.stage.x), to = int(k.stage.y);
        Spot b = shape_at(to, s, k, paths), a = b;
        Moment now = { k.stage.z, k.film.x, k.film.z }, before = { k.past.x, k.past.y, k.past.z };
        if (from != to) {
            a = shape_at(from, s, k, paths);
            float e = ease5(now.phase * 1.95 - s.v * 0.95);
            a.n = normalize(mix(a.n, b.n, e) + 1e-4); a.tone = mix(a.tone, b.tone, e); a.lum = mix(a.lum, b.lum, e); a.size = mix(a.size, b.size, e);
            a.push = mix(a.push, b.push, e); a.glow = mix(a.glow, b.glow, e);
        }
        float3 origin = from == to ? b.p : a.p;
        float3 p = travel(s, origin, b.p, now, k), n = a.n;
        float3 old = k.past.w > 0 ? travel(s, origin, b.p, before, k) : p;
        bool filming = now.age >= 0;
        float left = filming ? cloud_left(s, now.age) * k.film.y : 0.0;
        if (filming) { n = rotY(n, (1 - ease5(now.age / 1.80)) * TAU * k.film.y); }
        float solid = (1 - left) * (1 - k.film.z);

        // 在畫面上的左右位置就是頻率。
        float4 first = k.vp * float4(p, 1);
        float across = first.w > 0.05 ? first.x / first.w : 0.0, pitch = saturate(across / 0.90 * 0.5 + 0.5);
        float level = level_at(k, pitch);
        float3 move = n * a.push * level * amount * solid;

        // 大鼓：一道壓力波由核心走過整件雕塑，打下的那一幀就已經出發。
        float dist = length(p * float3(0.80, 1.05, 0.80)), wave = 0;
        for (int j = 0; j < 6; j++) {
            float4 hit = k.kicks[j]; if (hit.y <= 0 || hit.x > 1.1) continue;
            float front = 0.42 + hit.x * 3.3, gap = (dist - front) / (0.20 + hit.x * 0.18);
            wave += exp(-gap * gap) * hit.y * exp(-hit.x * 2.0);
        }
        float3 outward = p / (length(p) + 0.05);
        move += (outward * 0.6 + n * 0.5) * wave * 0.095 * amount * solid + p * 0.030 * k.beat.x * amount * solid;

        // 小鼓：一小段裡的一層粒子被甩出去再收回來。Hi-hat：零星幾顆閃一下。
        float thrown = 0, glint = 0;
        for (int j = 0; j < 6; j++) {
            float4 hit = k.snaps[j]; if (hit.y <= 0) continue;
            float x = (hit.x + 0.018) / 0.052, kickback = x * exp(1 - x), local = (across - mix(-0.74, 0.74, hit.w)) / 0.085;
            thrown += kickback * exp(-local * local) * smoothstep(0.35, 0.9, hit.y);
            uint pick = pcg4(uint4(id, uint(hit.w * 65535), 5, 9)).x;
            if (unit(pick) < 0.0045 * (0.5 + hit.y)) glint += hit.y * exp(-hit.x / 0.085);
        }
        float leap = s.r.w < 0.30 ? 0.06 + 0.34 * s.r.z * s.r.z : 0.015;
        float3 fling = n * thrown * leap * amount * solid;
        move += fling;
        p += move; old += move - fling * 0.35;

        float mirror = 1;
        if (k.ground.y > 0) {
            if (p.y < k.ground.x) { out[id] = m; return; }
            mirror = exp(-(p.y - k.ground.x) * 0.9);
            p.y = 2 * k.ground.x - p.y; old.y = 2 * k.ground.x - old.y; n.y = -n.y;
        }
        float4 clip = k.vp * float4(p, 1), trail = k.vp * float4(old, 1);
        if (clip.w < 0.10) { out[id] = m; return; }
        float2 px = float2(clip.x, -clip.y) / clip.w * 0.5 * screen, was = trail.w > 0.10 ? float2(trail.x, -trail.y) / trail.w * 0.5 * screen : px;
        m.tail = was - px;
        float limit = screen.y * 0.55, run = length(m.tail);
        if (run > limit) { m.tail *= limit / run; run = limit; }
        float lit = 0;
        if (k.touch.x + k.touch.y > 0) {
            float2 shift = hand(px + screen * 0.5, k, lit) * (0.80 + 0.35 * s.r.y) * mix(1.0, 0.35, saturate(k.film.z + left));
            clip.xy += shift * float2(2, -2) / screen * clip.w;
        }

        // 光：主光、鏡面、背光透出來的邊；自己發光的東西跳過。
        float3 eye = normalize(k.eye.xyz - p), key = normalize(float3(-0.45, 0.78, 0.50));
        float lambert = saturate(dot(n, key) * 0.6 + 0.4), rim = pow(1 - saturate(abs(dot(n, eye))), 2.5);
        float gloss = pow(saturate(dot(n, normalize(eye + key))), 34.0) * (0.35 + 1.3 * s.r.y);
        float shaded = max(0.0, k.light.w + k.light.x * lambert * lambert * 1.25 + k.light.z * rim);
        // 實心的材質（瓷、石墨）連光點也受光，淺色桌布上才有深淺。
        float hard = smoothstep(0.75, 0.95, k.make.z);
        float body = mix(shaded, 1.05, max(a.glow * (1 - 0.75 * hard), left * (1 - 0.5 * hard))), heat = 0;
        float tone = mix(a.tone, pitch, 0.62);
        float3 color = palette3(k.tint, tone);
        float energy = 0.84 + 0.34 * level + 0.80 * wave + 0.9 * thrown * step(0.02, leap - 0.05) + 0.10 * k.beat.x + lit;
        heat = saturate(0.45 * wave + 0.32 * thrown + 0.5 * glint + 0.35 * lit);
        // 炸開的瞬間是熱的，冷下來才回到原本的顏色。
        if (filming) { float hot = left * exp(-now.age * 2.6); heat = max(heat, hot * 0.45); energy += hot * 0.9 + left * 0.20 + 0.9 * exp(-abs(now.age - 1.74) * 9); }
        heat = max(heat, k.film.z * mix(0.55, 0.12, hard) * smoothstep(1.2, 0.0, dist));
        color = mix(k.shade.rgb, color, saturate(body)) + color * max(0.0, body - 1) * 0.5;
        color = mix(color, k.hot.rgb, heat * k.hot.w) + k.hot.rgb * gloss * k.light.y;
        color *= a.lum * mix(1.0, 0.96, hard) * energy;

        // 遠近：遠的小、淡、往暗面沉。
        float away = clip.w - k.eye.w, fog = smoothstep(-1.2, 2.2, away);
        color *= mix(1.10, 0.42, fog);
        float unitpx = k.view.w / clip.w, radius = 0.0074 * k.make.x * a.size * unitpx * (0.75 + 0.5 * s.r.z);
        radius *= 1 + 1.6 * saturate(glint) + 0.35 * saturate(wave);
        float blur = max(0.0, 1.9 - clip.w) * 0.010 * unitpx;       // 很靠近鏡頭的失焦
        radius = min(radius + blur, 15 * screen.y / 310);
        float least = 0.55 * max(1.0, k.view.z * 0.5), cover = 0.70;
        if (radius < least) { cover *= radius * radius / (least * least); radius = least; }
        cover *= smoothstep(0.0, 0.30, a.lum);
        cover *= radius > 3.2 * screen.y / 310 ? pow(3.2 * screen.y / 310 / radius, 1.3) : 1.0;
        // 拖尾把同一份光攤開。
        cover *= pow(radius * 2 / (radius * 2 + run), filming ? 0.86 : 0.55) * mix(1.0, s.r.x < 0.20 ? 0.34 : s.r.x < 0.78 ? 0.60 : 0.32, left) * (1 - 0.60 * left * (1 - left) * 4) * (filming ? mix(1.0, mix(0.38, 1.0, saturate(now.age * 2.6)), left) : 1.0) * mirror * mix(1.0, 0.75, fog) * mix(1.0, smoothstep(0.35, 2.0, clip.w), left);
        cover *= 1 - 0.55 * k.film.z * smoothstep(0.1, 1.2, dist);
        m.clip = clip; m.size = radius; m.kind = glint > 0.12 ? 1 : 0;
        m.color = half4(float4(color * cover, cover));
        m.extra = float2(max(max(a.glow, left), k.film.z), glint);
        out[id] = m;
    }
    """
}
