/// 粒子球的七個形狀：每一個都是「第幾顆粒子」的純函數，沒有要收斂的模擬。
/// 粒子沿著曲線（子午螺線、葉脈、流線）排列而不是隨機灑，表面才看得出結構。
enum ParticleSphereShapes {
    static let source = """
    struct Sculpture {
        float4x4 vp;
        float4 eye, right, up, forward;
        float4 view;      // 寬 px、高 px、每 pt 像素數、一單位在距離 1 時的 px
        float4 flow;      // 四個慢慢轉的角度（弧度）
        float4 stage;     // 從哪個形狀、到哪個形狀、進度 0…1、這次飛行的種子
        float4 film;      // 爆點秒數（負的是沒有）、爆點的份量、坍縮 0…1、種子
        float4 past;      // 一個快門之前的：進度、爆點秒數、坍縮；w 是快門秒數（0 表示不必畫拖尾）
        float4 beat;      // 大鼓包絡、能量、低頻、動態強度
        float4 make;      // 粒子大小倍率、線條收緊、實心程度、光暈
        float4 light;     // 漫射、鏡面、邊緣透光、環境
        float4 tint[3];   // 低／中／高
        float4 hot, shade; // 熱色；暗面的顏色
        float4 kicks[6], snaps[6];
        float4 bands[12]; // 48 段頻譜
        float4 touch;     // 軌跡點數、按下的波數、晃動 x、y
        float4 trail[12]; // px x、y、強度、位移的份量
        float4 press[3];  // px x、y、秒數、強度
        float4 ground;    // 地面高度、是否倒影、粒子總數、遠近遮蔽的份量
    };

    // 一顆粒子在某個形狀上的樣子。
    struct Spot {
        float3 p, n;
        float tone;   // 0…1 的色相位置
        float lum;    // 自己的亮度
        float size;
        float push;   // 頻譜把它往 n 推多遠
        float glow;   // 1 是自己發光的東西，不受光照與遮蔽影響
    };

    // 每顆粒子固定的亂數。u、v 是低差異序列：用整數乘法，編號再大也不會失去精度。
    struct Seed { float4 r; float u, v, g, h; uint id; };

    inline uint4 pcg4(uint4 v) {
        v = v * 1664525u + 1013904223u;
        v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
        v ^= v >> 16u;
        v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
        return v;
    }
    inline float unit(uint v) { return float(v >> 8) * 5.9604644775390625e-8; }
    inline Seed seed_of(uint id) {
        Seed s;
        uint4 a = pcg4(uint4(id, id * 7u + 3u, 71u, 13u)), b = pcg4(a);
        s.r = float4(unit(a.x), unit(a.y), unit(a.z), unit(a.w));
        s.u = unit(id * 3242174889u);
        s.v = unit(id * 2447445414u);
        // 兩個近似常態分布的值（標準差約 1）。
        s.g = (unit(b.x) + unit(b.y) + unit(b.z ^ 0x5bd1e995u) - 1.5) * 2.0;
        s.h = (unit(b.z) + unit(b.w) + unit(b.x ^ 0x2545f491u) - 1.5) * 2.0;
        s.id = id;
        return s;
    }

    inline float3 rotX(float3 p, float a) { float c = cos(a), s = sin(a); return float3(p.x, c * p.y - s * p.z, s * p.y + c * p.z); }
    inline float3 rotY(float3 p, float a) { float c = cos(a), s = sin(a); return float3(c * p.x + s * p.z, p.y, c * p.z - s * p.x); }
    inline float3 rotZ(float3 p, float a) { float c = cos(a), s = sin(a); return float3(c * p.x - s * p.y, s * p.x + c * p.y, p.z); }
    inline float3 lean3(float3 p, float3 a) { return rotZ(rotX(rotY(p, a.y), a.x), a.z); }

    // 0 球：兩組子午螺線織成的殼、內殼、核心，與伸到畫面兩側的環。
    inline Spot shape_sphere(Seed s, constant Sculpture &k) {
        Spot o;
        const float3 pose = float3(0.34, 0, -0.26);
        if (s.r.x < 0.55) {
            bool cross = s.r.y > 0.80;
            float lines = cross ? 34.0 : 44.0, loose = s.r.z < 0.22 ? 1.0 : 0.0;
            float y = 1 - 2 * fract(s.v + k.flow.x / TAU);
            float ring = sqrt(max(0.0, 1 - y * y));
            float turn = floor(s.u * lines) / lines * TAU + (cross ? -0.55 : 1.05) * atanh(y * 0.985) + (cross ? -k.flow.y : k.flow.y);
            turn += s.g * mix(0.018 * k.make.y, 0.09, loose);
            float3 d = float3(ring * cos(turn), y, ring * sin(turn));
            o.p = d * (0.77 + 0.004 * s.h);
            o.n = d;
            o.tone = 0.5 - 0.35 * y;
            o.lum = cross ? 0.7 : 1.05;
            o.size = loose > 0 ? 0.75 : 1.0;
            o.push = 0.27;
            o.glow = 0;
        } else if (s.r.x < 0.64) {
            float y = 1 - 2 * s.v, ring = sqrt(max(0.0, 1 - y * y));
            float turn = floor(s.u * 18) / 18 * TAU - 1.6 * y - k.flow.y * 2 + s.g * 0.03;
            o.n = float3(ring * cos(turn), y, ring * sin(turn));
            o.p = o.n * 0.44;
            o.tone = 0.12; o.lum = 0.8; o.size = 0.75; o.push = 0.06; o.glow = 0.5;
        } else if (s.r.x < 0.68) {
            float3 d = normalize(float3(s.g, s.h, s.r.y * 2 - 1) + 1e-3);
            o.p = d * 0.17 * pow(s.r.z, 1.5);
            o.n = d; o.tone = 0.1; o.lum = 1.75 - 1.1 * s.r.z; o.size = 0.9; o.push = 0.03; o.glow = 1;
        } else {
            // 環：六圈，中間有縫；頻譜讓它立起一道光幕。
            const float radii[6] = { 1.10, 1.25, 1.50, 1.74, 2.02, 2.33 }, widths[6] = { 0.012, 0.042, 0.070, 0.016, 0.075, 0.010 };
            float pick = s.u;
            int band = pick < 0.08 ? 0 : pick < 0.27 ? 1 : pick < 0.52 ? 2 : pick < 0.62 ? 3 : pick < 0.91 ? 4 : 5;
            float radius = radii[band] + widths[band] * (s.r.y * 2 - 1);
            float turn = s.v * TAU + (band < 3 ? k.flow.z : k.flow.y);
            o.p = float3(radius * cos(turn), 0.006 * s.g, radius * sin(turn));
            o.n = float3(0, 1, 0);
            float dust = 0.55 + 0.75 * vnoise(float2(radius * 9, turn * 2.2 - float(band)));
            o.tone = 0.62 + 0.10 * float(band - 2);
            o.lum = 0.95 * dust; o.size = 0.85;
            bool veil = s.r.z > 0.70; float up = (s.r.z - 0.70) / 0.30;
            o.push = veil ? 0.85 * up * up : 0.03; o.lum *= veil ? 0.8 : 1.05; o.glow = 0.45;
            o.p = rotZ(rotX(o.p, 0.17), -0.09); o.n = rotZ(rotX(o.n, 0.17), -0.09);
            return o;
        }
        o.p = lean3(o.p, pose); o.n = lean3(o.n, pose);
        return o;
    }

    // 1 雙螺旋：橫跨整條畫面，兩股纜線與一階一階的橫檔。
    inline Spot shape_helix(Seed s, constant Sculpture &k) {
        Spot o;
        const float span = 2.75, turns = 2.35;
        float roll = k.flow.z;
        if (s.r.x < 0.72) {
            bool other = s.r.y > 0.5;
            float x = s.v * 2 - 1, a = x * turns * PI + roll + (other ? 2.3 : 0.0);
            float3 axis = float3(x * span, 0.53 * sin(a), 0.53 * cos(a)), away = float3(0, sin(a), cos(a));
            float3 along = normalize(float3(span, 0.53 * turns * PI * cos(a), -0.53 * turns * PI * sin(a)));
            float3 side = cross(along, away);
            float t = floor(s.u * 7) / 7 * TAU + x * 26 + s.g * 0.10 * k.make.y;
            o.n = away * cos(t) + side * sin(t);
            o.p = axis + o.n * (0.115 + 0.004 * s.h);
            o.tone = other ? 0.92 : 0.10; o.lum = 1.0; o.size = 1; o.push = 0.10; o.glow = 0;
            o.p += away * 0; o.n = normalize(o.n + away * 0.8); o.push = 0.24;
        } else if (s.r.x < 0.90) {
            float step = floor(s.v * 30), x = (step + 0.5) / 30 * 2 - 1, a = x * turns * PI + roll;
            float3 p0 = float3(0, sin(a), cos(a)) * 0.48, p1 = float3(0, sin(a + 2.3), cos(a + 2.3)) * 0.48;
            float t = s.u; float3 c = mix(p0, p1, t);
            float ring = s.r.z * TAU;
            o.n = float3(cos(ring), 0, 0) + cross(normalize(p1 - p0), float3(1, 0, 0)) * sin(ring);
            o.p = float3(x * span, c.yz) + o.n * 0.028;
            float knot = exp(-pow((t - 0.5) / 0.05, 2.0));
            o.tone = t < 0.5 ? 0.25 : 0.78; o.lum = 0.75 + 1.4 * knot; o.size = 0.9 + 0.4 * knot; o.push = 0.05; o.glow = 0.35 + 0.65 * knot;
        } else {
            float x = s.v * 2 - 1, a = s.u * TAU - roll + x * 5, r = 0.80 + 0.20 * s.g;
            o.n = float3(0, sin(a), cos(a)); o.p = float3(x * span, 0, 0) + o.n * r;
            o.tone = 0.5; o.lum = 0.6; o.size = 0.6; o.push = 0.25; o.glow = 0.7;
        }
        o.p = lean3(o.p, float3(0.05, -0.22, 0.05)); o.n = lean3(o.n, float3(0.05, -0.22, 0.05));
        return o;
    }

    // 2 螺旋星系：兩條主臂、兩條淡的副臂、核球與盤面的星。
    inline Spot shape_galaxy(Seed s, constant Sculpture &k) {
        Spot o;
        o.n = float3(0, 1, 0);
        if (s.r.x < 0.70) {
            bool minor = s.r.y > 0.72;
            float side = s.u < 0.5 ? 0.0 : PI, radius = 0.17 + 1.52 * pow(s.v, 0.68);
            float wide = (minor ? 0.090 : 0.034) + 0.045 * radius, strand = (floor(s.r.w * 7) - 3) / 3,
                  off = (strand * (1.25 + 0.4 * sin(radius * 9 + strand * 5)) + s.g * (minor ? 0.55 : 0.20) * k.make.y) * wide;
            float a = side + (minor ? 1.45 : 0.0) + 3.15 * log(radius / 0.17) - k.flow.y;
            float clump = vnoise(float2(radius * 13 + side * 3, off * 18 + (minor ? 5.0 : 0.0)));
            o.p = float3(cos(a), 0, sin(a)) * radius + float3(-sin(a), 0, cos(a)) * off * 0.5 + float3(cos(a), 0, sin(a)) * off;
            o.p.y = s.h * 0.018;
            float hub = smoothstep(0.62, 0.85, clump);
            o.lum = (minor ? 0.55 : 1.0) * (0.46 + 0.50 * clump + 0.90 * hub) * (1 - 0.35 * abs(strand)) * smoothstep(1.70, 1.05, radius);
            o.tone = saturate(0.05 + radius * 0.48 + 0.12 * hub);
            o.size = 0.66 + 0.45 * hub * s.r.z; o.push = s.r.z > 0.8 ? 0.40 * (s.r.z - 0.8) / 0.2 : 0.02; o.glow = 0.75;
        } else if (s.r.x < 0.86) {
            float3 d = normalize(float3(s.g, s.h, s.r.y * 2 - 1) + 1e-3);
            o.p = d * float3(0.30, 0.20, 0.30) * pow(s.r.z, 1.25);
            o.n = d; o.tone = 0.02; o.lum = 1.45 - s.r.z * 0.95; o.size = 0.7; o.push = 0.08; o.glow = 1;
        } else {
            float radius = 0.2 + 1.6 * sqrt(s.v), a = s.u * TAU - k.flow.y;
            o.p = float3(cos(a) * radius, s.g * 0.03, sin(a) * radius);
            o.tone = 0.35 + radius * 0.25; o.lum = 0.42 * smoothstep(1.85, 1.1, radius); o.size = 0.7; o.push = 0.18 * s.r.z; o.glow = 0.7;
        }
        const float3 pose = float3(0.38, 0, 0.07);
        o.p = lean3(o.p, pose) * float3(1.42, 1, 1); o.n = lean3(o.n, pose);
        return o;
    }

    // 3 蓮花：四層花瓣，粒子排在葉脈與瓣緣上；低頻讓它開一點。
    inline Spot shape_lotus(Seed s, constant Sculpture &k) {
        Spot o;
        if (s.r.x < 0.93) {
            float pick = s.r.y;
            int layer = pick < 0.12 ? 0 : pick < 0.32 ? 1 : pick < 0.62 ? 2 : 3;
            const float counts[4] = { 5, 7, 9, 11 }, opens[4] = { 0.30, 0.72, 1.18, 1.62 }, lengths[4] = { 0.92, 1.22, 1.66, 2.05 };
            float leaf = floor(s.u * counts[layer]), across = fract(s.u * counts[layer]) * 2 - 1;
            // 三成在瓣緣，其餘多半在九條葉脈上。
            if (s.r.z < 0.26) { across = (across < 0 ? -1 : 1) * (1 - 0.035 * abs(s.g)); }
            else if (s.r.z < 0.80) { across = (floor((across * 0.5 + 0.5) * 9) + 0.5) / 9 * 2 - 1 + s.g * 0.018 * k.make.y; }
            float v = pow(s.v, 0.75), open = opens[layer] * (1 + 0.12 * k.beat.z) , theta = open * (1.02 - 0.20 * v * v);
            float width = lengths[layer] * 0.40 * pow(sin(PI * min(0.999, pow(v, 0.72) * 0.97 + 0.03)), 0.85);
            float turn = (leaf + 0.5 * float(layer & 1)) / counts[layer] * TAU + k.flow.y * 0.5;
            float reach = lengths[layer] * v;
            float3 out = float3(cos(turn), 0, sin(turn)), side = float3(-sin(turn), 0, cos(turn));
            o.p = out * reach * sin(theta) + float3(0, reach * cos(theta) - 0.62, 0) + side * across * width;
            o.p.y += across * across * width * 0.45;
            o.p -= out * across * across * width * 0.25;
            o.n = normalize(float3(0, sin(theta), 0) - out * cos(theta) - side * across * 0.75);
            float edge = smoothstep(0.90, 0.99, abs(across));
            o.tone = saturate(0.08 + 0.24 * float(layer) + 0.25 * v); o.lum = 0.72 + 0.5 * v + 0.5 * edge; o.size = 0.95;
            o.push = 0.10 + 0.14 * v; o.glow = 0.12 + 0.35 * edge;
        } else {
            float r = 0.20 * sqrt(s.r.y), a = s.r.z * TAU;
            o.p = float3(r * cos(a), -0.44 + 0.34 * sqrt(1 - s.r.y) * s.r.w, r * sin(a)); o.n = float3(0, 1, 0);
            o.tone = 0; o.lum = 1.5; o.size = 1.0; o.push = 0.2; o.glow = 1;
        }
        const float3 pose = float3(0.30, 0, 0.05);
        o.p = lean3(o.p, pose) * float3(1.12, 1, 1); o.n = lean3(o.n, pose);
        return o;
    }

    // 4 環面紐結：繞著一圈編成的皇冠，三股互相穿過。
    inline float3 knot_at(float t) {
        float a = t * TAU * 3, b = t * TAU * 8, r = 1.66 + 0.34 * cos(b);
        return float3(r * cos(a), 0.36 * sin(b), r * sin(a));
    }
    inline Spot shape_knot(Seed s, constant Sculpture &k) {
        Spot o;
        float t = s.v, a = t * TAU * 3;
        float3 c = knot_at(t), along = normalize(knot_at(t + 0.0015) - knot_at(t - 0.0015));
        float3 away = c - float3(1.66 * cos(a), 0, 1.66 * sin(a));
        away = normalize(away - along * dot(away, along) + 1e-4);
        float3 side = cross(along, away);
        float turn = floor(s.u * 9) / 9 * TAU + t * TAU * 44 - k.flow.z * 2 + s.g * 0.09 * k.make.y;
        o.n = away * cos(turn) + side * sin(turn);
        o.p = c + o.n * (0.118 + 0.004 * s.h);
        o.n = normalize(o.n + away * 0.5);
        o.tone = 0.5 + 0.5 * sin(a / 3 * 3 + 1.0); o.lum = 1.0; o.size = 1; o.push = 0.20; o.glow = 0;
        if (s.r.x > 0.93) { o.p = c + o.n * (0.2 + 0.18 * abs(s.g)); o.lum = 0.6; o.size = 0.6; o.glow = 0.8; }
        const float3 pose = float3(0.22, k.flow.x, -0.07);
        o.p = lean3(o.p, pose); o.n = lean3(o.n, pose);
        return o;
    }

    // 5 勞侖次吸引子：預先積分好的軌跡，粒子沿著它流。
    constant uint attractorPaths = 512, attractorSteps = 128;
    inline Spot shape_attractor(Seed s, constant Sculpture &k, const device float4 *paths) {
        Spot o;
        uint path = min(uint(s.u * 116), 115u);
        float at = fract(s.v + k.flow.x / TAU * 3) * float(attractorSteps - 2);
        uint step = uint(at);
        float4 a = paths[path * attractorSteps + step], b = paths[path * attractorSteps + step + 1];
        float3 q = mix(a.xyz, b.xyz, at - float(step));
        float3 p = float3(q.x / 20 * 2.20, (q.z - 25) / 25 * 0.92, q.y / 27 * 0.95);
        float3 heart = float3(q.x < 0 ? -0.95 : 0.95, 0.08, q.x < 0 ? -0.30 : 0.30);
        float3 d = p - heart;
        o.n = normalize(d + float3(0, 0, 0.35 * (q.x < 0 ? 1.0 : -1.0)) + 1e-3);
        o.p = p + float3(s.g, s.h, s.r.y - 0.5) * 0.008;
        float end = s.v; end = min(at, float(attractorSteps - 2) - at) / 8;
        o.tone = saturate(0.5 + 0.22 * p.x); o.lum = (0.65 + 0.9 * smoothstep(0.2, 1.0, a.w)) * saturate(end); o.size = 0.85;
        o.push = 0.18 * saturate(length(d)); o.glow = 0.4;
        float3 pose = float3(0.10, 0.34 * sin(k.flow.y), -0.05);
        o.p = lean3(o.p, pose); o.n = lean3(o.n, pose);
        return o;
    }

    // 6 蟲洞：兩個喇叭口在左右兩側張開，流線擰過中間的細腰。
    inline float throat(float x) { float a = abs(x); return 0.15 + 0.72 * pow(a, 2.1); }
    inline Spot shape_wormhole(Seed s, constant Sculpture &k) {
        Spot o;
        bool hoop = s.r.x > 0.74 && s.r.x < 0.95;
        float x = s.v * 2 - 1, turn;
        x = sign(x) * pow(abs(x), 0.78);
        if (hoop) {
            float side = s.v < 0.5 ? -1.0 : 1.0, ring = fract(floor(fract(s.v * 2) * 13) / 13 - k.flow.x / TAU * 4);
            x = side * ring;
            turn = s.u * TAU;
        } else {
            turn = floor(s.u * 36) / 36 * TAU + 2.7 * atan(x * 2.6) + k.flow.z + s.g * 0.022 * k.make.y;
        }
        float r = throat(x), slope = 0.72 * 2.1 * pow(abs(x), 1.1) * sign(x) / 2.32;
        float3 away = float3(0, sin(turn), cos(turn));
        o.n = normalize(away - float3(slope, 0, 0));
        o.p = float3(x * 2.32, 0, 0) + away * (r + 0.005 * s.h);
        float narrow = exp(-x * x * 22);
        o.tone = saturate(0.5 + 0.5 * x); o.lum = (hoop ? 0.85 : 0.95) - 0.35 * narrow + 0.4 * smoothstep(0.93, 1.0, abs(x)); o.size = 1; o.push = 0.20 * (0.4 + 0.6 * abs(x)); o.glow = 0.25 + 0.35 * narrow;
        if (s.r.x > 0.95) { o.p = float3(x * 2.32, 0, 0) + away * r * 0.5 * s.r.y; o.lum = 1.1; o.size = 0.7; o.glow = 1; }
        const float3 pose = float3(0.07, 0.56, 0.04);
        o.p = lean3(o.p, pose); o.n = lean3(o.n, pose);
        return o;
    }

    inline Spot shape_at(int which, Seed s, constant Sculpture &k, const device float4 *paths) {
        switch (which) {
            case 1: return shape_helix(s, k);
            case 2: return shape_galaxy(s, k);
            case 3: return shape_lotus(s, k);
            case 4: return shape_knot(s, k);
            case 5: return shape_attractor(s, k, paths);
            case 6: return shape_wormhole(s, k);
            default: return shape_sphere(s, k);
        }
    }

    // 吸引子的軌跡只在第一次用到時積分一次：每條自己的起點，先走到吸引子上再記錄。
    kernel void particle_attractor(device float4 *paths [[buffer(0)]], uint path [[thread_position_in_grid]]) {
        float4 r = seed_of(path + 9000).r;
        float3 q = float3(r.x * 20 - 10, r.y * 20 - 10, 15 + r.z * 20);
        const float h = 0.0085;
        for (uint i = 0; i < 700 + attractorSteps; i++) {
            float3 d = float3(10 * (q.y - q.x), q.x * (28 - q.z) - q.y, q.x * q.y - 8.0 / 3.0 * q.z);
            float3 m = q + d * h * 0.5;
            float3 e = float3(10 * (m.y - m.x), m.x * (28 - m.z) - m.y, m.x * m.y - 8.0 / 3.0 * m.z);
            q += e * h;
            if (i >= 700) { paths[path * attractorSteps + i - 700] = float4(q, saturate(length(e) / 260)); }
        }
    }
    """
}
