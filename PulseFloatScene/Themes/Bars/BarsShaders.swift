/// 直條主題的 MSL。整個畫面是一個以柱位查表的 fragment shader：
/// 每個像素只算自己那一柱（倒影再算一次鏡射後的位置），所以柱數不影響成本，倒影也能跟著水波位移。
enum BarsShaders {
    static let source = GPUShader("""
    struct Band {
        float4 shape;  // 柱高 pt、帽底高 pt、帽子不透明度、響度 0…1
        float4 state;  // 基線起伏 pt（往上為正）、帽子閃光、保留
        float4 body, hot, deep, glow;
    };
    struct Bars {
        float4 view;    // 寬、高 pt，每 pt 像素數，光暈強度
        float4 grid;    // 左緣、每柱間距、柱寬、柱數
        float4 rail;    // 基線 y、保留、模式（0 無倒影、1 倒影、2 鏡像）、細節（0 縮圖、1 完整）
        float4 gas;     // 音訊時鐘、activity、線條粗細倍率（大視窗較粗）、保留
        float4 wave[6]; // 起點、半徑、亮度（0 表示沒有）、保留
        float4 tail[6]; // 1/前緣寬、1/尾流寬、光由管底到管頂的延遲、保留
    };
    struct Ink { float4 color; float3 light; };

    inline void lay(thread Ink &ink, float4 color, float3 light) {
        ink.color = color + ink.color * (1 - color.a);
        ink.light = light + ink.light * (1 - color.a);
    }

    // x 0…1、管內高度 rise 0…1 處行進波的光：x 是尾流的亮度，y 是波峰的白熱程度。
    inline float2 bars_wave(float x, float rise, constant Bars &u) {
        float body = 0, crest = 0;
        for (int i = 0; i < 6; i++) {
            float4 w = u.wave[i];
            if (w.z <= 0) continue;
            float d = w.y - abs(x - w.x) - u.tail[i].z * rise;
            float front = d * u.tail[i].x;
            body += w.z * (d < 0 ? exp(-front * front) : exp(-d * u.tail[i].y));
            float c = (d * u.tail[i].x - 0.6) * 0.62;
            crest += w.z * exp(-c * c);
        }
        return float2(1 - exp(-1.25 * body), 1 - exp(-1.1 * crest));
    }

    // 圓角矩形，上下緣各自的圓角。
    inline float bars_box(float2 q, float hw, float y0, float y1, float topR, float bottomR) {
        float2 c = float2(q.x, q.y - 0.5 * (y0 + y1)), b = float2(hw, 0.5 * (y1 - y0));
        return sdBox(c, b, c.y > 0 ? topR : bottomR);
    }

    // 一支玻璃管：q 是相對柱底中心的位置（y 往上）。k 是每 pt 的邊緣銳利度。
    inline Ink bars_tube(float2 q, const device Band &b, constant Bars &u, float k, float2 wave, float slot) {
        Ink ink = { float4(0), float3(0) };
        float hw = u.grid.z * 0.5, h = b.shape.x, detail = u.rail.w;
        float unit = u.gas.z, round_ = min(hw, 5.0 * unit);

        // 帽子和柱頂之間殘留的微光。
        if (detail > 0 && b.shape.y > h + 1) {
            float d = bars_box(q, hw, 0, b.shape.y, 1, 1);
            float t = saturate((q.y - h) / (b.shape.y - h));
            float a = saturate(0.5 - d * k) * step(h - round_, q.y) * (0.05 + 0.17 * (1 - t) * (1 - t)) * b.shape.z;
            lay(ink, float4(b.body.rgb * a, a), float3(0));
        }

        float d = bars_box(q, hw, 0, h, min(round_, h * 0.5), min(min(round_, 1.5), h * 0.5));
        float cover = saturate(0.5 - d * k);
        if (cover > 0) {
            float s = saturate(q.y / max(h, 1e-3));
            // 矮柱（靜音的小膠囊）幾乎是單色，高柱才有完整的明暗。
            float tall = smoothstep(4.0, 26.0, h);
            float3 c = mix(b.deep.rgb, b.body.rgb, mix(0.72 + 0.28 * s, smoothstep(0.0, 0.7, s), tall));
            // 平時留一點亮度餘裕，波峰經過才看得出變亮。
            c = mix(c, b.deep.rgb, 0.16 * tall);
            c = mix(c, b.hot.rgb, 0.3 * smoothstep(0.6, 1.0, s) * tall);
            float a = mix(mix(0.86, 0.56, tall), 0.97, pow(s, 0.75));
            // 管內緩緩上升的氣體；跨柱連續，像同一片極光。
            float flow = vnoise(float2(slot * 0.16 + u.gas.x * 0.35, q.y * 0.034 / unit - u.gas.x * 0.8 + slot * 0.21));
            c = mix(c, b.hot.rgb, smoothstep(0.3, 1.0, flow) * 0.3 * u.gas.y * detail * tall * s);
            // 管壁：邊緣較深、較不透明。
            float rim = saturate(1 + d / (1.05 * unit)) * detail;
            c = mix(c, b.deep.rgb, rim * 0.42 * (1 - 0.6 * s));
            a += (1 - a) * rim * 0.4;
            // 左側一道內反光。
            float sheen = exp(-pow((q.x / hw + 0.36) / 0.24, 2.0)) * smoothstep(0.02, 0.3, s) * detail * step(3.0, u.grid.z * k);
            c = mix(c, b.hot.rgb, sheen * 0.36);
            // 頂端的亮液面。
            float lip = mix(0.4, 1.0, tall) * smoothstep(1.9 * unit, 0.7 * unit, -d) * smoothstep(h - round_ - 0.5, h - round_ * 0.35, q.y);
            c = mix(c, b.hot.rgb, lip * 0.85);
            a = mix(a, 1.0, lip);
            // 行進波：尾流把整管染成飽和的本色，波峰像霓虹管——芯是白熱的，管壁留著顏色，淺色桌布上才不會糊掉。
            c = mix(c, mix(b.glow.rgb, b.hot.rgb, 0.3 * s), wave.x * 0.6 * (1 - lip));
            float wall = saturate(1 + d / max(1.0, 0.36 * hw)) * detail;
            c = mix(c, mix(float3(1), b.glow.rgb, 0.68 * wall), wave.y * (0.74 + 0.24 * s));
            a = mix(a, 1.0, saturate(wave.x * 0.9 + wave.y * 0.4));
            float power = 0.05 + b.shape.w * (0.10 + 0.75 * s * s) + lip * b.shape.w * 0.6;
            float3 light = b.glow.rgb * power + mix(b.glow.rgb, float3(1), 0.12 * wave.y) * (wave.x * 0.42 + wave.y) * (0.35 + 0.65 * s);
            lay(ink, float4(c * a, a) * cover, light * cover);
        }

        // 峰值帽。
        if (b.shape.z > 0) {
            float thick = detail > 0 ? 2.0 * unit : 1.5;
            float dc = sdBox(q - float2(0, b.shape.y + thick * 0.5), float2(hw, thick * 0.5), min(hw, thick * 0.5));
            float a = saturate(0.5 - dc * k) * b.shape.z;
            float lit = saturate(b.state.y + wave.y * 0.7);
            // 下緣一道深色，白色的帽子在淺色桌布上也有輪廓。
            float under = smoothstep(0.62, 0.18, (q.y - b.shape.y) / thick) * detail;
            float3 c = mix(mix(b.body.rgb, b.hot.rgb, 0.5), b.deep.rgb, under * 0.75);
            c = mix(c, float3(1), lit * 0.8);
            lay(ink, float4(c * a, a), b.glow.rgb * a * (0.28 + 1.9 * lit));
        }
        return ink;
    }

    inline Ink bars_scene(float2 p, constant Bars &u, const device Band *bands) {
        Ink ink = { float4(0), float3(0) };
        int count = int(u.grid.w);
        float width = u.grid.y * u.grid.w, x = (p.x - u.grid.x) / max(width, 1e-3);
        float slot = (p.x - u.grid.x) / u.grid.y;
        float2 wave = bars_wave(saturate(x), 0, u);
        float fade = smoothstep(-0.028, 0.02, x) * smoothstep(1.028, 0.98, x);

        // 基線在兩柱之間連續起伏。
        float bend = 0;
        if (count > 0) {
            float s = clamp(slot - 0.5, 0.0, float(count - 1));
            int i = int(s), j = min(i + 1, count - 1);
            bend = mix(bands[i].state.x, bands[j].state.x, smoothstep(0.0, 1.0, s - float(i)));
        }
        float up = u.rail.x - bend - p.y, k = u.view.z;
        bool mirrored = u.rail.z > 1.5;
        float gap = u.rail.w > 0 ? 1.5 : 0.5;

        if (count > 0 && slot >= 0 && slot < float(count)) {
            int i = min(int(slot), count - 1);
            float qx = (slot - float(i) - 0.5) * u.grid.y;
            float y = mirrored ? abs(up) : up;
            if (y > 0) {
                float2 lit = bars_wave(saturate(x), saturate((y - gap) / bands[i].shape.x), u);
                ink = bars_tube(float2(qx, y - gap), bands[i], u, k, lit, slot);
            } else if (u.rail.z > 0.5) {
                // 倒影：高度壓縮、越深越淡越糊，並隨波前左右晃動。
                float depth = -up;
                float room = max(u.view.y - u.rail.x, 1.0);
                float sway = wave.x * 1.3 * u.gas.z * sin(depth * 0.32 / u.gas.z - x * 21.0) * saturate(depth / 12.0);
                float s = slot + sway / u.grid.y;
                int m = clamp(int(floor(s)), 0, count - 1);
                float mx = (s - float(m) - 0.5) * u.grid.y;
                float dim = exp(-3.1 * depth / room) * (1 - smoothstep(0.55, 0.92, depth / room));
                float ry = (depth - gap) / 0.42;
                float2 lit = bars_wave(saturate(x), saturate(ry / bands[m].shape.x), u);
                Ink r = bars_tube(float2(mx, ry), bands[m], u, 0.42 * k / (1 + depth * 0.05), lit * 0.8, s);
                // 倒影染上光暈的顏色，淺色的柱子才不會映成灰色。
                r.color.rgb = mix(r.color.rgb, bands[m].glow.rgb * r.color.a, 0.5);
                ink.color = r.color * 0.38 * dim;
                ink.light = r.light * 0.1 * dim;
            }
        }

        // 基線：一道細光，波經過時變亮。
        float line = saturate(0.5 - (abs(up) - 0.5 * u.gas.z) * k) * fade;
        if (line > 0) {
            int i = clamp(int(slot), 0, max(0, count - 1));
            float3 glow = bands[i].glow.rgb, base = mix(bands[i].body.rgb, glow, 0.5);
            float a = line * mix(0.4, 1.0, saturate(wave.x + wave.y));
            lay(ink, float4(mix(base, float3(1), 0.8 * wave.y) * a, a), glow * line * (0.1 + 1.6 * wave.x + 1.2 * wave.y));
        }
        return ink;
    }

    // 視窗圓角邊緣內側淡出，光暈不會切出矩形。
    inline float bars_vignette(float2 p, float2 size, float feather) {
        float d = -sdBox(p - size * 0.5, size * 0.5, min(14.0, 0.2 * min(size.x, size.y)));
        return smoothstep(0.0, feather, d);
    }

    // 發光來源（半解析度）。
    fragment float4 bars_light(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene(in.uv * u.view.xy, u, bands).light, 0);
    }

    // 光暈墊在最底層，柱身疊在上面才保持銳利。
    fragment float4 bars_main(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                              texture2d<float> bloom [[texture(0)]]) {
        float2 p = in.uv * u.view.xy;
        float room = min(u.view.x, u.view.y), edge = u.rail.w > 0 ? min(5.0, room * 0.05) : 0.01;
        float3 g = 1 - exp(-bloom.sample(linearZero, in.uv).rgb * u.view.w);
        float4 c = float4(g, 0.85 * max(g.r, max(g.g, g.b))) * bars_vignette(p, u.view.xy, min(16.0, room * 0.12));
        float4 ink = bars_scene(p, u, bands).color * bars_vignette(p, u.view.xy, edge);
        c = ink + c * (1 - ink.a);
        return dither(c, in.position.xy);
    }

    // MARK: 火花與高音閃點
    struct Mote {
        float4 a;     // 火花：尾端、頭端；閃點：中心、半徑
        float4 b;     // 頭端半徑、不透明度、種類（0 火花、1 閃點）、發光
        float4 color, glow;
    };
    struct MoteOut {
        float4 position [[position]];
        float2 p;
        uint id [[flat]];
    };
    vertex MoteOut mote_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Mote *motes [[buffer(1)]],
                               constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[iid];
        float2 corner = float2(vid & 1, vid >> 1), p;
        if (m.b.z > 0.5) {
            p = m.a.xy + (corner * 2 - 1) * m.a.z;
        } else {
            float2 d = m.a.zw - m.a.xy;
            float len = length(d);
            float2 dir = len > 1e-4 ? d / len : float2(1, 0), n = float2(-dir.y, dir.x);
            float h = m.b.x + 1.5 / u.view.z;
            p = mix(m.a.xy - dir * h, m.a.zw + dir * h, corner.x) + n * h * (corner.y * 2 - 1);
        }
        MoteOut out;
        out.position = float4(p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.p = p;
        out.id = iid;
        return out;
    }
    inline float4 mote_shade(MoteOut in, const device Mote &m, constant Bars &u) {
        float cover;
        float3 c = m.color.rgb;
        if (m.b.z > 0.5) {
            // 四芒星：兩條細長的光加上一個小核心。
            float2 q = abs(in.p - m.a.xy) / m.a.z;
            float arm = exp(-q.x * 5.0 - q.y * 30.0) + exp(-q.y * 5.0 - q.x * 30.0);
            cover = saturate((arm * 0.8 + exp(-dot(q, q) * 90.0)) * (1 - smoothstep(0.6, 1.0, max(q.x, q.y))));
        } else {
            float2 ba = m.a.zw - m.a.xy, pa = in.p - m.a.xy;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
            float r = m.b.x * mix(0.25, 1.0, t), px = r * 2 * u.view.z;
            float d = length(pa - ba * t) - max(r, 0.5 / u.view.z);
            cover = saturate(0.5 - d * u.view.z) * min(px, 1.0) * t * t;
            // 尾巴是飽和色，只有頭是熱的。
            c = mix(m.glow.rgb, c, smoothstep(0.7, 1.0, t));
        }
        return float4(c, 1) * cover * m.b.y * bars_vignette(in.p, u.view.xy, 5.0);
    }
    fragment float4 mote_main(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        return mote_shade(in, motes[in.id], u);
    }
    fragment float4 mote_light(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[in.id];
        return float4(m.glow.rgb * mote_shade(in, m, u).a * m.b.w, 0);
    }
    """)
}
