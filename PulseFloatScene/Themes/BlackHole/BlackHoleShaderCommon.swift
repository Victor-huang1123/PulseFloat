/// 黑洞各圖層共用的 MSL 函式與參數宣告（參數意義見 `BlackHoleShaders`）。
extension BlackHoleShaders {
    /// 共用函式（用 #ifndef 防止同一個材質的兩個 entry point 重複定義）。
    static let common = """
    #ifndef BH_COMMON
    #define BH_COMMON
    inline float bh_hash(int2 p) {
        uint2 q = as_type<uint2>(p) * uint2(1597334673u, 3812015801u);
        uint n = (q.x ^ q.y) * 1597334673u;
        n ^= n >> 16u;
        n *= 2246822519u;
        n ^= n >> 13u;
        return float(n) * 2.3283064e-10;
    }
    // 值噪聲；x 方向以 period（整數格）為週期，讓圓盤的角度方向無縫。
    inline float bh_noise(float2 x, int period) {
        float2 fl = floor(x);
        float2 f = x - fl;
        float2 u = f * f * (3.0 - 2.0 * f);
        int ix = int(fl.x);
        int iy = int(fl.y);
        int x0 = ((ix % period) + period) % period;
        int x1 = (x0 + 1) % period;
        float a = bh_hash(int2(x0, iy));
        float b = bh_hash(int2(x1, iy));
        float c = bh_hash(int2(x0, iy + 1));
        float d = bh_hash(int2(x1, iy + 1));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }
    inline float bh_fbm(float2 x, int period, int octaves, float seed) {
        float sum = 0.0;
        float amp = 0.5;
        float norm = 0.0;
        float2 offset = float2(0.0, seed * 7.0);
        for (int i = 0; i < octaves; i++) {
            sum += amp * bh_noise(x + offset, period);
            norm += amp;
            amp *= 0.5;
            x *= 2.0;
            period *= 2;
            offset = float2(0.0, offset.y * 1.5 + 5.3);
        }
        return sum / max(norm, 1e-4);
    }
    // 點質量透鏡（視空間）。mode 0：主像（往外推）；mode 1：次級像（對側，重新對應到陰影外緣的細環）。
    // 只有在黑洞中心平面後方的點才偏折，偏折量隨深度平滑增加，所以幾何保持連續。
    inline float3 bh_lens(float3 p, float3 hole, float RE, float d0, float mode, float rsAngle, thread float &weight) {
        float dp = max(-p.z, 1e-3);
        float dh = max(-hole.z, 1e-3);
        float2 hc = hole.xy / dh;
        float2 a = p.xy / dp - hc;
        float behind = dp - dh;
        float b2 = max(behind, 0.0) * max(behind, 0.0);
        float k = b2 / (b2 + d0 * d0);   // C1 平滑：穿過黑洞中心平面時不會有折角
        float te = RE / dh * sqrt(k);
        float b = length(a);
        float2 dir = b > 1e-6 ? a / b : float2(0.0, 1.0);
        float root = sqrt(b * b + 4.0 * te * te);
        float2 a2;
        float z = p.z;
        if (mode < 0.5) {
            a2 = dir * (0.5 * (b + root));
            weight = 1.0;
        } else {
            float bm = 0.5 * (root - b);
            float q = te > 1e-6 ? clamp(bm / te, 0.0, 1.0) : 0.0;
            a2 = -dir * rsAngle * (1.0 + 0.16 * q * q);
            weight = q * q * q;
            z = hole.z - 0.02;
        }
        return float3((a2 + hc) * dp, z);
    }
    // 細環的中心線（模型空間）：中頻諧波讓環變形，midPhase 只以整數倍出現（可在 2π 處折回）。
    inline float3 bh_ring_point(float t, float R0, float inc, float nd, float4 h, float mp, float mid) {
        float rr = R0 * (1.0 + h.x * 0.026 * cos(2.0 * t + mp + nd)
                              + h.y * 0.018 * cos(3.0 * t - 2.0 * mp + 2.0 * nd)
                              + h.z * 0.012 * cos(5.0 * t + 3.0 * mp));
        float y = R0 * mid * 0.022 * sin(3.0 * t - mp + 2.0 * nd);
        float3 p = float3(rr * cos(t), y, -rr * sin(t));
        float ci = cos(inc);
        float si = sin(inc);
        p = float3(p.x, p.y * ci - p.z * si, p.y * si + p.z * ci);
        float cn = cos(nd);
        float sn = sin(nd);
        return float3(p.x * cn + p.z * sn, p.y, -p.x * sn + p.z * cn);
    }
    // 軌道平面 → 模型空間：近點角（繞 y）、傾角（繞 x）、節點（繞 y）。
    inline float3 bh_orient(float3 p, float3 o) {
        float cw = cos(o.z);
        float sw = sin(o.z);
        p = float3(p.x * cw + p.z * sw, p.y, -p.x * sw + p.z * cw);
        float ci = cos(o.x);
        float si = sin(o.x);
        p = float3(p.x, p.y * ci - p.z * si, p.y * si + p.z * ci);
        float cn = cos(o.y);
        float sn = sin(o.y);
        return float3(p.x * cn + p.z * sn, p.y, -p.x * sn + p.z * cn);
    }
    // 一下大鼓的密度波（盤座標）：兩條拖曳旋臂從內緣旋開，外加一圈淡的波前。R 是旋臂頭目前的半徑、ang 是頭的角度。
    inline float bh_wave(float r, float psi, float rIn, float R, float ang, float width) {
        float reach = 2.0 * width;
        if (r > R + reach || r < R - 0.62 * (R - rIn) - reach) { return 0.0; }
        float d = fract((ang - psi) * 0.31830989);
        float arm = (r - (R - 0.62 * d * (R - rIn))) / reach;
        float ring = (r - R) / reach;
        float a = saturate(1.0 - arm * arm);
        float b = saturate(1.0 - ring * ring);
        return 1.5 * smoothstep(0.0, 0.1, d) * (1.0 - d) * a * a * a + 0.4 * b * b * b;
    }
    // 靠近視窗邊緣淡出（v 是視空間座標）
    inline float bh_window(float3 v, float4x4 proj) {
        float4 clip = proj * float4(v, 1.0);
        float2 ndc = abs(clip.xy / max(clip.w, 1e-3));
        return smoothstep(1.0, 0.93, ndc.x) * smoothstep(1.0, 0.86, ndc.y);
    }
    // 爆點的大重力波（drop = u_dyn2[3]）：一串逐漸變弱的四極波，由陰影外緣掃到最外圈。
    inline float3 bh_drop_wave(float r, float psi, float2 dir, float4 drop, thread float &glow) {
        float x = (r - 0.35 - 2.3 * drop.x) / 0.36;
        float g = min(drop.y, 1.4) * exp(-0.55 * drop.x) * smoothstep(1.7, 1.2, drop.x) * exp(-x * x * (x > 0.0 ? 1.3 : 0.14));
        float w = g * sin(x * 3.9);
        float q = 2.0 * psi + 1.1;
        glow += 0.75 * g * (0.5 + 0.5 * cos(x * 3.9));
        return float3(dir.x * w * 0.13 * cos(q), w * (0.10 * sin(q) + 0.05), dir.y * w * 0.13 * cos(q));
    }
    // 爆點時盤面由內往外重新點燃（s 是盤面徑向 0...1）：x 還沒點燃的比例、y 點火波前、z 波前後面的餘輝。
    inline float3 bh_ignite(float s, float4 drop) {
        if (drop.y <= 0.0) { return float3(1.0, 0.0, 0.0); }
        float f = 1.35 * (1.0 - exp(-drop.x * 3.6)) - 0.05;
        float ahead = smoothstep(f - 0.1, f + 0.05, s);
        float b = (s - f) / 0.075;
        float decay = min(drop.y, 1.4) * exp(-drop.x * 1.5) * smoothstep(2.35, 1.4, drop.x);
        return float3(ahead * smoothstep(1.6, 0.8, drop.x), exp(-b * b) * decay, (1.0 - ahead) * decay);
    }
    // 重力波紋：四極（cos 2ψ）的位移，波前一來一回；glow 累加波前經過的亮度。
    inline float3 bh_ripple(float3 p, float4x4 dyn, thread float &glow) {
        float r = length(p.xz);
        float psi = atan2(p.z, p.x);
        float3 o = float3(0.0);
        float2 dir = r > 1e-4 ? p.xz / r : float2(1.0, 0.0);
        for (int k = 0; k < 4; k++) {
            float A = dyn[1][k];
            if (A <= 0.0) { continue; }
            float x = (r + 0.12 * cos(psi - dyn[2][k]) - dyn[0][k]) / 0.3;
            float g = A * exp(-x * x);
            float w = g * (1.0 - 2.0 * x * x);
            float q = 2.0 * (psi - dyn[2][k]);
            o.xz += dir * (w * 0.055 * cos(q));
            o.y += w * (0.055 * sin(q) + 0.03 * sin(3.0 * psi + dyn[2][k]));
            glow += g;
        }
        if (dyn[3].y > 0.0) { o += bh_drop_wave(r, psi, dir, dyn[3], glow); }
        return o;
    }
    // 鏡頭到 p 的視線是否穿過盤面（y = 0、rIn...rOut）：1 = p 被盤面擋在後面。用來把粒子與細環分成盤後、盤前兩趟。
    inline float bh_disk_cover(float3 p, float3 cam, float rIn, float rOut) {
        float dy = cam.y - p.y;
        if (abs(dy) < 1e-5 || (cam.y > 0.0) == (p.y > 0.0)) { return 0.0; }
        float t = cam.y / dy;
        float3 hit = cam + (p - cam) * t;
        float r = length(hit.xz);
        return smoothstep(rIn * 0.9, rIn * 1.06, r) * (1.0 - smoothstep(rOut * 0.72, rOut * 0.96, r));
    }
    // 輸出 premultiplied 顏色：light 是發出的光（可以大於 opacity，等於加法光），opacity 是遮住底色的比例。
    // 材質用貼圖型的半透明 diffuse + .alpha 混合，SceneKit 會用 (one, 1−srcAlpha)：rgb = 光 + 底 × (1−a)。
    // opacity 至少是最亮的通道：淺色桌布上光仍有顏色，不會洗成白色。
    #define BH_OUTPUT(light, opacity) { float3 bhL = (light); _output.color = float4(bhL, clamp(max((opacity), max(bhL.r, max(bhL.g, bhL.b))), 0.0, 1.0)); }
    #endif

    """

    static let arguments = """
    #pragma arguments
    float4x4 u_dyn0;
    float4x4 u_dyn1;
    float4x4 u_dyn2;
    float4 u_shape;
    float4 u_mode;
    float4 u_hot;
    float4 u_mid;
    float4 u_cool;
    float4 u_dust;
    float4 u_style;

    """
}
