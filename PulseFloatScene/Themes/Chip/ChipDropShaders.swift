/// 爆點與張力的 MSL：分區斷電與上電、整顆晶片重新繞線、最後的確認波。
/// 只有張力或爆點進行時才換用這一組 pipeline（`stages`）。
enum ChipDropShaders {
    static let source = """
    // MARK: 爆點的時間表（秒）
    constant float dropRip = 0.13;     // 舊的繞線由根節點往外拆完
    constant float dropGrow = 0.15;    // 第一批線從起點長出來
    constant float dropClosed = 1.30;  // 最長的一條接通

    // 斷電的先後：電源分區就是葉節點負責的方格，離根節點越遠越早關；pad 最先。
    inline float domainOrder(float2 p) {
        if (abs(p.x) > 74 || abs(p.y) > 28) return 0.10 * hash21(floor(p / 5) + 3.7);
        float2 leaf = leafCentre(clamp(p, float2(-63.9, -31.9), float2(63.9, 31.9)));
        float reach = saturate((length(leaf / float2(60, 34)) - 0.27) / 0.90);
        return 0.80 - 0.66 * reach + 0.07 * (hash21(leaf) - 0.5);
    }
    // 1 供電、0 斷電。爆點時葉節點收到時脈才開電源，電力由每個方格的中央往外鋪。
    inline float domainPower(float2 p, constant Chip &c) {
        float order = domainOrder(p), before = 1 - smoothstep(order, order + 0.13, c.gate.x);
        if (c.surge.y <= 0) return before;
        float2 leaf = leafCentre(clamp(p, float2(-63.9, -31.9), float2(63.9, 31.9)));
        float front = 13 * (c.surge.x - c.pulse.y) / 0.20;
        return mix(before, 1.0, c.surge.x < c.pulse.y ? 0.0 : smoothstep(-2.0, 2.0, front - length(p - leaf)));
    }
    // 關掉之前最後亮一下。
    inline float lastBreath(float2 p, constant Chip &c) {
        if (c.surge.y > 0) return 0;
        float x = (c.gate.x - domainOrder(p)) / 0.05;
        return exp(-x * x) * saturate(c.gate.x * 12);
    }

    // 根節點往外的波前走到哪裡（橢圓，配合晶粒的長寬比）。
    inline float dieRadius(float2 p) { return length(p * float2(1, 1.5)); }
    // 確認波：最後一條線接通後掃過整顆晶片。種子決定由中央往外、由左往右或由右往左。
    inline float confirmWave(float2 p, constant Chip &c, float width) {
        float t = (c.surge.x - dropClosed) / 0.55;
        if (t <= 0 || t >= 1) return 0;
        float mode = floor(c.surge.z * 2.999);
        float at = mode < 0.5 ? 1.85 * dieRadius(p) : (mode < 1.5 ? p.x : -p.x) + 80 + 0.25 * p.y;
        float x = t * 200 - at;
        // 前緣銳利、後面拖著一段餘光。
        return (x > 0 ? exp(-x / (width * 2.2)) : exp(-x * x / 4.0)) * (1 - t * t * t);
    }

    // 一條線的生長：x 起點離開的時間、y 接通的時間。net 的整數部分是總長，小數部分是起點的 x 位置。
    inline float2 growSpan(float net, constant Chip &c) {
        float total = floor(net), from = fract(net), mode = floor(c.surge.z * 2.999);
        float wait = mode < 0.5 ? abs(from - 0.5) * 2 : mode < 1.5 ? from : 1 - from;
        float longest = c.pulse.w, begin = dropGrow + 0.24 * wait + 0.05 * hash11(net * 7.31 + c.surge.z * 53);
        float room = dropClosed - dropGrow - 0.29;
        return float2(begin, begin + 0.26 + (room - 0.26) * pow(saturate(total / longest), 0.62));
    }
    // 前緣目前走到的弧長；還沒開始時是負值，接通後比總長大。
    inline float growHead(float net, float2 span, constant Chip &c) {
        float k = (c.surge.x - span.x) / (span.y - span.x);
        return k <= 0 ? -1 : k >= 1 ? 1e6 : floor(net) * k * (0.72 + 0.28 * k);
    }
    // 拆線的波前：由根節點往外，碰到的線碎成小段消失。x 這一點還在不在、y 波前的亮度。
    inline float2 ripUp(float2 p, float s, constant Chip &c) {
        float front = 10 + 112 * c.surge.x / dropRip, ahead = dieRadius(p) - front;
        return float2(step(-14 * hash11(floor(s * 1.5) + 7.0), ahead), exp(-pow(ahead / 13.0, 2)));
    }
    // 爆點時一條訊號線在弧長 s 的這一點看不看得見。
    inline float grownPresence(float2 p, float s, float head, constant Chip &c) {
        return max(step(s, head), c.surge.x < dropRip ? ripUp(p, s, c).x : 0.0);
    }
    // 走線的光：前緣是一小段亮點，剛走過的地方慢慢冷卻，接通的那一刻整條亮一下。x 亮度、y 前緣（偏白）。
    inline float2 grownLight(float s, float net, float2 span, float head, constant Chip &c) {
        float t = c.surge.x;
        if (t < span.x) return 0;
        float total = floor(net), done = max(0.0, t - span.y);
        float behind = head > 1e5 ? total - s + done * 60 : head - s;
        float tip = exp(-behind / 2.0), trail = exp(-behind / 11.0);
        float closed = head > 1e5 ? exp(-done / 0.10) : 0;
        return float2(1.7 * tip + 0.50 * trail + 0.65 * closed + 0.10 * exp(-done / 0.22), saturate(1.2 * tip + 0.45 * closed));
    }
    """

    /// 接在金屬線與方塊之後：把上面的結果套在平常的表面上。
    static let surfaces = """
    // MARK: 張力與爆點的表面
    inline Surface poweredBlock(BlockOut in, constant Chip &c, constant GPUAudio &a, const device float *bands, texture2d<float> die) {
        Surface s = blockSurface(in, c, a, bands, die);
        float2 p = in.p.xy;
        float power = domainPower(p, c), kind = in.state.y;
        // 保持電壓：斷電的分區仍留一點熱圖，音樂還看得見。
        s.color *= mix(0.46, 1.0, power);
        s.light *= mix(0.30, 1.0, power) + 0.6 * lastBreath(p, c);
        float3 white = c.clock.rgb;
        if (kind < 1.5 && in.state.x > 1.5) {
            // 時脈停住時只剩根節點的一盞燈，跟著音量呼吸。
            float lamp = c.gate.x * (c.surge.y > 0 ? exp(-c.surge.x / 0.1) : 1.0);
            s.light += white * exp(-dot(p, p) / 46.0) * lamp * (0.16 + 0.20 * a.tone.x);
        }
        if (c.surge.y > 0) {
            float t = c.surge.x, power_ = c.surge.w;
            // 主角是正在長的線：葉節點的光池收斂一些。
            s.light *= 1 - 0.55 * smoothstep(0.20, 0.30, t) * (1 - smoothstep(1.0, 1.8, t));
            float3 hue = palette3(a.color, saturate((p.x + 58) / 116));
            float wave = confirmWave(p, c, kind > 1.5 ? 9.0 : 7.0);
            if (kind > 1.5) {
                // IO 的線由 pad 出發：出發時那一顆亮一下。
                float wait = floor(c.surge.z * 2.999) < 0.5 ? abs(p.x) / 80 : floor(c.surge.z * 2.999) < 1.5 ? p.x / 160 + 0.5 : 0.5 - p.x / 160;
                float since = t - dropGrow - 0.24 * wait;
                s.light += mix(hue, white, 0.45) * power_ * ((since > 0 ? exp(-since / 0.20) : 0.0) * 0.9 + wave * 1.1) * (in.state.x < 1.5 ? 0.35 : 1.0);
            } else if (in.state.x > 1.5) {
                float detail = die.sample(dieSampler, float2(p.x / 160 + 0.5, p.y / 66 + 0.5)).r;
                float2 leaf = leafCentre(clamp(p, float2(-63.9, -31.9), float2(63.9, 31.9)));
                float inrush = t < c.pulse.y ? 0.0 : exp(-pow((13 * (t - c.pulse.y) / 0.20 - length(p - leaf)) / 3.0, 2)) * exp(-(t - c.pulse.y) / 0.16);
                s.light += (mix(hue, white, 0.5) * inrush * (0.10 + 0.9 * detail) + mix(hue, white, 0.35) * wave * (0.12 + 1.3 * detail)) * power_;
            }
        }
        return s;
    }

    inline Surface poweredWire(WireOut in, constant Chip &c, constant GPUAudio &a, const device float *bands) {
        Surface s = wireSurface(in, c, a, bands);
        float2 p = in.p.xy;
        float kind = in.info.x, power = domainPower(p, c);
        float at = saturate((in.local.x + in.size.x) / max(2 * in.size.x, 1e-3)), arc = mix(in.arc.x, in.arc.y, at);
        float3 white = c.clock.rgb;
        if (kind > 0.5 && kind < 1.5 || kind > 3.5) {
            bool surging = c.surge.y > 0;
            // 時脈閘控：張力越高，脈衝越走不遠。
            float calm = surging ? 0.0 : c.gate.x;
            s.color *= mix(0.46, 1.0, surging ? saturate((c.surge.x * c.pulse.x / c.pulse.y - arc) / 6) : power);
            s.light *= mix(1.0, exp(-arc / 9.0), saturate(calm * 1.6));
            s.light += white * calm * exp(-arc / 5.0) * (0.22 + 0.34 * a.tone.x);
            if (surging) {
                // 上電：光由根節點走到葉節點後整棵樹亮著，等線都接通才暗下來。
                float t = c.surge.x + 0.012, k = saturate(t / c.pulse.y), head = c.pulse.x * (1 - pow(1 - k, 1.45));
                float lit = smoothstep(-0.5, 1.5, head - arc) * (0.34 + 0.75 * exp(-max(0.0, t - c.pulse.y) / 0.16)) * (1 - smoothstep(0.75, 1.45, t));
                s.light += white * (lit * (1 - 0.3 * abs(in.local.y / max(in.size.y, 1e-3))) + 0.9 * confirmWave(p, c, 6)) * c.surge.w;
            }
            return s;
        }
        s.color *= mix(0.40, 1.0, power);
        s.light *= mix(0.35, 1.0, power);
        if (c.surge.y <= 0) return s;
        if (in.state.w < 1e5) s.alpha *= grownPresence(p, arc, in.state.w, c);
        float t = c.surge.x, wave = confirmWave(p, c, 5.0);
        float3 hue = palette3(a.color, saturate((p.x + 58) / 116));
        if (kind > 1.5 && kind < 2.5) {
            // 電源條先有電。
            float on = t < c.pulse.y ? 0.0 : exp(-(t - c.pulse.y) / 0.22);
            s.light += mix(hue, white, 0.2) * (0.26 * on + 0.45 * wave) * c.surge.w;
            return s;
        }
        if (t < dropRip) s.light += mix(hue, white, 0.45) * ripUp(p, arc, c).y * 0.95 * c.surge.w;
        float2 lit = grownLight(arc, in.info.w, growSpan(in.info.w, c), in.state.w, c);
        s.light += (mix(hue, white, 0.12 + 0.75 * lit.y) * lit.x + mix(hue, white, 0.70) * wave * 1.5) * c.surge.w;
        return s;
    }

    inline Surface poweredVia(ViaOut in, constant Chip &c, constant GPUAudio &a) {
        Surface s = viaSurface(in, c);
        bool clock = in.info.w > 0.5;
        s.color *= mix(0.44, 1.0, domainPower(in.at, c));
        if (clock) {
            s.light *= mix(1.0, exp(-in.info.y / 9.0), saturate((c.surge.y > 0 ? 0.0 : c.gate.x) * 1.6));
            return s;
        }
        if (c.surge.y <= 0) return s;
        // 換層：前緣經過 via 時閃一下。
        float2 lit = grownLight(in.info.y, -in.info.w, growSpan(-in.info.w, c), in.state.w, c);
        float3 hue = palette3(a.color, saturate((in.at.x + 58) / 116));
        s.light += mix(hue, c.clock.rgb, 0.65) * (lit.x * 1.25 + 0.6 * confirmWave(in.at, c, 5.0)) * c.surge.w;
        return s;
    }
    """

    /// 張力與爆點專用的一組 pipeline；平常用原本那一組，畫面與成本都不變。
    static let stages = """
    vertex WireOut chip_drop_wire_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                         constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return wireVertex(vid, wires[iid], c, a, states, false, true); }
    vertex WireOut chip_drop_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wire *wires [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                           constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return wireVertex(vid, wires[iid], c, a, states, true, true); }
    vertex ViaOut chip_drop_via_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Via *vias [[buffer(0)]], constant Chip &c [[buffer(1)]],
                                       constant GPUAudio &a [[buffer(2)]], const device float4 *states [[buffer(5)]]) { return viaVertex(vid, vias[iid], c, a, states, true); }

    fragment float4 chip_drop_block_fragment(BlockOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                             const device float *bands [[buffer(3)]], texture2d<float> die [[texture(0)]]) {
        return visible(poweredBlock(in, c, a, bands, die));
    }
    fragment float4 chip_drop_block_glow(BlockOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                         const device float *bands [[buffer(3)]], texture2d<float> die [[texture(0)]]) {
        float4 light = luminous(poweredBlock(in, c, a, bands, die));
        return in.state.y > 1.5 ? light : light * float4(float3(0.42), 1);
    }
    fragment float4 chip_drop_wire_fragment(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                            const device float *bands [[buffer(3)]]) { return visible(poweredWire(in, c, a, bands)); }
    fragment float4 chip_drop_wire_glow(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                        const device float *bands [[buffer(3)]]) { return luminous(poweredWire(in, c, a, bands)); }
    fragment float4 chip_drop_shadow_fragment(WireOut in [[stage_in]], constant Chip &c [[buffer(1)]]) {
        float4 shade = shadowColor(in, c);
        if (c.surge.y <= 0 || in.state.w > 1e5) return shade;
        float at = saturate((in.local.x + in.size.x) / max(2 * in.size.x, 1e-3));
        return shade * grownPresence(in.p.xy, mix(in.arc.x, in.arc.y, at), in.state.w, c);
    }
    fragment float4 chip_drop_via_fragment(ViaOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]]) { return visible(poweredVia(in, c, a)); }
    fragment float4 chip_drop_via_glow(ViaOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]]) { return luminous(poweredVia(in, c, a)); }
    """
}
