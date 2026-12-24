/// 煙火、射擊攤的小火花與水花：每顆的位置都是時間的函數，沒有任何模擬狀態。
enum CoasterSparkShaders {
    static let source = """
    struct SparkOut {
        float4 position [[position]];
        float2 at;
        float2 along [[flat]];
        float radius [[flat]];
        float4 color [[flat]];
    };

    inline SparkOut spark_quad(constant CoasterScene &s, constant GPUAudio &audio, uint id, float3 p, float3 q, float size, float4 color, float scale, bool isNear = false) {
        SparkOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = out.along = 0;
        out.radius = 1;
        out.color = 0;
        float4 now = s.view * float4(p, 1), past = isNear ? s.before * float4(q, 1) : s.view * float4(q, 1);
        if (now.w < 0.08 || past.w < 0.08 || max(color.r, max(color.g, color.b)) < 0.004) return out;
        float2 half_size = audio.view.xy * 0.5 * scale, a = now.xy / now.w * half_size, streak = past.xy / past.w * half_size - a;
        float length_ = length(streak), longest = 0.3 * half_size.y * 2;
        if (length_ > longest) { streak *= longest / length_; length_ = longest; }
        float real = size / (now.w * s.look.x) * scale, radius = min(max(real, s.look.y * scale), 0.05 * half_size.y * 2);
        color *= min(1.0, real / radius + 0.1);
        // 從鏡頭旁飛過的水珠：拉得越長越淡、越細。
        if (isNear) { radius = min(radius, max(s.look.y * scale, 0.010 * half_size.y * 2)); color *= 3.0 * radius / (3.0 * radius + length_); }
        float2 dir = length_ > 0.5 ? streak / length_ : float2(1, 0), across = float2(-dir.y, dir.x);
        float pad = radius * 1.6 + 1;
        float2 e = dir * ((id & 1) ? length_ + pad : -pad) + across * ((id & 2) ? pad : -pad);
        out.position = float4((a + e) / half_size * now.w, now.z, now.w);
        out.at = e;
        out.along = dir * length_;
        out.radius = radius;
        out.color = color;
        return out;
    }

    // 煙火：前兩發在爆點那一幀已經炸開，其餘在鏡頭拉遠時升起。每發 `mirror.z` 顆。
    vertex SparkOut coaster_firework_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant CoasterScene &s [[buffer(1)]],
                                            constant float4 &mirror [[buffer(2)]], constant GPUAudio &audio [[buffer(5)]]) {
        int each = int(mirror.z), burst = int(which) / each, k = int(which) % each;
        float3 r = hash31(float(k) * 1.37 + float(burst) * 71.3 + 5), b = hash31(float(burst) * 7.7 + s.train.w * 91 + 2);
        // 最後兩發在甩尾時的海面上，倒影鋪在水上。
        bool sea = burst > 8, opening = burst < 3 || sea;
        // 第三發在倒掛於迴圈頂端時炸在腳下的夜空裡。
        float start = burst == 2 ? 0.46 : sea ? 1.33 + 0.14 * float(burst - 9) : opening ? -0.09 : 1.60 + 0.105 * float(burst - 3), t = s.bands.w - start;
        float3 center;
        if (opening) center = burst == 0 ? float3(-20.0, 10.0, -13.0) : (burst == 1 ? float3(-20.0, 9.0, 7.0) : (burst == 2 ? float3(20.0, 9.5, -14.0) : (burst == 9 ? float3(0.0, 7.5, 21.0) : float3(16.0, 6.0, 19.0))));
        else center = float3(-10.5 + 21.0 * fract(float(burst - 3) * 0.618 + 0.32), 5.7 + 1.5 * b.y, -10.5 + 1.5 * b.z);
        float life = opening ? 0.85 : 0.78, u = t / life;
        float y = 1 - 2 * (float(k) + 0.5) / float(each), a = float(k) * 2.39996 + b.x * 6, w = sqrt(max(1 - y * y, 0.0));
        float3 dir = float3(cos(a) * w, y, sin(a) * w);
        float reach = (opening ? 4.6 : 1.75 + 0.75 * b.x) * (0.82 + 0.18 * r.x);
        float grow = 1 - exp(-t * 5.5), last = 1 - exp(-max(t - 0.07, 0.0) * 5.5);
        float3 p = center + dir * reach * grow - float3(0, 0.9 * t * t, 0), q = center + dir * reach * last - float3(0, 0.9 * t * t, 0);
        float3 hue = mix(led_ramp(s, fract(b.x * 1.7 + 0.2 * r.y)), s.tone[6].rgb, burst % 3 == 1 ? 0.75 : 0.15);
        float sparkle = u > 0.55 ? 0.4 + 1.2 * step(0.5, fract(r.z * 7 + floor(t * 30) * 0.37)) : 1;
        float bright = t < 0 || u >= 1 ? 0 : (1 - u) * (1 - u) * 7.0 * sparkle * min(1.3, s.mood.z);
        p.y *= mirror.x;
        q.y *= mirror.x;
        return spark_quad(s, audio, id, p, q, 0.055, float4(hue * bright, 0), mirror.w);
    }

    // 小鼓：射擊攤上方的一小把火花。每下 `mirror.z` 顆。
    vertex SparkOut coaster_snare_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant CoasterScene &s [[buffer(1)]],
                                         constant float4 &mirror [[buffer(2)]], constant GPUAudio &audio [[buffer(5)]]) {
        int each = int(mirror.z), slot = int(which) / each, k = int(which) % each;
        float4 hit = audio.snaps[slot];
        float3 r = hash31(float(k) * 2.11 + hit.w * 211 + 3);
        float t = hit.x + 0.03, strength = smoothstep(0.35, 0.9, hit.y), u = t / (0.35 + 0.35 * r.z);
        float3 center = float3(3.6 + (hit.w - 0.5) * 1.6, 2.62, 0.1);
        float a = (r.x - 0.5) * 2.4;
        float3 v = float3(sin(a) * 1.5, cos(a) * 1.9 + 0.7, (r.y - 0.5) * 1.2) * (0.6 + 0.8 * r.z) * (0.6 + 0.6 * strength);
        float drag = (1 - exp(-t * 4.5)) / 4.5 * 2.4, before = (1 - exp(-max(t - 0.035, 0.0) * 4.5)) / 4.5 * 2.4;
        float3 p = center + v * drag - float3(0, 1.6 * t * t, 0), q = center + v * before - float3(0, 1.6 * max(t - 0.035, 0.0) * max(t - 0.035, 0.0), 0);
        float bright = hit.y > 0 && u < 1 && float(k) < float(each) * strength ? 5.0 * (1 - u) * (1 - u) * min(1.4, s.mood.z) * park_power(s, center) : 0;
        p.y *= mirror.x;
        q.y *= mirror.x;
        return spark_quad(s, audio, id, p, q, 0.030, float4(mix(led_ramp(s, 0.4 + 0.6 * hit.w), s.tone[6].rgb, 0.7) * bright, 0), mirror.w);
    }

    // 貼著水面甩尾的水花：emit 是噴出的位置與爆點秒數，push 是初速。
    struct CoasterSpray { float4 emit, push; };
    vertex SparkOut coaster_spray_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant CoasterSpray *drops [[buffer(0)]],
                                         constant CoasterScene &s [[buffer(1)]], constant float4 &mirror [[buffer(2)]], constant float4 *levels [[buffer(3)]],
                                         constant GPUAudio &audio [[buffer(5)]]) {
        CoasterSpray drop = drops[which];
        float t = s.ahead.w - drop.emit.w, u = t / drop.push.w, was = max(t - 0.022, 0.0);
        float3 p = drop.emit.xyz + drop.push.xyz * t - float3(0, 5.5 * t * t, 0), q = drop.emit.xyz + drop.push.xyz * was - float3(0, 5.5 * was * was, 0);
        float bright = s.ahead.w >= 0 && t > 0 && u < 1 && p.y > 0 ? (1 - u) * min(1.3, s.mood.z) : 0;
        float3 light = park_light(s, levels, p, float3(0, 0.3, 1)) * 0.6 + s.tone[5].rgb * 0.28 + s.tone[2].rgb * 0.35;
        p.y *= mirror.x;
        q.y *= mirror.x;
        return spark_quad(s, audio, id, p, q, 0.022, float4(light * bright * 1.9, bright * 0.3), mirror.w, true);
    }

    fragment float4 coaster_spark_fragment(SparkOut in [[stage_in]]) {
        float l = dot(in.along, in.along), h = l > 0.25 ? saturate(dot(in.at, in.along) / l) : 0;
        float d = length(in.at - in.along * h) / (in.radius * (1 - 0.5 * h));
        float shape = (1 - smoothstep(0.35, 1.25, d)) * (1 - 0.85 * h);
        return in.color * shape;
    }
    """
}
