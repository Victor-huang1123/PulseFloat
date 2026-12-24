/// 脈動晶片裡有厚度的東西：蓋板與核心、底座、晶粒、接腳、小零件。接在 `BoardWireShaders` 後面。
enum BoardSolidShaders {
    static let source = bodies + surfaces + pins + threads

    private static let bodies = """
    // MARK: 有倒角、圓角的方塊（頂點由編號算出，不用網格）
    struct Solid { float4 place; float4 shape; float4 look; };
    struct SolidOut {
        float4 position [[position]];
        float3 p, normal;
        float2 local;                  // 轉動前、以方塊中心為原點的位置
        float depth;                   // 比頂面低多少
        float4 look [[flat]];
        float4 shape [[flat]];
        float2 turn [[flat]];
        int zone [[flat]];             // 0 側面、1 倒角、2 頂面
    };
    // 240 個頂點：側面 16 格、倒角 16 格、頂面 16 個三角形。
    vertex SolidOut board_solid_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Solid *solids [[buffer(0)]],
                                       constant Board &b [[buffer(1)]], const device float4 *bands [[buffer(3)]]) {
        Solid s = solids[iid];
        int layer = int(s.place.w + 0.5), kind = int(s.look.z + 0.5);
        float low = s.shape.z, high = s.shape.w;
        if (kind == 3) high += 7.5 * b.die.w * bands[uint(s.look.w)].y;
        uint point, ring, c = vid % 6;
        bool cap = vid >= 192, centre = false;
        if (cap) { uint k = (vid - 192) % 3; point = (vid - 192) / 3 + (k == 2 ? 1 : 0); ring = 3; centre = k == 0; }
        else { point = (vid % 96) / 6 + ((c == 1 || c > 3) ? 1 : 0); ring = vid / 96 + ((c == 2 || c == 3 || c == 5) ? 1 : 0); }
        point %= 16;
        uint corner = point / 4;
        float angle = (float(corner) + float(point % 4) / 3) * PI * 0.5, bevel = s.look.y, round_ = max(s.look.x, bevel);
        float2 dir = float2(cos(angle), sin(angle)), sign_ = float2(corner == 0 || corner == 3 ? 1 : -1, corner < 2 ? 1 : -1);
        float2 q = sign_ * (s.shape.xy - round_) + dir * (round_ - (ring >= 2 ? bevel : 0));
        float z = ring == 0 ? low : ring == 1 ? high - bevel : high;
        if (centre) q = 0;
        // 倒角的法線由側面轉到頂面，輪廓光才是細細一條、不是一整片。
        float3 n = cap ? float3(0, 0, 1) : vid < 96 ? float3(dir, 0) : ring == 1 ? float3(dir * 0.92, 0.39) : float3(dir * 0.30, 0.95);
        float2 own = float2(cos(s.place.z), sin(s.place.z)), group = layer == 3 ? b.lid.xy : layer == 2 ? b.die.xy : float2(1, 0);
        SolidOut out;
        float2 flat_ = rotate(s.place.xy + rotate(q, own), group);
        out.depth = high - z;
        z += layer == 3 ? b.lid.z + b.heart.w : layer == 2 ? b.die.z : layer == 1 ? b.heart.w * smoothstep(1.4, 6.0, z) : 0.0;
        out.p = float3(flat_, z);
        out.normal = float3(rotate(rotate(n.xy, own), group), n.z);
        out.position = project(out.p, b);
        out.local = q; out.look = s.look; out.shape = float4(s.shape.xy, low, high);
        out.turn = group; out.zone = cap ? 2 : vid < 96 ? 0 : 1;
        return out;
    }

    // 側面映著板子上亮著的走線：左右角是最低與最高的頻段，越靠上下角越接近中間。
    inline float3 boardBelow(float3 p, constant Board &b, const device float4 *bands) {
        float pin = clamp((abs(p.y) * 1.41421 - 11.5) / 5, 0.0, 15.0), front = p.y > 0 ? 0 : 1;
        float level = bands[uint(p.x < 0 ? 2 * floor(pin) + front : 62 - 2 * floor(pin) + front)].y;
        return b.warm.rgb * (0.05 + 0.75 * level) * (0.6 + 0.4 * smoothstep(0.5, 0.2, abs(fract(pin) - 0.5))) * (1 - 0.7 * b.state.z);
    }
    """

    private static let surfaces = """
    // MARK: 核心：蓋板中央的玻璃窗，底下是一格格的運算單元，心跳時亮的範圍往外脹。
    inline float3 coreLight(float2 q, float px, constant Board &b, constant GPUAudio &a) {
        const float R = 13.6;
        float d = sdBox(q, float2(R), 3.4), inside = saturate(0.5 - d / px);
        float frame = saturate((0.42 - abs(d - 1.5)) / px + 0.5);
        float r = length(q) / R, swell = b.heart.x;
        float2 g = (q + R) / (2 * R) * 7, f = abs(fract(g) - 0.5), id = floor(g);
        float cell = smoothstep(0.46, 0.36, max(f.x, f.y)), own = hash21(id + 3.1);
        float wide = 0.34 + 0.34 * swell + 0.12 * b.state.w, hot = exp(-r * r / (wide * wide));
        float spread = exp(-r * r / (wide * wide * 5.0));
        float lively = 0.62 + 0.38 * sin((own + b.state.y / SPACING) * TAU) * b.state.x;
        float3 c = mix(b.rim.rgb, b.glow.rgb, saturate(spread * 1.3)) * spread * (0.10 + 0.90 * cell) * lively * (0.9 + 1.6 * swell + 0.9 * b.state.w);
        c += mix(b.core.rgb, float3(1), b.heart.y) * hot * (1.5 + 3.4 * swell + 1.3 * b.state.w + 2.4 * b.heart.y);
        float3 rimLight = b.glow.rgb * frame * (0.45 + 1.8 * swell + 0.6 * b.state.w);
        // 光從窗子漫到周圍的蓋板上。
        float3 spill = b.glow.rgb * exp(-max(d, 0.0) / 5.0) * (0.05 + 0.22 * swell + 0.10 * b.state.w) * (1 - inside);
        return c * inside + rimLight + spill;
    }

    inline float3 lidTop(float2 p, float3 v, constant Board &b, constant GPUAudio &a) {
        float2 q = square(p), side = abs(q);
        float m = max(side.x, side.y), px = max(max(fwidth(q.x), fwidth(q.y)), 1e-3);
        // 四個邊的紋理相同，轉 90 度看起來一樣。
        float2 t = side.x > side.y ? float2(side.x, q.y * sign(q.x)) : float2(side.y, -q.x * sign(q.y));
        float grain = fbm(t * 0.16, 3), fine = hash21(floor(t * 3.0)) - 0.5;
        float3 c = b.deep.rgb * (0.70 + 0.55 * grain + 0.10 * fine * b.view.y);
        float3 n = normalize(float3((grain - 0.45) * 0.06, 0, 1)), r = reflect(-v, n);
        // 柔光箱的倒影只落在後半面，亮面才有深淺。
        c += studio(r, b) * (0.040 + 0.6 * pow(1 - saturate(v.z), 5.0)) * (0.10 + 1.5 * smoothstep(-30.0, 75.0, p.y - 0.45 * p.x));
        // 外圈的細框。
        float border = saturate((0.20 - abs(m - 47.0 + 0.3)) / px + 0.5) * 0.7;
        c += b.rim.rgb * border * (0.10 + 0.25 * b.state.w + 0.8 * pulse(56, b, a).y);
        return c + coreLight(q, px, b, a);
    }

    fragment float4 board_solid(SolidOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        int kind = int(in.look.z + 0.5);
        float3 n = normalize(in.normal), v = normalize(eye(b) - in.p), r = reflect(-v, n);
        float facing = saturate(dot(n, v)), fresnel = 0.04 + 0.96 * pow(1 - facing, 5.0), depth = in.depth, dark = 1 - 0.55 * b.state.z;
        bool top = in.zone == 2, slope = in.zone == 1;
        float3 c = 0;
        if (kind == 0) {
            float glass = 1 - 0.55 * b.die.w;
            if (top) return float4(lidTop(rotate(in.p.xy, float2(in.turn.x, -in.turn.y)), v, b, a) * float3(mix(glass, 1.0, 0.4)), glass);
            // 倒角勾出輪廓光；側面暗、映著板子上的銅光。
            float2 lay = square(in.p.xy);
            float beam = 0.25 + 0.75 * exp(-pow((min(lay.x, lay.y) == lay.x ? lay.y - 14 : lay.x + 8) / 24, 2.0));
            c = b.deep.rgb * 0.7 + studio(r, b) * (slope ? 1.1 : 0.10 + 0.4 * fresnel) * beam;
            if (slope) c += b.glow.rgb * (0.02 + 0.05 * b.state.w + 0.60 * pulse(54, b, a).y) + mix(float3(0.9, 0.95, 1), b.glow.rgb, 0.5) * 0.16 * smoothstep(0.55, 0.05, facing);
            else c += boardBelow(in.p, b, bands) * 0.10;
        } else if (kind == 1 || (kind == 7 && top)) {
            c = b.deep.rgb * 0.55 + studio(r, b) * (0.05 + 0.5 * fresnel) * (top ? 0.4 : 1.0);
            if (top) {
                // 打開時看得到的底座：一整面鍍金觸點與正在發光的凹槽。
                float2 q = square(in.p.xy), g = abs(fract(q / 4.0) - 0.5) * 4;
                float dotted = smoothstep(1.15, 0.85, length(g)) * step(max(abs(q.x), abs(q.y)), 44.0);
                float d = max(abs(q.x), abs(q.y));
                c += (b.metal.rgb * 0.20 + b.glow.rgb * 0.6 * b.die.w * exp(-d / 30)) * dotted + b.rim.rgb * b.die.w * (0.16 + 0.6 * b.heart.z) * exp(-max(d - 30, 0.0) / 9);
            } else c += boardBelow(in.p, b, bands) * 0.22 * smoothstep(5.0, 0.0, in.p.z);
        } else if (kind == 2) {
            c = b.deep.rgb + studio(r, b) * (0.10 + 0.5 * fresnel) + b.glow.rgb * b.die.w * (top ? 0.12 : 0.6 * exp(-depth / 1.2)) + b.glow.rgb * b.heart.z * 0.35;
        } else if (kind == 3) {
            // 晶粒上的 64 個區塊：由左到右是低到高，越響越高、越亮。
            float level = bands[uint(in.look.w)].y, at = in.look.w / 63;
            float3 own = cool(at, b);
            float2 e = in.shape.xy - abs(in.local);
            float rim = smoothstep(0.9, 0.2, min(e.x, e.y));
            c = own * (top ? 0.10 + 1.9 * level * level + 0.5 * level * rim : (0.08 + 1.0 * level) * exp(-depth / 3.5)) + mix(own, b.core.rgb, 0.5) * b.heart.z * (top ? 0.8 : 0.4);
        } else if (kind == 7) {
            // 蓋板與底座之間的縫：晶片裡面的光從這裡漏出來。
            c = b.glow.rgb * (0.30 + 1.1 * b.state.w + 3.0 * pulse(58, b, a).y + 2.0 * b.heart.z);
        } else if (kind == 6) {
            c = mix(float3(0.80, 0.84, 0.90), b.metal.rgb, 0.30) * (0.05 + studio(r, b) * 0.85) * dark;
        } else {
            float3 body = kind == 5 ? mix(b.metal.rgb, float3(0.55, 0.50, 0.46), 0.6) * 0.16 : b.deep.rgb * 0.9 + 0.004;
            c = (body * (0.35 + 0.65 * saturate(dot(n, normalize(float3(-0.4, 0.2, 0.9))))) + studio(r, b) * (0.05 + 0.5 * fresnel) * (slope ? 2.2 : 1.0)) * dark;
        }
        if (kind > 3 && kind != 7) {
            // 小零件朝著晶片的一面被照亮。
            float2 to = -in.p.xy; float far = length(to);
            float lamp = saturate(dot(n, normalize(float3(to / max(far, 1.0), 0.35)))) * exp(-far / 90) * (0.10 + 0.6 * b.state.w + 0.8 * b.heart.x);
            c += b.glow.rgb * lamp * 0.35 + b.hot.rgb * (shock(in.p.xy, b) * 0.25 + pulse(68 + beside(in.p.xy) * 1.12, b, a).y * 0.10);
        }
        return float4(c, 1);
    }
    """

    private static let pins = """
    // MARK: 接腳：由晶片側面伸出、彎下來貼在焊墊上
    struct Pin { float4 at; float4 info; };
    struct PinOut { float4 position [[position]]; float3 p, normal; float across; float along; float2 side [[flat]]; float4 info [[flat]]; };
    // 離側面的距離與高度；法線（往外、往上）。
    constant float2 LEAD[6] = { float2(-1.5, 5.3), float2(2.4, 5.3), float2(4.2, 4.5), float2(6.2, 1.8), float2(7.8, 1.0), float2(12.6, 1.0) };
    constant float2 LEAN[6] = { float2(0, 1), float2(0.22, 0.97), float2(0.72, 0.69), float2(0.78, 0.62), float2(0.20, 0.98), float2(0, 1) };
    vertex PinOut board_pin_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Pin *pins [[buffer(0)]], constant Board &b [[buffer(1)]]) {
        Pin pin = pins[iid];
        float2 out_ = pin.at.zw, side = float2(-out_.y, out_.x);
        uint c = vid % 6, face = vid / 30, k = (vid % 30) / 6;
        bool next = c == 1 || c > 3, upper = c == 2 || c == 3 || c == 5;
        if (vid >= 90) { k = 5; next = false; }
        uint i = min(k + (next ? 1u : 0u), 5u);
        float2 rz = LEAD[i], lean = LEAN[i];
        float w = 1.5, across, drop = 0;
        float3 n = float3(out_ * lean.x, lean.y);
        if (vid >= 90) { across = (c == 1 || c > 3) ? 1 : -1; drop = upper ? 0 : 0.95; n = float3(out_, 0); }
        else if (face == 0) across = upper ? 1 : -1;
        else { across = face == 1 ? 1 : -1; drop = upper ? 0 : 0.95; n = float3(side * across, 0); }
        rz -= lean * drop;
        PinOut o;
        float2 p = pin.at.xy + out_ * rz.x + side * across * w;
        o.p = float3(p, rz.y + b.heart.w * smoothstep(7.5, 2.0, rz.x));
        o.normal = n; o.across = across; o.along = rz.x; o.info = pin.info; o.side = side;
        o.position = project(o.p, b);
        return o;
    }
    fragment float4 board_pin(PinOut in [[stage_in]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]], const device float4 *bands [[buffer(3)]]) {
        float3 n = normalize(in.normal), v = normalize(eye(b) - in.p);
        bool top = n.z > 0.3;
        // 沖壓的銅片：兩緣往下翻，反光是中間一道亮線。
        if (top) n = normalize(n + float3(in.side * in.across * smoothstep(0.25, 1.0, abs(in.across)) * 0.75, 0));
        float level = in.info.x >= 0 ? bands[uint(in.info.x)].y : 0, arc = in.info.y + max(in.along, 0.0);
        float3 light = studio(reflect(-v, n), b);
        float diffuse = 0.012 + 0.05 * saturate(dot(n, normalize(float3(-0.35, -0.25, 0.9))));
        // 蓋板底下照不到環境光。
        float shade = (top ? 1.0 : 0.35) * smoothstep(-0.5, 4.5, in.along);
        float3 c = b.metal.rgb * (diffuse + light * 0.75) * shade * (1 - 0.6 * b.state.z);
        // 走線的光由底下映上來，蓋板下的縫照亮靠近晶片的一段。
        c += b.metal.rgb * b.warm.rgb * (0.05 + 0.75 * level) * smoothstep(5.0, 12.0, in.along) * (top ? 0.7 : 1.0) * (1 - 0.7 * b.state.z);
        c += b.glow.rgb * (0.01 + 0.09 * b.state.w + 0.10 * b.heart.x) * exp(-max(in.along, 0.0) / 1.8) * (top ? 1.0 : 0.4);
        c += mix(b.glow.rgb, b.hot.rgb, smoothstep(0.0, 9.0, in.along)) * (dot(pulse(arc, b, a), float2(1.2, 0.5)) + inflow(arc, in.info.x, b) * 0.4);
        return float4(c, 1);
    }
    """

    private static let threads = """
    // MARK: 光絲：打開時連著晶粒與蓋板的 64 條細光，蓋板轉動時跟著扭；每一條是一個頻段，越響亮到越高的地方。
    struct ThreadOut { float4 position [[position]]; float2 local; float2 info [[flat]]; float half_ [[flat]]; };
    vertex ThreadOut board_thread_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Board &b [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                         const device float4 *bands [[buffer(3)]]) {
        float s = (float(iid) + 0.5) / 16, along = fract(s) * 2 - 1;
        int side = int(s);
        float2 n = side == 0 ? float2(-1, 1) : side == 1 ? float2(1, 1) : side == 2 ? float2(1, -1) : float2(-1, -1);
        float2 rim = (n + float2(n.y, -n.x) * along) * R2 * 28;
        float4 p = project(float3(rotate(rim, b.die.xy), 7 + b.die.z), b), q = project(float3(rotate(rim, b.lid.xy), 6.5 + b.lid.z), b);
        float2 view = a.view.xy * 0.5, u = (q.xy / q.w - p.xy / p.w) * view;
        float span = max(length(u), 1e-3), wide = 1.45 * b.view.x;
        float2 across = float2(-u.y, u.x) / span * (float(vid & 1) * 2 - 1) * wide / view;
        ThreadOut out;
        float4 at = (vid >> 1) ? q : p;
        out.position = at + float4(across * at.w, 0, 0);
        out.local = float2(float(vid >> 1), (float(vid & 1) * 2 - 1) * wide);
        out.info = float2(float(iid), bands[iid].y); out.half_ = 0.29 * b.view.x;
        return out;
    }
    fragment float4 board_thread(ThreadOut in [[stage_in]], constant Board &b [[buffer(1)]]) {
        float t = in.local.x, core = saturate(in.half_ + 0.5 - abs(in.local.y)), halo = exp(-abs(in.local.y) / (0.41 * b.view.x)) * 0.25;
        float climb = smoothstep(0.0, 0.12, in.info.y * 1.15 + 0.10 - t), run = 0.6 + 0.4 * cos((t * 1.5 - b.state.y * 2 / SPACING) * TAU);
        float light = (0.10 + climb * (0.5 + in.info.y) * run + b.heart.z * (1 - t)) * smoothstep(0.0, 0.25, b.die.w) * (1 - 0.6 * t);
        return float4(mix(b.core.rgb, b.glow.rgb, t) * light * (core + halo), 0);
    }
    """
}
