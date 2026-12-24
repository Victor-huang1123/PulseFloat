/// 龍身：沿著中心線掃出來的管子、一片壓一片的魚鱗、腹甲，以及當頻譜的背鰭。
enum DragonBodyShaders {
    static let source = """
    constant int DRAGON_RINGS = 224, DRAGON_SIDES = 20;
    struct DragonBodyOut {
        float4 position [[position]];
        float3 world, normal, along;
        float2 skin;   // x 沿身體的鱗片座標、y 繞身體的角度（0 是背）
        float at;
    };
    vertex DragonBodyOut dragon_body_vertex(uint id [[vertex_id]], constant DragonScene &s [[buffer(1)]], constant DragonStation *stations [[buffer(2)]]) {
        int ring = int(id) / (DRAGON_SIDES + 1), side = int(id) % (DRAGON_SIDES + 1);
        float at = float(ring) / float(DRAGON_RINGS), turn = (float(side) / float(DRAGON_SIDES) - 0.5) * TAU;
        DragonFrame f = dragon_station(at, stations);
        float swell = 1 + 0.14 * dragon_wave(at, s);
        // 截面略高，背脊收尖。
        float c = cos(turn), sn = sin(turn), high = c > 0 ? 1.10 + 0.10 * pow(c, 8.0) : 0.98;
        float3 out3 = f.n * c * high + f.b * sn * 0.96;
        DragonBodyOut out;
        out.world = f.p + out3 * f.radius * swell;
        out.normal = normalize(f.n * c / high + f.b * sn / 0.96);
        out.along = f.t;
        out.skin = float2(f.u, turn);
        out.at = at;
        out.position = dragon_project(out.world, s);
        return out;
    }

    struct DragonScale { float edge, across, lift, seed; float2 id; };
    // 魚鱗：每一片是往尾巴伸的半圓，靠近頭的壓住後面的；由上層往下找第一片蓋到的。
    inline DragonScale dragon_scale(float2 c) {
        DragonScale o = { 0, 0, 0, 0, float2(0) };
        float cover = 1;
        float base = floor(c.x);
        for (int k = 2; k >= 0; k--) {
            float row = base + float(k), shift = 0.5 * fmod(abs(row), 2.0);
            float column = floor(c.y - shift + 0.5), dx = c.y - shift - column, dy = max(row - c.x, 0.0);
            float d = length(float2(dx / 0.60, dy / 1.62));
            if (d < 1) {
                o.edge = 1 - d;
                o.across = dx;
                o.lift = cover;
                o.id = float2(row, fmod(column + 44.0, 22.0));
                o.seed = hash21(o.id + 3.7);
                return o;
            }
            cover = min(cover, smoothstep(0.0, 0.42, d - 1));
        }
        return o;
    }

    fragment DragonPixel dragon_body_fragment(DragonBodyOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant DragonScene &s [[buffer(1)]],
                                              constant float4 *levels [[buffer(3)]], depth2d<float> shadow [[texture(2)]]) {
        float3 n = normalize(in.normal), v = dragon_view(in.world, s), t = normalize(in.along), around = cross(t, n);
        float turn = abs(in.skin.y), wave = dragon_wave(in.at, s), level = dragon_level(in.at, levels);
        float2 lattice = float2(in.skin.x * 4.4, in.skin.y / TAU * 22);
        float blur = max(fwidth(lattice.x), length(float2(dfdx(in.skin.y), dfdy(in.skin.y))) * 22 / TAU);
        float detail = 1 - smoothstep(0.35, 0.95, blur);
        float belly = smoothstep(1.98, 2.06, turn);
        DragonScale scale = dragon_scale(lattice);
        float rim = smoothstep(0.20, 0.05, scale.edge) * detail;

        // 鱗片微微翹起：越靠近尾端越高；力量經過時整片翻開。
        float tilt = 0.22 + 0.75 * wave;
        float3 shaped = normalize(n + (t * (tilt * (0.8 - 1.3 * scale.edge)) + around * scale.across * 0.95) * detail * (1 - belly));
        float height = saturate(0.5 + 0.5 * cos(turn));
        float3 base = mix(s.main.rgb, s.deep.rgb, smoothstep(0.40, 0.95, height) * 0.80);
        base = mix(base, s.main.rgb * 1.10 + s.glow.rgb * 0.05, smoothstep(0.55, 0.20, height) * 0.6);
        base *= 1 + (scale.seed - 0.5) * 0.45 * detail;
        base *= mix(1.0, 0.38 + 0.62 * scale.lift, detail);
        // 虹彩：視線越斜越偏向發光色，每片略有不同。
        float nv = saturate(dot(shaped, v));
        float film = 0.5 + 0.5 * cos((nv * 1.7 + scale.seed * 0.35 + in.at * 2.0) * TAU);
        base = mix(base, mix(s.glow.rgb, s.mane.rgb, film) * 0.75, (0.05 + 0.24 * pow(1 - nv, 2.0)));
        float metal = 0.38 + 0.5 * rim;
        base = mix(base, s.metal.rgb * 0.75, rim * 0.45);

        // 腹甲：橫向的寬板，邊緣一道金屬線。
        float plate = fract(in.skin.x * 1.9), groove = smoothstep(0.0, 0.16, plate) * smoothstep(1.0, 0.90, plate);
        float seam = smoothstep(0.10, 0.03, abs(turn - 2.04)) * detail;
        float3 under = mix(s.main.rgb, s.cloudHigh.rgb, 0.55) * mix(0.45, 1.0, mix(0.7, groove, detail));
        base = mix(base, under, belly);
        shaped = normalize(shaped + t * (0.5 - plate) * 0.6 * belly * detail);
        base = mix(base, s.metal.rgb, seam * 0.8);
        metal = mix(metal, 0.12, belly) + seam * 0.5;

        float ao = mix(1.0, 0.28, smoothstep(0.9, 2.7, turn)) * mix(1.0, 0.55 + 0.45 * scale.lift, detail * (1 - belly));
        ao *= smoothstep(1.02, 0.86, in.at) * 0.45 + 0.55;
        float3 c = dragon_shade(in.world, shaped, v, base, saturate(metal), 0.62, ao, dragon_sun(in.world, n, 0.022, s, shadow), s);

        // 背鰭的光滲進旁邊的鱗片，沿著鱗縫流下來。
        float bleed = level * level * exp(-turn * 2.3) * (0.55 + 0.75 * rim + 0.5 * (1 - scale.lift) * detail);
        float3 emit = s.glow.rgb * bleed * 1.1;
        emit += mix(s.glow.rgb, s.metal.rgb, 0.4) * wave * (1 - belly * 0.7) * (0.16 + 0.95 * rim * height + 0.55 * pow(scale.seed, 4.0) * smoothstep(0.0, 0.5, scale.edge) * detail);
        // hi-hat：少數幾片鱗各閃一下。
        float spark = 0;
        for (int i = 0; i < 6; i++) {
            float4 hit = audio.snaps[i];
            if (hit.y <= 0) continue;
            float pick = fract(scale.seed * 7.31 + hit.w + scale.id.y * 0.37);
            spark += step(0.984, pick) * hit.y * exp(-hit.x / 0.09);
        }
        float3 glint = (s.metal.rgb * 0.6 + 0.4) * spark * detail * (1 - belly) * smoothstep(0.10, 0.75, scale.edge) * 4.0 * audio.clock.w;
        c += emit + glint;
        DragonPixel out;
        out.color = dragon_encode(dragon_haze(c, in.world, s) + emit * 0.4);
        out.glow = float4(emit * 0.55 + glint * 0.7, 1);
        return out;
    }

    // MARK: 背鰭
    constant int DRAGON_SPINE_ROWS = 9;
    struct DragonSpineOut {
        float4 position [[position]];
        float3 world, normal;
        float2 uv;
        float level [[flat]], at [[flat]];
    };
    vertex DragonSpineOut dragon_spine_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]],
                                              constant DragonStation *stations [[buffer(2)]], constant float4 *levels [[buffer(3)]]) {
        int row = int(id) / 3, column = int(id) % 3 - 1;
        float at = (float(which) + 0.5) / float(DRAGON_SPINES), h = float(row) / float(DRAGON_SPINE_ROWS - 1);
        float level = levels[which / 4][which % 4];
        DragonFrame f = dragon_station(0.035 + at * 0.925, stations);
        float size = mix(0.45, 1.0, smoothstep(0.0, 0.45, at)) * (0.82 + 0.18 * sin(float(which) * 2.4));
        float wave = dragon_wave(0.035 + at * 0.925, s);
        float tall = size * (0.060 + 0.40 * level * level * (1.4 - 0.4 * level) + 0.13 * wave);
        // 往尾巴彎的火焰形；底寬略大於間距，低音量時仍是一整排連續的鰭。
        float sway = 0.10 * sin(s.eye.z * 9 - float(which) * 0.42) * s.eye.w;
        float lean = tall * (0.18 * h + (0.52 + sway) * h * h);
        float wide = 0.044 * mix(0.7, 1.0, size) * pow(1 - h, 0.62) * (1 + 0.55 * h * (1 - h));
        float3 p = f.p + f.n * (f.radius * 1.08 + tall * h) - f.t * (lean - float(column) * wide);
        p += f.b * tall * 0.10 * sin(float(which) * 1.7) * h;
        DragonSpineOut out;
        out.world = p;
        out.normal = normalize(f.b * 0.85 + f.t * float(column) * 0.75 + f.n * 0.18);
        out.uv = float2(float(column), h);
        out.level = level;
        out.at = at;
        out.position = dragon_project(p, s);
        return out;
    }
    fragment DragonPixel dragon_spine_fragment(DragonSpineOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> shadow [[texture(2)]]) {
        float3 v = dragon_view(in.world, s), n = normalize(in.normal);
        if (dot(n, v) < 0) n = -n;
        float h = in.uv.y, rib = exp(-in.uv.x * in.uv.x * 14), side = smoothstep(0.55, 0.98, abs(in.uv.x));
        float3 base = mix(mix(s.main.rgb, s.deep.rgb, 0.35), s.metal.rgb * 0.9, saturate(0.55 * side + 0.75 * h * h * h));
        float3 c = dragon_shade(in.world, n, v, base, 0.45, 0.6, mix(0.55, 1.0, h), dragon_sun(in.world, n, 0.022, s, shadow), s);
        float power = in.level * in.level;
        float3 hot = mix(s.glow.rgb, s.glow.rgb * 0.45 + 0.55, 0.35 * power);
        float3 emit = hot * power * (1.15 * exp(-h * 3.0) + 0.42 * rib * (1 - 0.6 * h) + 0.22 * side) + s.glow.rgb * 0.05 * (1 - h);
        DragonPixel out;
        out.color = dragon_encode(dragon_haze(c, in.world, s) + emit * 1.25);
        out.glow = float4(emit * 0.60, 1);
        return out;
    }
    """
}
