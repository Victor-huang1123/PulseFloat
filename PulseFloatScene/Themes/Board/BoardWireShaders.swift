/// 脈動晶片的走線、焊墊與蓋板上的蝕刻線。接在 `BoardShaders` 的共用函式後面。
enum BoardWireShaders {
    static let source = """
    // MARK: 線
    struct Wire { float4 ends; float4 info; };   // info：起點與終點的弧長、半寬、頻段（負的是裝飾線的種子）
    struct WireOut {
        float4 position [[position]];
        float2 local;                  // 沿線、橫向（以線段中心為原點）
        float2 p;
        float4 info [[flat]];
        float half_ [[flat]];
    };
    constant float HALO = 3.4;         // 亮著的線照亮旁邊多寬的板子

    inline WireOut wireVertex(uint vid, Wire w, float z, float2 cs, constant Board &b) {
        float2 from = w.ends.xy, to = w.ends.zw, along = to - from;
        float span = max(length(along), 1e-4), pad = w.info.z + HALO;
        float2 dir = along / span, q = float2(vid & 1, vid >> 1) * 2 - 1, local = q * float2(span * 0.5 + pad, pad);
        float2 p = (from + to) * 0.5 + dir * local.x + float2(-dir.y, dir.x) * local.y;
        WireOut out;
        out.p = p;
        out.position = project(float3(rotate(p, cs), z), b);
        out.local = local; out.info = w.info; out.half_ = span * 0.5;
        return out;
    }
    vertex WireOut board_wire_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Board &b [[buffer(1)]]) {
        return wireVertex(vid, wires[iid], 0, float2(1, 0), b);
    }
    vertex WireOut board_etch_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Board &b [[buffer(1)]]) {
        return wireVertex(vid, wires[iid], 11.44 + b.lid.z + b.heart.w, b.lid.xy, b);
    }

    // 線寬不到一個像素時維持一個像素、改降低不透明度，鏡頭移動時才不會閃。
    inline float coverage(WireOut in, thread float &d) {
        float2 q = float2(max(abs(in.local.x) - in.half_, 0.0), in.local.y);
        d = length(q);
        float px = max(fwidth(in.local.y), 1e-3), wide = max(in.info.z, px * 0.55);
        return saturate((wide - d) / px + 0.5) * in.info.z / wide;
    }
    inline float arcAt(WireOut in) { return mix(in.info.x, in.info.y, saturate((in.local.x + in.half_) / (2 * in.half_))); }

    // 板子上的走線：銅線本身，加上這個頻段的光走到哪裡。
    fragment float4 board_wire(WireOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        float d, cover = coverage(in, d), arc = arcAt(in), across = in.local.y / in.info.z;
        float dark = 1 - 0.65 * b.state.z, halo = exp(-max(d - in.info.z, 0.0) / 1.15) * (1 - smoothstep(HALO - 1.2, HALO, d - in.info.z));
        float ring = shock(in.p, b);
        if (in.info.w < 0) {
            // 裝飾線埋在防焊漆底下，只有波前經過時才微微亮起。
            float seed = -in.info.w - 1, beat = pulse(arc, b, a).y * 0.14 + ring * 0.8;
            float3 metal = mix(b.deep.rgb * 3.4, b.metal.rgb * 0.07, step(0.70, seed)) * (0.8 + 0.5 * across);
            float3 light = mix(b.glow.rgb, b.warm.rgb, step(0.45, seed)) * beat;
            return float4((metal * dark + light) * cover + light * halo * (1 - cover) * 0.22, cover);
        }
        float4 band = bands[uint(in.info.w)];
        float behind = band.x - arc, lit = smoothstep(-1.5, 3.0, behind), head = lit * exp(-max(behind, 0.0) / 13.0);
        // 電流是一節節往外流的亮段；張力升高時倒著流回晶片。
        float flow = 0.5 + 0.5 * cos((arc - b.state.y) * TAU / SPACING), back = inflow(arc, in.info.w, b);
        // 離晶片越遠越亮，光走到哪裡一眼就看得出來。
        float far = 0.45 + 0.55 * saturate(1 - behind / 90) + 0.20 * saturate((arc - 60) / 200);
        float glow = (lit * (0.12 + 0.24 * band.y) * far * (1 - 0.40 * b.state.x * (1 - flow)) + head * (0.25 + 0.60 * band.y)) * (1 - 0.88 * b.state.z);
        float2 beat = pulse(arc, b, a) * (0.6 + 0.4 * lit);
        float3 metal = b.metal.rgb * (0.050 + 0.07 * (1 - across * across) + 0.08 * smoothstep(0.1, 0.9, across));
        float3 light = b.warm.rgb * (glow * 1.7 + beat.y * 0.9 + back * 0.4) + b.hot.rgb * (head * band.y * 0.7 * (1 - b.state.z) + beat.x * 2.4 + back * 0.6 + ring * 1.8);
        return float4((metal * dark + light) * cover + light * halo * (1 - cover) * 0.17, cover);
    }

    // 高頻的閃光：每一下在外半圈的蝕刻線上挑幾小點一起亮、先後熄滅，不和核心出發的光搶。
    inline float sparkle(float arc, float code, constant GPUAudio &a) {
        if (code < 0 || arc < 30) return 0;
        float sum = 0;
        for (int i = 0; i < 6; i++) if (a.snaps[i].y > 0) {
            float pick = hash31f(float3(floor(arc / 2.5), code, a.snaps[i].w * 57.3));
            sum += a.snaps[i].y * smoothstep(0.88, 0.96, pick) * exp(-max(a.snaps[i].x - fract(pick * 61) * 0.05, 0.0) / 0.065);
        }
        return sum * smoothstep(30.0, 36.0, arc);
    }
    // 蓋板上的蝕刻線：由裡面透出來的光。
    inline float3 etchLight(float arc, float code, constant Board &b, constant GPUAudio &a, const device float4 *bands) {
        float at = saturate((arc - 14) / 40), level = code >= 0 ? mix(bands[uint(code)].y, b.state.w, b.lid.w) : 0.35 * b.state.w;
        float idle = 0.19 * (1 - 0.45 * b.state.x) + 0.68 * level * level, back = inflow(arc, code, b);
        idle *= (0.40 + 0.60 * smoothstep(0.0, 0.6, at)) * (1 - 0.75 * b.state.z);
        float2 beat = pulse(arc, b, a);
        float3 spark = mix(b.glow.rgb, b.core.rgb, 0.3) * sparkle(arc, code, a) * b.view.y;
        return cool(at, b) * (idle + beat.y * 1.6 + 0.7 * b.die.w + back * 0.7) + spark * 3.0 + b.core.rgb * (beat.x * 2.6 + back * 0.7);
    }
    fragment float4 board_etch(WireOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        float d, cover = coverage(in, d), arc = arcAt(in);
        float3 light = etchLight(arc, in.info.w, b, a, bands);
        float halo = exp(-max(d - in.info.z, 0.0) / 0.8) * (1 - smoothstep(HALO - 1.4, HALO, d - in.info.z));
        return float4(light * (cover + halo * (1 - cover) * 0.10), cover * 0.9);
    }

    // MARK: 焊墊、導通孔與圓點
    struct Decal { float4 place; float4 look; float4 light; };
    struct DecalOut { float4 position [[position]]; float2 local; float2 p; float4 place [[flat]]; float4 look [[flat]]; float4 light [[flat]]; };
    inline DecalOut decalVertex(uint vid, Decal d, float z, float2 cs, constant Board &b) {
        float2 q = float2(vid & 1, vid >> 1) * 2 - 1;
        DecalOut out;
        out.local = q * (d.place.zw + 1.6);
        out.p = d.place.xy + rotate(out.local, float2(cos(d.look.x), sin(d.look.x)));
        out.position = project(float3(rotate(out.p, cs), z), b);
        out.place = d.place; out.look = d.look; out.light = d.light;
        return out;
    }
    vertex DecalOut board_pad_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Decal *pads [[buffer(0)]], constant Board &b [[buffer(1)]]) {
        return decalVertex(vid, pads[iid], 0, float2(1, 0), b);
    }
    vertex DecalOut board_dot_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Decal *pads [[buffer(0)]], constant Board &b [[buffer(1)]]) {
        return decalVertex(vid, pads[iid], 11.46 + b.lid.z + b.heart.w, b.lid.xy, b);
    }
    inline float padCover(DecalOut in, thread float &d) {
        d = sdBox(in.local, in.place.zw, in.look.y);
        return saturate(0.5 - d / max(length(float2(dfdx(d), dfdy(d))), 1e-3));
    }
    fragment float4 board_pad(DecalOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        float d, cover = padCover(in, d), dark = 1 - 0.65 * b.state.z;
        float3 v = normalize(eye(b) - float3(in.p, 0));
        // 焊錫微微鼓起，邊緣勾出一圈反光。
        float2 lean = in.local / max(in.place.zw, 0.1);
        float3 n = normalize(float3(rotate(lean * smoothstep(1.2, 0.0, -d) * 0.8, float2(cos(in.look.x), sin(in.look.x))), 1));
        float3 c = b.metal.rgb * (0.05 + studio(reflect(-v, n), b) * 0.62) * dark;
        float lit = 0, hole = 0;
        if (in.light.y >= 0) { float4 band = bands[uint(in.light.y)]; lit = smoothstep(-2.0, 2.0, band.x - in.light.x) * (0.3 + band.y) * (1 - 0.88 * b.state.z); }
        float beat = dot(pulse(in.light.x, b, a), float2(0.8, 0.5)) * (in.light.y >= 0 ? 1.0 : 0.12), ring = shock(in.p, b);
        if (in.look.z > 0) hole = saturate(0.5 + (in.look.z - length(in.local)) / max(fwidth(in.local.y), 1e-3));
        float3 light = b.warm.rgb * (lit * 1.3 + beat * 0.8) + b.hot.rgb * (lit * 0.6 + beat * 1.3 + ring * 1.3);
        c = mix(c, float3(0.0015), hole) + light * mix(1.0, 1.5, hole);
        return float4(c, 1) * cover;
    }
    fragment float4 board_dot(DecalOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        float r = length(in.local), px = max(fwidth(r), 1e-3), wide = max(in.place.z, px * 0.75);
        float cover = saturate((wide - r) / px + 0.5) * min(1.0, in.place.z * in.place.z / (wide * wide));
        float code = in.light.y >= 0 ? in.light.y : -1 - in.light.z;
        float3 light = etchLight(in.light.x, code, b, a, bands) * 1.35;
        float halo = exp(-max(r - wide, 0.0) / 0.6) * (1 - smoothstep(0.6, 1.6, r - in.place.z)) * 0.16;
        return float4(light * (cover + halo * (1 - cover)), cover * 0.9);
    }
    """
}
