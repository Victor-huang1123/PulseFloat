/// 鋼琴的 MSL（自動接在 `GPUShaders.common` 後面）：共用的攝影機與光、琴身、琴鍵、光與弦。
/// 單位是一個白鍵的寬度，x 向右、y 向上、z 朝向彈琴的人；顏色在線性空間計算，輸出時才編碼。
enum PianoShaders {
    static let source = GPUShader(NoteGlyphs.shader + common + PianoBodyShaders.source + PianoKeyShaders.source + PianoLightShaders.source)

    private static let common = """
    struct PianoFrame {
        float4 view;    // 寬 px、高 px、每單位的 px、每 pt 的 px
        float4 camera;  // sin、cos 俯角、距離、琴鍵中線在畫面上的 y（px）
        float4 state;   // 播放中 0…1、張力、爆點讓出舞台、跳動力度
        float4 look;    // 畫質 0…2、是否縮圖、大鼓包絡、高頻包絡
        float4 low, mid, high; // 低、中、高音的光（線性）
        float4 felt, lamp;
        float4 drift;   // 塵埃的漂移
        float4 left, right;    // 左右手的光（線性）
        float4 snaps[6];
    };
    struct PianoRay { float3 eye, dir; };

    // 世界座標 → 畫面單位（x 向右、y 向上，原點在琴鍵中線）；z 是到攝影機的距離。
    inline float3 piano_project(float3 p, constant PianoFrame &f) {
        float up = p.y * f.camera.y - (p.z - 3.2) * f.camera.x;
        float away = max(8.0, f.camera.z - p.y * f.camera.x - (p.z - 3.2) * f.camera.y);
        return float3(p.x * f.camera.z / away, up * f.camera.z / away, away);
    }
    inline float4 piano_clip(float2 at, float away, constant PianoFrame &f) {
        float2 px = float2(f.view.x * 0.5 + at.x * f.view.z, f.camera.w - at.y * f.view.z);
        float2 ndc = float2(px.x / f.view.x * 2 - 1, 1 - px.y / f.view.y * 2);
        return float4(ndc * away, saturate((away - 40) / 100) * away, away);
    }
    inline float2 piano_plane(float2 px, constant PianoFrame &f) { return float2(px.x - f.view.x * 0.5, f.camera.w - px.y) / f.view.z; }
    inline PianoRay piano_ray(float2 at, constant PianoFrame &f) {
        float s = f.camera.x, c = f.camera.y, d = f.camera.z;
        PianoRay r;
        r.eye = float3(0, s * d, 3.2 + c * d);
        r.dir = float3(at.x, -s * d + c * at.y, -c * d - s * at.y);
        return r;
    }
    // 0…1 是音高；2 是左手、3 是右手。
    inline float3 piano_tone(float t, constant PianoFrame &f) {
        if (t > 1.5) return t < 2.5 ? f.left.rgb : f.right.rgb;
        t = saturate(t) * 2;
        return t < 1 ? mix(f.low.rgb, f.mid.rgb, t) : mix(f.mid.rgb, f.high.rgb, t - 1);
    }
    // 沿著鍵盤 64 格的光。
    inline float3 piano_field(float x, constant float4 *field) {
        float at = clamp((x + 26) / 52, 0.0, 1.0) * 62.999;
        int i = int(at);
        return mix(field[i].rgb, field[i + 1].rgb, at - float(i));
    }
    // 檯燈照到的亮度：左上方一盞，光池在鍵盤中央偏左。
    inline float piano_lamp(float3 p) {
        float3 d = (p - float3(-6, 0, 2.2)) / float3(18, 9, 11);
        return 0.075 + 1.12 * exp(-dot(d, d));
    }
    // 張力：兩端先暗下來，最後只剩中央幾個鍵。
    inline float piano_dusk(float x, float tension) {
        float edge = 1.18 - 1.02 * tension;
        return tension <= 0 ? 1.0 : mix(1.0, 0.10, smoothstep(edge - 0.16, edge + 0.10, abs(x + 0.5) / 26) * saturate(tension * 5));
    }
    // 烤漆映出的房間：上方一片柔光、一盞暖燈，其餘是黑的大廳。
    inline float3 piano_room(float3 r, constant PianoFrame &f) {
        float2 q = r.xz / max(0.15, r.y + 0.35);
        float window = smoothstep(0.55, 0.15, abs(q.x + 0.75)) * smoothstep(1.1, 0.5, abs(q.y + 0.1));
        float bulb = exp(-dot(q - float2(-0.35, 0.35), q - float2(-0.35, 0.35)) * 26);
        return (float3(0.020, 0.022, 0.027) + float3(0.13, 0.145, 0.17) * window) * step(-0.3, r.y) + f.lamp.rgb * bulb * 0.9;
    }
    // 琴身外緣離琴鍵根部多遠；與 PianoLayout.tail 相同。
    inline float piano_tail(float x) {
        float t = saturate(((x + 27.5) / 55 - 0.26) / 0.64), side = min(x + 27.5, 27.5 - x);
        float depth = mix(14.4, 5.6, t * t * (3 - 2 * t)), corner = x < 0 ? 5.0 : 2.2, d = max(0.0, side);
        if (d < corner) { float k = (corner - d) / corner; depth -= corner * (1 - sqrt(max(0.0, 1 - k * k))); }
        return depth;
    }
    // 線性光 → 輸出：發光物的 alpha 等於最亮的通道，深色與淺色桌布上都是有色的光。
    inline float4 piano_glow(float3 linear) {
        float3 c = softClip(toSRGB(linear));
        return float4(min(c, 1.0), saturate(max(c.r, max(c.g, c.b))));
    }

    """
}
