/// 琴譜裡會發光的東西：背後的光、音條、琴鍵根部的亮光、火花與爆點的光束；還有音名。
enum RollLightShaders {
    static let source = """
    // MARK: 背後
    // 八度的細線、琴鍵上緣的一道光、爆點時跟著滑奏走的光幕。
    vertex RollOut roll_air_vertex(uint vid [[vertex_id]], constant RollFrame &f [[buffer(0)]]) {
        float2 px = roll_corner(vid) * float2(f.view.x, f.stage.x + 2 * f.view.z);
        RollOut out;
        out.position = roll_clip(px, f);
        out.at = px / f.view.z;
        out.a = 0; out.b = 0; out.tone = 0;
        return out;
    }
    fragment float4 roll_air(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float scale = f.view.z, white = f.view.w / scale, top = f.stage.x / scale, up = top - in.at.y;
        float place = f.stage.z + in.position.x / f.view.w, along = saturate((place + 26) / 52);
        // 每個 C 的左緣；C1 之前有兩個白鍵。
        float octave = (place + 24) / 7, line = abs(octave - round(octave)) * 7 * white;
        float live = f.state.x, tension = f.state.y;
        float lane = smoothstep(0.75, 0.25, line) * step(-0.01, octave) * (0.10 + 0.09 * live + 0.10 * tension) * smoothstep(top, top * 0.25, up);
        float4 c = float4(float3(0.55, 0.66, 0.82), 1) * lane;
        // 鍵床的呼吸；張力時光往中央收成一點。
        float reach = 1 - 0.72 * tension, middle = smoothstep(reach + 0.12, reach - 0.12, abs(in.position.x / f.view.x - 0.5) * 2);
        float breath = 0.16 + 0.12 * live + 0.42 * min(1.5, f.state.z) + 0.55 * tension;
        float rail = exp(-max(up, 0.0) / (1.0 + 0.6 * f.state.z)) * 0.9 + exp(-max(up, 0.0) / (5 + 5 * f.state.z + 6 * tension)) * 0.35;
        c = roll_over(roll_glow(roll_sweep(along, f) * rail * breath * mix(1.0, middle, saturate(tension * 3))), c);
        if (f.drop.y > 0) {
            float2 since = roll_since(along, f), glow = exp(-since * since / float2(0.0050, 0.0072)) * float2(1.0, 0.6);
            float curtain = (glow.x + glow.y) * exp(-up / (top * 0.55)) * f.drop.y;
            c = roll_over(roll_glow(roll_sweep(along, f) * curtain * 0.75), c);
        }
        return dither(c * roll_edge(in.position.x, f) * smoothstep(0.0, top * 0.12, in.at.y), in.position.xy);
    }

    // MARK: 音條
    vertex RollOut roll_bar_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device RollBar *bars [[buffer(1)]]) {
        RollBar b = bars[iid];
        float pad = 9 * f.view.z;
        // 爆點：放開了的音條越衝越快，拉長、散掉。
        float loose = b.hand.z * f.drop.x, rush = pow(loose / 0.55, 2.4) * f.view.y * 0.9;
        float head = b.place.z - rush * 1.35, foot = b.place.w - rush * 0.8;
        float2 q = roll_corner(vid);
        float2 px = float2(b.place.x + (q.x * 2 - 1) * (b.place.y + pad), mix(max(head - pad, -pad), min(foot + pad, f.stage.x), q.y));
        RollOut out;
        out.position = roll_clip(px, f);
        out.at = float2(px.x - b.place.x, px.y - head) / f.view.z;
        out.a = float4(b.place.y / f.view.z, max(0.0, foot - head) / f.view.z, b.look.x, b.look.w * (1 - smoothstep(0.10, 0.50, loose)));
        out.b = float4(b.look.yz, loose > 0 ? exp(-f.drop.x / 0.14) * f.drop.y : 0.0, b.hand.w);
        out.tone = roll_hand(b.hand.x, f);
        return out;
    }
    fragment float4 roll_bar(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float pixel = 0.5 / f.view.z, wide = in.a.x - 0.35, length = in.a.y, strength = in.a.z, y = in.at.y;
        float held = in.b.y < 0 ? 1.0 : exp(-in.b.y / 0.16), fresh = exp(-in.b.x / 0.12), flare = in.b.z;
        float d = sdBox(float2(in.at.x, y - length * 0.5), float2(wide, length * 0.5), min(wide, 3.6));
        float inside = smoothstep(pixel, -pixel, d), out = max(d, 0.0);
        float power = 0.66 + 0.34 * strength;
        // 玻璃的音條：起點最亮，往下慢慢暗；邊緣一圈亮邊；按著時根部有光流上來。
        float up = f.stage.x / f.view.z - in.position.y / f.view.z;
        float body = (0.86 + 0.18 * exp(-y / 9) + 0.18 * held) * power;
        float rim = smoothstep(-1.5, -0.2, d) * (0.24 + 0.2 * held);
        float root = held * exp(-max(up, 0.0) / 11) * 0.5;
        float white = saturate(rim * 0.8 + root * 0.8 + 0.30 * exp(-y / 1.6) + fresh * 0.55 + flare);
        float3 c = mix(in.tone * min(1.0, body + rim + root + flare), float3(1), white * (0.35 + 0.65 * power) * 0.75);
        float4 solid = float4(c, 1) * inside * 0.95;
        float halo = (0.20 + 0.30 * held + 0.7 * flare + 0.3 * fresh) * power * exp(-out / (2.0 + 1.8 * held + 3 * flare)) * smoothstep(9.0, 5.0, out);
        float4 light = roll_glow(in.tone * halo);
        float4 dark = float4(0.01, 0.02, 0.05, 1) * 0.42 * exp(-out / 0.9);
        float4 all = roll_over(solid, roll_over(light, dark) * (1 - inside));
        return dither(all * in.a.w * roll_top(in.position.y, f), in.position.xy);
    }

    // MARK: 琴鍵根部的亮光
    vertex RollOut roll_foot_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device RollKey *keys [[buffer(1)]]) {
        RollKey k = keys[iid];
        RollOut out;
        out.a = float4(k.place.y / f.view.z, k.light.y, k.light.z, 0); out.b = 0;
        out.tone = roll_hand(k.light.w, f);
        out.at = 0;
        out.position = float4(2, 2, 0, 1);
        if (k.light.y + k.light.z < 0.01) return out;
        float2 q = roll_corner(vid) * 2 - 1, reach = float2(20, 22) * f.view.z;
        out.at = q * reach / f.view.z;
        out.position = roll_clip(float2(k.place.x, f.stage.x) + q * reach, f);
        return out;
    }
    fragment float4 roll_foot(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float2 p = in.at;
        float glow = in.a.y, flash = in.a.z * (0.6 + 0.4 * f.state.w), wide = in.a.x;
        // 琴鍵上緣的一條亮線，加上一團往上散的光；剛彈下時炸開一圈。
        float line = exp(-p.y * p.y / 1.1) * smoothstep(wide + 1.5, wide - 1.5, abs(p.x));
        float cloud = exp(-(p.x * p.x / (wide * wide + 14) + p.y * p.y / (p.y < 0 ? 70.0 : 22.0)));
        float burst = exp(-dot(p, p * float2(1, 1.5)) / 46);
        float edge = smoothstep(1.0, 0.7, max(abs(p.x) / 20, abs(p.y) / 22));
        float3 c = in.tone * (glow * (line * 0.8 + cloud * 0.30) + flash * burst * 0.75) + float3(1) * (glow * line * 0.35 + flash * line * 0.8);
        return dither(roll_glow(c * edge) * roll_edge(in.position.x, f), in.position.xy);
    }

    // MARK: 火花
    // 每條音條 16 顆：剛彈下時從琴鍵濺起幾顆；爆點時整條炸開，沿著音條的長度往上噴。
    vertex RollOut roll_spark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device RollBar *bars [[buffer(1)]]) {
        RollBar b = bars[f.left.w < 0.5 ? iid / 6 : iid / 16];
        uint n = f.left.w < 0.5 ? iid % 6 : iid % 16;
        RollOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = 0; out.a = 0; out.b = 0; out.tone = roll_hand(b.hand.x, f);
        float3 h = hash31(float(n) * 7.31 + b.hand.y * 977), g = hash31(float(n) * 3.17 + b.hand.y * 431 + 50);
        float scale = f.view.z, life, t, power; float2 at, speed;
        if (b.hand.z > 0.5) {
            float start = 0.04 + 0.22 * h.z;
            t = f.drop.x - start; life = 0.30 + 0.38 * g.x;
            at = float2(b.place.x + (h.x * 2 - 1) * b.place.y, mix(b.place.z, b.place.w, h.y));
            speed = float2((g.y - 0.5) * 70, -(110 + 230 * g.z)) * scale * f.state.w;
            power = f.drop.y * 1.3;
        } else {
            if (n >= 6) return out;
            t = b.look.y; life = (0.20 + 0.26 * h.z) * (0.6 + 0.4 * b.look.x);
            at = float2(b.place.x + (h.x * 2 - 1) * b.place.y, f.stage.x);
            speed = float2((g.y - 0.5) * 64, -(46 + 92 * h.y) * (0.5 + 0.5 * b.look.x)) * scale;
            power = b.look.x;
        }
        if (t <= 0 || t >= life) return out;
        float gone = t / life;
        float2 now = at + speed * t * (1 - 0.35 * gone) + float2(0, 90 * scale) * t * t;
        float2 dir = normalize(speed * (1 - 0.7 * gone) + float2(0, 180 * scale) * t), across = float2(-dir.y, dir.x);
        float2 q = roll_corner(vid) * 2 - 1;
        float size = (0.8 + 0.5 * g.x) * scale * 1.8, stretch = 1 + length(speed) / scale * 0.007;
        out.position = roll_clip(now + across * q.x * size + dir * q.y * size * stretch, f);
        out.at = q;
        out.a = float4(power * (1 - gone * gone) * b.look.w, 0, 0, 0);
        return out;
    }
    fragment float4 roll_spark(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float d = dot(in.at, in.at);
        float3 c = (in.tone * exp(-d * 3) * 0.8 + mix(in.tone, float3(1), 0.7) * exp(-d * 12)) * in.a.x * smoothstep(1.0, 0.6, d);
        return roll_glow(c) * roll_top(in.position.y, f);
    }

    // MARK: 爆點的光束
    // 滑奏經過的每個鍵往上射出一道光；先快後慢，整排的頭連成一道弧。
    vertex RollOut roll_streak_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device RollKey *keys [[buffer(1)]]) {
        RollKey k = keys[iid / 2];
        RollOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = 0; out.a = 0; out.b = 0; out.tone = roll_sweep(k.place.w, f);
        bool again = iid % 2 == 1;
        float2 both = roll_since(k.place.w, f);
        float t = again ? both.y : both.x, life = again ? 0.75 : 0.95;
        if (t <= 0 || t >= life) return out;
        float gone = t / life, reach = f.stage.x * (again ? 0.72 : 1.02) * min(1.25, 0.6 + 0.4 * f.state.w) * f.drop.y;
        float head = reach * (1 - exp(-t / 0.20)), tail = reach * (1 - exp(-max(0.0, t - 0.20) / 0.26)) * 0.92;
        float2 q = roll_corner(vid);
        float wide = max(k.place.y * 0.80, 0.8 * f.view.z);
        out.position = roll_clip(float2(k.place.x + (q.x * 2 - 1) * wide * 1.6, f.stage.x - mix(tail, head + wide, q.y)), f);
        out.at = float2((q.x * 2 - 1) * 1.6, q.y);
        out.a = float4((1 - smoothstep(0.35, 1.0, gone)) * (again ? 0.6 : 0.95), 0, 0, 0);
        return out;
    }
    fragment float4 roll_streak(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float x = in.at.x, y = in.at.y;
        float beam = exp(-x * x * 2.6) * (0.10 + 0.90 * y * y) * smoothstep(0.0, 0.25, y) * smoothstep(1.0, 0.95, y);
        float3 c = (in.tone * beam * 0.95 + float3(1) * beam * (0.25 * y + smoothstep(0.72, 0.95, y)) * exp(-x * x * 4) * 0.8) * in.a.x;
        return dither(roll_glow(c) * roll_edge(in.position.x, f), in.position.xy);
    }

    // MARK: 音名
    vertex NoteGlyphOut roll_name_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device NoteGlyph *glyphs [[buffer(1)]]) {
        return note_glyph_place(vid, glyphs[iid], f.view.xy);
    }
    fragment float4 roll_name(NoteGlyphOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) { return note_glyph_ink(in, atlas); }
    """
}
