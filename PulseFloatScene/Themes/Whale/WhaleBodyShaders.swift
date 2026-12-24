/// 鯨的身體：依骨架彎曲的網格、濕亮的深色皮膚，以及皮膚底下分層的星雲、星星與隨頻譜漲落的光。
enum WhaleBodyShaders {
    static let source = """

    struct WhaleVertex { float4 place, normal, detail; };
    struct WhaleOut {
        float4 position [[position]];
        float3 world;
        float3 normal;
        float3 local;               // 體長為單位：x 是 s、y 往背、z 往側面
        float3 ray;                 // 視線在身體座標裡的方向
        float4 detail;
        float2 fin;                 // x 展向 0…1、y 倍率 w
        int part [[flat]];
        int whale [[flat]];
    };

    vertex WhaleOut whale_vertex(uint id [[vertex_id]], uint who [[instance_id]], constant WhaleFrame &f [[buffer(0)]],
                                 device const WhaleVertex *mesh [[buffer(1)]], device const WhaleNode *nodes [[buffer(2)]]) {
        WhaleVertex v = mesh[id];
        int part = int(v.place.w + 0.5);
        float size = who == 0 ? kMother : 1.22;
        WhaleOut out;
        float3 world, normal, axisX, axisY, axisZ;
        if (part == 0 || part == 4) {
            float x = clamp(v.place.x, 0.0, 1.0) * float(kNodes - 1);
            int i = min(int(x), kNodes - 2);
            float t = x - float(i);
            WhaleNode a = nodes[who * kNodes + i], b = nodes[who * kNodes + i + 1];
            axisX = normalize(mix(a.forward.xyz, b.forward.xyz, t));
            axisY = normalize(mix(a.up.xyz, b.up.xyz, t));
            axisZ = cross(axisX, axisY);
            // 幼鯨的頭與身體比例較圓。
            float2 off = v.place.yz * (who == 0 ? 1.0 : 1.10);
            world = mix(a.position.xyz, b.position.xyz, t) + (axisY * off.x + axisZ * off.y) * size;
            normal = axisX * v.normal.x + axisY * v.normal.y + axisZ * v.normal.z;
            out.local = v.place.xyz;
        } else {
            WhaleFin fin = f.fins[who * 3 + part - 1];
            float3 p = v.place.xyz;
            if (who == 1) p.z *= 0.86;
            float reach = abs(p.z), bend = fin.root.w * reach * reach / 0.17;
            float slope = 2 * fin.root.w * p.z / 0.17;
            axisX = fin.chord.xyz; axisY = fin.normal.xyz; axisZ = fin.span.xyz;
            world = fin.root.xyz + (axisX * p.x + axisY * (p.y + bend) + axisZ * p.z) * size;
            normal = axisX * v.normal.x + axisY * v.normal.y - axisZ * (v.normal.y * slope);
            out.local = p;
        }
        float3 ray = world - f.eye.xyz;
        out.ray = float3(dot(ray, axisX), dot(ray, axisY), dot(ray, axisZ)) / length(ray);
        float3 plane = toPlane(f, world);
        out.position = toClip(f, plane.xy, saturate((world.z + 6) / 12) * -0.98 + 0.99);
        out.world = world;
        out.normal = normalize(normal);
        out.detail = v.detail;
        out.fin = float2(v.normal.w, plane.z);
        out.part = part;
        out.whale = int(who);
        return out;
    }

    struct WhalePixel { float4 color [[color(0)]]; float4 depth [[color(1)]]; };

    // 嘴線：由吻端往後、在眼睛下方轉下去。
    inline float mouthLine(float s) { float k = max(0.0, s - 0.17); return 0.002 - 0.10 * s - 6.5 * k * k; }

    inline float3 nebula(constant WhaleFrame &f, texture2d<float> noise, float2 p, float hue) {
        // 三層視差：深的一層慢而大，近的一層有細絲。橫向的流動每層都是整數圈，繞回時接得上。
        float slow = f.drift.y;
        float wide = noise.sample(mipRepeat, float2(p.x * 1.0 + slow, p.y * 1.3 + 0.31)).g;
        float silk = noise.sample(mipRepeat, float2(p.x * 2.0 - slow, p.y * 2.4 + 0.12 + wide * 0.10)).b;
        float knots = noise.sample(mipRepeat, float2(p.x * 4.0 + slow * 2, p.y * 4.2 + 0.7)).g;
        float mass = smoothstep(0.30, 0.78, wide) * 0.75 + silk * 0.55;
        float3 a = tone(f, hue), b = tone(f, 0.5 + 0.5 * cos(hue * 3.6 + 0.6));
        float3 color = mix(a, b, smoothstep(0.40, 0.75, knots));
        return color * mass * (0.55 + 0.9 * knots);
    }

    fragment WhalePixel whale_fragment(WhaleOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                       texture2d<float> noise [[texture(0)]], texture2d<float> stars [[texture(1)]]) {
        float3 N = normalize(in.normal), V = normalize(f.eye.xyz - in.world), L = moonDirection();
        bool body = in.part == 0, baby = in.whale == 1;
        float s = body || in.part == 4 ? in.local.x : (in.part == 3 ? 0.985 : 0.30 + in.fin.x * 0.10);
        float size = baby ? 1.22 : kMother;
        float detail = f.eye.w;

        // 皮膚：細紋、舊疤與藤壺。
        float2 skinUV = body ? float2(in.local.x * 2.0, in.detail.w * 0.9) : float2(in.local.z * 2.4 + 0.3, in.local.x * 2.4 + 0.2 * in.part);
        float4 skin = noise.sample(mipRepeat, skinUV);
        float scars = smoothstep(0.60, 0.92, noise.sample(mipRepeat, float2(skinUV.x * 1.0 + 0.37, skinUV.y * 5.0)).b) * smoothstep(0.35, 0.7, skin.g);
        float relief = (skin.a - 0.5) * 0.10 + (skin.g - 0.5) * 0.16;
        float pale = 0;          // 腹面與鰭底較白
        float lines = 0, mouth = 0, eye = 0, groove = 0;
        if (body) {
            float angle = in.detail.w;
            // 喉腹的褶溝：從下巴到肚臍，一道一道沿著身體。
            float zone = smoothstep(0.46, 0.34, angle) * smoothstep(0.045, 0.10, s) * smoothstep(0.60, 0.44, s + angle * 0.10);
            zone *= smoothstep(0.002, 0.014, mouthLine(min(s, 0.262)) + smoothstep(0.20, 0.44, s) * 0.10 - in.local.y);
            float u = angle * 23 + 0.5 + sin(s * 9) * 0.12, wide = max(fwidth(u), 1e-4);
            float d = abs(fract(u) - 0.5);
            groove = (1 - smoothstep(0.04, 0.05 + max(0.14, wide), d)) * zone * saturate(1.4 - wide * 1.6);
            lines = zone;
            relief += cos(u * TAU) * -0.35 * zone * saturate(1 - wide * 1.4);
            float m = in.local.y - mouthLine(s), mw = max(fwidth(m), 1e-5);
            mouth = (1 - smoothstep(0.0007, 0.0016 + mw * 1.2, abs(m))) * smoothstep(0.272, 0.252, s) * step(0.004, s);
            float2 e = float2(s - 0.258, in.local.y + 0.040);
            eye = length(e * float2(1, 1.25));
            pale = smoothstep(0.42, 0.10, angle) * 0.5;
        } else if (in.part != 4) {
            pale = in.part == 3 ? 0.10 : 0.20;
        }
        N = normalize(N + (float3(0, 1, 0) * relief + float3(relief * 0.6, 0, 0)) * (detail > 0 ? 1.0 : 0.5));

        float facing = saturate(dot(N, V)), toMoon = dot(N, L);
        float3 H = normalize(L + V);
        float3 base = f.deep.rgb * (1.15 + 0.7 * skin.g) + f.mist.rgb * pale * 0.34;
        base = mix(base, f.mist.rgb * 0.9, scars * 0.20);
        float3 color = base * (0.55 + 0.75 * saturate(0.45 + toMoon * 0.6));
        // 濕亮的反光與月光的輪廓線。
        float gloss = pow(saturate(dot(N, H)), 46.0) * 0.55 + pow(saturate(dot(N, H)), 9.0) * 0.16;
        float fresnel = pow(1 - facing, 3.2);
        float sky = saturate(N.y * 0.5 + 0.5);
        color += f.moon.rgb * f.mist.w * (gloss * (0.7 + 0.5 * skin.a) + fresnel * (0.10 + 1.45 * saturate(toMoon + 0.30)) + 0.07 * sky * sky);
        // 雲海反射上來的光。
        color += f.mist.rgb * f.mist.w * (0.30 * saturate(-N.y) + 0.35 * fresnel * saturate(0.2 - N.y));

        // 體內：把視線延伸到身體的軸線，再往前往後幾層取樣。
        float lit = f.light.y <= 0 ? f.light.x * (baby ? 0.85 : 1.0) : f.light.x * smoothstep(f.light.y * 1.45 - 0.25, f.light.y * 1.45, 1.0 - s + 0.001);
        float hue = pitchAt(s);
        if (body) {
            float2 across = normalize(in.ray.yz + float2(0, -1e-4));
            float run = in.ray.x / max(0.35, length(in.ray.yz));
            float2 side = float2(-across.y, across.x);
            float depth = -dot(in.local.yz, across);
            float h = dot(in.local.yz, side);
            float x = in.local.x - run * depth;
            float top = in.detail.x, bottom = in.detail.y;
            // 靜止時體內仍留著一池淺淺的光。
            float calm = 1 - f.camera.w, level = max(levelAt(f, hue) * (baby ? 0.8 : 1.0), calm * (0.20 + 0.10 * sin(s * 7.0)));
            float wave = surge(audio, s) * f.mid.w;
            float swell = noise.sample(mipRepeat, float2(x * 3.0 + f.drift.y * 3, 0.37)).g - 0.5;
            level = saturate(level * (0.86 + 0.14 * f.mid.w) + wave * 0.34 + f.stage.y * (0.55 + 0.5 * swell));
            float fill = mix(-bottom, top, 0.10 + 0.84 * level) + swell * 0.020;
            float soft = 0.012 + 0.010 * level;
            float below = smoothstep(fill + soft, fill - soft * 2.2, h);
            float inside = smoothstep(0.10, 0.62, facing);
            float2 q = float2(x, h);
            float3 gas = nebula(f, noise, q * float2(1, 1) + float2(0.02 * run, 0), hue);
            float deepFade = smoothstep(-bottom * 1.1, fill, h);
            float power = 0.14 + 1.0 * level + 0.45 * wave;
            float3 glow = gas * gas * 0.95 * (0.20 + below * power * (0.5 + 1.0 * deepFade)) + gas * below * power * 0.42 * (0.4 + 0.6 * deepFade);
            glow += tone(f, hue) * tone(f, hue) * below * power * 0.13;
            // 光的水面：一道柔亮的線，下方慢慢沉下去。
            float rim = exp(-pow((h - fill) / (0.0055 + 0.004 * level), 2.0)), halo = exp(-pow((h - fill) / 0.026, 2.0));
            glow += mix(tone(f, hue), f.moon.rgb, 0.30) * (rim * (0.30 + 1.15 * level) + halo * 0.35 * level) * smoothstep(0.02, 0.16, level + 0.03);
            // 星星與星座在更深的一層，隨視角錯開。
            float2 at = float2(x - 0.035 * run, h * 1.08 + 0.004);
            float4 star = stars.sample(mipClamp, float2(at.x, 0.5 - at.y * 4));
            float twinkle = 0.62 + 0.38 * sin(f.drift.z * (2 + floor(star.a * 4)) + star.a * 40);
            twinkle += f.drift.w * step(0.55, fract(star.a * 7.3 + audio.snaps[0].w)) * 1.5 * f.mid.w;
            float keep = 1 - 0.92 * f.stage.x;
            float3 starColor = mix(f.moon.rgb, tone(f, fract(star.a * 3.1)), 0.35);
            glow += starColor * (star.r * 0.55 + star.g * 1.35 * twinkle + star.b * 0.30) * keep * (0.45 + 0.55 * lit);
            color = mix(color, color * 0.72, inside) + glow * inside * (0.12 + 0.88 * lit) * f.camera.w;
            color += glow * inside * lit * calm * 2.1;
            // 褶溝：跟著所在的頻段亮。
            float ridge = groove * (0.12 + 1.10 * level * (0.4 + 0.6 * level) + 0.6 * wave);
            color = mix(color, color * 0.62, lines * (1 - groove) * 0.35);
            color += mix(tone(f, hue), f.moon.rgb, 0.18 + 0.25 * level) * ridge * lit * (0.35 + 0.65 * facing) * (1 + 0.9 * calm);
            color = mix(color, f.deep.rgb * 0.35, mouth * 0.85);
            // 眼睛：小而深，帶一點月光。
            float pupil = smoothstep(0.0062, 0.0046, eye), lid = smoothstep(0.0115, 0.0070, eye) * (1 - pupil);
            color = mix(color, f.deep.rgb * 0.25, pupil * 0.95);
            color += f.mist.rgb * lid * 0.22;
            float2 spark = float2(s - 0.2562, in.local.y + 0.0382);
            color += f.moon.rgb * smoothstep(0.0021, 0.0010, length(spark)) * 0.9;
        } else {
            // 鰭薄，光從根部透進來。
            float root = in.part == 3 ? exp(-abs(in.local.z) * 13) : exp(-in.fin.x * 2.6);
            float level = levelAt(f, hue), beat = f.light.z * f.mid.w;
            float silk = noise.sample(mipRepeat, float2(in.local.z * 3.0, in.local.x * 5 + 0.4)).b;
            float power = (0.10 + 0.70 * level) * (0.35 + 0.65 * root) + f.stage.y * 0.35;
            if (in.part == 3) power += beat * 0.55 * (0.4 + 0.6 * smoothstep(0.0, 0.17, abs(in.local.z)));
            color += tone(f, hue) * (0.25 + 1.6 * silk) * power * lit * smoothstep(0.0, 0.6, facing) * 0.9;
            float edge = in.part == 4 ? 0 : smoothstep(0.75, 1.0, abs(in.detail.x));
            color += f.moon.rgb * edge * f.mist.w * 0.10 * (0.4 + saturate(N.y + 0.3));
        }
        // 遠側的鰭沉在身體的影子裡。
        if (in.part == 2) color *= 0.62;
        WhalePixel out;
        out.color = float4(softClip(max(color, 0.0)), 1);
        out.depth = float4(in.world.z, 1, 0, 1);
        return out;
    }
    """
}
