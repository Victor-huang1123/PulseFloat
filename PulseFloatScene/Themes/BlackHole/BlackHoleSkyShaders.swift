/// 背景的星星與星雲、被扯成光絲的恆星、噴流、陰影裡的封面。
extension BlackHoleShaders {
    static let sky = """
    // s 是光線最後逃往的方向：星星在天球上是圓點，被彎過的光線自然把它拉成弧。
    inline float3 hole_sky(constant HoleFrame &f, texture2d<float> noise, float3 s, float footprint) {
        float3 a = abs(s);
        float2 q;
        float face;
        if (a.x > a.y && a.x > a.z) { q = s.yz / a.x; face = s.x > 0 ? 1 : 2; }
        else if (a.y > a.z) { q = s.xz / a.y; face = s.y > 0 ? 3 : 4; }
        else { q = s.xy / a.z; face = s.z > 0 ? 5 : 6; }
        float3 color = 0;
        for (int k = 0; k < 2; k++) {
            float scale = k == 0 ? 13.0 : 27.0;
            float2 g = q * scale + face * 17.0 + k * 31.0, cell = floor(g);
            float2 h = hash22(cell);
            float lum = hash21(cell + 5.3);
            float2 d = (g - cell - 0.25 - 0.5 * h) / scale;
            float small = k == 0 ? 0.0030 : 0.0018, size = clamp(footprint * 0.75, small, 0.3 / scale);
            float keep = step(k == 0 ? 0.52 : 0.45, lum);
            float3 tint = mix(mix(f.nebula.rgb, float3(1), 0.55), f.hot.rgb, h.x * 0.7);
            color += tint * exp(-dot(d, d) / (size * size)) * keep * min(1.0, small * small * 2.2 / (footprint * footprint)) * (0.35 + 1.4 * lum * lum) * (k == 0 ? 1.5 : 0.8);
        }
        float2 uv = float2(atan2(s.x, s.z) / TAU, s.y * 0.5);
        float cloud = noise.sample(holeNoise, uv * float2(2, 0.7) + 0.13, level(3.0)).b * noise.sample(holeNoise, uv.yx * float2(1.6, 1) + 0.41, level(2.5)).b;
        color += f.nebula.rgb * smoothstep(0.16, 0.62, cloud) * 0.34;
        return color * f.seeds.w;
    }

    // 恆星的光絲：軌道面上的一條螺旋管子，由起點繞著黑洞落到視界。q 是軌道面極座標，dir 是光線的方向（軌道面座標，z 是法線）。
    inline float4 hole_star(constant HoleFrame &f, texture2d<float> noise, int which, float r, float angle, float3 dir) {
        float4 s = f.star[which];
        float start = f.starX[which].w, total = f.starZ[which].w;
        if (r > start * 1.8) return 0;
        float3 color = 0;
        float cover = 0;
        for (int m = 0; m < 3; m++) {
            float x = (angle + TAU * m) / total;
            if (x > 1.04) break;
            float drop = pow(max(x, 1e-4), 1.55), path = mix(start, 1.25, min(drop, 1.0));
            float slope = (1.25 - start) * 1.55 * pow(max(x, 1e-4), 0.55) / total / path;
            // 管子到光線的垂直距離：偏移在軌道面上，切線與光線的外積是量距離的方向。
            float3 tangent = normalize(float3(slope, 1, 0));
            float3 side = cross(tangent, dir);
            float gap = abs((r - path) * side.x) / max(length(side), 0.15);
            float along = saturate((x - s.x) / max(s.y - s.x, 1e-3));
            float inside = smoothstep(s.x - 0.012, s.x + 0.02, x) * smoothstep(s.y + 0.012, s.y - 0.02, x) * smoothstep(1.4, 2.4, r);
            float width = mix(0.15, 0.07, along) + 0.16 * s.w * (1 - along) * (1 - along);
            float strand = 0.65 + 0.7 * noise.sample(holeNoise, float2(x * 0.5 - f.jet.w * 0.6, gap * 0.35), level(0)).r;
            float line = exp(-gap * gap / (width * width)) + 0.16 * exp(-gap / (width * 3.2));
            color += hole_heat(f, 0.75 + 0.6 * along) * line * inside * strand * (1.4 + 1.8 * along) * s.z;
            cover = max(cover, exp(-gap * gap / (width * width)) * inside);
        }
        if (s.w > 0) {
            // 星體本身：光線到它的垂直距離，從哪個角度看都是圓的，沿著軌道被拉長。
            float x = s.x, path = mix(start, 1.25, pow(max(x, 1e-4), 1.55)), at = x * total;
            float2 local = float2(r * cos(angle - at) - path, r * sin(angle - at));
            float3 v = float3(local, 0);
            float turn = angle - at;
            float3 view = float3(dir.x * cos(turn) - dir.y * sin(turn), dir.x * sin(turn) + dir.y * cos(turn), dir.z);
            v -= view * dot(v, view);
            v.y /= 1 + 1.6 * x;
            float d = length(v) / s.w;
            color += (mix(f.hot.rgb, float3(1), 0.6) * exp(-d * d * 1.6) * 5.0 + f.hot.rgb * 0.55 * exp(-d * 1.1)) * s.z;
            cover = max(cover, exp(-d * d * 1.6));
        }
        return float4(color, saturate(cover * min(s.z, 1.0)));
    }

    // 噴流：a 沿著軸、q 橫向。
    inline float3 hole_jet(constant HoleFrame &f, texture2d<float> noise, float a, float q) {
        float h = abs(a), side = a > 0 ? 0.0 : 0.37;
        if (h < 1.3 || h > f.jet.x + 1.5) return 0;
        float width = 0.16 + 0.075 * h;
        float u = q / width;
        if (abs(u) > 5) return 0;
        float env = smoothstep(1.3, 2.6, h) * smoothstep(f.jet.y - 0.4, f.jet.y + 2.5, h) * (1 - smoothstep(f.jet.x - 1.2, f.jet.x, h));
        float4 n = noise.sample(holeNoise, float2(h * 0.045 - f.jet.w * 0.55, u * 0.07 + side), level(0.5));
        float braid = 0;
        for (int i = 0; i < 2; i++) {
            float d = u - 0.72 * sin(h * 1.7 - f.jet.w * 15.0 + i * PI + side * 9);
            braid += exp(-d * d * 9.0);
        }
        float knot = pow(0.5 + 0.5 * sin(h * 1.25 - f.jet.w * 21.0 + side * 11), 6.0);
        float core = exp(-u * u * 7.0) * (1.1 + 1.6 * knot + n.r);
        float sheath = exp(-u * u * 0.9) * (0.25 + 0.9 * n.r * n.g);
        float bow = (h - f.jet.x + 0.9 + 0.35 * u * u * width) / 0.42;
        float shock = exp(-bow * bow) * exp(-u * u * 0.12) * exp(-f.jet.w * 2.2);
        float3 c = mix(f.hot.rgb, float3(1), 0.75) * core * 1.7 + mix(f.hot.rgb, f.mid.rgb, 0.45) * (braid * 0.75 + sheath * 0.9);
        return (c * env * (1.0 - 0.45 * smoothstep(4.0, 16.0, h)) + mix(f.hot.rgb, float3(1), 0.4) * shock * 1.6) * f.jet.z;
    }

    // 陰影裡的封面：像在一口很深的井底，越靠近井口越被壓扁、越暗。q 是陰影裡的位置（半徑 1 是邊緣）。
    inline float3 hole_cover(constant HoleFrame &f, texture2d<float> now, texture2d<float> last, float2 q, float pixel) {
        float d = length(q);
        if (d > 0.93 || f.cover.x + f.cover.y <= 0) return 0;
        float2 dir = q / max(d, 1e-4);
        float bottom = d / 0.80;
        float2 at = dir * bottom * (0.80 + 0.20 * bottom * bottom) + f.cover.zw * (1 - d * d);
        float2 uv = float2(at.x, -at.y) * 0.5 + 0.5;
        constexpr sampler art(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float lod = log2(max(pixel * 0.5 * now.get_width(), 1.0));
        float3 a = now.sample(art, uv, level(lod)).rgb * f.cover.x, b = last.sample(art, uv, level(lod)).rgb * f.cover.y;
        float fade = 1 - smoothstep(0.42, 0.90, d);
        // 光從井口斜斜照進來：上緣的內壁有一圈盤光的反射。
        float wall = smoothstep(0.55, 0.86, d) * (1 - smoothstep(0.86, 0.93, d));
        float3 c = (a + b) * mix(float3(1), 0.55 + 0.6 * f.hot.rgb, 0.35) * 0.78 * fade * (0.72 + 0.28 * (1 - d));
        return c + f.mid.rgb * wall * 0.07 * (0.6 + 0.4 * dir.y);
    }
    """
}
