/// 探照燈的光束與照在空氣上的光斑；疊加進煙火的貼圖。
enum CityTouchShader {
    static let source = """
    struct CityBeam {
        float4 line;    // 燈座 x、y、照向的 x、y（設計點）
        float4 look;    // 0、1 光束，2 光斑；亮度、經過秒數、水面 y
        float4 color;
    };
    struct BeamOut { float4 position [[position]]; float2 at; };
    vertex BeamOut city_beam_vertex(uint vid [[vertex_id]], constant CityBeam &b [[buffer(0)]], constant CityView &view [[buffer(1)]]) {
        float2 side = float2(vid & 1 ? 1 : -1, vid & 2 ? 1 : -1), at;
        if (b.look.x > 1.5) {
            at = b.line.zw + side * float2(44, 30);
        } else {
            float2 along = b.line.zw - b.line.xy;
            float len = max(length(along), 1e-3);
            along /= len;
            at = side.y < 0 ? b.line.xy - along * 8.0 : b.line.xy + along * (len + 95.0);
            at += float2(-along.y, along.x) * side.x * (side.y < 0 ? 9.0 : 6.0 + (len + 95.0) * 0.10);
        }
        BeamOut out;
        out.at = at;
        out.position = float4(at / view.frame.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        return out;
    }
    // 整枝煙火都在樓的前面。
    fragment float4 city_spark_near(SparkOut in [[stage_in]]) {
        float d = in.across / in.color.a;
        float3 c = in.color.rgb * exp(-0.5 * d * d);
        return float4(c, max(c.r, max(c.g, c.b)));
    }
    // alpha 是光在大樓前面的部分。
    fragment float4 city_beam_fragment(BeamOut in [[stage_in]], constant CityBeam &b [[buffer(0)]]) {
        float2 at = in.at, drift = float2(b.look.z * 0.30, b.look.z * 0.05);
        // 空氣裡一團一團的薄霧，光束經過才看得到。
        float puff = fbm(at * float2(0.050, 0.085) + drift, 3);
        float light, front;
        if (b.look.x > 1.5) {
            float2 d = (at - b.line.zw) / float2(26, 17);
            float r2 = dot(d, d), cloud = smoothstep(0.30, 0.68, puff);
            light = exp(-r2 * 1.5) * (0.12 + 0.72 * cloud) * smoothstep(3.0, 1.6, r2 * 0.75);
            front = 0.55;
        } else {
            float2 along = b.line.zw - b.line.xy, from = at - b.line.xy;
            float len = max(length(along), 1e-3);
            along /= len;
            float s = dot(from, along), d = abs(dot(from, float2(-along.y, along.x)));
            float wide = 0.9 + max(s, 0.0) * 0.034, q = d / wide;
            // 中間實、邊緣俐落的光柱，越遠越散。
            light = (0.62 * exp(-q * q * q * q * 0.9) + 0.30 * exp(-q * q * 0.8)) * smoothstep(-0.5, 1.5, s);
            light *= (0.30 + 0.70 / (1.0 + s * 0.018)) * (0.60 + 0.75 * puff) * (1.0 - smoothstep(len + 10.0, len + 90.0, s));
            light = light * 0.85 + 2.6 * exp(-dot(from, from) / 5.0);
            front = 0.20;
        }
        light *= b.look.y * smoothstep(b.look.w + 1.0, b.look.w - 3.0, at.y);
        float3 c = b.color.rgb * light;
        return float4(c, max(c.r, max(c.g, c.b)) * front);
    }
    """
}
