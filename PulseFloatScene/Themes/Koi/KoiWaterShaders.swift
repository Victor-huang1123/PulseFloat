/// 會動的水：波動方程式、水面下的光，以及最後把水面、浮葉、岸石疊起來的合成。
enum KoiWaterShaders {
    static let source = """
    // MARK: 波動方程式
    struct KoiStep {
        float4 setup;       // 落水點數、造波器數、傳播係數、阻尼
        float4 world;       // 池子寬、高、每格的單位數
        float4 makers[8];   // 造波器：中心 x、半寬、力道、相位
        float4 sources[36]; // 落水點：xy、半徑、力道
    };
    // r 高度、g 速度。
    fragment float4 koi_wave(FullscreenOut in [[stage_in]], texture2d<float> state [[texture(0)]], texture2d<float> mask [[texture(1)]],
                             constant KoiStep &s [[buffer(0)]], constant int &first [[buffer(1)]]) {
        float2 t = 1.0 / float2(state.get_width(), state.get_height());
        float open = mask.sample(linearClamp, in.uv).g;
        if (open < 0.05) return float4(0);
        float2 c = state.sample(linearClamp, in.uv).rg;
        // 九點拉普拉斯，圓環才不會變成八角形；岸裡的鄰格不算，波就在岸邊反射。
        float sum = 0, drag = 0;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            if (x == 0 && y == 0) continue;
            float2 uv = in.uv + float2(x, y) * t;
            float weight = (x == 0 || y == 0 ? 0.6667 : 0.16667) * smoothstep(0.05, 0.5, mask.sample(linearClamp, uv).g);
            float2 near = state.sample(linearClamp, uv).rg - c;
            sum += weight * near.r;
            drag += weight * near.g;
        }
        float v = (c.g + s.setup.z * sum + 0.035 * drag) * s.setup.w;
        float2 p = in.uv * s.world.xy;
        if (first > 0) {
            int count = int(s.setup.x);
            for (int i = 0; i < count; i++) {
                float4 o = s.sources[i];
                float2 d = (p - o.xy) / max(o.z, s.world.z);
                float q = dot(d, d);
                // 中央下陷、周圍隆起，總水量不變。
                if (q < 9) v -= o.w * (1 - q) * exp(-q);
            }
        }
        float row = exp(-pow((p.y - 13.0) / 4.5, 2.0));
        if (row > 0.01) {
            int makers = int(s.setup.y);
            for (int i = 0; i < makers; i++) {
                float4 m = s.makers[i];
                float w = (p.x - m.x) / m.y;
                v += row * m.z * exp(-w * w) * sin(m.w + w * 1.3);
            }
        }
        float h = (c.r + v) * 0.9992;
        return float4(clamp(h, -6.0, 6.0), clamp(v, -3.0, 3.0), 0, 0);
    }

    // MARK: 水面下
    inline float koi_height(texture2d<float> water, float2 uv, float live) { return water.sample(linearClamp, uv).r * live; }

    fragment float4 koi_under(FullscreenOut in [[stage_in]], texture2d<float> bottom [[texture(0)]], texture2d<float> tile [[texture(1)]],
                              texture2d<float> water [[texture(2)]], constant KoiFrame &f [[buffer(0)]]) {
        float2 p = in.uv * f.world.xy;
        float4 base = bottom.sample(linearClamp, in.uv);
        float net = koi_caustic(tile, p, f);
        float focus = 0;
        if (f.world.w > 0) {
            float2 e = 1.6 / f.world.xy;
            float c = koi_height(water, in.uv, f.world.w);
            focus = 4 * c - koi_height(water, in.uv + float2(e.x, 0), f.world.w) - koi_height(water, in.uv - float2(e.x, 0), f.world.w)
                  - koi_height(water, in.uv + float2(0, e.y), f.world.w) - koi_height(water, in.uv - float2(0, e.y), f.world.w);
        }
        float band = koi_band(f, in.uv.x);
        // 頻譜：每個頻段由上緣往下照亮一段水，越響照得越深。
        float reach = 14 + 150 * band;
        float gain = f.light.x * (0.50 + 0.30 * band + 1.55 * band * (1 - smoothstep(reach * 0.35, reach, p.y)) * f.world.w);
        // 波峰像透鏡，把光聚在正下方。
        float light = net * gain + clamp(focus * 1.5, -0.25, 1.1) * (0.4 + 0.6 * min(f.look.x, 1.0));
        float3 color = base.rgb * (0.82 + 0.75 * max(light, -0.4) * base.a) + mix(f.glint.rgb, f.gold.rgb, 0.22) * max(light, 0.0) * base.a * 0.13;
        // 龍在場時池子退到暗處，光都留給牠。
        color *= 1 - 0.30 * f.look.w;
        // 漩渦中心的水比較深。
        float2 v = (p - f.vortex.xy) / float2(1.5, 1);
        color *= 1 - 0.55 * f.vortex.z * exp(-dot(v, v) / 420.0);
        return float4(color, 1);
    }

    // MARK: 合成
    // touched：手指碰著水面的那一種（KoiTouchShaders）；平常的那一種一個算式也不多。
    template <bool touched>
    inline float4 koi_compose(FullscreenOut in, texture2d<float> under, texture2d<float> water, texture2d<float> flora, texture2d<float> shore,
                              texture2d<float> mask, texture2d<float> front, constant KoiFrame &f, constant GPUAudio &audio, constant KoiTouch *hand) {
        float2 p = in.uv * f.world.xy;
        float4 edge = mask.sample(linearClamp, in.uv);
        float live = f.world.w;
        float2 slope = float2(0), swell = float2(0);
        float3 light = float3(0);
        float height = 0, lamp = 0;
        if (live > 0) {
            float2 e = 1.0 / f.world.xy;
            // 貼著岸的格子沒有水，差分在那裡會斷開，淡掉才不會描出一圈黑邊。
            float open = smoothstep(0.35, 1.0, edge.g);
            slope = open * float2(koi_height(water, in.uv + float2(e.x, 0), live) - koi_height(water, in.uv - float2(e.x, 0), live),
                           koi_height(water, in.uv + float2(0, e.y), live) - koi_height(water, in.uv - float2(0, e.y), live)) * 0.5;
            height = koi_height(water, in.uv, live);
            float2 w = 7.0 / f.world.xy;
            swell = open * float2(koi_height(water, in.uv + float2(w.x, 0), live) - koi_height(water, in.uv - float2(w.x, 0), live),
                           koi_height(water, in.uv + float2(0, w.y), live) - koi_height(water, in.uv - float2(0, w.y), live));
            // 剛落下的漣漪另外用解析式畫，任何尺寸都是銳利的一圈光。
            for (int i = 0; i < 12; i++) {
                float4 o = f.drops[i];
                if (o.w <= 0) continue;
                float2 d = p - o.xy;
                float r = length(d), big = i < 6 ? 1.0 : 0.0;
                float life = mix(0.42, 1.05, big * o.w), t = o.z / life;
                if (t >= 1) continue;
                float radius = 2.0 + 116 * o.z * (1.0 + 0.35 * exp(-o.z * 9));
                float width = mix(1.1, 1.8, big) + o.z * 3.0;
                float x = (r - radius) / width;
                float fade = (1 - t) * (1 - t) * o.w * live;
                float ring = exp(-x * x), inner = exp(-pow((r - radius * 0.62) / (width * 0.8), 2.0));
                slope += d / max(r, 0.5) * (-x * ring) * fade * 0.55;
                // 光從左上來：朝光的那一段比較亮。
                float facing = 0.62 + 0.38 * dot(d / max(r, 0.5), float2(-0.55, -0.83));
                light += f.glint.rgb * (ring * facing * 1.5 + inner * 0.38 * big) * fade * mix(0.60, 1.0, big);
                // 那滴光照亮周圍的池底，隨著水圈散開、變暗。
                float spread = 17 + 95 * o.z;
                lamp += big * o.w * live * exp(-r * r / (spread * spread)) * exp(-o.z * 5.5);
                float core = exp(-r * r / mix(6.0, 34.0, big * o.w)) * exp(-o.z * 11);
                light += mix(f.glint.rgb, f.gold.rgb, 0.45 * big) * core * o.w * mix(0.9, 2.3, big);
            }
            if (touched) koi_hand_rings(p, *hand, f, live, slope, light);
        }
        // 躍出水面的那一下：一圈水冠立起、散開，後面跟著掃過全池的大浪。
        if (f.surge.w > 0 && f.surge.z < 1.1) {
            float2 d = p - f.surge.xy;
            float r = length(d), age = f.surge.z, turn = atan2(d.y, d.x);
            float2 n = d / max(r, 0.5);
            float2 lap = float2(cos(turn), sin(turn));
            float ragged = vnoise(lap * 2.6 + 20) + 0.5 * vnoise(lap * 6.5 + 70);
            float front = 14 + 330 * age * (1 - 0.22 * age), x = (r - front) / (3.5 + 11 * age), fade = pow(1 - age / 1.1, 2.0) * f.surge.w;
            slope += n * (-x * exp(-x * x)) * fade * 1.5;
            light += mix(f.gold.rgb, f.glint.rgb, 0.45) * exp(-x * x) * fade * (0.75 + 0.35 * dot(n, float2(-0.55, -0.83)));
            float crown = 12 + 120 * age * (0.55 + 0.6 * ragged), y = (r - crown) / (1.6 + 5 * age);
            float wall = exp(-y * y) + 0.45 * smoothstep(crown, 9.0, r) * pow(saturate(ragged - 0.25), 2.0);
            light += mix(f.glint.rgb, f.gold.rgb, 0.30) * wall * exp(-age * 6.5) * f.surge.w * 1.25;
        }
        // 漩渦：對數螺旋的水紋，越近中心越陡。
        if (f.vortex.z > 0) {
            float2 d = (p - f.vortex.xy) / float2(1.5, 1);
            float r = length(d) + 0.5, turn = atan2(d.y, d.x);
            float arms = cos(turn * 3 - log(r) * 5.2 + f.vortex.w);
            float reach = exp(-r * r / 5200.0) * smoothstep(1.0, 9.0, r);
            float2 tangent = float2(-d.y, d.x) / r;
            slope += (d / r * 0.50 + tangent * 0.16) * arms * reach * f.vortex.z;
            slope -= d / r * f.vortex.z * 0.42 * exp(-r * r / 260.0);
            light += f.glint.rgb * pow(saturate(arms), 9.0) * reach * f.vortex.z * 0.62;
        }
        if (touched) lamp += koi_hand_lamp(p, *hand);
        float2 bend = clamp(-slope * 10.0, -5.0, 5.0) / f.world.xy;
        float3 color;
        if (f.look.x > 1.5) {
            // 折射的一點點色散：波前才有虹邊。
            color = float3(under.sample(linearClamp, in.uv + bend * 0.93).r, under.sample(linearClamp, in.uv + bend).g, under.sample(linearClamp, in.uv + bend * 1.08).b);
        } else {
            color = under.sample(linearClamp, in.uv + bend).rgb;
        }
        color = color * (1 + 2.1 * lamp) + mix(f.glint.rgb, f.gold.rgb, 0.4) * lamp * 0.13;
        // 天光：平靜時是一大片柔和的倒影，波面把它切成明暗的紋。
        float2 look = in.uv + clamp(slope, -0.8, 0.8) * float2(0.16, 0.42);
        float cloud = fbm(look * float2(3.2, 2.1) + 4.0, 3);
        float dusk = smoothstep(0.30, 0.78, cloud * 0.75 + 0.42 * (1 - look.y) * (0.45 + 0.55 * look.x));
        color = mix(color, f.sky.rgb, dusk * 0.10);
        // 最後的夕照：左上一抹暖光，跟著波面晃。
        float2 west = (look - float2(0.20, 0.02)) * float2(1.5, 1.0);
        color += mix(f.sky.rgb, f.lotus.rgb, 0.60) * 0.15 * exp(-dot(west, west) * 5.0) * (0.55 + 0.9 * cloud);
        float tilt = dot(slope, float2(-0.55, -0.83));
        color += f.sky.rgb * max(tilt, 0.0) * 0.55;
        color *= 1 - 0.30 * saturate(-tilt * 1.5);
        float2 h = slope * 2.6 - float2(-0.42, -0.60);
        color += mix(f.glint.rgb, f.gold.rgb, 0.45) * (0.85 * exp(-dot(h, h) * 26.0)) * saturate(length(slope) * 5);
        color += f.sky.rgb * height * 0.022;
        // 大鼓落下時，整池的光只微微抬高一點。
        color *= 1 + 0.10 * f.light.y;
        // 岸邊水淺，貼著石頭有一線天光。
        float lip = exp(-pow((edge.b * 24 - 3.2) / 1.5, 2.0));
        color += f.sky.rgb * lip * 0.24 * edge.r;
        color += light * edge.g;
        float body = edge.r * 0.93;
        float4 out = float4(softClip(color), 1) * body;
        // 浮葉隨著長波起伏，斜面跟著明暗。
        float2 drift = clamp(-swell * 1.3, -3.0, 3.0) / f.world.xy;
        if (touched) drift -= koi_hand_leaves(p, *hand) / f.world.xy;
        float4 leaf = flora.sample(linearClamp, in.uv + drift);
        if (leaf.a > 0) {
            leaf.rgb *= 1 + clamp(dot(swell, float2(-0.55, -0.83)) * 0.55, -0.35, 0.5);
            leaf.rgb += leaf.a * light * 0.12;
            out = leaf + out * (1 - leaf.a);
        }
        if (touched) out = koi_hand_food(p, *hand, f, out);
        out.rgb *= 1 - 0.35 * edge.a * (1 - leaf.a);
        float4 rock = shore.sample(linearClamp, in.uv);
        rock.rgb += rock.a * light * 0.10;
        out = rock + out * (1 - rock.a);
        float2 at = in.position.xy / audio.view.z;
        float rim = edge_mask(at, audio.view.xy / audio.view.z, 6);
        if (f.look.z > 0) {
            float4 top = front.sample(linearClamp, in.uv);
            // 前景在池外也可以畫，只在視窗邊緣淡出。
            top.rgb = softClip(top.rgb);
            out = top + out * (1 - saturate(top.a));
        }
        return dither(out * rim, in.position.xy);
    }

    fragment float4 koi_surface(FullscreenOut in [[stage_in]], texture2d<float> under [[texture(0)]], texture2d<float> water [[texture(1)]],
                                texture2d<float> flora [[texture(2)]], texture2d<float> shore [[texture(3)]], texture2d<float> mask [[texture(4)]],
                                texture2d<float> front [[texture(5)]], constant KoiFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        return koi_compose<false>(in, under, water, flora, shore, mask, front, f, audio, nullptr);
    }
    fragment float4 koi_surface_touch(FullscreenOut in [[stage_in]], texture2d<float> under [[texture(0)]], texture2d<float> water [[texture(1)]],
                                      texture2d<float> flora [[texture(2)]], texture2d<float> shore [[texture(3)]], texture2d<float> mask [[texture(4)]],
                                      texture2d<float> front [[texture(5)]], constant KoiFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                      constant KoiTouch *hand [[buffer(2)]]) {
        return koi_compose<true>(in, under, water, flora, shore, mask, front, f, audio, hand);
    }
    """
}
