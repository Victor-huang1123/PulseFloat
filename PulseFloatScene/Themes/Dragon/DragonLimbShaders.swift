/// 彎曲的錐管（鹿角、牙、腿、爪、龍鬚）與毛束（鬃毛、鬍、腿後的火焰毛、尾巴）。
/// 形狀都是固定的資料，放在頭、下顎或身體某一點的座標裡，由頂點著色器帶著走。
enum DragonLimbShaders {
    static let source = """
    struct DragonTube { float4 a, b, c, d, look; }; // 三次曲線的控制點與半徑；look：所在部位、身體位置、材質、編號
    struct DragonLock { float4 root, dir, bend, look; }; // 根部與長度；方向與寬度；彎曲方向與相位；look：所在部位、身體位置、柔軟度、明暗
    constant int DRAGON_TUBE_ROWS = 20, DRAGON_TUBE_SIDES = 8, DRAGON_LOCK_ROWS = 18;

    // 部位：0 身體、1 頭、2 下顎。
    inline float3 dragon_attach(float3 p, float part, float at, constant DragonScene &s, constant DragonStation *stations) {
        if (part < 0.5) { DragonFrame f = dragon_station(at, stations); return f.p + f.t * p.x + f.n * p.y + f.b * p.z; }
        if (part > 1.5) p = dragon_jaw_turn(p, s.headX.w);
        return s.headP.xyz + dragon_head_turn(p, s) * s.headY.w;
    }
    inline float3 dragon_attach_turn(float3 v, float part, float at, constant DragonScene &s, constant DragonStation *stations) {
        if (part < 0.5) { DragonFrame f = dragon_station(at, stations); return f.t * v.x + f.n * v.y + f.b * v.z; }
        if (part > 1.5) v = dragon_jaw_turn(v + float3(DRAGON_HINGE, 0), s.headX.w) - float3(DRAGON_HINGE, 0);
        return dragon_head_turn(v, s);
    }

    struct DragonTubeOut {
        float4 position [[position]];
        float3 world, normal;
        float2 uv;
        float kind [[flat]], seed [[flat]];
    };
    inline float3 dragon_tube_point(DragonTube in, float h, constant DragonScene &s, constant DragonStation *stations) {
        float k = 1 - h;
        float3 p = in.a.xyz * (k * k * k) + in.b.xyz * (3 * k * k * h) + in.c.xyz * (3 * k * h * h) + in.d.xyz * (h * h * h);
        if (in.look.x < 0.5) {
            // 整條腿繞著根部擺。
            int leg = int(in.look.w + 0.5);
            float a = s.legs[leg], c = cos(a), sn = sin(a);
            float2 q = p.xy;
            p.xy = float2(c * q.x - sn * q.y, sn * q.x + c * q.y);
        }
        p = dragon_attach(p, in.look.x, in.look.y, s, stations);
        if (in.look.z > 3.5) {
            // 龍鬚：由根部傳到末端的行波，小鼓時一甩。
            float side = in.look.w, phase = h * 6.2 - s.eye.z * 6 + side * 0.9;
            float3 sway = s.headY.xyz * sin(phase) + s.headZ.xyz * cos(h * 5.0 - s.eye.z * 5 + side * 0.7 + 1.1) * 0.6;
            p += sway * h * s.headY.w * (0.16 * s.eye.w + 0.02);
            p += s.headY.xyz * s.wind.w * h * 0.30 * sin(h * 8.5 + side) * s.headY.w + s.wind.xyz * h * h * 0.8;
        }
        return p;
    }
    vertex DragonTubeOut dragon_tube_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]],
                                            constant DragonStation *stations [[buffer(2)]], constant DragonTube *tubes [[buffer(4)]]) {
        DragonTube in = tubes[which];
        int row = int(id) / (DRAGON_TUBE_SIDES + 1), side = int(id) % (DRAGON_TUBE_SIDES + 1);
        float h = float(row) / float(DRAGON_TUBE_ROWS), k = 1 - h, e = 0.02;
        float3 p = dragon_tube_point(in, h, s, stations);
        float3 t = normalize(dragon_tube_point(in, h + e, s, stations) - dragon_tube_point(in, h - e, s, stations) + 1e-6);
        float radius = in.a.w * k * k * k + 3 * in.b.w * k * k * h + 3 * in.c.w * k * h * h + in.d.w * h * h * h;
        if (in.look.x > 0.5) radius *= s.headY.w;
        // 鹿角的節與溝。
        if (in.look.z > 0.5 && in.look.z < 1.5) radius *= 1 + 0.10 * sin(h * 30 + in.look.w) * (1 - h);
        // 縮得太小的細線至少留半個像素，不會斷成點。
        float least = 0.55 * (s.view.z - p.z) / (s.view.z * s.view.w);
        radius = max(radius, least * (in.look.z > 3.5 ? 1.2 : 0.4));
        float3 v = dragon_view(p, s), x = normalize(cross(t, v) + 1e-6), y = cross(x, t);
        float turn = float(side) / float(DRAGON_TUBE_SIDES) * TAU;
        DragonTubeOut out;
        out.normal = x * cos(turn) + y * sin(turn);
        out.world = p + out.normal * radius;
        out.uv = float2(turn, h);
        out.kind = in.look.z;
        out.seed = in.look.w;
        out.position = dragon_project(out.world, s);
        return out;
    }
    fragment DragonPixel dragon_tube_fragment(DragonTubeOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> shadow [[texture(2)]]) {
        float3 n = normalize(in.normal), v = dragon_view(in.world, s);
        float h = in.uv.y, metal = 0.2, gloss = 0.5, ao = 1;
        float3 base;
        if (in.kind < 0.5) {
            // 腿：和身體同色的細鱗。
            float2 q = float2(h * 13, in.uv.x * 1.6);
            q.y += 0.5 * fmod(floor(q.x), 2.0);
            float edge = length(fract(q) - float2(0.35, 0.5));
            float detail = saturate(1.4 - fwidth(q.x) * 2);
            base = mix(s.main.rgb, s.deep.rgb, 0.42) * mix(1.0, 0.45 + 0.75 * smoothstep(0.62, 0.38, edge), detail);
            base = mix(base, s.metal.rgb * 0.7, smoothstep(0.34, 0.46, edge) * smoothstep(0.62, 0.52, edge) * 0.45 * detail);
            metal = 0.35;
            ao = mix(0.35, 1.0, smoothstep(0.0, 0.3, h));
        } else if (in.kind < 1.5) {
            // 鹿角：根部沉、尖端亮的貴金屬。
            float groove = 0.5 + 0.5 * sin(in.uv.x * 5 + h * 9);
            base = mix(s.metal.rgb * 0.16 + s.deep.rgb * 0.35, s.metal.rgb, smoothstep(0.05, 0.95, h)) * (0.62 + 0.38 * groove);
            metal = 0.75;
            gloss = 0.7;
        } else if (in.kind < 2.5) {
            base = mix(float3(0.82, 0.74, 0.58), float3(0.97, 0.95, 0.90), h);
            metal = 0.05;
            gloss = 0.65;
        } else if (in.kind < 3.5) {
            base = mix(s.metal.rgb * 0.55, s.metal.rgb, h);
            metal = 0.8;
            gloss = 0.85;
        } else {
            base = mix(s.main.rgb, s.metal.rgb, 0.35 + 0.65 * h);
            metal = 0.4;
            ao = 1;
        }
        float3 c = dragon_shade(in.world, n, v, base, metal, gloss, ao, dragon_sun(in.world, n, 0.016, s, shadow), s);
        if (in.kind > 3.5) c += s.metal.rgb * 0.12 * s.look.x;
        DragonPixel out;
        out.color = dragon_encode(dragon_haze(c, in.world, s));
        out.glow = float4(0, 0, 0, 1);
        return out;
    }

    // MARK: 毛束
    struct DragonLockOut {
        float4 position [[position]];
        float3 world, along, side;
        float2 uv;
        float shade [[flat]], seed [[flat]];
    };
    inline float3 dragon_lock_point(DragonLock in, float3 root, float3 dir, float3 bend, float size, float h, constant DragonScene &s) {
        float len = in.root.w * size, soft = in.look.z, phase = in.bend.w * TAU;
        float3 p = root + dir * len * h * (1 - 0.18 * h);
        // 先順著彎曲方向垂下，尾端再捲回來。
        p += bend * len * (0.42 * h * h - 0.30 * h * h * h * h * h);
        float swing = s.eye.w * (0.10 + 0.05 * soft);
        p += bend * len * h * swing * sin(h * 5.0 - s.eye.z * 6 + phase);
        p += cross(dir, bend) * len * h * (0.10 * sin(phase * 3 + h * 2.6) + 0.6 * swing * sin(h * 4.0 - s.eye.z * 5 + phase * 1.7));
        // 風：速度越快整束越貼往後方，長度大致不變。
        float3 blown = p + s.wind.xyz * len * h * (0.35 + 0.65 * h) * soft;
        float3 way = blown - root;
        float reach = length(way), limit = len * h * 1.12 + 1e-4;
        return root + way * min(1.0, limit / max(reach, 1e-4));
    }
    vertex DragonLockOut dragon_lock_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]],
                                            constant DragonStation *stations [[buffer(2)]], constant DragonLock *locks [[buffer(4)]]) {
        DragonLock in = locks[which];
        int row = int(id) / 3, column = int(id) % 3 - 1;
        float h = float(row) / float(DRAGON_LOCK_ROWS - 1), size = in.look.x > 0.5 ? s.headY.w : 1.0;
        float3 root = dragon_attach(in.root.xyz, in.look.x, in.look.y, s, stations);
        float3 dir = dragon_attach_turn(in.dir.xyz, in.look.x, in.look.y, s, stations);
        float3 bend = dragon_attach_turn(in.bend.xyz, in.look.x, in.look.y, s, stations);
        float3 p = dragon_lock_point(in, root, dir, bend, size, h, s);
        float3 t = normalize(dragon_lock_point(in, root, dir, bend, size, h + 0.03, s) - dragon_lock_point(in, root, dir, bend, size, max(h - 0.03, 0.0), s) + 1e-6);
        float3 v = dragon_view(p, s), side = normalize(cross(t, v) + 1e-6);
        float wide = in.dir.w * size * pow(1 - h, 0.75) * (0.55 + 1.9 * h * (1 - h) + 0.45 * h);
        DragonLockOut out;
        out.world = p + side * wide * float(column) + v * wide * 0.35 * (1 - float(column * column));
        out.along = t;
        out.side = side;
        out.uv = float2(float(column), h);
        out.shade = in.look.w;
        out.seed = in.bend.w;
        out.position = dragon_project(out.world, s);
        return out;
    }
    fragment DragonPixel dragon_lock_fragment(DragonLockOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> shadow [[texture(2)]]) {
        float3 v = dragon_view(in.world, s), t = normalize(in.along);
        float x = in.uv.x, h = in.uv.y;
        float3 n = normalize(v * sqrt(max(0.05, 1 - x * x * 0.85)) + normalize(in.side) * x * 0.9);
        float strand = 0.5 + 0.5 * sin((x * 9 + in.seed * 40 + h * 2.2));
        float detail = saturate(1.5 - fwidth(x) * 4);
        float3 base = mix(mix(s.mane.rgb * 0.5, s.deep.rgb, 0.72), s.mane.rgb * 1.35, smoothstep(0.0, 0.70, h)) * in.shade;
        base *= mix(1.0, 0.42 + 0.72 * strand, detail);
        base = mix(base, s.metal.rgb, smoothstep(0.72, 1.0, abs(x)) * 0.28 * detail);
        float3 c = dragon_shade(in.world, n, v, base, 0.0, 0.2, mix(0.42, 1.0, smoothstep(0.0, 0.45, h)), dragon_sun(in.world, n, 0.028, s, shadow), s);
        // 沿著毛流的兩道高光。
        float th = dot(t, normalize(DRAGON_KEY + v)), shine = pow(sqrt(max(0.0, 1 - th * th)), 34.0);
        c += (s.mane.rgb * 0.6 + 0.4) * shine * 0.30 * (0.5 + 0.5 * strand) * s.look.x * smoothstep(0.05, 0.4, h);
        DragonPixel out;
        out.color = dragon_encode(dragon_haze(c, in.world, s));
        out.glow = float4(0, 0, 0, 1);
        return out;
    }
    """
}
