/// 跨年才用到的 MSL（接在 `CityDropShader.sparks` 後面）：無人機、塔身與河岸的煙火、接住顏色的硝煙、元旦爆點寫出的年份。
/// 全部畫進既有的火花貼圖，光暈、倒影、被樓遮住都沿用平常的合成。
enum CitySeasonShader {
    static let source = """
    constant float SHOW_CLIMB = \(CityShow.climb);

    // MARK: 無人機
    struct CityDrone { float4 place, color; };   // 現在與 1/50 秒前的位置；顏色與亮度
    struct DroneOut { float4 position [[position]]; float2 uv; float4 color [[flat]]; float2 look [[flat]]; };

    vertex DroneOut city_drone_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityDrone *drones [[buffer(0)]], constant CityView &view [[buffer(1)]],
                                      constant float2 &look [[buffer(2)]]) {
        CityDrone d = drones[iid];
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1, way = d.place.xy - d.place.zw;
        float px = view.frame.z, len = length(way), core = max(0.50 * look.y, 0.80 / px), dim = min(1.0, 0.50 * look.y / core);
        // 飛快的時候拉成一小段光跡，總亮度不變。
        float2 along = len > 0.02 ? way / len : float2(1, 0);
        float stretch = min(len * 0.75, 7.0), wide = core * 3.4;
        float2 at = (d.place.xy + d.place.zw) * 0.5 + along * c.x * (wide + stretch * 0.5) + float2(-along.y, along.x) * c.y * wide;
        DroneOut out;
        out.position = float4(at / view.frame.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.uv = float2(c.x * (wide + stretch * 0.5), c.y * wide) / core;
        out.color = float4(pow(d.color.rgb, 1.25), d.color.a * dim * (1 / (1 + 0.28 * stretch / core)));
        out.look = float2(stretch * 0.5 / core, look.x);
        return out;
    }

    fragment float4 city_drone_fragment(DroneOut in [[stage_in]]) {
        float2 q = float2(max(0.0, abs(in.uv.x) - in.look.x), in.uv.y); float r = dot(q, q);
        float core = exp(-r * 1.1), halo = 0.12 * exp(-r * 0.32);
        float3 c = (mix(in.color.rgb, float3(1), 0.24 * core) * core * 1.9 + in.color.rgb * halo) * in.color.a;
        return float4(c, max(c.r, max(c.g, c.b)) * in.look.y);
    }

    // MARK: 塔、河岸、閃星
    struct CityShowCall {
        float4 call;    // 組別、火花數、光跡點數、點燃後的秒數
        float4 place;   // 河岸：發射點數、間距、高度、順序；塔：—、塔高、長度、—；閃星：中心、半徑
        float4 more;    // 種子、壽命、強度、跳動力度
        float4 first, second;
    };

    vertex SparkOut city_show_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityShowCall &b [[buffer(0)]], constant CityView &view [[buffer(1)]]) {
        int group = int(b.call.x);
        float i = float(iid), n = b.call.y, step = float(vid / 2) / max(1.0, b.call.z - 1), seed = b.more.x, now = b.call.w + 0.03;
        float3 rnd = hash31(i * 1.71 + seed * 533.0 + float(group) * 61.0);
        float amount = 0.80 + 0.20 * min(b.more.w, 1.5), ground = view.water.x, tower = view.calm.z, tall = b.place.y;
        float2 from = 0, v = 0;
        float born = 0, life = 1, drag = 3, fall = 24, trail = 0.3, width = 0.45, light = 1.3, front = 0.5, grain = 0;
        float3 color = b.first.rgb;
        if (group == 0) {
            // 開場：兩股螺旋的彗星從塔底一層層繞到塔頂，越爬越快；前面的在塔前、後面的在塔後。
            float floors = 26, shots = 18, grains = 4;
            float k = fmod(i, floors), shot = fmod(floor(i / floors), shots); grain = fmod(floor(i / (floors * shots)), grains);
            float up = (k + 0.4) / floors, strand = fmod(shot, 2.0), wave = floor(shot / 2), turn = k * 0.62 + strand * PI + wave * 0.71 + 0.25 * (rnd.x - 0.5), fresh = exp(-wave * 0.22);
            float side = cos(turn), depth = sin(turn);
            // 最後三波隔得久一點：火光爬過之後，下面的樓層還在噴。
            born = SHOW_CLIMB * (pow(up, 0.70) - 0.05) + (wave < 6 ? wave * 0.16 : 0.8 + (wave - 5) * 0.62) + 0.04 * rnd.y;
            from = float2(tower + side * mix(7.6, 3.0, up), ground - tall * mix(0.05, 0.90, up));
            v = float2(side * (0.94 + 0.12 * rnd.z), -0.42 - 0.34 * up - 0.05 * wave) * b.place.z * mix(0.82, 1.12, up) * amount * (0.45 + 0.55 * fresh) * (0.85 + 0.3 * hash11(k * 7.1 + shot));
            front = depth > -0.15 ? 0.95 : 0.0; light = (depth > -0.15 ? 2.3 : 1.3) * (0.45 + 0.55 * fresh);
            life = 1.15; drag = 2.5; fall = 30; trail = 0.44; width = 0.92;
            color = mix(b.first.rgb, b.second.rgb, strand * 0.85);
        } else if (group == 1) {
            float count = b.place.x, comets = 2, grains = 6, order = b.place.w;
            grain = fmod(i, grains);
            float comet = fmod(floor(i / grains), comets), slot = fmod(floor(i / (grains * comets)), count), salvo = floor(i / (grains * comets * count));
            float x = view.frame.x * 0.5 + (slot - (count - 1) * 0.5) * b.place.y, lean = x - tower, r = saturate(abs(lean) / view.calm.w), q = x / view.frame.x;
            float late = order < 0.5 ? q : order < 1.5 ? 1 - q : order < 2.5 ? r : 1 - r;
            float way = order < 0.5 ? 1.0 : order < 1.5 ? -1.0 : 0.0;
            float angle = (comet * 2 - 1) * 0.20 + way * (salvo > 0 ? -0.42 : 0.42) + (way == 0 ? sign(lean) * (salvo > 0 ? 0.38 : -0.16) : 0.0);
            from = float2(x, ground - 2);
            v = float2(sin(angle), -cos(angle)) * b.place.z * amount * (0.88 + 0.20 * hash11(slot * 3.7 + salvo * 11 + seed * 61));
            born = late * 0.95 + salvo * 0.72; life = 1.15; drag = 2.6; fall = 26; trail = 0.42; width = 0.74; front = 0.9; light = 1.75;
            color = fmod(slot + salvo, 2.0) < 1 ? b.first.rgb : b.second.rgb;
        } else if (group == 2) {
            // 塔身左右展開的羽翼。
            float tiers = 10, tier = fmod(i, tiers), side = fmod(floor(i / tiers), 2.0) * 2 - 1, ray = fmod(floor(i / (tiers * 2)), 7.0), shot = floor(i / (tiers * 14));
            float up = (tier + 0.5) / tiers;
            born = up * 0.36 + shot * 0.30 + 0.07 * rnd.x;
            float angle = mix(0.02, 0.70, up) + (ray / 6 - 0.4 + 0.16 * (rnd.x - 0.5)) * mix(0.55, 1.0, up) + 0.16 * sin(shot * 2.1 + seed * 9);
            from = float2(tower + side * mix(7.0, 2.8, up), ground - tall * mix(0.15, 0.90, up));
            v = float2(side * cos(angle), -sin(angle)) * b.place.z * amount * (0.70 + 0.36 * sin(PI * (0.2 + 0.6 * up))) * mix(0.62, 1.10, rnd.y);
            life = 0.95 + 0.2 * rnd.z; drag = 3.4; fall = 26; trail = 0.30; width = 0.40; front = 0.5; light = 0.55 + 0.75 * rnd.y;
            color = shot < 1 ? b.first.rgb : mix(b.first.rgb, b.second.rgb, 0.8);
        } else if (group == 3) {
            // 皇冠：一直往上湧的噴泉，枝條彎下來像一把傘。
            float span = max(0.4, b.more.y - 1.9), angle = (fract(i * 0.618034) * 2 - 1) * 1.30;
            born = rnd.x * span * 0.92;
            from = float2(tower, ground - tall * mix(0.80, 0.97, rnd.y));
            v = float2(sin(angle), -cos(angle) * 1.05) * b.place.z * amount * (0.62 + 0.38 * rnd.z);
            life = 1.75; drag = 2.7; fall = 34; trail = 0.55; width = 0.42; front = 0.4; light = 1.1;
            color = rnd.y > 0.75 ? b.second.rgb : b.first.rgb;
        } else if (group == 4) {
            // 金雨：每一層簷口往外溢出，沿著塔身落到水面，像披上一件袍子。
            float side = fmod(i, 2.0) * 2 - 1, up = 1 - rnd.x * rnd.x * 0.80;
            born = rnd.y * (b.more.y - 2.4);
            from = float2(tower + side * mix(7.0, 2.4, up), ground - tall * mix(0.12, 0.90, up));
            v = float2(side * (0.22 + 0.78 * rnd.z) * b.place.z * (1.15 - 0.45 * up), -5 - 5 * rnd.z);
            life = 1.35 + 1.0 * up; drag = 1.7; fall = 46; trail = 0.26; width = 0.36; front = 0.75; light = 0.85;
        } else {
            float z = 1 - 2 * (i + 0.5) / n, phi = i * 2.399963 + seed * TAU, r = sqrt(max(0.0, 1 - z * z));
            from = b.place.xy;
            v = float2(r * cos(phi), r * sin(phi) * 0.8) * b.place.z * (0.35 + 0.65 * sqrt(rnd.x)) * amount;
            life = b.more.y * (0.72 + 0.28 * rnd.y); drag = 3.0; fall = 5; trail = 0; width = 0.62; front = 0.2; light = 1;
        }
        if (group < 2 && grain > 0) {
            // 彗尾沿路抖落的金粉。
            float shed = (grain - 1 + rnd.x) * 0.085;
            from += flight(v, drag, fall, shed);
            v = v * 0.10 + (rnd.yz - 0.5) * 9;
            born += shed; life = 0.72; trail = 0.10; width = 0.46; light *= 0.62;
            color = mix(color, view.warm.rgb, 0.5);
        }
        float age = now - born, q = saturate(age / life), t = max(0.0, age - step * trail);
        float2 at = from + flight(v, drag, fall, t), ahead = from + flight(v, drag, fall, t + 0.012);
        if (group == 5) {
            // 一顆顆各自明滅的銀星，慢慢飄落。
            at = from + flight(v, drag, fall, age) + float2(0, (step - 0.5) * 1.1); ahead = at + float2(0, 1);
            float on = hash21(float2(i, floor(age * 8.0 + rnd.z * 9.0)));
            light = (on > 0.70 ? 3.4 : 0.10) * smoothstep(0.0, 0.10, age);
        }
        light *= age <= 0 ? 0.0 : pow(1 - q, group == 5 ? 0.45 : 1.05) * (group == 5 ? 1.0 : pow(1 - step, group < 2 ? 1.7 : 1.3));
        float strobe = hash21(float2(i, floor(age * 20.0 + rnd.y * 7.0)));
        if (group != 5) light *= mix(1.0, strobe > 0.5 ? 1.8 : 0.25, smoothstep(0.50, 0.9, q) * 0.75);
        if (group < 2) width *= 1 - 0.55 * step;
        light *= (1 + 0.8 * exp(-max(age, 0.0) / 0.09)) * b.more.z * (0.65 + 0.35 * min(b.more.w, 1.4));
        float hot = (1 - smoothstep(0.0, 0.45, step)) * (1 - smoothstep(0.25, 0.8, q)), cold = smoothstep(0.35, 1.1, q + 0.45 * step);
        color = pow(color, 1.2);
        if (group != 1 && group != 5) color = mix(color, color * float3(1.0, 0.72, 0.48), cold * (1 - 0.6 * view.body.a));
        color = mix(color, mix(color, float3(1.0, 0.95, 0.82), 0.45), hot);
        SparkOut out = spark_ribbon(at, ahead, color, light, width, vid, view);
        out.front = front;
        return out;
    }

    // MARK: 元旦的爆點：每個數字從自己的中心炸開，停成年份，再垂下來熄滅
    struct CityYearCall { float4 place, first, second; };   // 中心 x、y、字高、經過秒數；兩個顏色（第一個的 a 是強度，第二個的 a 是半寬）
    vertex SparkOut city_year_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityYearCall &b [[buffer(0)]], constant CityView &view [[buffer(1)]],
                                     constant float2 *points [[buffer(2)]]) {
        float2 p = points[iid] - float2(0, 0.5);
        float3 rnd = hash31(float(iid) * 1.93 + 5.0);
        float half_width = max(0.1, b.second.a), digit = clamp(floor((p.x / half_width + 1) * 2), 0.0, 3.0), step = float(vid / 2) / 7.0;
        float2 heart = float2(((digit + 0.5) / 2 - 1) * half_width, 0);
        float age = b.place.w - 0.26 - digit * 0.10, trail = 0.20 + 0.10 * rnd.x;
        float t0 = max(0.0, age - step * trail), t1 = t0 + 0.012, sag0 = max(0.0, t0 - 1.05 - 0.25 * rnd.y), sag1 = max(0.0, t1 - 1.05 - 0.25 * rnd.y);
        // 有阻力的飛行剛好停在筆畫上，略微衝過頭再回來。
        float k0 = 1 - exp(-7.5 * t0) * cos(5.5 * t0), k1 = 1 - exp(-7.5 * t1) * cos(5.5 * t1);
        float2 centre = b.place.xy, goal = (p - heart) * b.place.z;
        float2 at = centre + heart * b.place.z + goal * k0 + float2(0, 34 * sag0 * sag0), ahead = centre + heart * b.place.z + goal * k1 + float2(0, 34 * sag1 * sag1);
        if (age > 0.6 || distance(at, ahead) < 0.02) { ahead = at + float2(0, 1); }
        // 停住之後光跡縮成一點，字才清楚。
        float settled = smoothstep(0.25, 0.6, age);
        at += float2(0, (step - 0.5) * 1.9) * settled;
        float glitter = hash21(float2(float(iid), floor(age * 15.0 + rnd.z * 9.0)));
        float light = age <= 0 ? 0.0 : mix(pow(1 - step, 1.5), 0.85 * sin(PI * step) * (glitter > 0.6 ? 1.6 : 0.8), settled) * (1 - smoothstep(1.60 + 0.3 * rnd.y, 2.25, b.place.w));
        light *= (1 + 1.2 * exp(-max(age, 0.0) / 0.10)) * b.first.a * 2.3;
        float3 color = mix(pow(mix(b.first.rgb, b.second.rgb, digit / 3), 1.2), float3(1, 0.96, 0.86), 0.12);
        SparkOut out = spark_ribbon(at, ahead, color, light, mix(0.62, 0.80, settled), vid, view);
        out.front = 0.9;
        return out;
    }

    // MARK: 硝煙：幾團慢慢飄的煙，本身不發光，只接住附近爆炸的顏色
    struct SmokeOut { float4 position [[position]]; float2 uv; float3 light; float seed [[flat]]; };
    vertex SmokeOut city_smoke_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant float4 &puff [[buffer(0)]], constant CityView &view [[buffer(1)]]) {
        // puff：午夜後的秒數、濃度、—、—
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(float(iid) * 3.7 + 1.0), g = hash31(float(iid) * 5.1 + 77.0);
        float wide = view.frame.x + 120;
        float2 at = float2(fract(h.x + puff.x * (0.006 + 0.005 * g.x)) * wide - 60, view.water.x - 22 - 74 * h.y - 3 * sin(puff.x * 0.21 + h.z * TAU));
        float radius = mix(24.0, 46.0, h.z);
        float3 light = 0;
        for (int i = 0; i < CITY_LIGHTS; i++) {
            float2 d = at - view.lights[i].xy;
            light += view.lightColors[i].rgb * view.lights[i].z / (1 + dot(d, d) / 1500.0);
        }
        // 靠近左右邊緣的淡掉，繞回來時看不出接縫。
        float edge = smoothstep(-50.0, 10.0, at.x) * smoothstep(view.frame.x + 50, view.frame.x - 10, at.x);
        SmokeOut out;
        out.position = float4((at + c * radius * float2(1.35, 1)) / view.frame.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.uv = c; out.light = light * 0.16 * puff.y * edge * (0.5 + 0.5 * g.y); out.seed = g.z * 40;
        return out;
    }
    fragment float4 city_smoke_fragment(SmokeOut in [[stage_in]]) {
        float r = dot(in.uv, in.uv);
        if (r > 1) discard_fragment();
        float body = saturate(1.5 * fbm(in.uv * 1.9 + in.seed, 3) - 0.18);
        return float4(in.light * body * (1 - r) * (1 - r), 0);
    }
    """
}
