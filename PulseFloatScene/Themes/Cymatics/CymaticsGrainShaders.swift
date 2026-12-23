extension CymaticsShaders {
    /// 一顆一顆的沙：受同一盞低角度的燈照亮，彈起時離開影子，hi-hat 讓少數幾顆閃一下。
    static let grains = """

    struct GrainOut {
        float4 position [[position]];
        float size [[point_size]];
        float3 color [[flat]];
        float3 kind [[flat]];   // 直徑 px、閃光、視窗邊緣的淡出
    };
    template <bool DROP> inline GrainOut grain_point(uint id, constant Grain *sand, Staged stage, constant Cymatics &u, constant GPUAudio &a, texture2d<float> heap) {
        Grain g = sand[id];
        if (DROP) g.at.xyz = stage.at;
        float4 own = dice(id, 53u);
        float2 p = g.at.xy, uv = plate_uv(p, u.view.w), texel = 1.0 / float2(heap.get_width(), heap.get_height());
        float pile = sqrt(heap.sample(linearClamp, uv, level(0)).r);
        float air = smoothstep(0.002, 0.03, g.at.z);
        // 堆在上層的沙比較高，沙脊才有輪廓。
        float3 at = project(u, p, g.at.z + pile * HEAP * own.x * (1.0 - air));

        float3 n = mix(heap_normal(heap, uv, texel, u.view.w), float3(0, 0, 1), air);
        if (DROP) n = mix(n, stage.normal, stage.form);
        n = normalize(n + (own.yzw - 0.5) * (DROP ? 0.60 - 0.35 * stage.air : 0.60));
        float lit = saturate(dot(n, LIGHT));
        float2 dye = DROP ? stage.dye : p;
        float power = sand_power(u, a, dye);
        float3 tint = sand_tint(u, a, dye + (own.zw - 0.5) * 0.10);
        float3 color = tint * (0.13 + 1.12 * lit * (0.70 + 0.60 * own.z) * (1.0 + 0.55 * power) + 0.12 * power + 0.55 * g.move.z * (0.35 + 0.65 * air));
        color = mix(color, float3(luma(color)), 0.10 * own.y);
        // 迎光的稜線被暖白的燈照到發白。
        color += float3(1.0, 0.94, 0.84) * pow(lit, 5.0) * (0.20 + 0.25 * power) * (1.0 - 0.6 * air);
        if (DROP) color *= mix(1.0, 0.25 + 1.0 * stage.shine, stage.air);
        // 石英的反光：每顆只有剛好對準燈的那一面會亮。
        float spark = pow(saturate(dot(n, normalize(LIGHT + float3(0, -0.6, 0.8)))), 60.0) * step(0.90, own.w);
        color += mix(tint, float3(1), 0.6) * spark * 0.55;

        // 只挑最後畫的一成沙子來閃，才不會被後面畫的蓋住。
        float glint = 0;
        for (int i = 0; i < 6 && float(id) > u.life.z * 0.9; i++) {
            float4 s = a.snaps[i];
            if (s.y <= 0 || s.x > 0.3) continue;
            float pick = dice(id, uint(s.w * 65535.0) + 977u).x;
            glint = max(glint, step(pick, 0.030 * s.y * a.clock.w) * s.y * exp(-s.x * 11.0) * (0.55 + 0.45 * own.x));
        }
        color = mix(color, mix(tint, float3(1), 0.55) * 1.15, saturate(glint * 1.6));

        GrainOut out;
        out.position = float4(at.xy / u.size.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        float size = u.size.w * (0.72 + 0.62 * own.x * own.x) * (at.z / u.view.z * u.camera.z) * (1.0 + 1.6 * g.at.z);
        out.size = glint > 0.05 ? max(size, 0.9 * u.size.z) * (1.5 + 7.0 * glint) : size;
        out.color = softClip(color);
        out.kind = float3(out.size, glint, edge_mask(at.xy / u.size.z, u.size.xy / u.size.z, DROP ? 7.0 + 9.0 * stage.air : 7.0));
        return out;
    }
    vertex GrainOut cymatics_grain_vertex(uint id [[vertex_id]], constant Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                                          constant GPUAudio &a [[buffer(2)]], texture2d<float> heap [[texture(0)]]) {
        return grain_point<false>(id, sand, Staged(), u, a, heap);
    }
    vertex GrainOut cymatics_grain_drop(uint id [[vertex_id]], constant Grain *sand [[buffer(0)]], constant Cymatics &u [[buffer(1)]],
                                        constant GPUAudio &a [[buffer(2)]], texture2d<float> heap [[texture(0)]], texture2d<float> field [[texture(1)]]) {
        return grain_point<true>(id, sand, staged(id, sand[id], u, field), u, a, heap);
    }
    fragment float4 cymatics_grain_fragment(GrainOut in [[stage_in]], float2 at [[point_coord]]) {
        float2 q = at * 2.0 - 1.0;
        float d = length(q), size = in.kind.x;
        if (in.kind.y > 0.05) {
            // 十字星芒：中心一點加上兩道細光。
            float core = exp(-d * d * 14.0);
            float2 b = abs(q);
            float star = (exp(-b.x * 16.0) * saturate(1.0 - b.y) + exp(-b.y * 16.0) * saturate(1.0 - b.x)) * 0.55;
            float m = saturate(core + star * saturate(1.0 - d));
            return float4(in.color, 1) * (m * in.kind.z);
        }
        float cover = saturate((1.0 - d) * max(size * 0.5, 0.75) + 0.35) * saturate(size * 0.62);
        // 夠大的顆粒看得出是球：背光側較暗。
        float round = 1.0 + saturate(size * 0.25 - 0.6) * dot(q, float2(-0.40, -0.30));
        return float4(in.color * round, 1) * (cover * in.kind.z);
    }
    """
}
