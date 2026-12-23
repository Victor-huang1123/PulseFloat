/// 轉場的著色器；參數與順序見 `TransitionPass.Uniforms`。
enum TransitionShaders {
    static let source = GPUShader(dissolve + waves + page)

    /// 粒子溶解與交叉淡化。
    private static let dissolve = """
    struct TransitionUniforms { float4 view, grid, motion, accent; };

    // 每個位置離開的時刻 0…1：方向掃描＋噪聲，邊緣不會是一條直線。
    inline float departure(float2 uv, constant TransitionUniforms &u) {
        float aspect = u.view.x / u.view.y;
        float2 q = uv - 0.5;
        float2 dir = u.motion.zw;
        float sweep = dot(q, dir) / (abs(dir.x) + abs(dir.y)) + 0.5;
        float n = fbm(float2(uv.x * aspect, uv.y) * 3.2 + u.grid.z * 37.0, 3) * 1.15;
        return saturate(sweep * 0.72 + n * 0.42 - 0.08);
    }
    inline float front(constant TransitionUniforms &u) { return u.view.w * (1.0 + u.grid.w); }
    // 加亮但不爆成白色：本來就亮的顏色只加到頂，其餘的能量拿去加彩度；不透明度跟著提高，淺色桌布上才不會只是變白。
    inline float4 heated(float4 c, float gain) {
        float k = min(gain, max(1.0, 1.05 / max(max(c.r, max(c.g, c.b)), 1e-3)));
        float3 rgb = c.rgb * k;
        rgb = max(mix(float3(dot(rgb, float3(0.299, 0.587, 0.114))), rgb, 1.0 + 0.55 * saturate(gain - k)), 0.0);
        return float4(rgb, max(min(1.0, c.a * k), 0.92 * max(rgb.r, max(rgb.g, rgb.b)) * step(1.001, gain)));
    }

    fragment float4 transition_fade(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                    constant TransitionUniforms &u [[buffer(0)]]) {
        return mix(a.sample(linearClamp, in.uv), b.sample(linearClamp, in.uv), u.view.w);
    }

    fragment float4 transition_reveal(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                      constant TransitionUniforms &u [[buffer(0)]]) {
        // 以粒子格為單位決定離開時刻，與粒子完全對齊，不會重疊也不會有縫。
        float2 cell = (floor(in.uv * u.grid.xy) + 0.5) / u.grid.xy;
        float f = front(u);
        float leaving = f - departure(cell, u);
        float smooth_ = f - departure(in.uv, u);
        float4 old = a.sample(linearClamp, in.uv) * (leaving > 0 ? 0.0 : 1.0);
        float reveal = smoothstep(0.04, 0.42, smooth_);
        // 新畫面浮現時從前緣方向輕微滑入。
        float2 shift = -u.motion.zw * (1 - reveal) * 0.018;
        float4 fresh = b.sample(linearZero, in.uv + shift) * reveal;
        float edge = exp(-abs(smooth_ - 0.10) * 26.0) * step(0.001, u.view.w) * smoothstep(1.0, 0.8, u.view.w);
        float4 c = old + fresh * (1 - old.a);
        return heated(c, 1.0 + 0.9 * edge);
    }

    struct ParticleOut { float4 position [[position]]; float2 local; float4 color [[flat]]; };
    vertex ParticleOut transition_particle_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], texture2d<float> a [[texture(0)]],
                                                  constant TransitionUniforms &u [[buffer(0)]]) {
        ParticleOut out;
        out.position = float4(-4, -4, 0, 1);
        out.local = 0; out.color = 0;
        uint columns = uint(u.grid.x);
        float2 cell = float2(iid % columns, iid / columns) + 0.5;
        float2 uv = cell / u.grid.xy;
        float t = (front(u) - departure(uv, u)) / u.grid.w;
        if (t <= 0 || t >= 1) return out;
        float4 c = a.sample(linearClamp, uv, level(0));
        if (max(c.a, max(c.r, max(c.g, c.b))) < 0.03) return out;
        float2 rnd = hash22(cell + u.grid.z * 91.0);
        float aspect = u.view.x / u.view.y;
        float2 q = float2(uv.x * aspect, uv.y);
        float ease = t * t * (2.2 - 1.2 * t);
        // 先被前緣推開，再順著流場飄散、微微上升。
        float2 flow = curl(q * 2.6 + u.grid.z * 19.0, t * 0.7 + rnd.x * 0.35);
        float2 offset = u.motion.zw * (0.10 + 0.22 * rnd.y) + flow * (0.10 + 0.10 * rnd.x) + float2(0, -0.12 * rnd.x);
        offset *= ease * (0.75 + 0.35 * u.motion.y) * (1 + 0.5 * u.motion.x);
        float2 p = uv * u.view.xy + offset * u.view.y;
        float size = 0.5 * u.view.x / u.grid.x * mix(1.05, 0.35 + 0.8 * rnd.y, smoothstep(0.0, 0.35, t));
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        p += corner * (size + 0.75);
        out.position = float4(p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.local = corner * (size + 0.75) / size;
        float fade = 1 - smoothstep(0.35, 1.0, t);
        float heat = exp(-t * 7.0);
        float4 hot = heated(c, 1 + 1.1 * heat);
        out.color = float4(hot.rgb, max(hot.a * (1 - 0.4 * smoothstep(0.1, 0.6, t)), 0.92 * max(hot.r, max(hot.g, hot.b)))) * fade;
        return out;
    }
    fragment float4 transition_particle_fragment(ParticleOut in [[stage_in]]) {
        // 一開始是方格（拼成原圖），飛散後變圓。
        float r = length(in.local);
        return in.color * (1 - smoothstep(0.85, 1.25, r));
    }
    """

    /// 翻牌、水波與躍遷。
    private static let waves = """
    // 加一層光：alpha 跟著最亮的通道，淺色桌布上是有色的光而不是變白。
    inline float4 lit(float4 c, float3 light) { float a = max(light.r, max(light.g, light.b)); return float4(light, a) + c * (1 - a); }

    // MARK: 翻牌
    // 每一格自己的進度：0 還沒開始、1 已經翻完。
    inline float tileTime(float2 cell, constant TransitionUniforms &u) {
        float2 uv = (cell + 0.5) / u.grid.xy, dir = u.motion.zw;
        float sweep = dot(uv - 0.5, dir) / (abs(dir.x) + abs(dir.y)) + 0.5;
        float start = saturate(sweep * 0.97 + 0.03 * hash21(cell + floor(u.grid.z * 53.0))) * (1.0 - u.grid.w);
        return saturate((u.view.w - start) / u.grid.w);
    }
    fragment float4 transition_tiles(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                     constant TransitionUniforms &u [[buffer(0)]]) {
        float t = tileTime(floor(in.uv * u.grid.xy), u);
        if (t <= 0) return a.sample(linearClamp, in.uv);
        return t >= 1 ? b.sample(linearClamp, in.uv) : float4(0);
    }

    struct TileOut { float4 position [[position]]; float2 local; float2 center [[flat]]; float angle [[flat]]; };
    vertex TileOut transition_tile_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant TransitionUniforms &u [[buffer(0)]]) {
        TileOut out;
        uint columns = uint(u.grid.x);
        float2 cell = float2(iid % columns, iid / columns), extent = 0.5 * u.view.xy / u.grid.xy;
        float t = tileTime(cell, u);
        out.position = float4(-4, -4, 0, 1); out.local = 0; out.center = (cell + 0.5) / u.grid.xy; out.angle = 0;
        if (t <= 0 || t >= 1) return out;
        out.angle = M_PI_F * t * t * (3 - 2 * t);
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        out.local = corner * (1 + 1.5 / extent);
        // 繞著與行進方向垂直的軸轉（長條視窗幾乎都是左右翻），靠近觀看者的那一側略大。
        // 方塊有一點厚度：完全側面時還看得到發亮的邊。
        float facing = cos(out.angle), thin = 0.55 * u.view.z / extent.x;
        float turned = out.local.x * (facing < 0 ? min(facing, -thin) : max(facing, thin)), depth = out.local.x * sin(out.angle) * (u.motion.z < 0 ? -1.0 : 1.0);
        float w = 1.0 + 0.24 * depth;
        float shrink = 1.0 - 0.07 * saturate(sin(out.angle));
        float2 p = out.center * u.view.xy + float2(turned, out.local.y) * extent * shrink / w;
        out.position = float4((p / u.view.xy * float2(2, -2) + float2(-1, 1)) * w, 0, w);
        return out;
    }
    fragment float4 transition_tile_fragment(TileOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                             constant TransitionUniforms &u [[buffer(0)]]) {
        bool front_ = cos(in.angle) > 0;
        float2 extent = 0.5 * u.view.xy / u.grid.xy, uv = in.center + float2(front_ ? in.local.x : -in.local.x, in.local.y) * 0.5 / u.grid.xy;
        float4 c = front_ ? a.sample(linearClamp, uv) : b.sample(linearClamp, uv);
        float open = saturate(sin(in.angle));
        float d = sdBox(in.local * extent, extent, 2.2 * u.view.z * open);
        // 面向光時亮、側過去時暗，轉到接近正面時掃過一道反光。
        float shade = mix(1.0, 0.55 + 0.45 * abs(cos(in.angle)), open);
        float gleam = exp(-pow((in.angle - 2.2 + 0.3 * in.local.y) * 3.0, 2.0));
        c = heated(float4(c.rgb * shade, c.a), 1.0 + (0.9 + 0.5 * u.motion.x) * gleam);
        float2 size = u.view.xy / u.view.z;
        float rim = exp(-pow(cos(in.angle) * 4.2, 2.0)) * edge_mask(in.center * size, size, 30.0);
        c = lit(c * (1 - rim), u.accent.rgb * rim * (0.35 + 0.3 * u.motion.y));
        return c * saturate(0.5 - d / max(fwidth(d), 1e-4));
    }

    // MARK: 水波
    // 三個色版的位移略有不同，波峰邊緣帶一點色散。
    inline float4 refracted(texture2d<float> image, float2 uv, float2 shift) {
        float4 r = image.sample(linearZero, uv + shift * 0.94), g = image.sample(linearZero, uv + shift), b = image.sample(linearZero, uv + shift * 1.07);
        return float4(r.r, g.g, b.b, max(r.a, max(g.a, b.a)));
    }
    fragment float4 transition_ripple(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                      constant TransitionUniforms &u [[buffer(0)]]) {
        float aspect = u.view.x / u.view.y, p = u.view.w;
        float2 origin = float2((0.22 + 0.56 * u.grid.z) * aspect, 0.56), q = float2(in.uv.x * aspect, in.uv.y) - origin;
        float d = length(q), reach = length(float2(max(origin.x, aspect - origin.x), 0.56));
        // 長度以視窗高為單位。s > 0 是波已經過去的地方；最後漣漪平息，新畫面靜靜留下。
        float s = (reach + 0.35) * (0.35 * p + 0.65 * smoothstep(0.0, 1.0, p * 0.5) * 2.0 * 0.999) - d;
        float calm = 1.0 - smoothstep(0.62, 1.0, p), onset = smoothstep(0.0, 0.06, p);
        float envelope = smoothstep(-0.09, 0.03, s) * exp(-max(s, 0.0) * 2.4) * calm * onset;
        float slope = cos(s * 19.0 - 0.5) * envelope;
        float2 shift = q / max(d, 1e-3) * slope * 0.062 * (0.75 + 0.25 * u.motion.y) * (1 + 0.4 * u.motion.x);
        shift.x /= aspect;
        float reveal = smoothstep(0.0, 0.13, s);
        float4 c = 0;
        if (reveal < 1) c += refracted(a, in.uv, shift) * (1 - reveal);
        if (reveal > 0) c += refracted(b, in.uv, shift) * reveal;
        // 波峰迎光的那一面加亮畫面本身；透明的地方只看得到一圈淡淡的光。
        float crest = pow(saturate(slope), 5.0);
        c = heated(c, 1.0 + 1.5 * crest);
        // 光從左上來：波紋迎光與背光的兩側亮，其他方向幾乎透明，看起來是水面而不是畫上去的圓。
        float facing = pow(abs(dot(q / max(d, 1e-3), float2(-0.55, -0.83))), 1.5);
        float ring = exp(-pow((s - 0.01) / 0.013, 2.0)) + 0.45 * exp(-pow((s - 0.33) / 0.02, 2.0)) + 0.2 * exp(-pow((s - 0.66) / 0.028, 2.0));
        ring *= calm * onset * (0.12 + 0.88 * facing) / (1.0 + 0.9 * d);
        return lit(c, u.accent.rgb * (0.85 * ring + 0.12 * crest) * (0.6 + 0.4 * u.motion.y));
    }

    // MARK: 躍遷
    // 快門打開期間倍率由 from 變到 to 的疊加。
    inline float4 zoomed(texture2d<float> image, float2 uv, float from, float to, float jitter) {
        float4 sum = 0;
        int i = 0;
        while (i < 14) {
            sum += image.sample(linearZero, (uv - 0.5) / mix(from, to, (float(i) + jitter) / 14.0) + 0.5);
            i += 1;
        }
        return sum / 14.0;
    }
    inline float leavingZoom(float p) { float x = max(p, 0.0) / 0.58; return exp(2.1 * x * x * x); }
    inline float arrivingZoom(float p) { float y = 1.0 - saturate((p - 0.26) / 0.74); return exp(-2.5 * y * y * y); }
    fragment float4 transition_warp(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                    constant TransitionUniforms &u [[buffer(0)]]) {
        float p = u.view.w, shutter = 0.05, jitter = hash21(in.position.xy);
        float leave = 1.0 - smoothstep(0.30, 0.58, p), arrive = smoothstep(0.28, 0.52, p);
        float4 old = leave > 0 ? zoomed(a, in.uv, leavingZoom(p - shutter), leavingZoom(p + shutter), jitter) * leave : 0;
        float4 fresh = arrive > 0 ? zoomed(b, in.uv, arrivingZoom(p - shutter), arrivingZoom(p + shutter), jitter) * arrive : 0;
        float4 c = heated(old, 1.0 + 0.7 * smoothstep(0.1, 0.45, p) * leave) + fresh * (1 - old.a);
        // 光束：每個角度一條，由中心往外拉長，速度最快時最亮。
        float aspect = u.view.x / u.view.y, speed = smoothstep(0.06, 0.40, p) * (1.0 - smoothstep(0.46, 0.86, p));
        if (speed > 0) {
            float2 q = (in.uv - 0.5) * float2(aspect, 1.0);
            float r = length(q), sector = (atan2(q.y, q.x) / (2.0 * M_PI_F) + 0.5) * 150.0, id = floor(sector);
            float2 rnd = hash22(float2(id, floor(u.grid.z * 97.0)));
            float travel = r * (0.75 + 0.5 * rnd.x) - (p - 0.06) * 2.6 + rnd.y;
            float beam = smoothstep(0.0, 0.75, fract(travel)) * smoothstep(1.0, 0.94, fract(travel)) * step(0.45, rnd.x);
            float across = (fract(sector) - 0.5) * r * 2.0 * M_PI_F / 150.0 * u.view.y / u.view.z; // pt
            beam *= exp(-across * across * 3.2) * smoothstep(0.06, 0.32, r);
            c = lit(c, mix(u.accent.rgb, float3(1), 0.45 * rnd.y) * beam * speed * (0.4 + 0.45 * rnd.y) * (0.6 + 0.4 * u.motion.y));
        }
        // 飛出去的畫面在視窗邊緣淡掉，不會被切成一條直線。
        float2 size = u.view.xy / u.view.z;
        return c * mix(1.0, edge_mask(in.uv * size, size, 26.0), smoothstep(0.0, 0.2, p) * (1.0 - smoothstep(0.75, 1.0, p)));
    }
    """

    /// 翻書頁。
    private static let page = """
    // 書頁背面：薄紙透出背後的舊畫面；light 是曲面朝向光的程度，fold 是離摺線多近（捲起來的地方紙比較厚實）。
    inline float4 page_back(float4 print, float3 accent, float light, float fold) {
        float3 paper = mix(float3(0.90, 0.92, 0.96), accent, 0.30) * light;
        float cover = min(0.96, 0.36 + 0.46 * print.a + 0.42 * fold);
        return float4(mix(paper * cover, print.rgb * (0.35 + 0.65 * light), 0.62 * print.a), cover);
    }
    // 距離書頁邊緣（圓角）多少 px 之內才算在頁面上。
    inline float page_mask(float2 q, float2 size, float scale) {
        return saturate(0.5 - sdBox((q - 0.5 * size) * scale, 0.5 * size * scale, 14.0 / 155.0 * scale));
    }
    fragment float4 transition_page(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                    constant TransitionUniforms &u [[buffer(0)]]) {
        // 長度以視窗高為單位；紙繞著半徑 r 的圓柱捲過去，s 是離圓柱軸的距離，正的那一側已經掀起。
        float2 size = float2(u.view.x / u.view.y, 1), p = in.uv * size, d = u.motion.zw, back = d;
        float t = u.view.w, e = mix(t, t * t * (3 - 2 * t), 0.6), r = 0.16 + 0.10 * sin(M_PI_F * t);
        float reach = 0.5 * (size.x * d.x + abs(d.y)), axis = mix(reach, -reach - 0.30, e);
        float s = dot(p - 0.5 * size, d) - axis, scale = u.view.y;
        // 新畫面，上面有捲起的紙投下的影子。
        float4 fresh = b.sample(linearClamp, in.uv), c = fresh;
        float shade = 0.42 * exp(-max(s - r, 0.0) * 5.5) * smoothstep(1.0, 0.86, t) * smoothstep(0.0, 0.08, t);
        c = float4(c.rgb * (1 - shade), c.a + (1 - c.a) * shade * 0.55 * edge_mask(in.uv * u.view.xy / u.view.z, u.view.xy / u.view.z, 26.0));
        // 還平放著的舊頁，或圓柱底下往上彎的那一段。
        float bend = s > 0 ? asin(min(s / r, 1.0)) : 0.0;
        if (s < r) {
            float2 q = p + d * (s > 0 ? bend * r - s : 0.0);
            float on = page_mask(q, size, scale);
            float4 old = a.sample(linearClamp, q / size) * on;
            old.rgb *= 1 - 0.55 * smoothstep(0.0, r, s) - 0.30 * exp(-max(-s, 0.0) * 9.0) * step(s, 0.0);
            // 舊頁透明的地方，掀起得越高才越看得到底下的新畫面，摺線處不會出現一條直線。
            c = s > 0 ? old + c * (1 - old.a) * mix(1.0, smoothstep(0.0, r, s), on) : old;
            // 翻過來的背面：圓柱上半，之後平平地蓋在左邊。
            float arc = s > 0 ? (M_PI_F - bend) * r : M_PI_F * r - s;
            float2 k = p + d * (arc - s);
            float over = page_mask(k, size, scale);
            // 圓柱最外側背光，往上轉到迎光面有一條柔和的亮帶，蓋下來之後是平均的紙面。
            float side = saturate(s / r), light = 0.80 + 0.30 * exp(-pow((side - 0.52) * 3.6, 2.0)) * step(0.0, s) - 0.50 * side * side * side;
            light += s < 0 ? 0.30 * exp(-pow(0.52 * 3.6, 2.0)) * exp(s * 7.0) : 0.0;
            float4 sheet = page_back(a.sample(linearClamp, k / size), u.accent.rgb, light, s > 0 ? 1.0 : exp(s * 5.0)) * over;
            // 紙的邊緣有一條細細的亮邊。
            float rim = over * saturate(1.5 + sdBox((k - 0.5 * size) * scale, 0.5 * size * scale, 14.0 / 155.0 * scale) / u.view.z);
            sheet = lit(sheet, mix(u.accent.rgb, float3(1), 0.4) * 0.35 * rim);
            c = sheet + c * (1 - sheet.a);
        }
        return c;
    }
    """
}
