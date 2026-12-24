/// 幾千顆燈泡：每顆一個面向鏡頭的小圓點，鏡頭移動時沿著它在畫面上的真實路徑拉成光跡。
///
/// 光跡照底片的道理：燈在每一處停留的時間決定那裡多亮，所以拉得越長越暗、遠處的一端又細又亮，兩頭漸細淡掉。
enum CoasterBulbShaders {
    static let source = """
    struct CoasterBulb { float4 place, info; };
    struct BulbOut {
        float4 position [[position]];
        float2 at [[center_no_perspective]];    // 以光點半徑為單位：x 超出光跡兩端多少、y 橫向
        float time [[center_no_perspective]];   // 光跡上的時刻：0 快門關上（現在）…1 打開
        float3 color [[center_no_perspective]];
        float moving [[flat]];                  // 0 圓點…1 光跡
    };

    // 摩天輪的 LED：r 離軸心、a 繞輪子 0…1（跟著輪子轉）。三種圖案輪流，都跟著低、中、高音伸縮。
    inline float3 wheel_leds(constant CoasterScene &s, float r, float a) {
        float x = saturate((r - 0.34) / 0.63), spoke = floor(a * 24 + 0.5);
        float mirror = abs(fract(spoke / 8.0) - 0.5) * 2;
        float voice = mirror < 0.5 ? mix(s.bands.x, s.bands.y, mirror * 2) : mix(s.bands.y, s.bands.z, mirror * 2 - 1);
        float reach = 0.10 + 1.05 * voice;
        float star = smoothstep(reach + 0.06, reach - 0.06, x) * (0.45 + 0.55 * x / max(reach, 0.1)) + 0.10;
        float arm = fract(a * 6 + x * 0.55 - s.turn.z), spiral = smoothstep(0.10 + 0.55 * s.bands.x, 0.0, arm) + 0.12 + 0.35 * s.bands.z * smoothstep(0.75, 0.8, arm);
        float ring = fract(x * 2.0 - s.turn.z), rings = smoothstep(0.15 + 0.5 * s.bands.y, 0.0, ring) * (0.6 + 0.4 * s.bands.x) + 0.12;
        float t = fract(s.turn.w / 3.0) * 3;
        float3 w = float3(max(1 - t, t - 2), max(1 - abs(t - 1), 0.0), max(1 - abs(t - 2), 0.0));
        w = saturate(w);
        float3 color = led_ramp(s, x * 0.62 + 0.10 * mirror);
        return color * (star * w.x + spiral * w.y + rings * w.z);
    }

    vertex BulbOut coaster_bulb_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant CoasterBulb *bulbs [[buffer(0)]],
                                       constant CoasterScene &s [[buffer(1)]], constant float4 &mirror [[buffer(2)]], constant float4 *levels [[buffer(3)]],
                                       constant GPUAudio &audio [[buffer(5)]]) {
        CoasterBulb bulb = bulbs[which];
        int kind = int(bulb.info.x + 0.5);
        float3 p = bulb.place.xyz;
        float x = bulb.info.y, y = bulb.info.z, z = bulb.info.w, size = bulb.place.w, life = s.mood.x, amount = s.mood.z;
        float3 warm = s.tone[6].rgb, color = 0;
        if (kind == 1 || kind == 2) p = to_world(s, p, 1);
        if (kind == 4 && y < 0.999) p = to_world(s, p, 2);
        float power = park_power(s, p);
        float wave = kick_wave(audio, abs(p.x - s.wheel.x)) * amount;
        if (kind == 0) color = warm * (2.4 + 0.6 * life + 4.0 * wave);
        else if (kind == 10) color = warm * (1.5 + 3.0 * wave) * (0.55 + 0.45 * life);
        else if (kind == 9) {
            float run = fract(x * 7 - s.turn.z * 2);
            color = warm * (0.7 + life * 1.6 * smoothstep(0.45, 0.0, run) + 1.8 * wave);
        } else if (kind == 1) {
            float ring = kick_ring(audio, x) * amount;
            color = mix(warm * 0.16, wheel_leds(s, x, y) * 1.7, life) + mix(s.tone[5].rgb, warm, 0.88) * ring * 11.0;
            size *= 1 + 0.75 * min(ring, 1.2);
        } else if (kind == 2) {
            float ring = kick_ring(audio, x) * amount;
            float run = fract(y * 12 - s.turn.z);
            float3 lit = led_ramp(s, x > 0.9 ? 0.62 : 0.05) * (0.8 + 1.0 * smoothstep(0.5, 0.0, run));
            color = mix(warm * (x > 0.9 ? 0.85 : 0.6), lit, life) + mix(s.tone[5].rgb, warm, 0.88) * ring * 11.0;
            size *= 1 + 0.5 * min(ring, 1.2);
        } else if (kind == 3) {
            // 頻譜：由水面往上一顆一顆亮，最上面那顆最亮；沒亮的燈泡只看得到玻璃。
            int i = int(x + 0.5);
            float level = levels[i >> 2][i & 3], top = levels[13 + (i >> 2)][i & 3], f = x / 51.0;
            float lit = saturate((level - y) / z + 0.75), head = saturate(1 - abs(y - max(level - 0.5 * z, 0.0)) / (1.05 * z)) * smoothstep(0.02, 0.07, level);
            float held = saturate(1 - abs(y - top + 0.5 * z) / (0.8 * z)) * smoothstep(0.03, 0.08, top) * (1 - lit);
            float3 hue = led_ramp(s, f);
            color = hue * lit * (1.0 + 2.2 * y / max(level, 0.12)) + mix(hue, float3(1), 0.35) * (head * 6.5 + held * 1.8);
            color += warm * (y < 0.05 ? 0.55 : 0.022) * (1 - life * 0.7);
            size *= 1 + 0.30 * head;
        } else if (kind == 4) {
            // 屋頂的跑馬燈：hi-hat 每打一下往前走一格。
            float run = fract(x * 8 + y * 0.8 - s.turn.z), on = smoothstep(0.42, 0.0, run);
            color = mix(warm, led_ramp(s, 0.4 + 0.6 * fract(x * 4)), 0.35 * life) * (0.75 + life * (2.4 * on + 1.0 * audio.beat.w) + 1.6 * wave);
        } else if (kind == 5) {
            float hit = s.lead.w;
            if (y > 0.5) {
                float pick = 0;
                for (int k = 0; k < 6; k++) {
                    float power = audio.snaps[k].y, age = audio.snaps[k].x;
                    if (power > 0) pick += power * step(0.62, hash21(float2(x * 21, audio.snaps[k].w * 97))) * exp(-age * 7.0);
                }
                color = led_ramp(s, 0.3 + 0.7 * fract(x * 5)) * (0.25 + 5.0 * pick * amount);
                size *= 1 + 0.4 * min(pick, 1.0);
            } else {
                color = warm * (0.8 + 3.2 * hit) * (0.8 + 0.2 * life);
            }
        } else if (kind == 6) {
            // 軌道的導引燈：列車經過時一路亮過去。
            float gap = x - s.train.x;
            gap -= round(gap);
            float lag = gap < 0 ? 900.0 : 9000.0;
            color = warm * (abs(p.z - 1.0) < 0.5 ? 0.40 : 1.0) * (2.0 + 1.6 * life + 6.0 * exp(-gap * gap * lag) * life * s.train.y + 3.0 * wave);
        } else if (kind == 11) {
            // 燈環：全景裡只是淡淡一圈，坐在車上時全亮。
            float run = fract(x * 0.25 + y * 2 - s.turn.z);
            color = (fmod(x, 2.0) < 0.5 ? warm : led_ramp(s, 0.35 + 0.5 * fract(x * 0.37))) * mix(0.35, 3.4, s.up.w) * (0.6 + 0.8 * smoothstep(0.5, 0.0, run)) * (0.4 + 0.6 * max(life, s.up.w));
        } else if (kind == 7) {
            // 鏈條坡兩側的燈由下往上一對一對熄滅。
            float climbed = saturate((s.mood.y - 0.24) / 0.70);
            float off = smoothstep(0.0, 0.09, climbed * 1.02 - x * 0.88 - 0.04);
            color = warm * 2.6 * (1 - 0.97 * off * step(1e-4, s.mood.y));
            power = s.look.z;
        } else if (kind == 12) {
            // 水面上的船與燈門：大場面甩尾時才點亮，回到全景前熄掉。
            color = (y > 0.5 ? warm : led_ramp(s, x)) * z * s.up.w * smoothstep(0.85, 1.15, s.ahead.w);
            power = s.look.z;
        } else {
            float twinkle = 0.75 + 0.25 * sin(s.waves.x * 3 + x * 40);
            color = mix(warm, led_ramp(s, fract(x * 7)), 0.25) * (0.35 + 0.8 * x) * twinkle;
            power = 1;
        }
        color *= power;

        p.y *= mirror.x;
        // 往鏡頭靠一點，燈泡才不會一半埋在桿子裡。
        float3 toward = s.eye.xyz - p;
        float away = max(length(toward), 1e-3);
        p += toward / away * min(size * 1.2, away * 0.3);
        BulbOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = 0;
        out.time = out.moving = 0;
        out.color = 0;
        // 三個時刻的鏡頭各投影一次，中間用二次曲線接起來；剛飛到鏡頭後面的燈從近平面開始畫。
        float4 now = s.view * float4(p, 1), half_way = s.middle * float4(p, 1), past = s.trail * float4(p, 1);
        const float near = 0.12;
        if (max(now.w, past.w) < near || max(color.r, max(color.g, color.b)) < 0.004) return out;
        float t0 = now.w < near ? (near - now.w) / (past.w - now.w) : 0, t1 = past.w < near ? (near - now.w) / (past.w - now.w) : 1;
        int count = int(mirror.y), row = int(id >> 1);
        float time = saturate(float(row - 1) / float(count)), t = mix(t0, t1, time);
        float4 curve = past - 2 * half_way + now, slope = 2 * half_way - 1.5 * now - 0.5 * past;
        float4 here = now + 2 * t * slope + 2 * t * t * curve, going = (2 * slope + 4 * t * curve) * (t1 - t0);
        here.w = max(here.w, near * 0.7);
        float2 half_size = audio.view.xy * 0.5 * mirror.w, center = here.xy / here.w * half_size;
        // 每一處的速度（px／快門時間）決定那裡曝光多少。
        float2 velocity = (going.xy - here.xy / here.w * going.w) / here.w * half_size;
        float speed = length(velocity), real = size / (here.w * s.look.x) * mirror.w, least = s.look.y * mirror.w, tall = half_size.y * 2;
        float radius = min(max(real, least), 0.032 * tall), moving = 0;
        if (count > 1) {
            float4 ends = float4((now + 2 * t0 * slope + 2 * t0 * t0 * curve).xyw, 0), other = float4((now + 2 * t1 * slope + 2 * t1 * t1 * curve).xyw, 0);
            float span = length((ends.xy / max(ends.z, near * 0.7) - other.xy / max(other.z, near * 0.7)) * half_size);
            moving = smoothstep(1.0, 5.0, span / min(max(size / (max(ends.z, other.z) * s.look.x) * mirror.w, least), 0.032 * tall));
        }
        color *= min(1.0, pow(real / radius, 1.1) + 0.06);
        // 光跡比燈泡細，亮度集中在芯上。
        float thin = clamp(radius * 0.55, least, 0.0125 * tall) * (0.45 + 0.55 * smoothstep(0.0, 0.3, time) * smoothstep(1.0, 0.5, time));
        color *= mix(1.0, 3.2 * pow(2.2 * radius / (2.2 * radius + speed), 0.85), moving);
        radius = mix(radius, max(thin, least * 0.8), moving);
        float2 dir = speed > 0.5 ? velocity / speed : float2(1, 0), across = float2(-dir.y, dir.x);
        float pad = radius * 1.8 + 1, cap = row == 0 ? -pad : (row == count + 2 ? pad : 0), wide = (id & 1) ? pad : -pad;
        out.position = float4((center + dir * cap + across * wide) / half_size * here.w, here.z, here.w);
        out.at = float2(cap, wide) / radius;
        out.time = time;
        out.color = color;
        out.moving = moving;
        return out;
    }

    fragment float4 coaster_bulb_fragment(BulbOut in [[stage_in]]) {
        float d = length(in.at);
        // 圓點加上貼身的一圈暈；大的光暈由 bloom 負責。
        float core = 1 - smoothstep(0.55, 1.10, d), halo = 0.22 * exp(-d * d * 1.3);
        float shape = max(core, halo) * smoothstep(1.8, 1.4, d);
        // 光跡：亮芯加上淡淡的外圍，兩端慢慢淡掉。
        float ends = smoothstep(0.0, 0.25, in.time) * smoothstep(1.0, 0.45, in.time);
        float trace = (exp(-d * d * 4.5) + 0.20 * exp(-d * d * 1.1)) * smoothstep(1.8, 1.3, d) * ends;
        return float4(in.color * mix(shape, trace, in.moving), saturate(core * 0.7) * (1 - in.moving));
    }

    """
}
