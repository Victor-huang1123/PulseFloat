/// 爆點效果的著色器；參數與順序見 `MomentPass.Uniforms`。
enum MomentShaders {
    static let source = GPUShader("""
    struct MomentUniforms { float4 view, pulse, accent; };

    fragment float4 moment_shock(FullscreenOut in [[stage_in]], texture2d<float> stage [[texture(0)]], constant MomentUniforms &u [[buffer(0)]]) {
        float2 size = u.view.xy, q = (in.uv - 0.5) * size / size.y;
        float t = u.view.w / u.pulse.z, power = u.pulse.x;
        // 往前一衝，再由欠阻尼的彈簧拉回。
        float punch = 1.0 + 0.06 * power * exp(-t * 5.0) * cos(t * 9.0);
        float r = length(q), reach = (size.x / size.y) * 0.62 * (1.0 - pow(1.0 - t, 2.4));
        float band = exp(-pow((r - reach) / 0.09, 2.0)) * (1.0 - t);
        float2 push = r > 1e-4 ? q / r * band * 0.055 * power : float2(0);
        float2 base = (q / punch - push) * size.y / size + 0.5, split = push * size.y / size * 0.35;
        float4 c = stage.sample(linearZero, base);
        c.r = stage.sample(linearZero, base - split).r;
        c.b = stage.sample(linearZero, base + split).b;
        c.a = max(c.a, max(c.r, max(c.g, c.b)));
        float3 light = u.accent.rgb * band * 0.35 * power * edge_mask(in.position.xy / u.view.z, size / u.view.z, 14.0);
        float a = max(light.r, max(light.g, light.b));
        return float4(light, a) + c * (1.0 - a);
    }
    """)
}
