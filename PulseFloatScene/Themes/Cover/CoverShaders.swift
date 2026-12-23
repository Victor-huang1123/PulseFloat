/// 封面粒子的 MSL。單位：封面半邊長為 1、原點在視窗中央、y 向下、z 朝向觀眾。
///
/// 每顆粒子的位置都是（編號、音訊時鐘、鼓點經過時間、換圖進度）的純函數：
/// `coverHome`（排成圖）→ `coverPlaced`（換圖的漩渦）→ `coverShock`（鼓點波前）→ 鏡頭。
enum CoverShaders {
    static let source = GPUShader("""
    struct CoverUniforms {
        float4 frame;    // x 封面半邊長 px、y 視窗半寬（單位）、z 粒子半徑 px、w 動態強度
        float4 audio;    // bass、mid、treble、activity
        float4 pose;     // x 振膜位移、y yaw、z pitch、w 浮雕高度
        float4 clock;    // x 音訊時鐘、y 絲流相位 0…1、z 唱片轉角、w 快門（秒）
        float4 change;   // x 換圖經過秒數、y 換圖快門（秒）、z 全長、w 1 表示沒有在換圖
        float4 counts;   // x 封面每邊顆數、y 每側絲線數、z 每條絲線顆數、w 歷史欄數
        float4 history;  // x 最新一欄、y 最新完成的一欄距今秒數、z 欄距、w 絲流穿越秒數
        float4 kind;     // x 舊圖種類、y 新圖種類（0 封面、1 圖示、2 唱片）、z／w 取樣的 mip
        float4 crop[2];
        float4 tint[6];  // 舊圖低中高、新圖低中高
        float4 drop;     // x 張力、y 爆點那一刻的張力、z 絲流往內吸的相位
    };
    struct CoverParticle {
        float4 place;    // xy 位置 px、zw 動態模糊的半向量 px
        float4 color;    // 直 alpha
        float4 shape;    // x 半徑 px、y 柔邊 0…1、z 發光、w 加白
        float4 under;    // 墊在下面的底色：x 半徑倍率、y 亮度、z 透明度、w 柔邊
        float4 seat;     // xy 底色的位置 px
    };
    constant int COVER_ROWS = 33;
    constant float COVER_CAMERA = 4.4;
    constant float RECORD_RADIUS = 1.36;
    constant float RECORD_TILT = 0.86;

    // 頻譜歷史：f 頻率 0…1、age 幾秒前。回傳 x 能量、y 從低頻累加的厚度。
    inline float2 coverHistory(const device float2 *h, constant CoverUniforms &u, float f, float age) {
        float acc = u.history.y;
        float column = age < acc ? age / max(acc, 1e-5) : 1.0 + (age - acc) / u.history.z;
        column = clamp(column, 0.0, u.counts.w - 2.0);
        float row = saturate(f) * float(COVER_ROWS - 1);
        int c0 = int(column), r0 = min(int(row), COVER_ROWS - 2), n = int(u.counts.w), head = int(u.history.x);
        int a = ((head - c0 + n) % n) * COVER_ROWS + r0, b = ((head - c0 - 1 + n) % n) * COVER_ROWS + r0;
        float t = row - float(r0);
        return mix(mix(h[a], h[a + 1], t), mix(h[b], h[b + 1], t), column - float(c0));
    }
    inline float3 coverTint(constant CoverUniforms &u, int which, float t) {
        constant float4 *c = u.tint + which * 3;
        t = saturate(t) * 2;
        return t < 1 ? mix(c[0].rgb, c[1].rgb, t) : mix(c[1].rgb, c[2].rgb, t - 1);
    }
    // 方形格點 → 圓盤的同心映射：每一圈方框變成一圈溝槽。回傳（半徑 0…1、角度）。
    inline float2 coverGroove(float2 g) {
        float2 a = abs(g);
        if (max(a.x, a.y) < 1e-5) return float2(0);
        return a.x > a.y ? float2(a.x, PI / 4 * (g.y / g.x) + (g.x < 0 ? PI : 0.0))
                         : float2(a.y, PI / 2 - PI / 4 * (g.x / g.y) + (g.y < 0 ? PI : 0.0));
    }
    inline float2 rotate2(float2 p, float a) { float s = sin(a), c = cos(a); return float2(p.x * c - p.y * s, p.x * s + p.y * c); }

    // MARK: 顏色
    struct CoverInk { float3 rgb; float a; float light; float relief; };

    inline CoverInk coverRecordInk(int which, float2 g, float4 rnd, constant CoverUniforms &u, const device float2 *h) {
        CoverInk ink;
        float2 polar = coverGroove(g);
        float r = polar.x, t = saturate((r - 0.36) / 0.61);
        float ring = floor(r * u.counts.x * 0.5 + 0.01);
        float3 hue = coverTint(u, which, 0.1 + 0.8 * t);
        ink.relief = 0;
        if (r < 0.345) {
            // 圓標：兩色對半，跟著轉。
            float side = smoothstep(-0.02, 0.02, sin(polar.y));
            float3 label = mix(coverTint(u, which, 0.0), coverTint(u, which, 0.62), side);
            float line = smoothstep(0.012, 0.0, abs(r - 0.26)) + smoothstep(0.012, 0.0, abs(r - 0.10));
            ink.rgb = mix(label, float3(1), 0.18) * (1 - 0.45 * line);
            ink.a = smoothstep(0.045, 0.065, r) * (1 - smoothstep(0.330, 0.345, r));
            ink.light = 0.22;
            return ink;
        }
        // 溝槽：深色盤面＋不隨盤面轉動的蝴蝶結反光；每一圈是一個頻率，由內往外亮起。
        float world = polar.y + u.clock.z;
        float bow = pow(abs(cos(world - 0.55)), 18.0) + 0.45 * pow(abs(cos(world - 0.95)), 40.0);
        float groove = 0.72 + 0.28 * hash11(ring * 3.7 + 1.0);
        float gap = (hash11(ring + 9.0) > 0.86) ? 0.45 : 1.0;
        float e = coverHistory(h, u, t, r * 0.22).x * step(0.35, hash11(ring * 1.9 + 4.0));
        float grit = 0.7 + 0.6 * rnd.x;
        float3 body = mix(float3(0.045, 0.05, 0.07), hue, 0.20 + 0.07 * rnd.y);
        float shine = bow * groove * grit * gap;
        ink.rgb = body * groove + mix(hue, float3(1), 0.35) * shine * 0.62 + mix(hue, float3(1), 0.10) * e * (0.10 + 0.28 * grit) * gap * groove;
        float rim = smoothstep(0.962, 0.985, r);
        ink.rgb = mix(ink.rgb, mix(hue, float3(1), 0.30), rim * 0.75);
        ink.a = 1;
        ink.light = 0.08 + 0.5 * shine + 0.30 * e + 0.25 * rim;
        return ink;
    }

    inline CoverInk coverPictureInk(int which, float2 g, constant CoverUniforms &u, texture2d<float> art) {
        CoverInk ink;
        float4 crop = u.crop[which];
        float mip = which == 0 ? u.kind.z : u.kind.w;
        float2 uv = crop.xy + (g * 0.5 + 0.5) * crop.zw;
        float4 c = art.sample(mipClamp, uv, level(mip));
        float3 rgb = c.rgb / max(c.a, 0.02);
        float y = luma(rgb);
        // 由鄰點亮度差得到斜率，左上方打光：封面像一塊淺浮雕。
        float2 e = crop.zw * 1.4 / u.counts.x;
        float dx = luma(art.sample(mipClamp, uv + float2(e.x, 0), level(mip)).rgb) - luma(art.sample(mipClamp, uv - float2(e.x, 0), level(mip)).rgb);
        float dy = luma(art.sample(mipClamp, uv + float2(0, e.y), level(mip)).rgb) - luma(art.sample(mipClamp, uv - float2(0, e.y), level(mip)).rgb);
        float shade = clamp((dx + dy) * (0.45 + 1.3 * u.pose.w), -0.35, 0.35);
        ink.rgb = saturate(rgb * (1 + shade) + max(shade, 0.0) * 0.12);
        ink.a = c.a;
        bool icon = (which == 0 ? u.kind.x : u.kind.y) > 0.5;
        if (!icon) {
            float soft = 1.2 / u.counts.x;
            ink.a *= 1 - smoothstep(-soft, soft, sdBox(g, float2(1), 0.17));
        }
        float chroma = max(rgb.r, max(rgb.g, rgb.b)) - min(rgb.r, min(rgb.g, rgb.b));
        ink.light = 0.04 + 0.42 * smoothstep(0.40, 0.95, y) * saturate(0.15 + 2.2 * chroma);
        ink.relief = y - 0.42;
        return ink;
    }
    inline CoverInk coverInk(int which, float2 g, float4 rnd, constant CoverUniforms &u, const device float2 *h, texture2d<float> art) {
        return (which == 0 ? u.kind.x : u.kind.y) > 1.5 ? coverRecordInk(which, g, rnd, u, h) : coverPictureInk(which, g, u, art);
    }

    // MARK: 位置
    inline float3 coverHome(int which, float2 g, float relief, constant CoverUniforms &u, const device float2 *h, float back) {
        if ((which == 0 ? u.kind.x : u.kind.y) > 1.5) {
            float2 polar = coverGroove(g);
            float a = polar.y + u.clock.z - back * 1.15;
            float t = saturate((polar.x - 0.36) / 0.61);
            float lift = polar.x > 0.345 ? coverHistory(h, u, t, polar.x * 0.22 + back).x * 0.15 * (0.5 + 0.5 * u.frame.w) : 0.02;
            float2 disc = float2(cos(a), sin(a)) * polar.x * RECORD_RADIUS;
            float s = sin(RECORD_TILT), c = cos(RECORD_TILT);
            float3 p = float3(disc.x, disc.y * c - lift * s, disc.y * s + lift * c);
            p.xy = rotate2(p.xy, -0.09) - float2(0, 0.17);
            return p;
        }
        return float3(g, relief * u.pose.w);
    }

    // 漩渦：兩條對數螺旋臂，內圈轉得快；盤面傾斜成一片星系。
    inline float3 coverVortex(float2 g, float4 rnd, float time) {
        float radius = length(g), angle = atan2(g.y, g.x);
        float r = 0.03 + 2.7 * pow(mix(radius / 1.42, rnd.x, 0.62), 1.9);
        float curve = 2.5 * log(r + 0.30), arm = PI;
        float nearest = round((angle - curve) / arm) * arm + curve;
        float a = mix(angle, nearest, (0.35 + 0.45 * rnd.y) * smoothstep(0.05, 0.60, r)) + time * 5.2 / (0.45 + r);
        float3 p = float3(cos(a) * r, sin(a) * r, (rnd.w - 0.5) * 0.9 * (0.4 + 0.6 * rnd.z));
        const float tilt = 1.08;
        p = float3(p.x, p.y * cos(tilt) - p.z * sin(tilt), p.y * sin(tilt) + p.z * cos(tilt));
        p.xy = rotate2(p.xy, 0.20);
        return p;
    }

    // 換圖的三個階段在這一瞬間的權重：x 吸氣、y 炸開、z 歸位。
    inline float3 coverStages(float2 g, float4 rnd, float time) {
        float radius = length(g) / 1.42;
        float burst = saturate((time - 0.09 - 0.10 * radius - 0.05 * rnd.y) / 0.50);
        float gather = saturate((time - 0.56 - 0.20 * radius - 0.10 * rnd.z) / 0.62);
        gather = gather * gather * gather * (gather * (gather * 6 - 15) + 10);
        float hold = 1 - burst;
        return float3(sin(PI * saturate(time / 0.24)), 1 - hold * hold * hold, gather);
    }

    inline float3 coverPlaced(float2 g, float4 rnd, float2 relief, constant CoverUniforms &u, const device float2 *h, float back) {
        float3 a = coverHome(0, g, relief.x, u, h, back);
        if (u.change.w > 0.5) return a;
        float time = u.change.x - (back > 0 ? u.change.y : 0.0);
        float3 w = coverStages(g, rnd, time);
        float3 b = coverHome(1, g, relief.y, u, h, back);
        a *= 1 - 0.09 * w.x;
        // 歸位時繼續沿同一個方向轉進去，外圈多轉一點，看起來是螺旋收束。
        float left = 1 - w.z;
        b.xy = rotate2(b.xy, -left * (1.3 + 0.9 * length(g))) * (1 + 0.22 * left);
        return mix(mix(a, coverVortex(g, rnd, time), w.y), b, w.z);
    }

    // 鼓點：波前從中心往外走，粒子在它到達時被推起，再以阻尼彈簧彈回。
    // 回傳 x 位移、y 閃亮。到達前先被微微壓下去，讓打擊看得出預備動作。
    inline float2 coverShock(float r, constant CoverUniforms &u, constant GPUAudio &audio, float back) {
        float push = 0, flash = 0;
        for (int i = 0; i < 6; i++) {
            float4 pulse = audio.kicks[i];
            if (pulse.y <= 0) continue;
            // 提早一幀：打下的那一幀中心就已經動了。
            float tau = pulse.x + 0.017 - back - r / 4.3;
            // 輕的只是一圈細細的漣漪，重的才是整面震開。
            float weight = pulse.y * pulse.y * (1.9 - 0.9 * pulse.y) / (1 + 0.55 * r), thin = 1 - pulse.y;
            if (tau < 0) {
                push -= weight * 0.16 * exp(tau * 26);
            } else {
                push += weight * (exp(-tau * 9.0) * sin(tau * 24.0) * 1.15 - 0.16 * exp(-tau * 60));
                flash += weight * exp(-tau * (15.0 + 22.0 * thin)) * (1 - exp(-tau * 90)) * 1.25;
            }
        }
        return float2(push, flash) * u.frame.w;
    }

    inline float3 coverLens(float3 p, constant CoverUniforms &u) {
        float s = sin(u.pose.y), c = cos(u.pose.y);
        p = float3(p.x * c + p.z * s, p.y, p.z * c - p.x * s);
        s = sin(u.pose.z); c = cos(u.pose.z);
        p = float3(p.x, p.y * c - p.z * s, p.y * s + p.z * c);
        float scale = COVER_CAMERA / max(0.8, COVER_CAMERA - p.z);
        return float3(p.xy * scale, scale);
    }
    // 視窗邊緣（圓角 14 pt）的淡出：畫面裡永遠看不出視窗的矩形。
    inline float coverWindow(float2 px, constant GPUAudio &audio) {
        float2 half_ = audio.view.xy * 0.5;
        float pt = audio.view.z, unit = min(pt, audio.view.y / 90.0);
        float d = -sdBox(px - half_, half_, min(14 * pt, half_.y));
        return smoothstep(0.0, 9 * unit, d) * smoothstep(0.0, 34 * unit, min(px.x, audio.view.x - px.x));
    }

    \(CoverDrop.source)

    // MARK: 封面本體
    // DROP 是爆點與張力專用的版本；平常的版本編譯出來和沒有大場面時完全相同，不多花時間。
    template <bool DROP> inline CoverParticle coverFace(uint id, constant CoverUniforms &u, constant GPUAudio &audio, const device float2 *h,
                                   texture2d<float> artA, texture2d<float> artB) {
        CoverParticle out;
        out.place = float4(-1e4, -1e4, 0, 0); out.color = 0; out.shape = 0; out.under = 0; out.seat = 0;
        uint n = uint(u.counts.x);
        float2 cell = float2(id % n, id / n);
        float2 g = (cell + 0.5) / u.counts.x * 2 - 1;
        float4 rnd = float4(hash22(cell + 3.1), hash22(cell * 1.7 + 41.7));
        bool changing = u.change.w < 0.5;
        // 左右邊緣有一部分粒子被音樂吹散，和絲流接在一起；沒有聲音時完全歸位。唱片沒有這道邊。
        float fray = smoothstep(0.55, 1.0, abs(g.x)) * rnd.x * rnd.x * rnd.x * coverHistory(h, u, abs(g.y), 0.0).x * 0.55;

        CoverInk ink = coverInk(0, g, rnd, u, h, artA);
        float2 relief = float2(ink.relief);
        float storm = 0, landing = 0, solid = u.kind.x > 1.5 ? 0.35 : 1.0;
        if (changing) {
            CoverInk fresh = coverInk(1, g, rnd, u, h, artB);
            relief.y = fresh.relief;
            float t = smoothstep(0.42, 0.92, u.change.x + (rnd.y - 0.5) * 0.24);
            ink.rgb = mix(ink.rgb, fresh.rgb, t);
            ink.a = mix(ink.a, fresh.a, t);
            ink.light = mix(ink.light, fresh.light, t);
            solid = mix(solid, u.kind.y > 1.5 ? 0.35 : 1.0, t);
            float3 w = coverStages(g, rnd, u.change.x);
            storm = w.y * (1 - w.z);
            landing = w.z * (1 - w.z) * 4 * step(0.5, w.z);
        }
        // 爆點：捲成星系的程度與漩渦共用同一套光塵外觀。
        bool dropping = DROP && coverDropping(audio);
        float tight = DROP ? u.drop.x : 0.0, lift = 0;
        CoverBlast blast = { 0, 1, 0 };
        if (DROP && dropping) {
            float rank = coverGroove(g).x;
            blast = coverBlast(rank, rnd, audio.drop.x);
            storm = max(storm, 1 - blast.home);
            lift = coverHistory(h, u, rank, audio.drop.x * 0.1).x * (0.20 + 0.15 * rnd.z) * blast.open;
        }
        if (ink.a < 0.01) return out;

        float edge = smoothstep(0.55, 1.0, max(abs(g.x), abs(g.y)));
        float2 shock = 0;
        float3 view[2];
        float2 seat = 0;
        for (int pass = 0; pass < 2; pass++) {
            float back = pass == 0 ? 0.0 : u.clock.w;
            if (pass == 1 && changing) back = max(back, 1e-4);
            float3 p = coverPlaced(g, rnd, relief, u, h, back);
            if (DROP && tight > 0) p = coverCore(p, g, rnd, tight, u.clock.x - back);
            if (DROP && dropping) p = coverBlown(p, g, rnd, coverBlast(coverGroove(g).x, rnd, audio.drop.x + 0.017 - back), audio.drop.x + 0.017 - back, lift, u, audio);
            float r = length(p.xy);
            float2 s = coverShock(r, u, audio, back) * solid;
            if (pass == 0) shock = s;
            float2 dir = p.xy / max(r, 0.05);
            float3 loose = float3(rnd.zw - 0.5, rnd.x - 0.35);
            // 整體往外推＋往上抬，再加上每顆不同的散開。
            float free = rnd.y * rnd.y * rnd.y;
            p.xy += dir * s.x * 0.06;
            p.z += s.x * 0.29 + u.pose.x * solid * exp(-r * r * 1.3) * 0.24;
            p.xy *= 1 + 0.035 * u.audio.x * u.frame.w;
            if (pass == 0) seat = coverLens(p, u).xy;
            // 以上是整片一起動；以下是少數粒子各自脫離，底色留在原位，所以縫裡不會破洞。
            p += loose * float3(0.40, 0.40, 1.1) * (abs(s.x) * free);
            p.x += sign(g.x) * fray * solid * (1 - storm) * (DROP ? 1 - tight : 1.0);
            float buzz = edge * u.audio.z * u.frame.w * 0.028 * rnd.z * rnd.z;
            float time = u.clock.x - back;
            p.xy += float2(sin(time * (31 + 17 * rnd.x) + rnd.y * TAU), sin(time * (27 + 21 * rnd.y) + rnd.w * TAU)) * buzz;
            view[pass] = coverLens(p, u);
            if (pass == 0) view[1] = view[0];
            if (u.clock.w <= 0 && !changing) break;
        }

        float2 px = audio.view.xy * 0.5 + view[0].xy * u.frame.x;
        float scale = view[0].z;
        float twinkle = pow(max(0.0, sin(u.clock.x * (5 + 9 * rnd.x) + rnd.y * TAU)), 30.0) * step(0.90, rnd.w) * edge * u.audio.z * u.frame.w;
        // 淺景深：離觀眾近的粒子大而柔。
        float blur = max(0.0, abs(scale - 1.0) - 0.10) * 3.2;
        out.place = float4(px, (view[0].xy - view[1].xy) * u.frame.x * 0.5);
        float flash = max(shock.y, 0.0);
        float bright = luma(ink.rgb);
        float calm = 1 - 0.75 * bright;   // 本來就亮的地方少加一點，不要燒成白色
        float3 rgb = ink.rgb * (1 + 0.75 * flash * calm + 0.25 * storm * calm + 0.8 * storm * (1 - smoothstep(0.0, 0.35, bright))) + flash * 0.07 * calm;
        out.color = float4(rgb, ink.a * coverWindow(px, audio) / (1 + 0.9 * blur) * (1 - 0.55 * step(0.975, rnd.z) * storm));
        // 漩渦裡大多是細塵，偶爾一顆失焦的大光點。
        float bokeh = step(0.975, rnd.z) * storm;
        float speck = mix(1.0, 0.50 + 0.62 * rnd.x * rnd.x, storm) * (1 + 2.2 * bokeh);
        out.shape = float4(u.frame.z * scale * (0.90 + 0.18 * bright) * speck * (1 + blur), saturate(0.10 + blur * 0.9 + 0.5 * storm),
                           ink.light * (1 - 0.45 * storm) + 0.85 * flash * calm + storm * (0.22 * calm + 0.7 * exp(-2.6 * length(view[0].xy))) + 0.6 * landing * rnd.x + 3.0 * twinkle, twinkle);
        if (DROP && tight > 0) {
            out.shape.x *= mix(1.0, 0.62, tight);
            out.color.rgb *= 1 + 0.25 * tight * tight * calm;
            out.shape.z += 0.55 * tight * tight * (0.3 + 0.7 * bright);
        }
        if (DROP && dropping) coverStarlight(out, blast, length(view[0].xy), lift, rnd, u, audio);
        // 粒子散開時從縫裡看到的是同色的暗底，而不是桌布；捲成漩渦時底色消失，只剩光塵。
        out.under = float4(1.9, 0.76 + 0.16 * bright + 0.10 * flash, 0.94 * (1 - storm) * (1 - storm), 0.35);
        out.seat.xy = audio.view.xy * 0.5 + seat * u.frame.x;
        return out;
    }

    // MARK: 兩側的絲流
    // 每條絲線固定在一個頻率；粒子沿著它往外走，帶著離開封面那一刻的能量。
    // 帶子的上下位置是低頻到高頻累加的厚度，所以側翼的輪廓就是正在往外流的頻譜。
    template <bool DROP> inline float3 coverThread(float side, float up, float f, float w, float s, float change, constant CoverUniforms &u, const device float2 *h, thread float2 &e) {
        e = coverHistory(h, u, f, s * u.history.w);
        // 起點貼著主體的邊：封面是直線，唱片是傾斜的橢圓。
        float2 square = float2(0.93, up * f * 0.90), badge = float2(0.70, up * f * 0.72);
        float2 rim = float2(RECORD_RADIUS * 0.98 * sqrt(max(0.0, 1 - f * f * 0.90)), up * f * 0.80 + 0.05);
        // App 圖示四周有留白：由圖示背後長出來，邊上才沒有缺口。
        float2 root = mix(u.kind.x > 1.5 ? rim : (u.kind.x > 0.5 ? badge : square), u.kind.y > 1.5 ? rim : (u.kind.y > 0.5 ? badge : square), change);
        if (DROP) root *= 1 - 0.72 * u.drop.x;
        float x = root.x + (u.frame.y + 0.03 - root.x) * (0.22 * s + 0.78 * pow(s, 1.55));
        float leave = smoothstep(0.0, 0.42, s);
        float spread = 0.012 + 0.12 * f + 1.45 * e.y;
        if (DROP) spread *= 1 - 0.62 * u.drop.x * (1 - 0.45 * s);   // 張力：兩側收成往核心灌進去的漏斗
        float y = mix(root.y, up * spread, leave);
        float time = u.clock.x, activity = u.audio.w;
        // 旗子一樣的起伏往外傳；離封面越遠擺動越大。
        float wind = (DROP ? 1 - 0.6 * u.drop.x : 1.0) * leave * activity * (0.45 + 0.75 * u.audio.y);
        y += wind * (0.13 * sin(x * 2.0 - time * 2.7 + side * 0.8) + 0.05 * sin(x * 4.3 - time * 3.9 + f * 2.5));
        float z = leave * (0.42 * sin(x * 1.5 - time * 1.4 + up * f * 2.6 + side) * (0.35 + 0.65 * activity) + 0.12 * (w - 0.5));
        // 靜止時留一點固定的弧度，不是直線。
        y += 0.05 * leave * sin(x * 2.6 + f * 5.0 + side * 2.0);
        return float3(side * x, y, z);
    }

    // 圖的邊緣色；圖示往內取樣並除回透明度。
    inline float3 coverRim(texture2d<float> art, float2 g, float kind, float mip) {
        float4 c = art.sample(mipClamp, g * (kind > 0.5 ? 0.74 : 1.0) * 0.5 + 0.5, level(mip));
        return c.rgb / max(c.a, 0.05);
    }

    template <bool DROP> inline CoverParticle coverFlow(uint id, constant CoverUniforms &u, constant GPUAudio &audio, const device float2 *h,
                                   texture2d<float> artA, texture2d<float> artB) {
        CoverParticle out;
        out.place = float4(-1e4, -1e4, 0, 0); out.color = 0; out.shape = 0; out.under = 0; out.seat = 0;
        uint threads = uint(u.counts.y), beads = uint(u.counts.z);
        uint line = id / beads, bead = id % beads;
        float side = line < threads ? -1.0 : 1.0;
        line = line % threads;
        float4 rnd = float4(hash22(float2(line, side * 7 + 11)), hash22(float2(bead * 1.3 + 5, line + side * 31)));
        float up = (line & 1) == 0 ? -1.0 : 1.0;
        float f = saturate((float(line / 2) + rnd.x) / (u.counts.y * 0.5));
        float s = fract((float(bead) + rnd.z * 0.8) / u.counts.z + rnd.y + u.clock.y - (DROP ? u.drop.z : 0.0));

        float change = u.change.w > 0.5 ? 1.0 : smoothstep(0.45, 1.05, u.change.x);
        float2 e, unused;
        float3 p = coverThread<DROP>(side, up, f, rnd.x, s, change, u, h, e);
        float3 q = coverThread<DROP>(side, up, f, rnd.x, s - 0.028, change, u, h, unused);
        float r = length(p.xy);
        float2 shock = coverShock(r, u, audio, 0.0);
        float2 push = p.xy / max(r, 0.05) * shock.x * 0.14;
        p.xy += push; q.xy += push;
        p.z += shock.x * 0.5; q.z += shock.x * 0.5;

        float hush = 1, bump = 0;
        if (u.change.w < 0.5) {
            // 換圖時絲流跟著漩渦捲進去、變淡，再重新吹出來。
            bump = smoothstep(0.08, 0.40, u.change.x) * (1 - smoothstep(0.95, 1.45, u.change.x));
            float swirl = bump * 0.75 / (0.4 + r);
            p.xy = rotate2(p.xy, swirl); q.xy = rotate2(q.xy, swirl);
            hush = 1 - 0.80 * bump;
        }
        // 爆點：絲流的光塵也被甩出去，成為星系外緣的塵埃，最後再接回兩側。
        float flung = 0, spark = 0, mist = 0;
        float4 dust = 0;
        if (DROP && coverDropping(audio)) {
            dust = float4(hash22(float2(id, 17.3)), hash22(float2(id * 0.37, 5.1)));
            float3 star[2];
            for (int i = 0; i < 2; i++) {
                float time = audio.drop.x + 0.017 * (1 - i);
                CoverBlast blast = coverBlast(0.55 + 0.45 * dust.z, dust, time);
                star[i] = coverGalaxy(0.12 + 0.88 * dust.x, dust.w * TAU, dust, time, blast.open, 0, u, audio);
                star[i] = mix(star[i], i == 0 ? p : q, blast.home);
                if (i == 0) flung = 1 - blast.home;
            }
            p = star[0]; q = star[1];
            spark = flung * step(0.97, dust.y);
            mist = flung * step(0.82, dust.z);
        }
        float3 a = coverLens(p, u), b = coverLens(q, u);
        float2 px = audio.view.xy * 0.5 + a.xy * u.frame.x;

        // 有聲音時由能量決定亮度與長度；沒有聲音時只剩貼著封面的幾縷。
        float energy = pow(e.x, 0.8);
        float wisp = exp(-s * 6.5) * step(0.40, rnd.y) * 0.60;
        // 封面離開時根部也要散開，否則會露出一道筆直的切口。
        float fade = smoothstep(0.0, 0.05 + 0.60 * bump, s) * pow(1 - s, 0.75);
        float body = max(energy * 1.75, wisp);
        float sheen = 0.62 + 0.38 * sin(f * 23.0 + p.x * 2.2 * side - u.clock.x * 1.3);
        float alpha = saturate(body) * fade * hush * mix(0.55, 1.0, sheen) * (0.74 + 0.26 * rnd.w);
        if (DROP) alpha *= 1 - 0.45 * u.drop.x * s;
        if (DROP) alpha = mix(mix(alpha, 0.30 + 0.55 * dust.z, flung), 0.075, mist);   // 其中一些是又大又淡的星雲，把旋臂連成一片
        if (alpha < 0.012) return out;

        // 顏色：封面邊緣同高度的顏色，混進代表色。
        float2 g = float2(side * (0.96 - 0.25 * rnd.w), up * f * 0.92);
        float3 tint = mix(coverTint(u, 0, u.kind.x > 1.5 ? 0.22 + 0.78 * f : f), coverTint(u, 1, u.kind.y > 1.5 ? 0.22 + 0.78 * f : f), change);
        float3 rim = tint;
        if (u.kind.x < 1.5 || u.kind.y < 1.5) {
            float3 ra = u.kind.x < 1.5 ? coverRim(artA, g, u.kind.x, u.kind.z + 2) : coverTint(u, 0, f);
            float3 rb = u.kind.y < 1.5 ? coverRim(artB, g, u.kind.y, u.kind.w + 2) : coverTint(u, 1, f);
            rim = mix(ra, rb, change);
        }
        float3 rgb = mix(rim, tint, 0.45 + 0.45 * smoothstep(0.0, 0.5, s));
        float y = luma(rgb);
        rgb = y < 0.36 ? rgb + (tint - rgb) * saturate((0.36 - y) * 3.0) : rgb;
        // 太亮的顏色在淺色桌布上會消失：壓暗並補回飽和度。
        rgb = y > 0.72 ? saturate(mix(float3(0.72), rgb * (0.72 / y), 1.7)) : rgb;
        rgb = mix(rgb * 0.90, mix(rgb, float3(1), 0.22), sheen * 0.6);
        float twinkle = pow(max(0.0, sin(u.clock.x * (6 + 8 * rnd.w) + rnd.z * TAU)), 26.0) * step(0.93, rnd.z) * u.audio.z * u.frame.w;
        float flash = max(shock.y, 0.0);
        float blur = max(0.0, abs(a.z - 1.0) - 0.06) * 3.0;
        out.place = float4(px, (a.xy - b.xy) * u.frame.x * 0.5);
        out.color = float4(rgb * (1 + 0.5 * flash), alpha * coverWindow(px, audio) / (1 + blur));
        out.shape = float4(u.frame.z * a.z * (0.60 + 0.55 * rnd.x * rnd.x + 0.50 * e.x) * (1 + blur), saturate(0.25 + blur),
                           (0.30 + 0.45 * energy + 0.5 * flash) * hush + 2.5 * twinkle, twinkle);
        // 每條絲線下面墊一層寬而薄的紗，整片看起來是綢緞而不是一根根的線。
        // 紗比線深而且飽和：淺色桌布靠它托住顏色，深色桌布上則讓亮線更分明。
        out.under = float4(3.4, 0.72, 0.66 * saturate(energy * 1.6 + 0.2) * (DROP ? 1 - flung : 1.0), 1.0);
        if (DROP && flung > 0) {
            out.color.a *= coverShore(px, flung, audio);
            out.shape.x = mix(out.shape.x, u.frame.z * a.z * (0.45 + 0.35 * dust.x + 0.8 * spark), flung);
            out.shape.z = mix(out.shape.z, 0.35 + 1.6 * spark, flung);
            out.shape.x = mix(out.shape.x, u.frame.x * (0.10 + 0.13 * dust.y), mist);
            out.shape.y = mix(out.shape.y, 1.0, mist);
            out.place.zw *= 1 - mist;
        }
        out.seat.xy = px;
        return out;
    }

    kernel void cover_particles(uint id [[thread_position_in_grid]], device CoverParticle *out [[buffer(0)]], constant CoverUniforms &u [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]], const device float2 *history [[buffer(3)]],
                                texture2d<float> artA [[texture(0)]], texture2d<float> artB [[texture(1)]]) {
        uint face = uint(u.counts.x) * uint(u.counts.x);
        out[id] = id < face ? coverFace<false>(id, u, audio, history, artA, artB) : coverFlow<false>(id - face, u, audio, history, artA, artB);
    }
    kernel void cover_particles_drop(uint id [[thread_position_in_grid]], device CoverParticle *out [[buffer(0)]], constant CoverUniforms &u [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]], const device float2 *history [[buffer(3)]],
                                texture2d<float> artA [[texture(0)]], texture2d<float> artB [[texture(1)]]) {
        uint face = uint(u.counts.x) * uint(u.counts.x);
        out[id] = id < face ? coverFace<true>(id, u, audio, history, artA, artB) : coverFlow<true>(id - face, u, audio, history, artA, artB);
    }

    // MARK: 繪製
    struct CoverSprite {
        float4 position [[position]];
        float2 local;               // px，以粒子為中心、x 沿著拖尾
        float4 color [[flat]];
        float4 shape [[flat]];      // x 半徑、y 柔邊、z 發光、w 加白
        float stretch [[flat]];
    };
    vertex CoverSprite cover_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device CoverParticle *particles [[buffer(0)]],
                                    constant float4 &target [[buffer(1)]]) {  // target：輸出寬高 px、目標比例、1 表示畫底色
        CoverParticle p = particles[iid];
        if (target.w > 0.5) {
            p.shape = float4(p.shape.x * p.under.x, p.under.w, 0, 0);
            p.color = float4(saturate(mix(float3(luma(p.color.rgb)), p.color.rgb, 1 + 0.45 * smoothstep(0.5, 1.0, p.under.w))) * p.under.y, p.color.a * p.under.z);
            p.place.xy = p.seat.xy;
        }
        CoverSprite out;
        out.position = float4(-4, -4, 0, 1);
        out.local = 0; out.color = p.color; out.shape = p.shape; out.stretch = 0;
        if (p.color.a <= 0.002) return out;
        float k = target.z;
        float2 trail = p.place.zw * k;
        float stretch = min(length(trail), 13.0 * p.shape.x * k);
        float2 axis = stretch > 0.05 ? normalize(trail) : float2(1, 0);
        float radius = p.shape.x * k;
        // 小於一個像素的粒子畫成一個像素，用透明度補回覆蓋率。
        float drawn = max(radius, 0.72);
        out.color.a *= (radius / drawn) * (radius / drawn) * drawn / (drawn + 0.42 * stretch);
        out.shape.x = drawn;
        out.stretch = stretch;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float pad = drawn + 0.8;
        out.local = corner * float2(pad + stretch, pad);
        float2 px = p.place.xy * k + axis * out.local.x + float2(-axis.y, axis.x) * out.local.y;
        out.position = float4(px / (target.xy * k) * float2(2, -2) + float2(-1, 1), 0, 1);
        return out;
    }
    inline float coverMask(CoverSprite in) {
        float2 q = float2(max(abs(in.local.x) - in.stretch, 0.0), in.local.y);
        float d = length(q), r = in.shape.x;
        float soft = max(0.75, r * in.shape.y * 1.3);
        // 拖尾的兩端漸淡，看起來是光痕而不是短棒。
        float along = abs(in.local.x) / (in.stretch + r + 0.6);
        return (1 - smoothstep(r - soft, r + 0.6, d)) * (1 - 0.75 * along * along * saturate(in.stretch / r - 0.25));
    }
    fragment float4 cover_fragment(CoverSprite in [[stage_in]]) {
        float a = in.color.a * coverMask(in);
        float3 rgb = softClip(in.color.rgb + in.shape.w * 0.8);
        return float4(rgb * a, a);
    }
    // 光暈來源：rgb 是發光量、alpha 是覆蓋率（拿來做柔影）。
    fragment float4 cover_glow_fragment(CoverSprite in [[stage_in]]) {
        float a = in.color.a * coverMask(in);
        return float4(in.color.rgb * a * in.shape.z, a);
    }

    // 粒子底下的柔影：把封面從桌布上托起來，也填住粒子之間的縫。
    fragment float4 cover_shade(FullscreenOut in [[stage_in]], texture2d<float> glow [[texture(0)]], constant CoverUniforms &u [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]]) {
        float2 drop = float2(0, -3.0 * audio.view.z) / audio.view.xy;
        float cover = glow.sample(linearZero, in.uv + drop).a;
        float a = 0.58 * (1 - exp(-cover * 0.60)) * coverWindow(in.position.xy, audio);
        float3 ink = mix(u.tint[1].rgb, u.tint[4].rgb, saturate(u.change.x / u.change.z)) * 0.10;
        return dither(float4(ink * a, a), in.position.xy);
    }
    // 爆點：星系底下不是暗影，而是一層與封面同色的星雲。
    fragment float4 cover_shade_drop(FullscreenOut in [[stage_in]], texture2d<float> glow [[texture(0)]], constant CoverUniforms &u [[buffer(1)]],
                                     constant GPUAudio &audio [[buffer(2)]]) {
        float2 drop = float2(0, -3.0 * audio.view.z) / audio.view.xy;
        float cover = glow.sample(linearZero, in.uv + drop).a, time = audio.drop.x;
        float mist = audio.drop.y * smoothstep(0.0, 0.25, time) * (1 - smoothstep(1.30, 1.90, time));
        float a = mix(0.58, 0.40, mist) * (1 - exp(-cover * 0.60)) * coverWindow(in.position.xy, audio);
        float3 ink = mix(u.tint[1].rgb, u.tint[4].rgb, saturate(u.change.x / u.change.z)) * mix(0.10, 0.62, mist);
        return dither(float4(ink * a, a), in.position.xy);
    }
    template <bool DROP> inline float4 coverBloom(FullscreenOut in, texture2d<float> glow, constant CoverUniforms &u, constant GPUAudio &audio) {
        float4 source = glow.sample(linearZero, in.uv);
        float3 c = source.rgb * (0.42 + 0.16 * u.frame.w);
        c = 1 - exp(-c);
        if (DROP) c = min(c + coverFlare(in.position.xy, u, audio), 1.0);
        // 封面本身不透明，光直接加上去；絲流與四周的光暈要帶足 alpha，淺色桌布上才是有色的光。
        float a = max(c.r, max(c.g, c.b)) * mix(0.90, 0.26, smoothstep(0.55, 0.95, source.a));
        return dither(float4(c, a) * coverWindow(in.position.xy, audio), in.position.xy);
    }
    fragment float4 cover_bloom(FullscreenOut in [[stage_in]], texture2d<float> glow [[texture(0)]], constant CoverUniforms &u [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]]) { return coverBloom<false>(in, glow, u, audio); }
    fragment float4 cover_bloom_drop(FullscreenOut in [[stage_in]], texture2d<float> glow [[texture(0)]], constant CoverUniforms &u [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]]) { return coverBloom<true>(in, glow, u, audio); }
    """)
}
