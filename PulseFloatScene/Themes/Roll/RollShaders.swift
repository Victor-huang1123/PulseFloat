/// 琴譜的 MSL（自動接在 `GPUShaders.common` 後面）。位置一律是像素、y 向下；顏色是 sRGB 編碼值，輸出 premultiplied。
enum RollShaders {
    static let source = GPUShader(NoteGlyphs.shader + common + RollKeyShaders.source + RollLightShaders.source)

    private static let common = """
    struct RollFrame {
        float4 view;    // 寬、高、每 pt 的像素、一個白鍵的寬度
        float4 stage;   // 琴鍵上緣、下緣的高度，左緣是第幾個白鍵（-26…26），音條每秒走多遠
        float4 state;   // 播放中 0…1、張力、大鼓、跳動力度
        float4 left;    // 左手的顏色；w 畫質 0…2
        float4 right;   // 右手的顏色；w 是否縮圖
        float4 drop;    // 爆點經過秒數、強度、種子
    };
    struct RollBar {
        float4 place;   // 中心 x、半寬、上緣、下緣
        float4 look;    // 力度、彈下後的秒數、放開後的秒數（按著時為負）、不透明度
        float4 hand;    // 是否左手、種子、爆點時炸開、是否黑鍵
    };
    struct RollKey {
        float4 place;   // 中心 x、半寬、是否黑鍵、鍵盤上的位置 0…1
        float4 light;   // 按下、琴鍵裡的光、剛彈下的閃光、是否左手
    };
    struct RollOut {
        float4 position [[position]];
        float2 at;                 // pt；各層自己的原點
        float4 a [[flat]];
        float4 b [[flat]];
        float3 tone [[flat]];
    };

    inline float2 roll_corner(uint vid) { return float2(vid & 1, vid >> 1); }
    inline float4 roll_clip(float2 px, constant RollFrame &f) { return float4(px.x / f.view.x * 2 - 1, 1 - px.y / f.view.y * 2, 0, 1); }
    inline float4 roll_over(float4 top, float4 below) { return top + below * (1 - top.a); }
    // 有色的光：alpha 等於最亮的通道，淺色桌布上不會變成灰影。
    inline float4 roll_glow(float3 c) { c = softClip(c); return float4(min(c, 1.0), saturate(max(c.r, max(c.g, c.b)))); }
    inline float roll_top(float y, constant RollFrame &f) { return smoothstep(0.02, 0.30, y / f.stage.x); }
    inline float roll_edge(float x, constant RollFrame &f) {
        float soft = min(\(RollStage.soft) * f.view.z, f.view.x * 0.1);
        return smoothstep(0.0, soft, x) * smoothstep(0.0, soft, f.view.x - x);
    }
    inline float3 roll_hand(float isLeft, constant RollFrame &f) { return isLeft > 0.5 ? f.left.rgb : f.right.rgb; }
    // 沒有音可依據的光：左邊是左手的顏色，右邊是右手的。
    inline float3 roll_sweep(float along, constant RollFrame &f) { return mix(f.left.rgb, f.right.rgb, smoothstep(0.25, 0.75, along)); }
    // 滑奏的光掃到這個鍵之後幾秒；與 RollDrop 相同。
    inline float2 roll_since(float along, constant RollFrame &f) {
        return f.drop.x - float2(\(RollDrop.first(0)) + \(RollDrop.sweep) * along, \(RollDrop.turn) + \(RollDrop.back) * (1 - along));
    }

    """
}

/// 琴鍵：半透明的玻璃白鍵與深色黑鍵，按下時沉下去、整個鍵亮成那隻手的顏色。
enum RollKeyShaders {
    static let source = """
    vertex RollOut roll_key_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RollFrame &f [[buffer(0)]], const device RollKey *keys [[buffer(1)]]) {
        RollKey k = keys[iid];
        bool black = k.place.z > 0.5;
        float pad = 3 * f.view.z, length = (f.stage.y - f.stage.x) * (black ? 0.62 : 1.0);
        float2 q = roll_corner(vid), low = float2(k.place.x - k.place.y - pad, f.stage.x), high = float2(k.place.x + k.place.y + pad, f.stage.x + length + pad);
        float2 px = mix(low, high, q);
        RollOut out;
        out.position = roll_clip(px, f);
        out.at = (px - float2(k.place.x, f.stage.x)) / f.view.z;
        out.a = float4(k.place.y / f.view.z, length / f.view.z, k.place.zw);
        out.b = k.light;
        out.tone = roll_hand(k.light.w, f);
        return out;
    }
    fragment float4 roll_key(RollOut in [[stage_in]], constant RollFrame &f [[buffer(0)]]) {
        float pixel = 0.5 / f.view.z, wide = in.a.x, length = in.a.y, along = in.a.w;
        bool black = in.a.z > 0.5;
        float press = in.b.x, glow = in.b.y, flash = in.b.z, unit = length / (black ? 20.0 : 32.0);
        // 前緣露出一小片正面；按下時頂面往下沉，正面就看不到了。
        float lip = (black ? 2.6 : 2.4) * unit * (1 - 0.9 * saturate(press)), sink = 1.0 * unit * press;
        float round = min(black ? 1.6 : 2.2, wide * 0.6), bottom = length - (black ? 1.0 : 0.6) * unit + sink * 0.6;
        float2 p = float2(in.at.x, in.at.y - bottom * 0.5 + 4);
        float body = sdBox(p, float2(wide - (black ? 0.0 : 0.18), bottom * 0.5 + 4), round);
        float face = sdBox(p + float2(0, lip * 0.5), float2(wide - (black ? 0.7 : 0.18), bottom * 0.5 + 4 - lip * 0.5), round);
        float cover = smoothstep(pixel, -pixel, body), top = smoothstep(pixel, -pixel, face);
        float y = in.at.y / length, side = wide - abs(in.at.x);

        float3 c; float a;
        if (black) {
            c = mix(float3(0.035, 0.045, 0.075), float3(0.12, 0.14, 0.20), top * (0.35 + 0.65 * y));
            c += float3(0.30, 0.35, 0.44) * top * smoothstep(0.9, 0.2, abs(in.at.x + wide * 0.34)) * smoothstep(0.1, 0.5, y) * 0.55;
            a = 0.94;
        } else {
            c = mix(float3(0.60, 0.67, 0.78), mix(float3(0.80, 0.85, 0.92), float3(0.93, 0.95, 0.98), y), top);
            c *= 1 - 0.30 * smoothstep(0.20, 0.0, y);
            a = 0.74;
        }
        // 大鼓：整排琴鍵輕輕吸一口氣；張力：從兩側往中間暗下來。
        c *= 1 + 0.10 * f.state.z * (black ? 0.4 : 1.0);
        float dusk = f.state.y * smoothstep(0.55 - 0.5 * f.state.y, 0.75 - 0.35 * f.state.y, abs(along - 0.5) * 2);
        c *= 1 - 0.55 * dusk;
        a *= 1 - 0.25 * dusk;

        // 沉下去的鍵：左右是鄰居擋出來的影子，裡面整條亮起來，越靠音條越亮。
        float sunk = saturate(press) * smoothstep(1.8, 0.0, side) * top;
        float lit = saturate(glow);
        float3 light = in.tone * (0.86 + 0.14 * smoothstep(0.7, 0.0, y)) + (1 - in.tone) * (0.42 * exp(-y * 4.5) + 0.5 * flash * exp(-y * 2));
        c = mix(c, light * (top > 0.5 ? 1.0 : 0.6), lit * (black ? 0.95 : 0.98));
        a = mix(a, 1.0, lit);
        c *= 1 - 0.38 * sunk;

        // 爆點：滑奏的光掃過每一個鍵。
        if (f.drop.y > 0) {
            float2 since = roll_since(along, f);
            float pass = (since.x > 0 ? exp(-since.x / 0.16) : 0.0) + (since.y > 0 ? 0.8 * exp(-since.y / 0.16) : 0.0);
            pass *= f.drop.y * (1 - smoothstep(2.0, 2.35, f.drop.x));
            c = mix(c, mix(roll_sweep(along, f), float3(1), 0.45 * pass), saturate(pass) * top);
            a = mix(a, 1.0, saturate(pass));
        }
        // 鍵與鍵之間的縫、黑鍵落在白鍵上的影子。
        float shade = black ? 0.42 * exp(-max(body, 0.0) / 1.1) * step(0.0, in.at.y) : 0.55 * smoothstep(0.9, 0.0, abs(body)) * (1 - cover * 0.4);
        float4 out = roll_over(float4(min(c, 1.0), 1) * a * cover, float4(0.02, 0.03, 0.06, 1) * shade);
        return out * roll_edge(in.position.x, f);
    }

    """
}
