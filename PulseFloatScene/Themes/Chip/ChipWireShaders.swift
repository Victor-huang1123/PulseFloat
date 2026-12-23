/// 金屬線（訊號、電源條、時脈樹）與 via 的 MSL，接在 `ChipShaders` 的共用函式後面。
enum ChipWireShaders {
    static let source = """
    // MARK: 金屬線
    struct Wire { float4 ends; float4 shape; float4 info; }; // shape：層、半寬、起點與終點的弧長；info：種類（0 訊號、1 時脈、2 電源條、3 via 墊片、4 時脈分支點）、種子、狀態、總長與起點（見 growSpan）
    struct WireOut {
        float4 position [[position]];
        float3 p;
        float2 local;             // 沿線、橫向（以線段中心為原點）
        float4 size [[flat]];     // 半長、半寬、離焦造成的模糊（單位）、層
        float4 info [[flat]];
        float4 arc [[flat]];      // 起點與終點的弧長、葉節點與根節點的閃光
        float4 state [[flat]];    // 可見下限、溶解程度、閃光、爆點時長到哪裡
        float2 axis [[flat]];
        float flash [[flat]];
    };
    // shadow 為 true 時畫的是壓在下一層上的接觸陰影：同一條線放低、加寬、放軟。
    inline WireOut wireVertex(uint vid, const device Wire &w, constant Chip &c, constant GPUAudio &a, const device float4 *states, bool shadow, bool surging) {
        WireOut out;
        float2 from = w.ends.xy, to = w.ends.zw, along = to - from;
        float span = length(along);
        float2 dir = span > 1e-4 ? along / span : float2(1, 0), side = float2(-dir.y, dir.x);
        float layer = w.shape.x, z = height(c, layer), hw = w.shape.y;
        float4 state = states[uint(w.info.z)];
        hw *= 1 + 0.75 * min(1.0, state.z);    // 剛接通的線短暫變粗；兩側間距仍大於半軌
        if (surging) state.w = 1e6;
        if (surging && c.surge.y > 0 && (w.info.x < 0.5 || (w.info.x > 2.5 && w.info.x < 3.5))) {
            float2 grow = growSpan(w.info.w, c);
            state.w = growHead(w.info.w, grow, c);
            if (!shadow && c.surge.x > grow.x) hw *= 1 + 0.55 * exp(-max(0.0, c.surge.x - grow.y) / 0.20);
        }
        float2 mid = (from + to) * 0.5;
        float ext = w.info.x > 2.5 ? 0 : hw;   // 線端超出轉角半個線寬，剛好蓋住 via
        float drop = layer > 3.5 ? 2.6 : 0.95;
        if (shadow) { z = max(z - drop, 0.25); mid += float2(0.18, 0.26) * drop; }
        float4 centre = project(float3(mid, z), c);
        float unit = 1 / pixelsPerUnit(centre.w, c, a), blur = blurPixels(centre.w, c) * unit;
        float soft = shadow ? (layer > 3.5 ? 1.5 : 0.62) : 0;
        float pad = soft + (2.0 * unit + blur) / max(c.up.w > 0 ? length(float2(c.up.x, c.up.y)) : 1.0, 0.35);
        float2 q = float2(vid & 1, vid >> 1) * 2 - 1;
        float2 local = q * float2(span * 0.5 + ext + pad, hw + pad);
        out.p = float3(mid + dir * local.x + side * local.y, z);
        out.position = project(out.p, c);
        if (state.y >= 1) out.position = float4(-2, -2, 0, 1);
        out.local = local;
        out.size = float4(span * 0.5 + ext, hw, shadow ? soft : blur, layer);
        out.info = w.info;
        out.state = state;
        out.axis = dir;
        float2 flash = clockFlash(c, a);
        out.arc = float4(w.shape.z, w.shape.w, flash);
        out.flash = w.info.x > 3.5 ? (w.shape.z >= c.pulse.x - 0.5 ? flash.x : w.shape.z < 0.5 ? flash.y : 0) : 0;
        return out;
    }
    vertex WireOut chip_wire_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                    constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return wireVertex(vid, wires[iid], c, a, states, false, false); }
    vertex WireOut chip_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                      constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return wireVertex(vid, wires[iid], c, a, states, true, false); }

    // 解析式的覆蓋率：線寬不到一個像素時保持一個像素寬、改降低不透明度，鏡頭移動時不會閃爍。
    inline float coverage(float2 local, float2 half_, float blur) {
        float2 px = float2(fwidth(local.x), fwidth(local.y)) + blur;
        float2 wide = max(half_, px * 0.5);
        float2 c = saturate((wide - abs(local)) / px + 0.5);
        return c.x * c.y * min(1.0, half_.y / wide.y) * min(1.0, half_.x / wide.x);
    }
    // 被拆掉的線由每一小段各自消失，新的線由終點往起點長回來。
    inline float presence(float s, float4 state) {
        float gone = state.y > 0 ? step(hash11(floor(s * 1.5) + 3.0), state.y * 1.02) : 0;
        return step(state.x, s + 0.01) * (1 - gone);
    }

    inline Surface wireSurface(WireOut in, constant Chip &c, constant GPUAudio &a, const device float *bands) {
        Surface s;
        float layer = in.size.w, kind = in.info.x;
        float at = saturate((in.local.x + in.size.x) / max(2 * in.size.x, 1e-3)), arc = mix(in.arc.x, in.arc.y, at);
        s.alpha = coverage(in.local, in.size.xy, in.size.z) * presence(arc, in.state);
        float across = in.local.y / max(in.size.y, 1e-3) * (abs(in.axis.x) > 0.5 ? 1 : -1); // 正值是朝光源的反側
        float sheen = exp(-pow((in.p.x * 0.55 + in.p.y * 0.8 + 16) / 34, 2.0));
        float bevel = 0.92 - 0.24 * smoothstep(-0.2, 1.0, across) + 0.22 * smoothstep(0.35, 0.95, -across);
        s.light = 0;
        if (kind > 1.5 && kind < 2.5) {
            // 電源條：寬、暗，中間開槽。
            float slot = smoothstep(0.30, 0.12, abs(across)) * step(0.35, fract(arc * 0.25));
            s.color = c.metal[1].rgb * (0.30 + 0.16 * sheen) * ambient(c) * bevel * (1 - 0.35 * slot);
            return s;
        }
        if (kind > 0.5 && kind < 1.5 || kind > 3.5) {
            bool tap = kind > 3.5;
            float e = clockPulse(arc, c, a);
            s.color = mix(c.metal[3].rgb, c.clock.rgb, 0.30) * (0.52 + 0.40 * sheen) * bevel * ambient(c);
            if (tap) {
                float ring = smoothstep(0.55, 0.75, max(abs(in.local.x) / in.size.x, abs(across)));
                s.color *= 0.55 + 0.6 * ring;
                e = max(e * 0.8, in.flash * 1.25);
            }
            float core = 1 - 0.30 * across * across;
            s.light = c.clock.rgb * e * core * 1.35 * (0.35 + 0.65 * c.pulse.z);
            return s;
        }
        float3 metal = c.metal[clamp(int(layer + 0.5), 0, 3)].rgb;
        float lift = 0.32 + 0.06 * layer;
        s.color = metal * (lift + 0.30 * sheen) * bevel * ambient(c) * (kind > 2.5 ? 1.18 : 1.0);
        // 訊號光點：每條線有自己的節奏，出現的機率跟著所在頻段的能量。
        float level = band(bands, in.p.x);
        float3 hue = palette3(a.color, saturate((in.p.x + 58) / 116));
        // 底下亮起的元件也照亮上方的金屬，越低的層越亮。
        s.color += hue * heat(in.p.xy, level, 0.5) * bevel * (0.21 - 0.03 * layer) * (0.4 + 0.6 * level);
        if (c.look.x > 0.5) {
            // 高畫質：時脈樹的光也落在底下的金屬上。
            float2 off = in.p.xy - leafCentre(in.p.xy);
            float fall = in.arc.z * exp(-dot(off, off) / 20.0) + in.arc.w * exp(-dot(in.p.xy, in.p.xy) / 70.0);
            s.color += metal * c.clock.rgb * fall * bevel * (0.45 + 0.12 * layer) * c.pulse.z;
        }
        float gap = 15, travel = arc - c.look.y * (0.75 + 0.5 * in.info.y) + in.info.y * 97;
        float slot = floor(travel / gap), ahead = (1 - fract(travel / gap)) * gap;
        float odds = hash21(float2(slot, in.info.y * 317));
        float on = smoothstep(odds - 0.04, odds + 0.10, level * 0.55 * c.look.z) * saturate(level * c.look.z * 24);
        float spark = on * exp(-ahead / 2.6) * smoothstep(0.0, 0.35, ahead);
        s.light = mix(hue, c.clock.rgb, 0.25) * spark * 1.5 * step(kind, 0.5);
        // 重繞：剛接通的線整條亮，生長中的前緣最亮。
        if (in.info.z > 0.5) {
            float tip = in.state.x > 0 ? exp(-max(0.0, arc - in.state.x) / 3.5) : 0;
            s.light += mix(c.accent.rgb, c.clock.rgb, 0.35) * (in.state.z * 1.15 + tip);
        }
        return s;
    }
    fragment float4 chip_wire_fragment(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float *bands [[buffer(3)]]) {
        return visible(wireSurface(in, c, a, bands));
    }
    fragment float4 chip_wire_glow(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float *bands [[buffer(3)]]) {
        return luminous(wireSurface(in, c, a, bands));
    }
    inline float4 shadowColor(WireOut in, constant Chip &c) {
        float at = saturate((in.local.x + in.size.x) / max(2 * in.size.x, 1e-3)), arc = mix(in.arc.x, in.arc.y, at);
        float2 q = (abs(in.local) - in.size.xy) / in.size.z;
        float2 fall = 1 - smoothstep(-0.9, 1.0, q);
        float strength = in.size.w > 3.5 ? 0.50 : in.info.x > 1.5 && in.info.x < 2.5 ? 0.35 : 0.42;
        return float4(c.deep.rgb * 0.35, 1) * fall.x * fall.y * strength * presence(arc, in.state);
    }
    fragment float4 chip_shadow_fragment(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]]) { return shadowColor(in, c); }

    // MARK: via：兩層之間的金屬柱
    struct Via { float4 at; float4 info; }; // at：x、y、下層、上層索引；info：半寬、弧長、狀態、種類（1 時脈；訊號線是負的總長與起點）
    struct ViaOut { float4 position [[position]]; float across; float up; float4 info [[flat]]; float4 state [[flat]]; float half_ [[flat]]; float2 at [[flat]]; float flash [[flat]]; };
    inline ViaOut viaVertex(uint vid, const device Via &v, constant Chip &c, constant GPUAudio &a, const device float4 *states, bool surging) {
        float top = float(vid >> 1), side = float(vid & 1) * 2 - 1;
        float4 state = states[uint(v.info.z)];
        float z = height(c, top > 0.5 ? v.at.w : v.at.z);
        float4 p = project(float3(v.at.xy, z), c);
        float unit = 1 / pixelsPerUnit(p.w, c, a), reach = v.info.x + 1.5 * unit;
        p.x += side * reach * c.right.w;
        ViaOut out;
        if (surging) state.w = 1e6;
        if (surging && c.surge.y > 0 && v.info.w < 0.5) {
            state.w = growHead(-v.info.w, growSpan(-v.info.w, c), c);
            if (grownPresence(v.at.xy, v.info.y, state.w, c) < 0.5) state.y = 1;
        }
        out.position = state.y >= 1 || state.x > v.info.y ? float4(-2, -2, 0, 1) : p;
        out.across = side * reach; out.up = z / height(c, 5); out.info = v.info; out.state = state; out.half_ = v.info.x; out.at = v.at.xy;
        out.flash = clockPulse(v.info.y, c, a) * 0.8 + (v.info.w > 0.5 && v.info.y >= c.pulse.x - 0.5 ? clockFlash(c, a).x : 0);
        return out;
    }
    inline Surface viaSurface(ViaOut in, constant Chip &c) {
        Surface s;
        float px = fwidth(in.across), wide = max(in.half_, px * 0.5);
        s.alpha = saturate((wide - abs(in.across)) / px + 0.5) * min(1.0, in.half_ / wide);
        float round_ = in.across / in.half_, shade = ambient(c) * (0.24 + 0.30 * in.up) * (1.0 - 0.45 * smoothstep(-0.4, 1.0, round_));
        bool clock = in.info.w > 0.5;
        s.color = (clock ? mix(c.metal[3].rgb, c.clock.rgb, 0.25) : c.metal[2].rgb) * shade;
        s.light = clock ? c.clock.rgb * in.flash * 0.75 * c.pulse.z : c.accent.rgb * in.state.z * 0.8;
        return s;
    }
    vertex ViaOut chip_via_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Via *vias [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                  constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return viaVertex(vid, vias[iid], c, a, states, false); }
    fragment float4 chip_via_fragment(ViaOut in [[stage_in]], constant Chip &c [[buffer(1)]]) { return visible(viaSurface(in, c)); }
    fragment float4 chip_via_glow(ViaOut in [[stage_in]], constant Chip &c [[buffer(1)]]) { return luminous(viaSurface(in, c)); }
    """
}
