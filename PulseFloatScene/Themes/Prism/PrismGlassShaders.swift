/// 稜鏡的玻璃與最後合成（MSL）。
extension PrismShaders {
    /// 凸多面體的解析求交；每個波長各自折射，內部反射時一路收集光束與環境。
    static let glass = """

    struct PrismHit { float near; float far; int first; int last; };
    inline PrismHit prism_hit(float3 o, float3 d, constant float4 *planes) {
        PrismHit h = { -1e5, 1e5, -1, -1 };
        for (int i = 0; i < 14; i++) {
            float slope = dot(planes[i].xyz, d), gap = planes[i].w - dot(planes[i].xyz, o);
            float at = gap / (abs(slope) < 1e-6 ? 1e-6 : slope);
            if (slope < 0) { if (at > h.near) { h.near = at; h.first = i; } }
            else if (at < h.far) { h.far = at; h.last = i; }
        }
        return h;
    }
    // 從內部出發：只找最近的出口。
    inline float prism_exit(float3 o, float3 d, constant float4 *planes, thread int &last) {
        float far = 1e5;
        for (int i = 0; i < 14; i++) {
            float slope = dot(planes[i].xyz, d);
            if (slope <= 1e-6) continue;
            float at = (planes[i].w - dot(planes[i].xyz, o)) / slope;
            if (at < far) { far = at; last = i; }
        }
        return max(far, 0.0);
    }
    inline float prism_fresnel(float cosine, float eta) {
        float g = eta * eta - 1.0 + cosine * cosine;
        if (g <= 0) return 1.0;
        g = sqrt(g);
        float a = (g - cosine) / (g + cosine), b = (cosine * (g + cosine) - 1.0) / (cosine * (g - cosine) + 1.0);
        return 0.5 * a * a * (1.0 + b * b);
    }

    // 有限距離的柔光箱：玻璃是平面，燈要近，反射才會是有邊界、會移動的光條。
    inline float prism_softbox(float3 o, float3 d, float3 center, float2 size, float soft) {
        float3 n = normalize(-center), side = normalize(cross(float3(0, 1, 0.001), n)), up = cross(n, side);
        float facing = -dot(d, n);
        if (facing < 0.02) return 0;
        float3 q = o + d * (dot(o - center, n) / facing) - center;
        float2 e = size - abs(float2(dot(q, side), dot(q, up)));
        return smoothstep(0.0, soft, e.x) * smoothstep(0.0, soft, e.y);
    }
    // 攝影棚：rgb 是光，a 是不透明度；shine 是燈的倍率（表面反射的燈要更亮，玻璃才像拋光過）；正後方是使用者的桌布（透明）。
    inline float4 prism_room(float3 o, float3 d, float shine, constant PrismU &u, constant PrismRay *rays) {
        // 加上位置的影響，同一面玻璃裡才有上下的明暗漸層。
        float window = smoothstep(0.50, 0.86, -d.z), height = smoothstep(-0.75, 0.85, d.y + 0.9 * o.y);
        float3 c = mix(float3(0.006, 0.010, 0.020), float3(0.045, 0.062, 0.095), height);
        c += u.body.rgb * 0.05 * saturate(d.x);
        c *= 1.0 - window;
        float glint = shine * (1.0 + 2.4 * u.drive.y);
        c += float3(1.0, 0.98, 0.95) * 1.9 * glint * prism_softbox(o, d, float3(-1.7, 1.5, 1.9), float2(0.24, 1.3), 0.14);
        c += float3(0.80, 0.90, 1.0) * 1.7 * glint * prism_softbox(o, d, float3(2.2, 0.5, -0.5), float2(0.16, 1.2), 0.10);
        c += float3(0.92, 0.96, 1.0) * 1.0 * prism_softbox(o, d, float3(0.2, 2.6, 0.3), float2(1.2, 0.40), 0.30);
        c += float3(0.86, 0.94, 1.0) * 0.8 * glint * prism_softbox(o, d, float3(1.7, 1.5, -2.0), float2(0.13, 2.4), 0.07);
        c += float3(0.70, 0.82, 1.0) * 0.20 * glint * prism_softbox(o, d, float3(2.5, 0.2, -2.2), float2(0.55, 1.4), 0.6);
        c += float3(0.75, 0.86, 1.0) * 0.8 * prism_softbox(o, d, float3(-2.1, 0.1, -1.6), float2(0.12, 1.1), 0.10);
        // 光譜本身也照亮玻璃的右側。
        float lit = smoothstep(0.25, 0.95, d.x) * (0.10 + 0.28 * u.drive.z + 0.9 * u.drive.x);
        c += prism_ray(rays, saturate(0.5 - d.y)).color.rgb * lit;
        return float4(c, mix(0.74, 0.22, height) * (1.0 - window));
    }

    // 一條視線：回傳玻璃的顏色（線性）與不透明度。lane 是 -1…1 的波長位移，讓各個取樣分攤不同波長。
    template <bool staged> inline float4 prism_glass(float3 o, float3 d, PrismHit h, float lane, constant PrismU &u, constant PrismRay *rays, constant float4 *planes,
                              float2 size, texture2d<float> light) {
        float3 n = planes[h.first].xyz, a = o + d * h.near;
        float cosine = saturate(-dot(d, n));
        float surface = prism_fresnel(cosine, 1.5);
        bool edge = h.first > 4;
        float4 sheen = prism_room(a, reflect(d, n), edge ? 1.0 : 3.0, u, rays);
        float3 c = sheen.rgb * (edge ? max(surface, 0.30) : surface * 1.25);
        float alpha = edge ? 0.30 : 0.05;
        int bands = int(u.detail.y), bounces = int(u.detail.z);
        for (int k = 0; k < bands; k++) {
            float index = bands == 1 ? 1.50 : 1.50 + 0.028 * (float(k) - 1.0 + 0.33 * lane);
            float3 weight = bands == 1 ? float3(1) : float3(k == 0, k == 1, k == 2);
            float share = bands == 1 ? 1.0 : 1.0 / 3.0;
            float3 at = a, dir = refract(d, n, 1.0 / index);
            float carry = 1.0 - surface;
            float3 got = 0;
            float cover = 0;
            for (int j = 0; j <= bounces; j++) {
                int last = 0;
                float far = prism_exit(at + dir * 1e-4, dir, planes, last);
                float cross_z = -at.z / (abs(dir.z) < 1e-4 ? 1e-4 : dir.z);
                float3 tint = exp(-far * (1.0 - u.body.rgb) * 0.55);
                if (cross_z > 0 && cross_z < far) got += carry * prism_inside<staged>(at.xy + dir.xy * cross_z, u, rays);
                got += carry * u.drive.x * far * 0.06 * u.body.rgb;
                carry *= dot(tint, weight) / dot(weight, float3(1));
                float3 b = at + dir * far, m = planes[last].xyz;
                float inner = saturate(dot(dir, m));
                // 內側的反射率：反過來從空氣看的角度；超過臨界角就是全反射。
                float sine = index * index * (1.0 - inner * inner);
                float mirror = sine >= 1.0 ? 1.0 : prism_fresnel(sqrt(1.0 - sine), index);
                if (mirror < 0.999) {
                    float3 out = refract(dir, -m, index);
                    float4 room = prism_room(b, out, 1.0, u, rays);
                    got += carry * (1.0 - mirror) * room.rgb;
                    cover += carry * (1.0 - mirror) * room.a;
                    float toward = -b.z / (abs(out.z) < 1e-4 ? 1e-4 : out.z);
                    if (toward > 0 && toward < 1.2) {
                        float2 q = b.xy + out.xy * toward;
                        got += carry * (1.0 - mirror) * light.sample(linearZero, (u.view.xy + q * float2(1, -1) * u.view.z) / size).rgb;
                    }
                }
                carry *= mirror;
                at = b;
                dir = reflect(dir, m);
                if (carry < 0.02) break;
            }
            // 走不完的光：深處的暗面。
            got += carry * float3(0.020, 0.030, 0.050);
            cover += carry * 0.86;
            c += got * weight;
            alpha += cover * share;
        }
        return float4(c, saturate(alpha));
    }
    """

    static let compose = """

    // 給光暈的來源：外面的光加上玻璃裡的光。
    template <bool staged> inline float4 glow_color(FullscreenOut in, constant GPUAudio &audio, constant PrismU &u, constant PrismRay *rays,
                                                    constant float4 *planes, texture2d<float> light) {
        float2 p = (in.uv * audio.view.xy - u.view.xy) / u.view.z * float2(1, -1);
        float3 c = light.sample(linearClamp, in.uv).rgb;
        float3 q = float3(p, 0);
        float inside = max(dot(planes[0].xyz, q) - planes[0].w, max(dot(planes[1].xyz, q) - planes[1].w, dot(planes[2].xyz, q) - planes[2].w));
        if (inside < 0) c += prism_inside<staged>(p, u, rays) * 0.6;
        return float4(min(c, 6.0), 1);
    }

    fragment float4 prism_glow(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                               constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]], texture2d<float> light [[texture(0)]]) {
        return glow_color<false>(in, audio, u, rays, planes, light);
    }
    fragment float4 prism_glow_staged(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                                      constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]], texture2d<float> light [[texture(0)]]) {
        return glow_color<true>(in, audio, u, rays, planes, light);
    }

    // 線性光 → 顯示：亮部柔和壓縮但保留色相，很亮時才稍微偏白。
    inline float3 prism_tone(float3 c) {
        float m = max(c.r, max(c.g, c.b));
        if (m < 1e-5) return 0;
        float mapped = 1.0 - exp(-1.25 * m);
        c *= mapped / m;
        return toSRGB(mix(c, float3(mapped), 0.38 * smoothstep(1.2, 5.0, m)));
    }

    template <bool staged> inline float4 compose_color(FullscreenOut in, constant GPUAudio &audio, constant PrismU &u, constant PrismRay *rays,
                                                       constant float4 *planes, texture2d<float> light, texture2d<float> bloom) {
        float2 px = in.position.xy;
        float2 p = (px - u.view.xy) / u.view.z * float2(1, -1);
        float4 plane = light.sample(linearClamp, in.uv);
        float3 add = plane.rgb;
        float4 solid = 0;
        if (staged ? dot(p, p) < 0.45 : (abs(p.x) < 0.60 && p.y < 0.56 && p.y > -0.36)) {
            int count = int(u.detail.x);
            float3 eye = float3(0, 0, u.view.w);
            float cover = 0, front = 0;
            for (int i = 0; i < count; i++) {
                // 旋轉過的網格取樣。
                float2 jitter = count == 1 ? float2(0) : float2(fract(float(i) * 0.7548777 + 0.125), (float(i) + 0.5) / float(count)) - 0.5;
                float2 q = p + jitter / u.view.z;
                float3 d = normalize(float3(q, 0) - eye);
                PrismHit h = prism_hit(eye, d, planes);
                if (h.near >= h.far) { front += 1.0; continue; }
                cover += 1.0;
                // 光的平面在玻璃前面：光疊在玻璃上。
                if (h.near > -eye.z / d.z) front += 1.0;
                solid += prism_glass<staged>(eye, d, h, count == 1 ? 0.0 : 2.0 * (float(i) + 0.5) / float(count) - 1.0, u, rays, planes, audio.view.xy, light);
            }
            solid /= float(count);
            add *= front / float(count);
            plane.a *= 1.0 - 0.8 * cover / float(count);
        }
        add += bloom.sample(linearClamp, in.uv).rgb * 0.16 + prism_star(p, u);
        // 玻璃是有不透明度的實體，光疊在上面；光的 alpha 等於最亮的通道，淺色桌布上才是有色的光。
        float3 body = prism_tone(solid.rgb), glow = prism_tone(add);
        float bodyAlpha = max(solid.a, max(body.r, max(body.g, body.b)));
        float a = max(glow.r, max(glow.g, glow.b));
        glow *= u.body.w;
        a += plane.a * (1.0 - a);
        float4 c = float4(glow + body * (1.0 - a), a + bodyAlpha * (1.0 - a));
        float scale = audio.view.z;
        return dither(c * edge_mask(px / scale, audio.view.xy / scale, 22.0), px);
    }

    fragment float4 prism_compose(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                                  constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]],
                                  texture2d<float> light [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
        return compose_color<false>(in, audio, u, rays, planes, light, bloom);
    }
    fragment float4 prism_compose_staged(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                                         constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]],
                                         texture2d<float> light [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
        return compose_color<true>(in, audio, u, rays, planes, light, bloom);
    }
    """
}
