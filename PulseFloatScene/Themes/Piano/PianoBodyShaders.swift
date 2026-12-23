/// 琴身：鍵座、面板、鑄鐵骨架、響板與黑漆外框。幾何逐像素求交，只在尺寸或配色改變時烘焙一次。
enum PianoBodyShaders {
    static let source = """
    struct PianoSurface {
        float4 color;   // 線性、直 alpha
        float4 mask;    // x 青銅、y 烤漆、z 鍵座、w 離鍵盤多遠（0…1）
    };
    struct PianoBake { float4 color [[color(0)]]; float4 mask [[color(1)]]; };

    inline float3 piano_hit(PianoRay r, float y) { float s = (r.eye.y - y) / -r.dir.y; return r.eye + r.dir * s; }
    inline float3 piano_hitz(PianoRay r, float z) { float s = (r.eye.z - z) / -r.dir.z; return r.eye + r.dir * s; }

    // 骨架的實心部分：正值在鐵裡（離邊緣多遠），負值在開口裡。at.x 橫向、at.y 往琴尾的深度。
    inline float piano_iron(float2 at, float inner) {
        float solid = max(3.1 - at.y, 1.15 - inner);
        // 支桿跟著弦的方向微微傾斜。
        float slant = (at.y - 2.7) / 9.0;
        solid = max(solid, 0.30 - abs(at.x + 14.6 - 1.2 * slant));
        solid = max(solid, 0.26 - abs(at.x + 3.6 + 1.2 * slant));
        solid = max(solid, 0.24 - abs(at.x - 9.6 + 0.6 * slant));
        solid = max(solid, 0.22 - abs(at.x - 19.0 + 0.3 * slant));
        // 靠琴尾的圓孔。
        float cell = 2.9, cx = (floor(at.x / cell) + 0.5) * cell;
        float hole = length(float2(at.x - cx, inner - 0.58)) - 0.27;
        return inner < 1.3 && at.y > 4 ? min(solid, hole) : solid;
    }

    inline PianoSurface piano_harp(float3 p, float inner, constant PianoFrame &f) {
        PianoSurface s;
        float2 at = float2(p.x, -p.z);
        float e = 0.05, iron = piano_iron(at, inner);
        float2 slope = float2(piano_iron(at + float2(e, 0), inner) - iron, piano_iron(at + float2(0, e), inner) - iron) / e;
        // 燈光往琴裡慢慢暗下來。
        float3 rel = float3(p.x + 9, 0, p.z + 4) / float3(19, 1, 10);
        float light = 0.055 + 1.05 * exp(-dot(rel, rel));
        float grain = fbm(at * float2(9, 9), 3);
        if (iron > 0) {
            float rim = smoothstep(0.20, 0.0, iron);
            float facing = dot(normalize(slope + 1e-4), normalize(float2(0.8, -0.6)));
            float3 bronze = float3(0.56, 0.335, 0.115) * (0.80 + 0.36 * grain);
            float3 c = bronze * light * (0.62 + rim * facing * 0.55);
            // 掠過鐵面的長反光。
            float sheen = exp(-pow((at.x + 9 - (at.y - 4) * 0.9) / 3.4, 2.0));
            c += float3(1.0, 0.76, 0.42) * light * (0.20 * sheen * (0.6 + 0.8 * grain) + rim * pow(max(0.0, facing), 3.0) * 0.35);
            // 三排調音釘。
            if (at.y < 2.7 && f.look.y < 0.5) {
                float row = clamp(floor((at.y - 1.25) / 0.42), 0.0, 2.0);
                float2 pin = float2(fract(at.x * 1.72 + row * 0.33) - 0.5, (at.y - 1.25 - (row + 0.5) * 0.42) * 1.72);
                float r = length(pin), shade = length(pin - float2(0.10, 0.08));
                c *= 1 - 0.6 * smoothstep(0.30, 0.16, shade);
                c = mix(c, float3(0.40, 0.41, 0.44) * light * (0.55 + 1.6 * smoothstep(0.16, 0.0, length(pin + float2(0.07, 0.06)))), smoothstep(0.20, 0.13, r));
            }
            // 弦枕：一道亮銅線，弦從這裡開始。
            c += float3(0.95, 0.70, 0.36) * light * 0.55 * smoothstep(0.09, 0.03, abs(at.y - 2.78));
            s.color = float4(c, 1);
            s.mask = float4(1, 0, 0, saturate(at.y / 14));
        } else {
            // 響板：斜紋的雲杉，壓在骨架的影子裡。
            float along = at.x * 0.80 + at.y * 0.60;
            float across = at.y * 0.8 - at.x * 0.6;
            float wood = 0.62 + 0.34 * vnoise(float2(along * 13, across * 0.25)) + 0.30 * vnoise(float2(along * 3.1, across * 0.12));
            float shade = 0.30 + 0.70 * smoothstep(0.0, 1.1, -iron);
            float3 c = float3(0.29, 0.128, 0.040) * wood * light * shade * 0.60;
            // 琴橋。
            float bridge = abs(inner - 2.35);
            c = mix(c, float3(0.13, 0.055, 0.018) * light * 1.5, smoothstep(0.22, 0.16, bridge));
            c += float3(0.4, 0.22, 0.09) * light * 0.35 * smoothstep(0.05, 0.0, abs(inner - 2.17));
            s.color = float4(c, 1);
            s.mask = float4(0.35 * wood, 0, 0, saturate(at.y / 14));
        }
        return s;
    }

    // 一道烤漆面：法線 n 反射房間，加上極淡的底色。
    inline float3 piano_lacquer(float3 p, float3 n, float3 eye, constant PianoFrame &f) {
        float3 v = normalize(p - eye), r = reflect(v, n);
        float fresnel = 0.06 + 0.94 * pow(1 - saturate(-dot(v, n)), 5.0);
        return float3(0.0065, 0.0066, 0.0075) * (0.5 + piano_lamp(p)) + piano_room(r, f) * (fresnel * 1.1 + 0.02);
    }

    inline PianoSurface piano_surface(float2 screen, constant PianoFrame &f) {
        PianoRay r = piano_ray(screen, f);
        PianoSurface s;
        s.color = 0; s.mask = 0;
        const float half_ = 27.5, top = 2.8;
        // 1. 外框與面板的頂面（y = 2.8）。
        float3 p = piano_hit(r, top);
        float edge = min(half_ - abs(p.x), (piano_tail(p.x) + p.z) * 0.93);
        float width = 0.85;
        bool lid = p.z < -0.15 && p.z > -1.15;
        if (p.z < -0.15 && edge > 0 && (edge < width || lid)) {
            // 圓潤的邊：往外、往內各彎一點，外緣亮出一條細光。
            float2 out2 = p.z < -1.15 || abs(p.x) > 26.6 ? normalize(float2(abs(p.x) > 26.4 ? sign(p.x) : (piano_tail(p.x - 0.1) - piano_tail(p.x + 0.1)) / 0.2, -1)) : float2(0, 1);
            float bend = lid && edge > width ? smoothstep(0.25, 0.0, -0.15 - p.z) : smoothstep(0.30, 0.0, edge) - 0.8 * smoothstep(0.22, 0.0, width - edge);
            float3 n = normalize(float3(out2.x * bend, 1, out2.y * bend));
            float3 c = piano_lacquer(p, n, r.eye, f);
            float gleam = smoothstep(0.17, 0.10, abs(edge - 0.28)) * step(p.z, -1.0);
            c += f.lamp.rgb * gleam * 0.30 * exp(-pow((p.x + 14) / 13, 2.0));
            c += float3(0.30, 0.34, 0.40) * gleam * 0.045;
            if (lid) c += f.lamp.rgb * 0.16 * smoothstep(0.10, 0.02, abs(p.z + 0.27)) * piano_lamp(float3(p.x, 0, 2));
            s.color = float4(c, 1);
            s.mask = float4(0, 1, 0, saturate(-p.z / 14));
            return s;
        }
        // 2. 骨架與響板（y = 1.9）。
        float3 h = piano_hit(r, 1.9);
        float inner = min(half_ - abs(h.x), (piano_tail(h.x) + h.z) * 0.93) - width;
        if (p.z < -1.15 && edge > 0) {
            // 外框的內壁在骨架上投下影子；左上方的框遮掉一段光。
            s = piano_harp(h, max(0.0, inner), f);
            float wall = smoothstep(0.0, 0.7, inner);
            s.color.rgb *= 0.22 + 0.78 * wall;
            if (inner <= 0) { s.color.rgb = piano_lacquer(h, float3(0, 0.2, 1), r.eye, f) * 0.6; s.mask = float4(0, 0.5, 0, 0.5); }
            return s;
        }
        // 3. 琴鍵兩側的木塊與前緣。
        float3 b = piano_hit(r, 0.30);
        if (abs(b.x) > 26.12 && abs(b.x) < half_ && b.z > -0.15 && b.z < 7.45) {
            float2 q = abs(float2(abs(b.x) - 26.81, b.z - 3.65)) - float2(0.69, 3.8);
            float e = -max(q.x, q.y);
            float3 n = normalize(float3(q.x > q.y ? sign(abs(b.x) - 26.81) * sign(b.x) * smoothstep(0.2, 0.0, e) : 0, 1, q.y >= q.x ? smoothstep(0.25, 0.0, e) : 0));
            s.color = float4(piano_lacquer(b, n, r.eye, f) + f.lamp.rgb * 0.05 * smoothstep(0.12, 0.04, e) * piano_lamp(b), 1);
            s.mask = float4(0, 1, 0, 0);
            return s;
        }
        float3 a = piano_hit(r, -0.62);
        float3 g = piano_hitz(r, 7.45);
        bool cheek = abs(g.x) > 26.12 && g.y > -0.62;
        if (abs(a.x) < half_ && a.z > 6.72 && a.z < 7.45) {
            float t = (a.z - 6.72) / 0.73;
            float3 n = normalize(float3(0, 1, 0.9 * smoothstep(0.55, 1.0, t)));
            s.color = float4(piano_lacquer(a, n, r.eye, f) + f.lamp.rgb * 0.24 * smoothstep(0.16, 0.0, abs(t - 0.82)) * piano_lamp(a), 1);
            s.mask = float4(0, 0.6, 0, 0);
            return s;
        }
        if (abs(g.x) < half_ && (g.y <= -0.62 || cheek) && g.y > -2.35 && a.z >= 7.45) {
            float2 q = abs(float2(g.x, g.y + 0.9)) - float2(half_, 1.45) + 0.55;
            if (length(max(q, 0.0)) - 0.55 > 0 && g.y < -1) return s;
            float down = saturate((-0.62 - g.y) / 1.7);
            float3 c = float3(0.011, 0.011, 0.013) * (1.1 - 0.7 * down) * (0.4 + piano_lamp(float3(g.x, 0, 4)));
            // 前緣映出一條很淡的地平線。
            c += float3(0.05, 0.055, 0.065) * exp(-pow((down - 0.32) / 0.10, 2.0)) * (0.35 + piano_lamp(float3(g.x, 0, 4)));
            s.color = float4(c, 1);
            s.mask = float4(0, 0.35, 0, 0);
            return s;
        }
        // 4. 面板（直立的烤漆）與氈條。
        float3 w = piano_hitz(r, -0.15);
        if (abs(w.x) < half_ && w.y > 0.02 && w.y <= top) {
            float3 c = float3(0.006, 0.0062, 0.0072) * (0.5 + piano_lamp(float3(w.x, 0, 0)));
            c += float3(0.030, 0.034, 0.042) * smoothstep(0.4, 2.8, w.y) * exp(-pow((w.x + 11 + w.y * 1.4) / 9, 2.0));
            float felt = smoothstep(0.42, 0.34, w.y);
            c = mix(c, f.felt.rgb * (0.10 + 0.60 * piano_lamp(float3(w.x, 0, 0))) * (0.8 + 0.4 * hash21(floor(w.xy * 22))), felt);
            // 琴鍵蓋的長銅鉸鏈。
            float hinge = smoothstep(0.07, 0.03, abs(w.y - 2.42));
            c += float3(0.80, 0.56, 0.26) * hinge * (0.10 + 0.5 * piano_lamp(float3(w.x, 0, 0))) * (0.65 + 0.35 * step(0.12, fract(w.x * 1.0)));
            s.color = float4(c, 1);
            s.mask = float4(0.3 * hinge, 1 - felt, 0, 0);
            return s;
        }
        // 5. 空的鍵座：琴鍵飛走之後才看得到。
        float3 d = piano_hit(r, -0.95);
        if (abs(d.x) < half_ && d.z > -1.2 && d.z < 6.9) {
            float3 c = float3(0.075, 0.038, 0.015) * (0.6 + 0.5 * vnoise(float2(d.x * 1.3, d.z * 14)));
            float strip = smoothstep(0.55, 0.45, abs(d.z - 2.9)) + smoothstep(0.5, 0.4, abs(d.z - 5.9));
            c = mix(c, f.felt.rgb * 0.42, saturate(strip));
            float2 pin = float2(fract(d.x) - 0.5, d.z - 2.9);
            c = mix(c, float3(0.75, 0.60, 0.34), smoothstep(0.13, 0.07, length(pin)));
            c = mix(c, float3(0.75, 0.60, 0.34), smoothstep(0.11, 0.06, length(float2(pin.x, d.z - 5.9))));
            c *= 0.35 + 0.65 * smoothstep(6.8, 5.6, d.z) * smoothstep(-0.2, 1.5, d.z);
            c *= smoothstep(26.4, 26.0, abs(d.x));     // 兩側是木塊的內壁
            s.color = float4(c * piano_lamp(d) * 0.8 + 0.003, 1);
            s.mask = float4(0, 0, 1, 0);
        }
        return s;
    }

    fragment PianoBake piano_bake(FullscreenOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]]) {
        float4 color = 0, mask = 0;
        int n = f.look.x > 1.5 ? 4 : (f.look.x > 0.5 ? 3 : 2);
        for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) {
            float2 px = in.position.xy - 0.5 + (float2(x, y) + 0.5) / float(n);
            PianoSurface s = piano_surface(piano_plane(px, f), f);
            color += float4(s.color.rgb * s.color.a, s.color.a);
            mask += s.mask * s.color.a;
        }
        PianoBake out;
        out.color = color / float(n * n);
        out.mask = mask / max(color.a, 1e-4);
        return out;
    }

    // 烘焙好的琴身加上會動的光：音符照亮青銅與響板、在烤漆面拉出倒影。
    fragment float4 piano_body(FullscreenOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], constant float4 *field [[buffer(1)]],
                               texture2d<float> baked [[texture(0)]], texture2d<float> masks [[texture(1)]]) {
        uint2 at = uint2(in.position.xy);
        float4 base = baked.read(at);
        if (base.a <= 0) return 0;
        float4 mask = masks.read(at);
        float2 screen = piano_plane(in.position.xy, f);
        PianoRay r = piano_ray(screen, f);
        float3 p = piano_hit(r, mask.w > 0 ? 1.9 : 0.0);
        float stage = f.state.z, dusk = piano_dusk(p.x, f.state.y);
        float3 light = piano_field(p.x, field);
        float near = exp(-mask.w * 3.2);
        float3 c = base.rgb * mix(1.0, 0.42, stage * (1 - mask.z)) * mix(1.0, dusk, 0.75);
        c += light * mask.x * float3(0.42, 0.33, 0.22) * near * base.a;
        // 面板上的倒影往上淡掉；外框頂面只有一點。
        float up = saturate((screen.y - 2.4) / 1.9);
        float3 tight = mask.w > 0 ? light * 0.05 : light * 0.32 * (1 - up) * (1 - up);
        c += tight * mask.y * base.a * step(2.2, screen.y);
        // 空的鍵座裡透出光。
        c += (f.mid.rgb * 0.04 * stage + light / (1 + luma(light)) * 0.22) * mask.z * base.a;
        return dither(float4(toSRGB(c / max(base.a, 1e-4)) * base.a, base.a), in.position.xy);
    }

    """
}
