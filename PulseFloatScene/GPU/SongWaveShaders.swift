/// 換歌效果的著色器；參數與順序見 `SongWavePass.Uniforms`。
/// 長度以視窗高為單位、原點在中央；玻璃波是橢圓，半徑 1 剛好碰到視窗的四邊。
enum SongWaveShaders {
    static let source = GPUShader(shared + glass + shards)

    private static let shared = """
    struct SongWaveUniforms {
        float4 view;   // 寬、高（px）、每 pt 像素數、經過秒數
        float4 pulse;  // 強度（已乘動態強度）、種子、全長（秒）、折射取樣數
        float4 accent; // 玻璃波的顏色
        float4 grid;   // 碎片的欄、列、重新開始、保留
    };
    constant float FRONT_REACH = 1.66, FRONT_TIME = 1.02, FRONT_EASE = 2.0;

    // 玻璃波在 age 秒時的半徑，以及半徑 r 的地方被掃到的時刻。
    inline float front_radius(float age) { return FRONT_REACH * (1.0 - pow(1.0 - saturate((age + 0.02) / FRONT_TIME), FRONT_EASE)); }
    inline float front_arrival(float r) { return FRONT_TIME * (1.0 - pow(saturate(1.0 - r / FRONT_REACH), 1.0 / FRONT_EASE)) - 0.02; }
    inline float brightest(float3 c) { return max(c.r, max(c.g, c.b)); }
    // 加一層光：不透明度跟著最亮的通道，淺色桌布上是有色的光而不是變白。
    inline float4 lit(float4 c, float3 light) { float a = min(1.0, brightest(light)); return float4(light, a) + c * (1.0 - a); }
    // 光譜上的一個波長（0 紅...1 紫）。
    inline float3 wavelength(float u) { return saturate(1.5 - abs(4.0 * u - float3(1, 2, 3))); }
    """

    /// 往前一推、玻璃波與橫向光條。
    private static let glass = """
    fragment float4 songwave_glass(FullscreenOut in [[stage_in]], texture2d<float> stage [[texture(0)]], constant SongWaveUniforms &u [[buffer(0)]]) {
        float2 size = u.view.xy, half_ = float2(size.x / size.y, 1.0) * 0.5, q = (in.uv - 0.5) * size / size.y, pt = in.position.xy / u.view.z;
        float age = u.view.w, t = age / u.pulse.z, power = u.pulse.x, point = u.view.z / size.y;
        float3 accent = u.accent.rgb;
        float edge = edge_mask(pt, size / u.view.z, 16.0), settle = 1.0 - smoothstep(0.66, 0.98, t);

        // 玻璃波：d 是到波前的距離（正值在外側），x 是在玻璃管截面上的位置 -1...1。
        float r = max(length(q / half_), 1e-4), front = front_radius(age);
        float2 slope = q / (half_ * half_) / r;
        float steep = max(length(slope), 1e-4), d = (r - front) / steep;
        float2 normal = slope / steep;
        float width = (0.050 + 0.085 * saturate(front)) * (0.75 + 0.25 * power), x = clamp(d / width, -1.0, 1.0);
        float glass = saturate((width - abs(d)) * size.y + 0.5);

        // 欠阻尼的彈簧：開始的那一幀已經衝到最前面。越靠近視窗邊緣動得越少，畫面不會被切掉。
        float spring = 0.060 * power * exp(-age * 7.5) * cos(age * 17.0);
        float2 border = half_ - abs(q);
        float hold = smoothstep(0.0, 0.16, min(border.x, border.y)) * settle;
        float2 base = q * (1.0 - spring / (1.0 + spring) * hold);
        // 厚玻璃：中間放大，邊緣急遽彎折；最初幾幀整張畫面沿著衝的方向拉出色散。
        float2 bend = -normal * width * (0.62 * x + 0.95 * x * x * x * x * x) * settle * min(power, 1.3) * edge;
        // 往外取樣時最多取到視窗邊，滿版的主題才不會在玻璃裡缺一角；波前離開視窗時折射也跟著放鬆。
        float2 room = saturate(border * 0.8 / max(abs(bend) * 1.2, 1e-4));
        bend *= select(float2(1), room, bend * q > 0.0) * (1.0 - smoothstep(0.80, 1.35, front));
        float2 rush = -q * 0.075 * power * exp(-age * 16.0) * hold;
        float2 plain = base * size.y / size + 0.5;
        float4 c = stage.sample(linearZero, plain);
        if (glass > 0.0 || age < 0.2) {
            float2 shift = (glass > 0.0 ? bend : float2(0)) * size.y / size, smear = rush * size.y / size;
            float3 sum = 0, weight = 0;
            float cover = 0;
            int count = int(u.pulse.w), i = 0;
            while (i < count) {
                float w = float(i) / float(count - 1);
                float3 tint = wavelength(w);
                float4 s = stage.sample(linearZero, plain + shift * (0.80 + 0.40 * w) + smear * w);
                sum += s.rgb * tint;
                weight += tint;
                cover += s.a;
                i += 1;
            }
            float4 split = float4(sum / weight, cover / float(count));
            split.a = max(split.a, brightest(split.rgb));
            // 玻璃的輪廓以覆蓋率混合，邊緣才不會有鋸齒；一開始整張畫面都在色散，慢慢收回玻璃裡。
            c = mix(c, split, max(glass, smoothstep(0.2, 0.1, age)));
        }

        // 波前剛過去的地方：亮部被扯走一點，再慢慢補回來。
        float behind = smoothstep(width, -width, d) * exp(min(d + width, 0.0) / 0.20) * settle;
        c *= 1.0 - 0.22 * min(power, 1.2) * behind;

        // 管壁上的光：左上方來的主光，加上兩側細亮的邊。
        float facing = 0.30 + 0.70 * pow(abs(dot(normal, float2(-0.50, -0.866))), 1.6);
        float rimWidth = 0.85 * point, spread = 1.0 - 0.45 * saturate(front);
        float outer = exp(-pow((d - width) / rimWidth, 2.0)), inner = exp(-pow((d + width) / rimWidth, 2.0));
        float gleam = exp(-pow((x - 0.42) / 0.13, 2.0)) * facing * facing + 0.5 * exp(-pow((x + 0.55) / 0.10, 2.0)) * (1.0 - facing);
        float3 light = mix(accent, float3(1), 0.38) * (0.95 * outer + 0.50 * inner) * facing + mix(accent, float3(1), 0.22) * gleam * 0.42;
        // 外側一圈極細的光譜，內側柔和的餘光。
        float fringe = (d - width) / (6.5 * point);
        if (fringe > 0.0 && fringe < 1.0) light += wavelength(1.0 - fringe) * mix(float3(1), accent, 0.45) * 0.42 * facing * sin(fringe * PI);
        // 波前離開視窗時餘光先退，才不會在邊緣照出一個方框。
        light += accent * (0.26 * exp(-abs(d) / (width * 0.9)) + 0.20 * behind) * (0.6 + 0.4 * facing) * (1.0 - smoothstep(0.62, 1.12, front));
        light *= settle * spread * min(power, 1.3) * smoothstep(0.02, 0.16, front);
        // 後面跟著一道細細的餘波。
        float second = front_radius(age - 0.13), late = (r - second) / steep;
        light += mix(accent, float3(1), 0.25) * (0.55 * exp(-pow(late / (1.1 * point), 2.0)) + 0.16 * exp(-abs(late) / 0.045))
            * facing * settle * min(power, 1.3) * smoothstep(0.05, 0.3, second) * (1.0 - 0.6 * saturate(second));

        // 橫向的光條：只有最初幾幀，由中央射向兩端。
        float flash = exp(-age * 9.0) * smoothstep(1.0, 0.6, age / 0.45) * power;
        if (flash > 0.004) {
            float reach = half_.x * (0.80 + 0.25 * smoothstep(0.0, 0.06, age)), along = saturate(1.0 - abs(q.x) / reach);
            float y = abs(q.y) / point;
            float core = exp(-pow(y / (0.7 + 1.9 * along * along), 2.0)) * sqrt(along), halo = exp(-y / (2.5 + 9.0 * along)) * along;
            float heart = exp(-dot(q, q) / 0.012);
            light += (mix(accent, float3(1), 0.45) * core * 1.1 + accent * (0.60 * halo + 0.55 * heart)) * flash;
        }
        return lit(c, softClip(light) * edge);
    }
    """

    /// 被玻璃波扯下來的碎片：波前到達的那一刻記下那裡最亮的顏色，之後自己飛、捲曲、燒盡。
    private static let shards = """
    struct Shard { float4 color; float4 home; }; // home：x、y 位置，z 出發的時刻（負值表示還沒），w 亂數

    kernel void songwave_tear(uint2 cell [[thread_position_in_grid]], texture2d<float> stage [[texture(0)]],
                            device Shard *shards [[buffer(1)]], constant SongWaveUniforms &u [[buffer(0)]]) {
        uint2 grid = uint2(u.grid.xy);
        if (cell.x >= grid.x || cell.y >= grid.y) return;
        device Shard &shard = shards[cell.y * grid.x + cell.x];
        if (u.grid.z > 0.5) { shard.color = 0; shard.home = float4(0, 0, -1, 0); }
        if (shard.home.z >= 0) return;
        float2 half_ = float2(u.view.x / u.view.y, 1.0) * 0.5, key = float2(cell) + u.pulse.y * 91.0;
        float arrival = front_arrival(length((float2(cell) + 0.5) / float2(grid) * 2.0 - 1.0));
        if (arrival > u.view.w) return;
        // 細線也抓得到：格子裡取幾點，留最亮的。
        float4 best = 0;
        float2 place = 0.5;
        int i = 0;
        while (i < 6) {
            float2 uv = (float2(cell) + hash22(key + float(i) * 7.7)) / float2(grid);
            float4 c = stage.sample(linearClamp, uv, level(0));
            if (brightest(c.rgb) > brightest(best.rgb)) { best = c; place = uv; }
            i += 1;
        }
        shard.color = best;
        shard.home = float4((place - 0.5) * 2.0 * half_, arrival, hash21(key + 3.1));
    }

    struct ShardOut { float4 position [[position]]; float2 local; float4 color [[flat]]; };

    inline float2 shard_place(float2 home, float2 outward, float2 flow, float speed, float t) {
        return home + outward * speed * (1.0 - exp(-4.2 * t)) / 4.2 + flow * t * t * 0.85;
    }

    vertex ShardOut songwave_shard_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Shard *shards [[buffer(1)]],
                                        constant SongWaveUniforms &u [[buffer(0)]]) {
        ShardOut out;
        out.position = float4(-4, -4, 0, 1);
        out.local = 0; out.color = 0;
        Shard shard = shards[iid];
        float2 rnd = hash22(float2(shard.home.w * 911.0, float(iid % 977)));
        float t = u.view.w - shard.home.z, life = 0.38 + 0.55 * rnd.x, power = min(u.pulse.x, 1.5), glow = brightest(shard.color.rgb);
        if (shard.home.z < 0 || t < 0 || t >= life || glow < 0.14 || shard.home.w > 0.30 + 0.35 * power) return out;
        float2 half_ = float2(u.view.x / u.view.y, 1.0) * 0.5, home = shard.home.xy, slope = home / (half_ * half_);
        // 沿著波前的法線飛；正中央沒有方向，隨機挑一個。
        float2 outward = length(slope) > 0.02 ? normalize(slope) : float2(cos(rnd.y * TAU), sin(rnd.y * TAU));
        float2 flow = curl(home * 3.4 + u.pulse.y * 19.0, rnd.x * 0.8);
        // 少數幾道又長又亮，其餘是細小的火星。
        float grand = smoothstep(0.80, 0.98, rnd.y);
        float speed = (0.40 + 0.75 * rnd.y + 1.30 * grand) * (0.55 + 0.45 * power), burn = t / life;
        float2 head = shard_place(home, outward, flow, speed, t), tail = shard_place(home, outward, flow, speed, max(0.0, t - (0.065 + 0.060 * grand) * (1.0 - 0.3 * burn)));
        float2 along = head - tail;
        float point = u.view.z / u.view.y, reach = length(along);
        along = reach > 1e-5 ? along / reach : outward;
        float width = (0.55 + 0.55 * rnd.x + 0.70 * grand) * point * (1.0 - 0.45 * burn), tall = max(reach * 0.5, width);
        float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0, side = float2(-along.y, along.x);
        float2 p = (head + tail) * 0.5 + along * corner.x * (tall + width) + side * corner.y * (width + 0.5 * point);
        out.position = float4(p / half_ * float2(1, -1), 0, 1);
        out.local = corner * float2(1, 1.0 + 0.5 * point / width);
        // 剛扯下來最亮，接著燒成主色、熄滅；飽和的顏色在淺色桌布上才看得見。
        float3 hue = shard.color.rgb / glow;
        float3 hot = mix(hue, u.accent.rgb / max(brightest(u.accent.rgb), 1e-3), 0.65 * smoothstep(0.15, 0.9, burn));
        float2 size = u.view.xy / u.view.z;
        float fade = (1.0 - burn * burn) * (1.0 - 0.5 * burn) * (0.62 + 0.38 * grand) * smoothstep(0.0, 0.02, t + 0.01) * edge_mask((head / half_ * 0.5 + 0.5) * size, size, 18.0);
        fade *= (1.0 - smoothstep(0.80, 0.99, u.view.w / u.pulse.z)) * saturate(0.55 + glow) * min(1.0, 0.5 + 0.5 * power);
        out.color = float4(hot, 1.0) * fade;
        return out;
    }
    fragment float4 songwave_shard_fragment(ShardOut in [[stage_in]]) {
        // 頭亮尾細。
        float body = 0.5 + 0.5 * in.local.x, across = abs(in.local.y) / mix(0.25, 1.0, body);
        return in.color * (body * smoothstep(1.0, 0.85, body) * smoothstep(1.15, 0.55, across) * 1.15);
    }
    """
}
