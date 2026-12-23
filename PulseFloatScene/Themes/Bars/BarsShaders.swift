/// 直條主題的 MSL。整個畫面是一個以柱位查表的 fragment shader：
/// 每個像素只算自己那一柱（倒影再算一次鏡射後的位置），所以柱數不影響成本，倒影也能跟著水波位移。
/// 樣板參數 Q 是畫質（0 低、1 中、2 高），編譯時就把用不到的細節拿掉。
enum BarsShaders {
    static let source = GPUShader("""
    struct Band {
        float4 shape;  // 柱高 pt、帽底高 pt、帽子不透明度、響度 0…1
        float4 state;  // 基線起伏 pt（往上為正）、帽子的亮度、柱頂的亮度、保留
        float4 body, hot, wall, deep, glow;
        float4 place;  // 爆點時柱子自己的位置：中心 x pt、寬度 pt、拖在內側的光 pt（往右飛為正）、熱度 0…1
    };
    struct Bars {
        float4 view;    // 寬、高 pt，每 pt 像素數，光暈強度
        float4 grid;    // 第一格的左緣、每柱間距、柱寬、柱數
        float4 rail;    // 基線 y、最高柱高、模式（0 無倒影、1 倒影、2 鏡像）、細節（0 縮圖、1 完整）
        float4 gas;     // 音訊時鐘、activity、線條粗細倍率（大視窗較粗）、波的數量
        float4 cap;     // 峰值帽的厚度 pt；爆點的光波離中央多遠（半寬的倍數）、亮度；保留
        float4 wave[6]; // 波前位置、亮度、光能爬多高（最高柱高的倍數）、保留
        float4 tail[6]; // 1/前緣寬、1/尾流寬、斜度、保留
    };
    struct Ink { float4 color; float3 light; };

    inline void lay(thread Ink &ink, float3 color, float alpha, float3 light) {
        ink.color = float4(color * alpha, alpha) + ink.color * (1 - alpha);
        ink.light = light + ink.light * (1 - alpha);
    }

    // 樣板參數 W：爆點與張力期間柱子各自移動，改用 place 查位置；平常編譯成等距的版本，不多花時間。
    // 回傳 x 位置落在第幾格（連續），以及這裡相鄰兩柱的間距 pt。
    template <bool W>
    inline float2 bars_slot(float px, constant Bars &u, const device Band *bands) {
        if (!W || u.grid.w < 2) { return float2((px - u.grid.x) / u.grid.y, u.grid.y); }
        int low = 0, high = int(u.grid.w) - 1;
        while (high - low > 1) {
            int middle = (low + high) / 2;
            if (bands[middle].place.x <= px) { low = middle; } else { high = middle; }
        }
        float left = bands[low].place.x, gap = max(bands[high].place.x - left, 0.05);
        return float2(float(low) + 0.5 + (px - left) / gap, gap);
    }

    // 橫向 x 0…1、離柱底 rise（最高柱高的倍數）處行進波的光：x 是尾流的亮度，y 是波峰的白熱程度。
    template <bool W>
    inline float2 bars_wave(float x, float rise, constant Bars &u) {
        float2 sum = 0;
        if (W && u.cap.z > 0) {
            // 爆點的光波：由中央往兩側，光拖在後面。
            float d = u.cap.y - abs(x - 0.5) * 2 - 0.1 * rise, near = d / 0.035;
            sum += u.cap.z * (1 - 0.6 * saturate(rise)) * float2(d < 0 ? exp(-near * near) : exp(-d / 0.16), exp(-(near - 0.8) * (near - 0.8) * 0.5));
        }
        int count = int(u.gas.w);
        for (int i = 0; i < count; i++) {
            float4 w = u.wave[i], t = u.tail[i];
            float d = w.x - x - t.z * rise, near = d * t.x, crest = near - 0.7;
            crest *= crest < 0 ? 0.85 : 0.42;
            float power = w.y * (1 - smoothstep(0.4 * w.z, w.z, rise));
            sum += power * float2(d < 0 ? exp(-near * near) : exp(-d * t.y), exp(-crest * crest));
        }
        return 1 - exp(-float2(1.2, 1.4) * sum);
    }

    // 圓角矩形，上下緣各自的圓角。
    inline float bars_box(float2 q, float hw, float y0, float y1, float topR, float bottomR) {
        float2 c = float2(q.x, q.y - 0.5 * (y0 + y1)), b = float2(hw, 0.5 * (y1 - y0));
        return sdBox(c, b, c.y > 0 ? topR : bottomR);
    }

    // 一支裝著光的玻璃管：q 是相對柱底中心的位置（y 往上），k 是每 pt 的邊緣銳利度，lit 是這個高度的波光。
    // 芯可以淡到近白，管壁一定是飽和的本色，淺色桌布上才有輪廓。
    template <int Q, bool W>
    inline Ink bars_tube(float2 q, const device Band &b, constant Bars &u, float k, float2 lit, float slot) {
        Ink ink = { float4(0), float3(0) };
        float hw = (W ? b.place.y : u.grid.z) * 0.5, h = b.shape.x, detail = u.rail.w, unit = u.gas.z;

        // 液面以上、帽子以下的空管：很薄的餘光，往上散掉。
        if (detail > 0 && b.shape.y > h + 1 && q.y > h - hw && q.y < b.shape.y) {
            float t = saturate((q.y - h) / (b.shape.y - h));
            lay(ink, b.glow.rgb, saturate(0.5 - (abs(q.x) - hw) * k) * (0.04 + 0.16 * (1 - t) * (1 - t)) * b.shape.z, float3(0));
        }

        // 矮柱（靜音時）是一顆圓珠，高柱才有完整的明暗。
        float tall = smoothstep(2.6 * hw, 12 * hw, h), dome = min(min(hw, 5 * unit), h * 0.5);
        float d = bars_box(q, hw, 0, h, dome, mix(dome, min(dome, 1.5 * unit), tall));
        float cover = saturate(0.5 - d * k);
        if (cover > 0) {
            float s = saturate(q.y / max(h, 1e-3));
            float wall = (1 - smoothstep(0.1, max(0.2, min(1.3 * unit, 0.65 * hw)), -d)) * detail;
            float3 core = mix(b.deep.rgb, b.body.rgb, mix(0.6 + 0.4 * s, smoothstep(0.0, 0.7, s), tall));
            core = mix(core, b.hot.rgb, 0.35 * smoothstep(0.55, 1.0, s) * tall);
            // 縮圖的柱子太細、沒有管壁，改讓整支染上管壁的顏色。
            core = mix(b.wall.rgb, core, detail > 0 ? 1.0 : 0.55);
            float a = mix(mix(0.95, 0.7, tall), 0.97, sqrt(s));
            if (Q > 0 && detail > 0) {
                // 管內緩緩上升的氣體；跨柱連續，像同一片極光。
                float flow = vnoise(float2(slot * 0.16 + u.gas.x * 0.35, q.y * 0.034 / unit - u.gas.x * 0.8 + slot * 0.21));
                core = mix(core, b.hot.rgb, smoothstep(0.35, 1.0, flow) * 0.35 * u.gas.y * tall * s);
                // 左側一道內反光。
                float sheen = (q.x / hw + 0.34) / 0.22;
                core = mix(core, b.hot.rgb, exp(-sheen * sheen) * smoothstep(0.02, 0.3, s) * 0.3);
            }
            float3 c = mix(core, mix(b.deep.rgb, b.wall.rgb, mix(1.0, smoothstep(0.0, 0.5, s), tall)), 0.88 * wall);
            a += (1 - a) * wall * 0.6;
            // 液面：管壁裡面一彎亮光，高頻打擊時閃一下。
            float lip = smoothstep(h - 3.4 * unit, h - 1.2 * unit, q.y) * (1 - wall) * mix(0.35, 1.0, tall);
            float glint = b.state.z * smoothstep(h - 10 * unit, h, q.y);
            c = mix(c, b.hot.rgb, lip * 0.85);
            c = mix(c, mix(float3(1), b.glow.rgb, wall), glint * 0.9);
            // 行進波：尾流把整管染成飽和的本色；波峰的芯是白熱的，管壁留著顏色。
            // 中性配色（wall.w 為 1）的光暈接近白色，管壁改留原本的深色，淺色桌布上波峰裡的柱子才有輪廓。
            float3 rim = mix(b.glow.rgb, b.wall.rgb, b.wall.w);
            c = mix(c, mix(b.hot.rgb, rim, 0.4 + 0.6 * wall), lit.x * 0.65 * (1 - lip));
            c = mix(c, mix(float3(1), rim, mix(0.9, 1.0, b.wall.w) * wall), lit.y * 0.92);
            a = mix(a, 1.0, max(max(lit.x * 0.9, lit.y), max(lip, glint)));
            float power = 0.04 + b.shape.w * (0.08 + 0.55 * s * s + 0.5 * lip) + 0.4 * lit.x + 1.1 * lit.y + 1.2 * glint;
            if (W) {
                // 張力越高管芯越燙；管壁留著飽和的顏色，淺色桌布上才不會挖空。
                float heat = b.place.w * (0.35 + 0.65 * s);
                c = mix(c, mix(b.hot.rgb, rim, saturate(0.25 + 0.75 * wall)), saturate(heat * 0.95));
                a = mix(a, 1.0, saturate(heat));
                power += heat * 1.1;
            }
            lay(ink, c, a * cover, b.glow.rgb * power * cover);
        }

        // 峰值帽：外緣是管壁的顏色、上半有一線亮光的小膠囊。
        float thick = u.cap.x;
        if (b.shape.z > 0 && q.y > b.shape.y - 1 && q.y < b.shape.y + thick + 1) {
            float dc = sdBox(q - float2(0, b.shape.y + thick * 0.5), float2(hw, thick * 0.5), min(hw, thick * 0.5));
            float a = saturate(0.5 - dc * k) * b.shape.z;
            float inner = mix(0.6, smoothstep(0.1, 0.9 * unit, -dc), detail), flash = saturate(max(b.state.y, b.state.z) + lit.y * 0.8);
            float3 c = mix(b.wall.rgb, b.hot.rgb, inner * mix(0.2, 0.88, smoothstep(0.42, 0.7, (q.y - b.shape.y) / thick)));
            c = mix(c, mix(b.glow.rgb, float3(1), inner), flash * 0.9);
            lay(ink, c, a, b.glow.rgb * a * (0.25 + 1.6 * flash));
        }
        return ink;
    }

    // 倒影的一個取樣：只有輪廓、漸層、帽子與波光。soft 是邊緣糊掉的半徑 pt（橫、直）。
    template <bool W>
    inline Ink bars_image(float slot, float y, float2 soft, float2 lit, float pitch, const device Band *bands, constant Bars &u) {
        Ink ink = { float4(0), float3(0) };
        int m = int(floor(slot));
        if (m < 0 || m >= int(u.grid.w)) return ink;
        const device Band &b = bands[m];
        float hw = (W ? b.place.y : u.grid.z) * 0.5, h = b.shape.x, unit = u.gas.z, across = abs(slot - float(m) - 0.5) * pitch;
        float s = saturate(y / max(h, 1e-3)), tall = smoothstep(2.6 * hw, 12 * hw, h), dome = min(min(hw, 5 * unit), h * 0.5);
        // 這個高度的半寬：兩端跟本體一樣是圓的。
        float round_ = s > 0.5 ? dome : mix(dome, min(dome, 1.5 * unit), tall), over = max(round_ - (s > 0.5 ? h - y : y), 0.0);
        float reach = hw - round_ + sqrt(max(round_ * round_ - over * over, 0.0));
        float side = 1 - smoothstep(reach - soft.x, reach + soft.x, across);
        float tube = side * (1 - smoothstep(h - soft.y, h + soft.y, y)) * smoothstep(-soft.y, soft.y, y);
        // 映像比本體暗，淡色直接變暗會發灰，所以乘上光暈的顏色讓它維持本色。
        float3 c = mix(b.deep.rgb, b.body.rgb, mix(0.6 + 0.4 * s, smoothstep(0.0, 0.7, s), tall));
        c = mix(c, b.hot.rgb, saturate(lit.x * 0.3 + lit.y * 0.7)) * mix(b.glow.rgb, float3(1), 0.3 + 0.4 * lit.y);
        float cap = (1 - smoothstep(hw - soft.x, hw + soft.x, across)) * (1 - smoothstep(1.0, 1.0 + soft.y, abs(y - b.shape.y - 0.5 * u.cap.x))) * b.shape.z;
        lay(ink, b.glow.rgb, cap * 0.4, float3(0));
        lay(ink, c, tube * mix(0.8, 1.0, s), b.glow.rgb * tube * (0.05 + 0.2 * lit.x + 0.35 * lit.y));
        return ink;
    }

    // 倒影：像擦亮的黑玻璃，離得越遠越糊。貼著基線時 1:1（靜音的圓珠映出來還是圓的），往下逐漸壓縮到四成。
    // 低、中畫質用一個取樣，糊的部分靠放寬的邊緣；高畫質真的取一圈平均。
    template <int Q, bool W>
    inline Ink bars_mirror(float slot, float depth, float2 lit, float pitch, const device Band *bands, constant Bars &u) {
        float d = max(depth, 0.0), near = 8 / (d + 8), blur = 0.25 + 0.075 * d;
        float y = depth * (1 + 1.4 * (1 - near)), slope = 1 + 1.4 * (1 - near * near);
        if (Q < 2) { return bars_image<W>(slot, y, float2(blur, blur * slope), lit, pitch, bands, u); }
        Ink sum = { float4(0), float3(0) };
        float soft = 0.25 + 0.5 * blur;
        for (int i = 0; i < 10; i++) {
            float r = sqrt((float(i) + 0.5) / 10) * 1.9 * blur, angle = float(i) * 2.399963;
            Ink one = bars_image<W>(slot + r * cos(angle) / pitch, y + r * sin(angle) * slope, float2(soft, soft * slope), lit, pitch, bands, u);
            sum.color += one.color;
            sum.light += one.light;
        }
        sum.color /= 10;
        sum.light /= 10;
        return sum;
    }

    template <int Q, bool W>
    inline Ink bars_scene(float2 p, constant Bars &u, const device Band *bands) {
        Ink ink = { float4(0), float3(0) };
        int count = int(u.grid.w);
        float2 place = bars_slot<W>(p.x, u, bands);
        float slot = place.x, pitch = place.y, x = slot / max(u.grid.w, 1.0), k = u.view.z, unit = u.gas.z;

        // 相鄰兩柱與之間的位置；基線在兩柱之間連續起伏，玻璃管與帽子則是整支一起抬升，不會跟著彎。
        float between = clamp(slot - 0.5, 0.0, max(u.grid.w - 1, 0.0));
        int i = int(between), j = min(i + 1, max(count - 1, 0)), m = clamp(int(floor(slot)), 0, max(count - 1, 0));
        between = smoothstep(0.0, 1.0, between - float(i));
        float up = u.rail.x - mix(bands[i].state.x, bands[j].state.x, between) - p.y, across = (slot - float(m) - 0.5) * pitch;
        bool mirrored = u.rail.z > 1.5, inside = count > 0 && slot >= 0 && slot < float(count);
        float own = abs(across) < 0.5 * (W ? bands[m].place.y : u.grid.z) + 1 / k ? u.rail.x - bands[m].state.x - p.y : up;
        float gap = u.rail.w > 0 ? 1.5 : 0.5, y = (mirrored ? abs(own) : own) - gap;

        if (inside && y > -1) {
            // 柱與柱之間很深的本色：深色桌布上幾乎看不見，淺色桌布上淡色的柱子才有東西襯著。靜音的圓珠之間不需要。
            float top = min(bands[i].shape.x, bands[j].shape.x), shade = 0.42 * u.rail.w * smoothstep(5.0, 30.0 * unit, top);
            shade *= step(0.5, slot) * step(slot, u.grid.w - 0.5) * (1 - smoothstep(top - 12 * unit, top, y)) * step(0.0, y);
            lay(ink, mix(bands[i].deep.rgb, bands[j].deep.rgb, between) * 0.8, shade, float3(0));
            if (W) {
                // 柱子往外飛時拖在內側的光：外側那一柱的本色，離它越遠越淡，靠近柱頂最亮。
                int outer = p.x > u.view.x * 0.5 ? j : i;
                float reach = abs(bands[outer].place.z), high = bands[outer].shape.x;
                if (reach > 0.2) {
                    float streak = exp(-abs(p.x - bands[outer].place.x) / reach) * saturate(reach / 4) * smoothstep(-0.1, 0.9, y / high) * (1 - smoothstep(high - 3, high, y));
                    lay(ink, bands[outer].glow.rgb, streak * 0.75, bands[outer].glow.rgb * streak * 0.4);
                }
            }
            float2 lit = bars_wave<W>(x, max(y, 0.0) / u.rail.y, u);
            Ink tube = bars_tube<Q, W>(float2(across, y), bands[m], u, k, lit, slot);
            ink.color = tube.color + ink.color * (1 - tube.color.a);
            ink.light = W ? tube.light + ink.light * (1 - tube.color.a) : tube.light;
        } else if (count > 0 && y < 0 && u.rail.z == 1 && abs(x - 0.5) < 0.5 + 1.5 / u.grid.w) {
            // 倒影：越深越淡越糊，並隨波前左右晃動。
            float depth = -up - gap, room = max(u.view.y - u.rail.x, 1.0);
            if (depth > -1) {
                float2 foot = bars_wave<W>(x, 0, u);
                float sway = foot.x * 1.3 * unit * sin(depth * 0.32 / unit - x * 21.0) * saturate(depth / 12.0);
                Ink image = bars_mirror<Q, W>(slot + sway / pitch, depth, foot, pitch, bands, u);
                float dim = exp(-3.4 * max(depth, 0.0) / room) * (1 - smoothstep(0.5, 0.9, depth / room));
                ink.color = image.color * (W ? 0.5 + 0.4 * saturate(foot.x) : 0.5) * dim;
                ink.light = image.light * (W ? 1 + 2 * foot.x : 1.0) * dim;
            }
        }

        // 基線：一道細光，波經過時變亮，兩端淡出。柱子收攏時留在原地、暗下來，等它們回來。
        float still = 1;
        if (W) {
            still = 0.4 + 0.6 * smoothstep(-0.5, 1.5, min(slot, u.grid.w - slot));
            x = (p.x - u.grid.x) / (u.grid.y * max(u.grid.w, 1.0));
        }
        float line = saturate(0.5 - (abs(up) - 0.5 * unit) * k) * smoothstep(-0.028, 0.02, x) * (1 - smoothstep(0.98, 1.028, x));
        if (W) { line *= still; }
        if (line > 0) {
            float2 foot = bars_wave<W>(saturate(x), 0, u);
            float3 glow = bands[i].glow.rgb;
            // 只提亮一半：在淺色桌布上，波峰處的線仍然看得見。
            lay(ink, mix(bands[i].wall.rgb, bands[i].hot.rgb, 0.5 * foot.y), line * mix(0.55, 1.0, saturate(foot.x + foot.y)),
                glow * line * (0.08 + 1.2 * foot.x + 1.2 * foot.y));
        }
        return ink;
    }

    // 視窗圓角邊緣內側淡出，光暈不會切出矩形。
    inline float bars_vignette(float2 p, float2 size, float feather) {
        float d = -sdBox(p - size * 0.5, size * 0.5, min(14.0, 0.2 * min(size.x, size.y)));
        return smoothstep(0.0, feather, d);
    }

    // 發光來源（縮小的解析度）。
    fragment float4 bars_light(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene<0, false>(in.uv * u.view.xy, u, bands).light, 0);
    }
    fragment float4 bars_light_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene<0, true>(in.uv * u.view.xy, u, bands).light, 0);
    }

    // 低畫質的光暈：在八分之一解析度上用螺旋取樣一次做完，形狀接近 GlowPass 的四級相加，但只要一個 pass。
    fragment float4 bars_halo(FullscreenOut in [[stage_in]], texture2d<float> light [[texture(0)]]) {
        float2 texel = 1.0 / float2(light.get_width(), light.get_height());
        float3 sum = 0;
        for (int i = 0; i < 28; i++) {
            float r = 7.0 * (float(i) + 0.5) / 28, angle = float(i) * 2.399963;
            float4 falloff = float4(0.31, 0.08, 0.014, 0.0025) * exp(-r * r / float4(0.72, 2.0, 8.0, 32.0));
            sum += light.sample(linearZero, in.uv + float2(cos(angle), sin(angle)) * r * texel).rgb * dot(falloff, 1.0) * r;
        }
        return float4(sum * TAU * 7.0 / 28, 0);
    }

    // 光暈墊在最底層，柱身疊在上面才保持銳利。
    template <int Q, bool W>
    inline float4 bars_compose(FullscreenOut in, constant Bars &u, const device Band *bands, texture2d<float> bloom) {
        float2 p = in.uv * u.view.xy;
        float room = min(u.view.x, u.view.y), edge = u.rail.w > 0 ? min(5.0, room * 0.05) : 0.01;
        float3 g = 1 - exp(-bloom.sample(linearZero, in.uv).rgb * u.view.w);
        // alpha 等於最亮的通道：淺色桌布上是有顏色的光，不是灰影也不會洗白。
        float4 c = float4(g, max(g.r, max(g.g, g.b))) * bars_vignette(p, u.view.xy, min(16.0, room * 0.12));
        float4 ink = bars_scene<Q, W>(p, u, bands).color * bars_vignette(p, u.view.xy, edge);
        return dither(ink + c * (1 - ink.a), in.position.xy);
    }
    fragment float4 bars_main_low(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, false>(in, u, bands, bloom); }
    fragment float4 bars_main_medium(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, false>(in, u, bands, bloom); }
    fragment float4 bars_main_high(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, false>(in, u, bands, bloom); }
    fragment float4 bars_main_low_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, true>(in, u, bands, bloom); }
    fragment float4 bars_main_medium_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, true>(in, u, bands, bloom); }
    fragment float4 bars_main_high_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, true>(in, u, bands, bloom); }

    // MARK: 火花與高音閃點
    struct Mote {
        float4 a;          // 火花：頭的位置、速度 pt/s；閃點：中心
        float4 b;          // 半徑 pt、不透明度、種類（0 火花、0.25 彗星、1 閃點）、發光強度
        float4 c;          // 火花：尾巴有幾秒長、重力 pt/s²、白熱程度 0…1、橫向的加速度 pt/s²
        float4 hot, edge, glow;
    };
    struct MoteOut {
        float4 position [[position]];
        float2 p;               // 視窗位置 pt
        float2 q;               // 火花：離頭多遠（往尾巴為正）、離軌跡多遠 pt；閃點：相對中心的位置 ÷ 半徑
        float reach [[flat]];   // 火花的尾巴全長 pt
        uint id [[flat]];
    };
    constant int moteSteps = 8;

    // 火花是沿著拋物線往回長的細帶，尾巴會跟著弧線彎；閃點用同一條帶子攤成方形。
    vertex MoteOut mote_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Mote *motes [[buffer(1)]],
                               constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[iid];
        MoteOut out;
        float side = float(vid & 1) * 2 - 1;
        int step = int(vid >> 1);
        out.reach = 0;
        if (m.b.z > 0.5) {
            out.q = float2(float(step) / float(moteSteps) * 2 - 1, side);
            out.p = m.a.xy + out.q * m.b.x;
        } else {
            float half_ = 1.5 * m.b.x + 1.5 / u.view.z, ago = m.c.x * float(max(step - 1, 0)) / float(moteSteps - 1);
            float2 fall = float2(m.c.w, m.c.y), then = m.a.xy - m.a.zw * ago + 0.5 * fall * ago * ago, v = m.a.zw - fall * ago;
            float2 dir = v / max(length(v), 1e-3);
            float along = distance(then, m.a.xy);
            if (step == 0) { then += dir * half_; along = -half_; }
            out.p = then + float2(-dir.y, dir.x) * side * half_;
            out.q = float2(along, side * half_);
            out.reach = distance(m.a.xy, m.a.xy - m.a.zw * m.c.x + 0.5 * fall * m.c.x * m.c.x);
        }
        out.position = float4(out.p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.id = iid;
        return out;
    }
    inline float4 mote_shade(MoteOut in, const device Mote &m, constant Bars &u) {
        float cover, heat;
        float3 tint = m.edge.rgb;
        if (m.b.z > 0.5) {
            // 四芒星：兩條細長的光加上一個小核心。
            float2 q = abs(in.q);
            float arm = exp(-q.x * 5.0 - q.y * 30.0) + exp(-q.y * 5.0 - q.x * 30.0), core = exp(-dot(q, q) * 90.0);
            cover = saturate((arm * 0.8 + core) * (1 - smoothstep(0.6, 1.0, max(q.x, q.y))));
            heat = saturate(core * 1.4 + arm * 0.3);
        } else {
            // 頭裡裹著一點白熱，尾巴收細、冷卻成更深的本色後散掉：淺色桌布上也是一顆實心的火花。
            float t = 1 - saturate(in.q.x / max(in.reach, 1e-3)), r = max(m.b.x * mix(0.2, 1.0, t * t), 0.5 / u.view.z);
            float d = length(float2(min(in.q.x, 0.0), in.q.y)) - r;
            float soft = max(0.5 / u.view.z, 0.45 * r);
            cover = (1 - smoothstep(-soft, soft, d)) * min(2 * m.b.x * u.view.z, 1.0) * t * t;
            float2 spot = float2(in.q.x * (in.q.x > 0 ? 0.3 : 1.0), in.q.y) / (0.45 * m.b.x);
            heat = m.c.z * exp(-dot(spot, spot));
            tint *= mix(tint, float3(1), t);
            if (m.b.z > 0) {
                // 彗星：一滴光後面拖著一路連回柱頂的細絲。
                float back = max(in.q.x, 0.0);
                r = max(m.b.x * (0.26 * (0.35 + 0.65 * t) + 0.74 * exp(-back / (5 * m.b.x))), 0.4 / u.view.z);
                d = length(float2(min(in.q.x, 0.0), in.q.y)) - r;
                soft = max(0.5 / u.view.z, 0.3 * r);
                cover = (1 - smoothstep(-soft, soft, d)) * mix(0.85 * sqrt(t) * smoothstep(0.0, 0.35, t), 1.0, exp(-back / (4 * m.b.x)));
                tint = mix(m.edge.rgb, m.glow.rgb, 0.5);
            }
        }
        return float4(mix(tint, m.hot.rgb, heat), 1) * cover * m.b.y * bars_vignette(in.p, u.view.xy, 5.0);
    }
    fragment float4 mote_main(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        return mote_shade(in, motes[in.id], u);
    }
    fragment float4 mote_light(MoteOut in [[stage_in]], const device Mote *motes [[buffer(1)]], constant Bars &u [[buffer(0)]]) {
        const device Mote &m = motes[in.id];
        // 光暈的解析度低時，彗星的細絲會被撐成一個像素寬：按比例調暗。
        float fine = m.b.z > 0 && m.b.z < 0.5 ? saturate(0.6 * m.b.x * u.view.z) : 1.0;
        return float4(m.glow.rgb * mote_shade(in, m, u).a * m.b.w * fine, 0);
    }
    """)
}
