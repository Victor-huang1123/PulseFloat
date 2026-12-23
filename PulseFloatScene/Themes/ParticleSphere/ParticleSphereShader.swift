/// 粒子球的 Metal shader modifier。
///
/// 頂點階段：晶格自轉 → 變形場座標 → l ≤ 4 實球諧場（24 個係數）＋頻譜輪廓＋高頻細振動＋大鼓波前 → 徑向位移；
/// 大鼓再把一部分粒子沿水平面拋出去。塵埃環的粒子走另一條路（極座標、差速公轉、被波前往外推），
/// 再把每顆粒子的 4 個頂點沿鏡頭的右／上方向展開成圓點（最小 0.7 px，過小時以覆蓋率補償亮度）。
/// 顏色在頂點階段算好：premultiplied（rgb 可以大於 alpha → 同時有遮蓋與加法光），片段階段只乘上圓點輪廓。
/// 沒有使用 u_time 或任何時間：所有變化都來自 CPU 每幀設定的 uniform（音訊驅動）。
enum ParticleSphereShader {

    static let geometry = nova + """
    #pragma arguments
    float4x4 u_sh0;
    float4x4 u_sh1;
    float4x4 u_lat;
    float4x4 u_fld;
    float4x4 u_pulse;
    float4x4 u_glow;
    float4x4 u_body;
    float4x4 u_spec;
    float4x4 u_kick;

    #pragma varyings
    float4 v_col;
    float3 v_uv;

    #pragma body
    // 每個 float4x4 是 4 個 float4（行 i = SCNMatrix4 的第 i 列）；分開宣告太多參數會超過頂點階段的 buffer 上限
    float4 u_c0 = u_sh0[0], u_c1 = u_sh0[1], u_c2 = u_sh0[2], u_c3 = u_sh0[3];
    float4 u_c4 = u_sh1[0], u_c5 = u_sh1[1], u_motion = u_sh1[2], u_pamp = u_sh1[3];
    float4 u_lat0 = u_lat[0], u_lat1 = u_lat[1], u_lat2 = u_lat[2], u_key = u_lat[3];
    float4 u_fld0 = u_fld[0], u_fld1 = u_fld[1], u_fld2 = u_fld[2], u_view = u_fld[3];
    float4 u_p0 = u_pulse[0], u_p1 = u_pulse[1], u_p2 = u_pulse[2], u_p3 = u_pulse[3];
    float4 u_g0 = u_glow[0], u_g1 = u_glow[1], u_g2 = u_glow[2], u_hot = u_glow[3];
    float4 u_b0 = u_body[0], u_b1 = u_body[1], u_b2 = u_body[2], u_style = u_body[3];
    float3 base = _geometry.position.xyz;
    float4 attr = _geometry.color;
    float2 corner = _geometry.texcoords[0];
    float profile = attr.w;

    // 晶格自轉：u_lat 前三行是 latticeRotation 的三列，p = L · base
    float3 p = float3(dot(u_lat0.xyz, base), dot(u_lat1.xyz, base), dot(u_lat2.xyz, base));
    float r0 = length(p);
    float3 d = r0 > 1.0e-4 ? p / r0 : float3(0.0, 0.0, 1.0);
    float3 f = float3(dot(u_fld0.xyz, d), dot(u_fld1.xyz, d), dot(u_fld2.xyz, d));
    float x = f.x, y = f.y, z = f.z;
    float x2 = x * x, y2 = y * y, z2 = z * z;

    // l = 1...4 實球諧場（係數已含增益與正負號）
    float field = u_c0.x * x + u_c0.y * y + u_c0.z * z
        + u_c0.w * (2.0 * x * y) + u_c1.x * (2.0 * y * z) + u_c1.y * (1.5 * z2 - 0.5) + u_c1.z * (2.0 * x * z) + u_c1.w * (x2 - y2)
        + u_c2.x * (y * (3.0 * x2 - y2)) + u_c2.y * (5.2 * x * y * z) + u_c2.z * (0.726 * y * (5.0 * z2 - 1.0))
        + u_c2.w * (0.5 * z * (5.0 * z2 - 3.0)) + u_c3.x * (0.726 * x * (5.0 * z2 - 1.0)) + u_c3.y * (2.6 * z * (x2 - y2))
        + u_c3.z * (x * (x2 - 3.0 * y2))
        + u_c3.w * (4.0 * x * y * (x2 - y2)) + u_c4.x * (3.08 * y * z * (3.0 * x2 - y2)) + u_c4.y * (1.555 * x * y * (7.0 * z2 - 1.0))
        + u_c4.z * (0.947 * y * z * (7.0 * z2 - 3.0)) + u_c4.w * (0.125 * (35.0 * z2 * z2 - 30.0 * z2 + 3.0))
        + u_c5.x * (0.947 * x * z * (7.0 * z2 - 3.0)) + u_c5.y * (0.778 * (x2 - y2) * (7.0 * z2 - 1.0))
        + u_c5.z * (3.08 * x * z * (x2 - 3.0 * y2)) + u_c5.w * (x2 * (x2 - 3.0 * y2) - y2 * (3.0 * x2 - y2));

    // 高頻細振動：空間上連續的細紋，相位只隨音訊前進
    float ph = u_motion.z;
    float hf = sin(dot(f, float3(11.0, 7.0, -5.0)) + ph) * sin(dot(f, float3(-6.0, 12.0, 8.0)) + 1.3 * ph)
             + 0.6 * sin(dot(f, float3(4.0, -9.0, 13.0)) - 0.8 * ph);

    // 頻譜輪廓：沿鏡頭的左右軸由低頻排到高頻（所以上下剪影就是頻譜），兩端收到軸上
    float3 right = normalize((scn_node.inverseModelViewTransform * float4(1.0, 0.0, 0.0, 0.0)).xyz);
    float3 up = normalize((scn_node.inverseModelViewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float axis = dot(d, right);
    float sx = clamp(acos(clamp(-axis, -1.0, 1.0)) * 5.0929582 - 0.5, 0.0, 15.0);
    int s0 = int(sx);
    int s1 = min(s0 + 1, 15);
    float sf = sx - float(s0);
    sf = sf * sf * (3.0 - 2.0 * sf);
    float spec = mix(u_spec[s0 / 4][s0 % 4], u_spec[s1 / 4][s1 % 4], sf) * smoothstep(1.0, 0.9, abs(axis));

    // 大鼓波前：路徑長 = 由球心往外 + 沿球面離起點的角距離（先點亮起點，再以環狀擴散到整顆球與外圍）
    float path = r0 * 0.55;
    float pulse = 0.0;
    float s;
    s = (path + 0.5 * acos(clamp(dot(f, u_p0.xyz), -1.0, 1.0)) - u_p0.w) * 8.0; pulse += u_pamp.x * exp(-s * s);
    s = (path + 0.5 * acos(clamp(dot(f, u_p1.xyz), -1.0, 1.0)) - u_p1.w) * 8.0; pulse += u_pamp.y * exp(-s * s);
    s = (path + 0.5 * acos(clamp(dot(f, u_p2.xyz), -1.0, 1.0)) - u_p2.w) * 8.0; pulse += u_pamp.z * exp(-s * s);
    s = (path + 0.5 * acos(clamp(dot(f, u_p3.xyz), -1.0, 1.0)) - u_p3.w) * 8.0; pulse += u_pamp.w * exp(-s * s);
    pulse = min(pulse, 1.2);

    float resp = attr.y;
    // 爆點（見 ParticleSphereNova）：秒數、強度、收緊、種子，借用三個矩陣沒用到的 w
    float4 u_nova = float4(u_lat0.w, u_lat1.w, u_lat2.w, u_key.w);
    float rr = r0 * (1.0 + u_motion.x * (0.55 + 0.45 * resp)) + r0 * resp * (0.45 * field + spec + u_motion.y * hf) + 0.07 * pulse * resp;
    if (u_nova.z > 0.0) { rr *= 1.0 - (0.4 + 0.12 * smoothstep(0.9, 1.4, r0)) * u_nova.z; }
    float3 pos = d * rr;
    float hash = fract(sin(dot(base, float3(12.9898, 78.233, 37.719))) * 43758.5453);
    float glint = step(fract(hash * 91.7 + u_kick[3].w * 0.618034), 0.05) * u_kick[3].z * step(0.7, resp);
    float energy = clamp(max(field, 0.0) * 2.5 + max(spec, 0.0) * 2.6 + 1.0 * pulse + u_motion.y * 12.0 * max(hf, 0.0) + glint, 0.0, 1.0);
    // 拋出去的那層：每一下挑不同的四分之一粒子，外殼全部；沿水平面飛得遠、上下飛得近（視窗是寬的）
    float thrown = 0.0;
    if (resp > 0.7 && profile < 0.5) {
        for (int k = 0; k < 4; k++) {
            float pick = fract(hash * 7.31 + float(k) * 0.271);
            float share = resp > 1.1 ? 1.0 : smoothstep(0.7, 1.0, pick);
            thrown += u_kick[0][k] * share * (0.55 + 0.45 * fract(pick * 17.0));
        }
        thrown *= u_view.w;
        float3 flat = d - up * dot(d, up);
        pos += (flat * (0.35 + 1.25 * dot(flat, flat)) + up * dot(d, up) * 0.3) * thrown;
        energy = clamp(energy + 0.55 * thrown, 0.0, 1.0);
    }
    float ringGlow = 0.0;
    bool isRing = profile > 3.5;
    if (isRing) {
        // 塵埃環：base = (半徑, 起始角, 高度)，attr.y = 角速度
        float rad = base.x;
        float push = 0.0;
        for (int k = 0; k < 4; k++) {
            float x = (rad - u_kick[1][k]) / 0.42;
            float g = u_kick[2][k] * mix(0.5, 1.0, u_view.w) * exp(-x * x);
            ringGlow += g;
            push += g * (0.16 + 0.22 * hash);
        }
        // 張力把塵埃吸進來；超新星的殼層穿過時把它照亮、往外推
        if (u_nova.z > 0.0) { rad *= 1.0 - 0.42 * u_nova.z; }
        if (u_nova.y > 0.0) {
            float x = (rad - 4.4 * ps_reach(u_nova.x)) / 0.55;
            float g = u_nova.y * exp(-x * x) * smoothstep(1.3, 0.6, u_nova.x) + 0.35 * u_nova.y * smoothstep(0.1, 0.4, u_nova.x) * smoothstep(1.9, 0.9, u_nova.x);
            ringGlow += g;
            push += g * (0.1 + 0.3 * hash);
        }
        float a = base.y + attr.y * u_kick[3].y;
        float rx = rad * (1.0 + 0.25 * u_motion.x) + push;
        float lift = base.z * (1.0 + 4.0 * ringGlow) + 0.10 * ringGlow * sin(2.0 * a + 1.0);
        float3 q = float3(rx * cos(a), lift, rx * sin(a));
        // 固定傾斜：左低右高、近側朝下
        q = float3(q.x * 0.9925 - q.y * 0.1219, q.x * 0.1219 + q.y * 0.9925, q.z);
        pos = float3(q.x, q.y * 0.9976 - q.z * 0.0698, q.y * 0.0698 + q.z * 0.9976);
        float edge = clamp((rad - u_view.x) / (u_view.z - u_view.x), 0.0, 1.0);
        glint = step(fract(hash * 91.7 + u_kick[3].w * 0.618034), 0.035) * u_kick[3].z;
        energy = clamp(0.9 * ringGlow + glint, 0.0, 1.0);
        y = 1.0 - 2.0 * edge;
    }

    // 超新星：每顆粒子飛到橢球殼上最近的一條細絲，再沿旋臂被拉回來
    float blown = 0.0;
    if (u_nova.y > 0.0 && !isRing && (profile < 0.5 || (profile > 1.5 && profile < 2.5))) {
        float t = u_nova.x;
        float back = saturate((t - 1.0 - 0.42 * hash) / 0.78);
        back = back * back * back * (back * (back * 6.0 - 15.0) + 10.0);
        blown = ps_reach(t - 0.05 * fract(hash * 13.7)) * (1.0 - back);
        float3 ce = (scn_node.modelViewTransform * float4(0.0, 0.0, 0.0, 1.0)).xyz;
        float3 dv = normalize((scn_node.modelViewTransform * float4(d, 0.0)).xyz);
        float hold = 0.1 + 1.25 * sqrt(fract(hash * 57.3));
        for (int k = 0; k < 2; k++) {
            float4 fil = ps_filament(dv, u_nova.w);
            dv = normalize(dv - fil.xyz * (min(hold, 1.0) * fil.w / (dot(fil.xyz, fil.xyz) + 6.0)));
        }
        float turn = 1.7 * back + ps_twirl(t);
        dv.xy = float2(dv.x * cos(turn) - dv.y * sin(turn), dv.x * sin(turn) + dv.y * cos(turn));
        // 內層粒子留在殼裡面，外層略微超前：殼有厚度
        float layer = resp < 0.7 ? 0.45 + 0.45 * fract(hash * 29.3) : (resp > 1.1 ? 0.97 + 0.1 * fract(hash * 29.3) : 0.985 + 0.02 * fract(hash * 29.3));
        float3 shell = dv * ps_axes(-ce.z, scn_frame.projectionTransform, u_nova.y) * layer;
        shell.xy *= 1.0 - shell.z / -ce.z;   // 抵消透視：投影後剛好落在氣體殼層的細絲上
        float3 home = (scn_node.modelViewTransform * float4(pos, 1.0)).xyz;
        pos = (scn_node.inverseModelViewTransform * float4(mix(home, ce + shell, blown), 1.0)).xyz;
        energy = clamp(energy + blown * (0.3 + 0.5 * exp(-t * 3.0)), 0.0, 1.0);
    }

    // 深度（相對球心，+1 朝鏡頭）與每單位的像素數
    float4 vc = scn_node.modelViewTransform * float4(pos, 1.0);
    float4 v0 = scn_node.modelViewTransform * float4(0.0, 0.0, 0.0, 1.0);
    float facing = 0.5 + 0.5 * clamp((vc.z - v0.z) / 1.25, -1.0, 1.0);
    float pxPerUnit = scn_frame.projectionTransform[1][1] * 0.5 / (scn_frame.inverseResolution.y * max(0.05, -vc.z));

    bool isGlow = profile > 0.5 && profile < 1.5;
    bool isLine = profile > 1.5 && profile < 2.5;
    bool isHot = profile > 2.5 && !isRing;
    float cover = 1.0;
    if (!isLine) {
        float size = attr.x * (1.0 + 0.45 * energy);
        if (isGlow) { size *= 1.0 + 0.35 * u_motion.w + u_motion.x + 0.9 * u_kick[3].x; }
        if (isHot) { size *= 1.0 + 0.5 * u_kick[3].x; pos *= 1.0 + 0.5 * u_kick[3].x; }
        size *= 1.0 + 0.9 * glint + 0.7 * thrown;
        if (isGlow || isHot) { size *= 1.0 + 0.35 * u_nova.z; }
        size *= 1.0 + 0.35 * blown;
        float minSize = 0.7 / pxPerUnit;
        if (size < minSize) { cover = (size * size) / (minSize * minSize); size = minSize; }
        if (blown > 0.0) {
            // 衝出去與被拉回來的時候沿著飛行方向拉長成光痕
            float2 way = float2(dot(pos, right), dot(pos, up));
            way = length(way) > 1.0e-4 ? normalize(way) : float2(1.0, 0.0);
            float trail = 1.0 + (10.0 * exp(-5.2 * u_nova.x) + 0.7 + 3.0 * smoothstep(1.0, 1.7, u_nova.x)) * smoothstep(0.0, 0.3, blown);
            corner = way * corner.x * trail + float2(-way.y, way.x) * corner.y * pow(trail, -0.25);
        }
        pos += (right * corner.x + up * corner.y) * size;
    }
    _geometry.position = float4(pos, 1.0);

    // 顏色：場座標的高度決定漸層位置，能量把顏色推向熱色；假的主光與深度讓球有體積
    float t = clamp(0.5 + 0.42 * y + 0.2 * (r0 - 0.9), 0.0, 1.0);
    float3 g = t < 0.5 ? mix(u_g0.xyz, u_g1.xyz, t * 2.0) : mix(u_g1.xyz, u_g2.xyz, t * 2.0 - 1.0);
    float3 b = t < 0.5 ? mix(u_b0.xyz, u_b1.xyz, t * 2.0) : mix(u_b1.xyz, u_b2.xyz, t * 2.0 - 1.0);
    float3 wn = normalize((scn_node.modelTransform * float4(d, 0.0)).xyz);
    float key = max(dot(wn, u_key.xyz), 0.0);
    float lit = (0.5 + 0.5 * key) * (0.35 + 0.65 * facing);
    float depthCover = 0.4 + 0.6 * facing;
    float bright = attr.z * cover;
    // 靠近視窗邊緣淡出（環與拋出去的粒子都不會被切斷）
    float4 clip = scn_node.modelViewProjectionTransform * float4(pos, 1.0);
    float2 ndc = abs(clip.xy / max(clip.w, 1e-3));
    bright *= smoothstep(1.0, 0.84, ndc.x) * smoothstep(1.0, 0.82, ndc.y);
    float heat = energy;
    float bodyOpacity = u_style.x;
    if (isHot) { heat = 0.5 + 0.5 * u_motion.w + 0.4 * u_kick[3].x; lit = 0.7 + 0.3 * facing; depthCover = 1.0; }
    if (isGlow) { bright *= 0.45 + 0.9 * u_motion.w + 0.9 * u_kick[3].x; lit = 1.0; heat = 0.35 + 0.65 * u_motion.w; bodyOpacity = u_style.z; depthCover = 1.0; }
    if (isLine) { bright *= (0.12 + 1.6 * energy) * u_view.y * clamp((pxPerUnit - 40.0) / 90.0, 0.0, 1.0); }
    if (isRing) {
        // 內側亮、外側淡；球後面的那一段稍暗，環才有前後
        bright *= (0.6 + 0.3 * u_motion.w + 1.1 * ringGlow + 1.2 * glint) * (0.55 + 0.45 * facing);
        lit = 0.8;
    }
    if (u_nova.z > 0.0) {
        // 屏住呼吸：殼層暗下來，核心在自己的色相裡越來越亮
        if (isHot || isGlow) { heat += u_nova.z; bright *= 1.0 + 0.9 * u_nova.z; } else { bright *= 1.0 - 0.42 * u_nova.z; }
    }
    if (isLine) { bright *= 1.0 - 0.9 * blown; }
    float3 glow = mix(g, u_hot.xyz, clamp(heat * u_hot.w, 0.0, 1.0));
    // 輪廓光（fresnel）：殼層在剪影邊緣稍亮，球的邊界清楚
    float3 nv = normalize((scn_node.modelViewTransform * float4(d, 0.0)).xyz);
    float rim = (isGlow || isHot || isRing) ? 0.0 : pow(1.0 - abs(dot(nv, normalize(-vc.xyz))), 3.0) * step(0.7, resp);
    // 遮蓋（alpha）主要由深度決定，光照只影響發光：淺色桌布上整顆球的覆蓋率夠，深色桌布上有明暗與體積
    float vis = bright * depthCover;
    float alpha = clamp(vis * bodyOpacity, 0.0, 1.0);
    float emit = vis * u_style.y * (lit * (0.32 + 1.3 * heat) + 0.55 * rim);
    // 核心光暈：以半透明的本體色「染色」為主、加法光為輔（淺色桌布上才不會變成一團白霧）
    if (isGlow) { emit = bright * u_style.y * (0.22 + 0.5 * u_motion.w + 0.3 * u_kick[3].x); }
    float3 col = b * alpha * (0.75 + 0.25 * lit) + glow * emit;
    // 遮蓋跟著光走：淺色桌布上亮起來的粒子仍有顏色，不會變成白點
    alpha = clamp(max(alpha, 0.92 * max(col.r, max(col.g, col.b))), 0.0, 1.0);
    out.v_col = float4(col, alpha);
    out.v_uv = float3(_geometry.texcoords[0], profile);
    """

    static let fragment = """
    #pragma varyings
    float4 v_col;
    float3 v_uv;

    #pragma body
    float2 uv = in.v_uv.xy;
    float r2 = dot(uv, uv);
    float prof = in.v_uv.z;
    float a = 1.0;
    if (prof < 0.5 || prof > 2.5) {
        // 柔和但有輪廓的圓點：中心平台、邊緣快速收掉
        float edge = clamp(1.0 - r2, 0.0, 1.0);
        a = pow(edge, 1.4);
    } else if (prof < 1.5) {
        float edge = clamp(1.0 - r2, 0.0, 1.0);
        a = edge * edge * exp(-r2 * 2.5);
    }
    _output.color = in.v_col * a;
    """
}
