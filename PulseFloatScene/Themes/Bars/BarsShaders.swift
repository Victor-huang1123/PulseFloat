/// 直條主題的 MSL。整個畫面是一個以柱位查表的 fragment shader：
/// 每個像素只算自己那一柱（倒影再算一次鏡射後的位置），所以柱數不影響成本，倒影也能跟著水波位移。
/// 樣板參數 Q 是畫質（0 低、1 中、2 高），編譯時就把用不到的細節拿掉。
enum BarsShaders {
    static let source = GPUShader("""
    struct Band {
        float4 shape;  // 柱高 pt、帽底高 pt、帽子不透明度、響度 0…1
        float4 state;  // 基線起伏 pt（往上為正）、帽子的亮度、柱頂的亮度、帽子落地後的不透明度
        float4 body, hot, wall, deep, glow;
        float4 place;  // 爆點時柱子自己的位置：中心 x pt、寬度 pt、拖在內側的光 pt（往右飛為正）、熱度 0…1
        float4 touch;  // 被滑鼠碰到：中段彎了幾 pt（往右為正）、碰到的地方的亮度、離基線的高度 pt、按下的波峰
    };
    struct Bars {
        float4 view;    // 寬、高 pt，每 pt 像素數，光暈強度
        float4 grid;    // 第一格的左緣、每柱間距、柱寬、柱數
        float4 rail;    // 基線 y、最高柱高、模式（0 無倒影、1 倒影、2 鏡像）、細節（0 縮圖、1 完整）
        float4 gas;     // 音訊時鐘、activity、線條粗細倍率（大視窗較粗）、波的數量
        float4 cap;     // 峰值帽的厚度 pt；爆點的光波離中央多遠（半寬的倍數）、亮度；保留
        float4 wave[6]; // 波前位置、亮度、光能爬多高（最高柱高的倍數）、保留
        float4 tail[6]; // 1/前緣寬、1/尾流寬、斜度、保留
        float4 shock;   // 爆點：中央的 x、壓力波離中央多遠 pt、亮度；張力 0…1
        float4 foot;    // 爆點：整排柱子的半寬 pt、壓力波的高度 pt、保留
    };
    struct Ink { float4 color; float3 light; };

    inline void lay(thread Ink &ink, float3 color, float alpha, float3 light) {
        ink.color = float4(color * alpha, alpha) + ink.color * (1 - alpha);
        ink.light = light + ink.light * (1 - alpha);
    }

    // 樣板參數 W：爆點與張力期間柱子各自移動，改用 place 查位置；平常編譯成等距的版本，不多花時間。
    // T：滑鼠碰過，柱子會彎。belly 是這個高度彎了中段的幾倍。
    template <bool T>
    inline float bars_center(int i, float belly, const device Band *bands) { return bands[i].place.x + (T ? bands[i].touch.x * belly : 0.0); }

    // 回傳 x 位置落在第幾格（連續），以及這裡相鄰兩柱的間距 pt。
    template <bool W, bool T>
    inline float2 bars_slot(float px, float belly, constant Bars &u, const device Band *bands) {
        if (!(W || T) || u.grid.w < 2) { return float2((px - (T ? bands[0].touch.x * belly : 0.0) - u.grid.x) / u.grid.y, u.grid.y); }
        int low = 0, high = int(u.grid.w) - 1;
        if (W) {
            while (high - low > 1) {
                int middle = (low + high) / 2;
                if (bars_center<T>(middle, belly, bands) <= px) { low = middle; } else { high = middle; }
            }
        } else {
            // 只彎開一點點：從等距的位置出發，走幾步就找到。
            low = clamp(int((px - u.grid.x) / u.grid.y - 0.5), 0, high - 1);
            while (low > 0 && bars_center<T>(low, belly, bands) > px) { low -= 1; }
            while (low < high - 1 && bars_center<T>(low + 1, belly, bands) <= px) { low += 1; }
            high = low + 1;
        }
        float left = bars_center<T>(low, belly, bands), gap = max(bars_center<T>(high, belly, bands) - left, 0.05);
        return float2(float(low) + 0.5 + (px - left) / gap, gap);
    }

    // 弦的兩端固定：下端在基線、上端在最高柱高之外，中段彎得最多。x 彎了中段的幾倍（和 `BarsTouch.belly` 相同）、y 每 pt 的斜率。
    inline float2 bars_belly(float y, constant Bars &u) {
        float t = saturate(y / (1.2 * u.rail.y)), s = t * (1.1 - 0.1 * t);
        return float2(4 * s * (1 - s), 4 * (1 - 2 * s) * (1.1 - 0.2 * t) / (1.2 * u.rail.y));
    }

    // 基線下方 depth 處的倒影映的是哪個高度；和 `bars_mirror` 裡的 y 相同。
    inline float bars_mirrored(float depth) { return depth * (1 + 1.4 * depth / (max(depth, 0.0) + 8)); }

    // 碰到的地方亮起來，光沿著管子往上下散開；按下的波峰整管一起亮。加在行進波的光上。
    inline float2 bars_touched(float y, float h, const device Band &b, constant Bars &u) {
        float near = (y - min(b.touch.z, h)) / (mix(44.0, 13.0, b.touch.y) * u.gas.z);
        return b.touch.y * exp(-near * near) * float2(0.85, 0.62) + b.touch.w * float2(0.5, 1.0);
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
    template <int Q, bool W, bool T>
    inline Ink bars_tube(float2 q, const device Band &b, constant Bars &u, float k, float2 lit, float slot) {
        Ink ink = { float4(0), float3(0) };
        float hw = (W ? b.place.y : u.grid.z) * 0.5, h = b.shape.x, detail = u.rail.w, unit = u.gas.z;
        if (T) { lit = saturate(lit + bars_touched(q.y, h, b, u)); }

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
            if (W || T) {
                // 張力越高管芯越燙，按下的波走過也會留一點；管壁留著飽和的顏色，淺色桌布上才不會挖空。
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
    template <int Q, bool W, bool T>
    inline Ink bars_mirror(float slot, float depth, float2 lit, float pitch, const device Band *bands, constant Bars &u) {
        float d = max(depth, 0.0), near = 8 / (d + 8), blur = 0.25 + 0.075 * d;
        float y = depth * (1 + 1.4 * (1 - near)), slope = 1 + 1.4 * (1 - near * near);
        if (T) {
            int m = clamp(int(floor(slot)), 0, int(u.grid.w) - 1);
            lit = saturate(lit + bars_touched(y, bands[m].shape.x, bands[m], u));
        }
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

    // 爆點的壓力波：貼著地板往兩側衝出去的一道光，加上一圈薄薄的光穹。畫在柱子後面。
    inline void bars_shock(thread Ink &ink, float2 p, float up, const device Band &b, constant Bars &u) {
        // 中性配色的光是白的，淺色桌布上改用管壁的深色才看得見。
        float3 tint = b.glow.rgb, ink_ = mix(tint, b.wall.rgb, b.wall.w);
        float across = abs(p.x - u.shock.x), ahead = across - u.shock.y, unit = u.gas.z, power = u.shock.z;
        // 有倒影時地板下是壓扁的映像，沒有倒影時光只滲下去一點，鏡像時上下相同。
        float below = up > 0 || u.rail.z > 1.5 ? 1.0 : (u.rail.z == 1 ? 0.35 : exp(up / (3 * unit))), rise = up < 0 && u.rail.z == 1 ? -up * 2.5 : abs(up);
        // 光穹：橢圓的邊緣，外側銳利、內側拖著餘光。
        float2 r = float2(u.shock.y, max(u.foot.y, 1.0)), q = float2(across, rise);
        float size = length(q / r), d = (size - 1) * size / max(length(q / (r * r)), 1e-4);
        float rim = d > 0 ? exp(-d * d / (1.6 * unit * unit)) : exp(d / (7 * unit)) * 0.6 + 0.4 * exp(-d * d / (3 * unit * unit));
        float dome = rim * power * 0.5 * below * (1 - 0.5 * saturate(rise / r.y));
        lay(ink, ink_, dome, tint * dome * 0.5);
        // 地板上的波頭。
        float body = ahead > 0 ? exp(-ahead * ahead / (9 * unit * unit)) : exp(ahead / (30 * unit));
        float plume = body * exp(-rise / ((3 + 9 * exp(-ahead * ahead / (90 * unit * unit))) * unit)) * power * below;
        lay(ink, mix(ink_, b.hot.rgb, 0.8 * plume * plume), saturate(1.2 * plume), tint * plume * 1.4);
    }

    template <int Q, bool W, bool T>
    inline Ink bars_scene(float2 p, constant Bars &u, const device Band *bands) {
        Ink ink = { float4(0), float3(0) };
        int count = int(u.grid.w);
        float above = u.rail.x - p.y, belly = T ? bars_belly(above > 0 ? above : (u.rail.z > 1.5 ? -above : bars_mirrored(-above)), u).x : 0.0;
        float2 place = bars_slot<W, T>(p.x, belly, u, bands);
        float slot = place.x, pitch = place.y, x = slot / max(u.grid.w, 1.0), k = u.view.z, unit = u.gas.z;

        // 相鄰兩柱與之間的位置；基線在兩柱之間連續起伏，玻璃管與帽子則是整支一起抬升，不會跟著彎。
        float between = clamp(slot - 0.5, 0.0, max(u.grid.w - 1, 0.0));
        int i = int(between), j = min(i + 1, max(count - 1, 0)), m = clamp(int(floor(slot)), 0, max(count - 1, 0));
        between = smoothstep(0.0, 1.0, between - float(i));
        float up = u.rail.x - mix(bands[i].state.x, bands[j].state.x, between) - p.y, across = (slot - float(m) - 0.5) * pitch;
        bool mirrored = u.rail.z > 1.5, inside = count > 0 && slot >= 0 && slot < float(count);
        float own = abs(across) < 0.5 * (W ? bands[m].place.y : u.grid.z) + 1 / k ? u.rail.x - bands[m].state.x - p.y : up;
        if (W && u.shock.z > 0 && count > 0) { bars_shock(ink, p, u.rail.x - p.y, bands[i], u); }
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
            // 彎的地方沿著垂直柱身的方向量寬度，才不會越彎越細。
            if (T) { float lean = bands[m].touch.x * bars_belly(y, u).y; across /= sqrt(1 + lean * lean); }
            Ink tube = bars_tube<Q, W, T>(float2(across, y), bands[m], u, k, lit, slot);
            ink.color = tube.color + ink.color * (1 - tube.color.a);
            ink.light = W ? tube.light + ink.light * (1 - tube.color.a) : tube.light;
        } else if (count > 0 && y < 0 && u.rail.z == 1 && abs(x - 0.5) < 0.5 + 1.5 / u.grid.w) {
            // 倒影：越深越淡越糊，並隨波前左右晃動。
            float depth = -up - gap, room = max(u.view.y - u.rail.x, 1.0);
            if (depth > -1) {
                float2 foot = bars_wave<W>(x, 0, u);
                float sway = foot.x * 1.3 * unit * sin(depth * 0.32 / unit - x * 21.0) * saturate(depth / 12.0);
                Ink image = bars_mirror<Q, W, T>(slot + sway / pitch, depth, foot, pitch, bands, u);
                float dim = exp(-3.4 * max(depth, 0.0) / room) * (1 - smoothstep(0.5, 0.9, depth / room));
                // 只有爆點的光波照亮地面；張力期間的一般鼓點和平常一樣。
                float lit = W ? foot.x * saturate(u.cap.z) : 0.0;
                image.color *= (0.5 + 0.4 * saturate(lit)) * dim;
                image.light *= (1 + 2 * lit) * dim;
                ink.color = W ? image.color + ink.color * (1 - image.color.a) : image.color;
                ink.light = W ? image.light + ink.light * (1 - image.color.a) : image.light;
            }
        }

        // 基線：一道細光，波經過時變亮，兩端淡出。柱子收攏時留在原地、暗下來，等它們回來。
        float still = 1;
        if (W) {
            // 基線兩端本來就伸出最外側的柱子約兩格，那裡不能先暗。
            still = 0.4 + 0.6 * smoothstep(-4.0, -2.0, min(slot, u.grid.w - slot));
            x = (p.x - u.grid.x) / (u.grid.y * max(u.grid.w, 1.0));
        }
        float charge = W ? u.shock.w : 0.0, away = p.x - u.shock.x;
        // 張力接近頂點時基線像繃緊的弦一樣細細顫動。
        if (W) { up += charge * charge * 0.9 * unit * sin(away * 0.55 / unit) * sin(u.gas.x * 61.0 + away * 0.021); }
        float line = saturate(0.5 - (abs(up) - 0.5 * unit) * k) * smoothstep(-0.028, 0.02, x) * (1 - smoothstep(0.98, 1.028, x));
        if (W) { line *= still; }
        if (line > 0) {
            float2 foot = bars_wave<W>(saturate(x), 0, u);
            float3 glow = bands[i].glow.rgb;
            // 只提亮一半：在淺色桌布上，波峰處的線仍然看得見。
            lay(ink, mix(bands[i].wall.rgb, bands[i].hot.rgb, 0.5 * foot.y), line * mix(0.55, 1.0, saturate(foot.x + foot.y)),
                glow * line * (0.08 + 1.2 * foot.x + 1.2 * foot.y));
        }
        if (W && charge > 0 && count > 0) {
            // 光沿著基線一段一段被吸進柱腳，在那裡越積越亮。
            float beyond = max(abs(away) - u.foot.x, 0.0), span = max(0.5 * u.view.x - u.foot.x, 1.0);
            float pulse = pow(0.5 + 0.5 * cos((beyond / span * 2.0 + u.gas.x * 1.3) * TAU), 14.0) * (1 - smoothstep(0.4, 0.95, beyond / span));
            float pool = exp(-beyond / (9 * unit)) * exp(-abs(up) / (5 * unit)), bead = pulse * saturate(1 - abs(up) / (1.2 * unit)) * step(0.5, beyond);
            float3 glow = bands[i].glow.rgb;
            lay(ink, mix(glow, bands[i].hot.rgb, 0.6), 0.75 * charge * bead, glow * charge * bead);
            ink.light += glow * charge * 1.1 * pool;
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
        return float4(bars_scene<0, false, false>(in.uv * u.view.xy, u, bands).light, 0);
    }
    fragment float4 bars_light_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene<0, true, false>(in.uv * u.view.xy, u, bands).light, 0);
    }
    fragment float4 bars_light_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene<0, false, true>(in.uv * u.view.xy, u, bands).light, 0);
    }
    fragment float4 bars_light_drop_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]]) {
        return float4(bars_scene<0, true, true>(in.uv * u.view.xy, u, bands).light, 0);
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
    template <int Q, bool W, bool T>
    inline float4 bars_compose(FullscreenOut in, constant Bars &u, const device Band *bands, texture2d<float> bloom) {
        float2 p = in.uv * u.view.xy;
        float room = min(u.view.x, u.view.y), edge = u.rail.w > 0 ? min(5.0, room * 0.05) : 0.01;
        float3 g = 1 - exp(-bloom.sample(linearZero, in.uv).rgb * u.view.w);
        // alpha 等於最亮的通道：淺色桌布上是有顏色的光，不是灰影也不會洗白。
        float4 c = float4(g, max(g.r, max(g.g, g.b))) * bars_vignette(p, u.view.xy, min(16.0, room * 0.12));
        float4 ink = bars_scene<Q, W, T>(p, u, bands).color * bars_vignette(p, u.view.xy, edge);
        return dither(ink + c * (1 - ink.a), in.position.xy);
    }
    fragment float4 bars_main_low(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, false, false>(in, u, bands, bloom); }
    fragment float4 bars_main_medium(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, false, false>(in, u, bands, bloom); }
    fragment float4 bars_main_high(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, false, false>(in, u, bands, bloom); }
    fragment float4 bars_main_low_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, true, false>(in, u, bands, bloom); }
    fragment float4 bars_main_medium_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, true, false>(in, u, bands, bloom); }
    fragment float4 bars_main_high_drop(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, true, false>(in, u, bands, bloom); }
    fragment float4 bars_main_low_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, false, true>(in, u, bands, bloom); }
    fragment float4 bars_main_low_drop_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<0, true, true>(in, u, bands, bloom); }
    fragment float4 bars_main_medium_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, false, true>(in, u, bands, bloom); }
    fragment float4 bars_main_medium_drop_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<1, true, true>(in, u, bands, bloom); }
    fragment float4 bars_main_high_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, false, true>(in, u, bands, bloom); }
    fragment float4 bars_main_high_drop_touch(FullscreenOut in [[stage_in]], constant Bars &u [[buffer(0)]], const device Band *bands [[buffer(1)]],
                                  texture2d<float> bloom [[texture(0)]]) { return bars_compose<2, true, true>(in, u, bands, bloom); }
    """ + BarsMoteShaders.source)
}
