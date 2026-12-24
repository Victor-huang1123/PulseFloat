/// 音訊地形的 shader modifier（Metal）。
///
/// 資料流：`TerrainHistory` 把頻譜切片寫進一張 rgba32Float 小貼圖（每列一個切片的環狀緩衝，最後一列是參數），
/// geometry modifier 用整數座標 `read()` 取高度、算法線並把網格往後捲動；fragment modifier 自己算光照與線條。
///
/// 實測（Xcode 26.6）：
/// - 自訂參數要寫在 `#pragma arguments` 區段，而且「哪個 modifier 用到就在哪個 modifier 宣告」（同名可在兩處重複宣告）。
///   `uniform texture2d<float>` 的寫法編譯會失敗（洋紅色）。
/// - `#pragma varyings` 可以把 geometry 的值傳給 fragment（`out.x` / `in.x`）。
/// - `_surface.diffuse` 與 `_output.color` 都是 premultiplied alpha。
/// - 輸出貼圖是 bgra8Unorm，SceneKit 不做 gamma 編碼，所以這裡的顏色一律用顯示空間（sRGB 0...1）的值。
enum TerrainShaders {
    /// 共用的函式（放在所有 pragma 之前）；同一個材質的兩個 modifier 會編進同一份程式，所以用 #ifndef 防止重複定義。
    private static let helpers = """
    #ifndef TR_HELPERS
    #define TR_HELPERS
    float tr_depthOf(int k, float frac, int rows, float depth) {
        if (k <= 0) { return 0.0; }
        float dz = depth / float(max(rows - 2, 1));
        return clamp((float(k) - 1.0 + frac) * dz, 0.0, depth);
    }
    uint tr_slotOf(int head, int k, int rows) {
        int s = (head + 1 - k) % rows;
        if (s < 0) { s += rows; }
        return uint(s);
    }
    float tr_heightOf(float v, float s, float depth, float curve, float taperStart, float u, float edge) {
        float taper = 1.0 - smoothstep(depth * taperStart, depth, s);
        if (edge > 0.0) { taper *= smoothstep(0.0, edge, u) * smoothstep(1.0, 1.0 - edge, u); }
        return pow(clamp(v, 0.0, 1.0), curve) * taper;
    }
    // 大鼓的衝擊波：從前緣往地平線推進、微微彎曲的波前，後面跟著一道淺谷。回傳 (抬升, 波前亮度)。
    float2 tr_wave(float4 front, float4 amp, float u, float s, float depth, float edge) {
        float d = length(float2((u - 0.5) * 0.5, s / depth));
        float2 w = float2(0.0);
        for (int i = 0; i < 4; i++) {
            if (amp[i] <= 0.0) { continue; }
            float x = d - front[i] * 1.03;
            float crest = saturate(1.0 - x * x / 0.0081);
            float trough = saturate(1.0 - (x + 0.14) * (x + 0.14) / 0.0081);
            w.x += amp[i] * (crest * crest - 0.35 * trough * trough * step(0.12, front[i]));
            w.y += amp[i] * crest * crest;
        }
        float side = edge > 0.0 ? smoothstep(0.0, edge * 2.0, u) * smoothstep(1.0, 1.0 - edge * 2.0, u) : 1.0;
        // 前緣本身只抬一點：地面不會像布一樣整片掀起來
        w.x *= mix(0.3, 1.0, smoothstep(0.0, 0.16, s / depth));
        return w * side * (1.0 - smoothstep(0.75, 1.0, s / depth));
    }
    // 精簡模式：靠近視窗邊緣淡出（clip 是裁切座標）
    float tr_window(float3 clip) {
        float2 ndc = abs(clip.xy / max(clip.z, 1e-3));
        return smoothstep(1.0, 0.9, ndc.x) * smoothstep(1.0, 0.86, ndc.y);
    }
    // 含衝擊波的高度（世界單位）：山被波前撐高，谷也被抬起一點。
    float tr_lifted(float hn, float wave, float height, float lift) {
        return hn * height * (1.0 + 0.45 * wave) + lift * wave;
    }
    #endif

    """

    /// 頂點共用的開頭：讀參數列、算出這個頂點的深度、切片與高度。
    private static let vertexPrologue = """
    int cols = int(u_hist.get_width());
    int rows = int(u_hist.get_height()) - 1;
    float4 P = u_hist.read(uint2(0, uint(rows)));
    float4 W0 = u_hist.read(uint2(1, uint(rows)));
    float4 W1 = u_hist.read(uint2(2, uint(rows)));
    int head = int(P.x + 0.5);
    float frac = P.y;
    float u = _geometry.texcoords[0].x;
    int k = int(_geometry.texcoords[0].y + 0.5);
    int col = clamp(int(u * float(cols - 1) + 0.5), 0, cols - 1);
    float W = u_dims.x;
    float D = u_dims.y;
    float H = u_dims.z;
    float zf = u_dims.w;
    float s = tr_depthOf(k, frac, rows, D);
    uint slot = tr_slotOf(head, k, rows);
    float4 c0 = u_hist.read(uint2(uint(col), slot));
    float hn = tr_heightOf(c0.r, s, D, u_shape.x, u_shape.w, u, u_edge.x);
    float2 wave = tr_wave(W0, W1, u, s, D, u_edge.x);
    float hy = tr_lifted(hn, wave.x, H, u_edge.w);
    // 爆點與張力（平常全部是 0，這一段不執行）
    float4 S = cols > 4 ? u_hist.read(uint2(4, uint(rows))) : float4(0.0);
    bool staged = S.y > 0.0 || S.z > 0.0;
    // 遠處往兩側張開（精簡模式）
    float spread = 1.0 + u_edge.z * s / D;

    """

    /// 地形曲面：位移、由相鄰切片算平滑法線、把座標交給 fragment。
    static let surfaceGeometry = helpers + drop + """
    #pragma arguments
    texture2d<float> u_hist;
    float4 u_dims;
    float4 u_shape;
    float4 u_edge;
    #pragma varyings
    float4 tv;
    float4 tw;
    float4 tx;
    float4 tc;
    float4 ts;
    #pragma body

    """ + vertexPrologue + """
    int cl = max(col - 1, 0);
    int cr = min(col + 1, cols - 1);
    int kf = max(k - 1, 0);
    int kb = min(k + 1, rows - 1);
    float sf = tr_depthOf(kf, frac, rows, D);
    float sb = tr_depthOf(kb, frac, rows, D);
    float du = 1.0 / float(max(cols - 1, 1));
    float hl = tr_heightOf(u_hist.read(uint2(uint(cl), slot)).r, s, D, u_shape.x, u_shape.w, float(cl) * du, u_edge.x);
    float hr = tr_heightOf(u_hist.read(uint2(uint(cr), slot)).r, s, D, u_shape.x, u_shape.w, float(cr) * du, u_edge.x);
    float hf = tr_heightOf(u_hist.read(uint2(uint(col), tr_slotOf(head, kf, rows))).r, sf, D, u_shape.x, u_shape.w, u, u_edge.x);
    float hb = tr_heightOf(u_hist.read(uint2(uint(col), tr_slotOf(head, kb, rows))).r, sb, D, u_shape.x, u_shape.w, u, u_edge.x);
    // 斜率也含衝擊波，波前的光影才立得起來
    hl = tr_lifted(hl, tr_wave(W0, W1, float(cl) * du, s, D, u_edge.x).x, H, u_edge.w);
    hr = tr_lifted(hr, tr_wave(W0, W1, float(cr) * du, s, D, u_edge.x).x, H, u_edge.w);
    hf = tr_lifted(hf, tr_wave(W0, W1, u, sf, D, u_edge.x).x, H, u_edge.w);
    hb = tr_lifted(hb, tr_wave(W0, W1, u, sb, D, u_edge.x).x, H, u_edge.w);
    float4 stage = float4(0.0);
    if (staged) {
        TerrainScene here = tr_scene(hy, u, s / D, S, H, u_edge.x);
        hy = here.height;
        hl = tr_scene(hl, float(cl) * du, s / D, S, H, u_edge.x).height;
        hr = tr_scene(hr, float(cr) * du, s / D, S, H, u_edge.x).height;
        hf = tr_scene(hf, u, sf / D, S, H, u_edge.x).height;
        hb = tr_scene(hb, u, sb / D, S, H, u_edge.x).height;
        hn = saturate(hy / H);
        // 爆點那一幀：整片線條亮一下，由遠而近
        if (S.y > 0.0) { wave.y += S.y * exp(-S.x * 10.0) * (0.35 + 0.75 * s / D); }
        // w：爆點期間遠方的霧退開，看得到地平線上的浪與山
        stage = float4(here.crest, here.dim, here.curl, S.y > 0.0 ? smoothstep(2.3, 1.3, S.x) : 0.0);
    }
    float dx = max(float(cr - cl), 1.0) * W * spread / float(max(cols - 1, 1));
    float dz = max(sb - sf, D / float(max(rows - 2, 1)));
    _geometry.position = float4((u - 0.5) * W * spread, hy, zf - s, 1.0);
    _geometry.normal = normalize(float3(-(hr - hl) / dx, 1.0, (hb - hf) / dz));
    _geometry.position.z += 0.16 * D * 0.3 * stage.z;
    out.ts = stage;
    out.tv = float4(u, (P.z - float(k)) / max(u_shape.z, 1.0), s / D, hn);
    out.tw = float4(c0.g, float(k), P.w, min(wave.y, 1.5));
    out.tx = float4(u_hist.read(uint2(3, uint(rows))).xyz, 0.0);
    out.tc = scn_node.modelViewProjectionTransform * _geometry.position;
    """

    /// 地形曲面的著色：高度漸層、柔和光照、菲涅耳、景深淡出，再疊上抗鋸齒的線（時間切片、頻率格線、前緣、等高線）。
    static let surfaceFragment = helpers + """
    #pragma arguments
    float4 u_fillLow;
    float4 u_fillHigh;
    float4 u_fillHot;
    float4 u_lineCol;
    float4 u_lineHot;
    float4 u_lineFreq;
    float4 u_beatCol;
    float4 u_keyLight;
    float4 u_fillLight;
    float4 u_shade;
    float4 u_lines;
    float4 u_mode;
    float4 u_edge;
    #pragma transparent
    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    if (dot(N, V) < 0.0) { N = -N; }
    float3 L = normalize((scn_frame.viewTransform * float4(u_keyLight.xyz, 0.0)).xyz);
    float3 L2 = normalize((scn_frame.viewTransform * float4(u_fillLight.xyz, 0.0)).xyz);
    float hn = in.tv.w;
    float sd = in.tv.z;
    float beat = saturate(in.tw.x);
    float wave = in.tw.w;

    // 填色：高度漸層 × 包覆式漫射 + 谷底遮蔽，菲涅耳讓掠射角較不透明
    float3 albedo = mix(u_fillLow.rgb, u_fillHigh.rgb, smoothstep(0.0, 0.85, hn));
    albedo = mix(albedo, u_fillHot.rgb, smoothstep(0.6, 1.0, hn) * u_fillHot.a);
    float3 up = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float wrap = saturate((dot(N, L) + 0.3) / 1.3);
    float light = u_shade.x * mix(0.7, 1.0, saturate(dot(N, up))) + u_keyLight.w * wrap + u_fillLight.w * saturate(dot(N, L2));
    light *= mix(0.55, 1.08, smoothstep(0.0, 0.45, hn));
    float3 Hv = normalize(L + V);
    float spec = u_shade.y * pow(saturate(dot(N, Hv)), u_shade.z);
    float fres = pow(1.0 - saturate(dot(N, V)), 3.0);
    float a = mix(u_fillLow.a, u_fillHigh.a, smoothstep(0.05, 1.0, sd));
    a = saturate(a + fres * u_shade.w * (1.0 - a));
    float3 rgb = albedo * light + u_beatCol.rgb * (beat * u_mode.y * u_beatCol.a);
    // 衝擊波經過的坡面亮起脈衝色
    rgb = mix(rgb, u_beatCol.rgb, min(0.42 * wave, 0.6));
    a = saturate(a + 0.2 * wave);
    float4 color = float4(rgb * a + spec * (0.4 + 0.6 * a), a);
    float fog = mix(1.0, u_mode.x, smoothstep(0.18, 1.0, sd));
    if (u_mode.x <= 0.0) { fog = (1.0 - smoothstep(0.35 + 0.4 * in.ts.w, 0.97, sd)) * tr_window(in.tc.xyw); }   // 精簡模式：遠端完全融進霧裡
    if (u_edge.y > 0.0) { fog *= smoothstep(0.0, u_edge.y, in.tv.x) * smoothstep(1.0, 1.0 - u_edge.y, in.tv.x); }
    // 浪的顏色：脈衝色；脈衝色是白色的材質（霓虹）改用沿頻率軸的光色，整片浪才不會變成一塊死白
    float chroma = max(u_beatCol.r, max(u_beatCol.g, u_beatCol.b)) - min(u_beatCol.r, min(u_beatCol.g, u_beatCol.b));
    float3 surge = mix(mix(u_lineCol.rgb, u_lineFreq.rgb, u_lineFreq.a * smoothstep(0.05, 0.95, in.tv.x)), u_beatCol.rgb, smoothstep(0.08, 0.3, chroma));
    // 浪頭：光往上漸亮，最高處近乎白
    if (in.ts.x > 0.0) {
        float shine = saturate(in.ts.x);
        // 浪腹是深而飽和的脈衝色，光從頂上透下來
        float belly = smoothstep(0.0, 0.12, in.ts.z);
        color = mix(color, float4(surge * (0.16 + 0.3 * light * light), 1.0), 0.86 * belly);
        float3 tip = mix(surge, float3(1.0), 0.8 * smoothstep(0.75, 1.05, in.ts.x));
        color = mix(color, float4(tip, 1.0), smoothstep(0.0, 0.62, shine));
    }
    color *= fog;

    // 線：fwidth 抗鋸齒；太密時（小視窗、遠處）只留每隔一條，再密才淡出
    float rc = in.tv.y;
    float fr = max(fwidth(rc), 1e-5);
    float lw = u_lines.x * (1.0 + 0.9 * min(wave, 1.0));   // 波前經過時線條加粗
    float r0 = saturate(lw * 0.5 + 0.5 - abs(fract(rc + 0.5) - 0.5) / fr);
    float r1 = saturate(lw * 0.5 + 0.5 - abs(fract(rc * 0.5 + 0.5) - 0.5) / (fr * 0.5));
    float rowLine = mix(r0, r1, smoothstep(0.12, 0.24, fr)) * (1.0 - smoothstep(0.32, 0.8, fr));
    float cc = in.tv.x * u_lines.z;
    float fc = max(fwidth(cc), 1e-5);
    float c0l = saturate(u_lines.x * 0.5 + 0.5 - abs(fract(cc + 0.5) - 0.5) / fc);
    float c1l = saturate(u_lines.x * 0.5 + 0.5 - abs(fract(cc * 0.5 + 0.5) - 0.5) / (fc * 0.5));
    float colLine = mix(c0l, c1l, smoothstep(0.12, 0.24, fc)) * (1.0 - smoothstep(0.32, 0.8, fc));
    float kk = in.tw.y;
    float fk = max(fwidth(kk), 1e-5);
    float front = saturate(u_lines.y * (1.0 + 0.6 * in.tw.z) + 0.5 - kk / fk);
    float contour = 0.0;
    if (u_lines.w > 0.0) {
        float hc = hn / u_lines.w;
        float fh = max(fwidth(hc), 1e-5);
        contour = saturate(1.0 - abs(fract(hc + 0.5) - 0.5) / fh) * (1.0 - smoothstep(0.2, 0.5, fh)) * smoothstep(0.01, 0.05, hn);
    }
    float3 lc = mix(u_lineCol.rgb, u_lineFreq.rgb, u_lineFreq.a * smoothstep(0.05, 0.95, in.tv.x));
    lc = mix(lc, u_lineHot.rgb, smoothstep(0.5, 1.0, hn));
    lc = mix(lc, u_beatCol.rgb, saturate(max(beat * (1.0 - u_mode.y), 1.3 * wave)));
    float la = max(max(rowLine * u_mode.w * (1.0 + beat * (1.0 - u_mode.y)), colLine * u_lineHot.a), max(front, contour * saturate(u_mode.z + wave)));
    la = saturate(la) * u_lineCol.a * fog;
    // 沿著浪面往上爬的光絲
    if (in.ts.x > 0.0) {
        float vein = colLine * smoothstep(0.02, 0.2, in.ts.z) * (0.35 + 0.65 * saturate(in.ts.x)) * fog;
        lc = mix(lc, mix(surge, float3(1.0), 0.55), saturate(in.ts.z * 3.0));
        la = max(la, 0.75 * vein);
    }
    if (in.ts.y > 0.0) {
        la *= 1.0 - 0.8 * in.ts.y;
        color *= 1.0 - 0.45 * in.ts.y;
    }
    color = color * (1.0 - la) + float4(lc * la, la);
    // 高頻打擊：高處的格點閃一下（每一下換一批），大小固定約 4 px
    if (in.tx.x > 0.0) {
        float2 cell = floor(float2(cc, rc) + 0.5);
        float2 off = (float2(cc, rc) - cell) / float2(fc, fr);
        float pick = fract(sin(dot(float2(cell.x, cell.y + in.tx.z), float2(12.9898, 78.233)) + in.tx.y * 1.618) * 43758.5453);
        float dotShape = exp(-dot(off, off) * 0.16) + 0.6 * exp(-abs(off.x) * 0.3 - abs(off.y) * 2.0) + 0.6 * exp(-abs(off.y) * 0.3 - abs(off.x) * 2.0);
        float g = saturate(dotShape * in.tx.x * step(0.82, pick) * smoothstep(0.12, 0.45, hn)) * fog * (1.0 - smoothstep(0.35, 0.8, fr));
        color = color * (1.0 - g) + float4(mix(u_beatCol.rgb, float3(1.0), 0.35) * g, g);
    }
    _output.color = color;
    """

    /// 雕塑模式的切面（四周裙邊）：底部頂點固定在台座底，頂部頂點跟著地形高度。
    static let skirtGeometry = helpers + drop + """
    #pragma arguments
    texture2d<float> u_hist;
    float4 u_dims;
    float4 u_shape;
    float4 u_edge;
    #pragma varyings
    float4 sv;
    float4 sw;
    float4 sc;
    #pragma body
    float top = _geometry.position.y;

    """ + vertexPrologue + """
    if (staged) {
        TerrainScene here = tr_scene(hy, u, s / D, S, H, u_edge.x);
        hy = here.height;
        hn = saturate(hy / H);
        wave.y += here.crest;
    }
    float y = top > 0.5 ? hy : -u_shape.y;
    _geometry.position = float4((u - 0.5) * W * spread, y, zf - s, 1.0);
    out.sv = float4(top, y, hn, s / D);
    out.sc = float4((scn_node.modelViewProjectionTransform * _geometry.position).xyw, hy - y);
    out.sw = float4(c0.g, P.w, u, wave.y);
    """

    /// 切面著色：不透明的剖面、地層線、地面線，頂緣是剖面輪廓線（前面的切面就是即時頻譜的剪影）。
    static let skirtFragment = helpers + """
    #pragma arguments
    float4 u_face;
    float4 u_faceLow;
    float4 u_rimCol;
    float4 u_rimHot;
    float4 u_keyLight;
    float4 u_fillLight;
    float4 u_shade;
    float4 u_faceDims;
    float4 u_beatCol;
    float4 u_edge;
    #pragma transparent
    #pragma body
    float3 N = normalize(_surface.normal);
    float3 L = normalize((scn_frame.viewTransform * float4(u_keyLight.xyz, 0.0)).xyz);
    float3 L2 = normalize((scn_frame.viewTransform * float4(u_fillLight.xyz, 0.0)).xyz);
    float t = in.sv.x;
    float y = in.sv.y;
    float hn = in.sv.z;
    float fog = mix(1.0, u_faceDims.w, smoothstep(0.3, 1.0, in.sv.w));
    float light = u_shade.x + u_keyLight.w * saturate((dot(N, L) + 0.3) / 1.3) + u_fillLight.w * saturate(dot(N, L2));
    float slab = 1.0 - step(0.0, y);
    float3 base = mix(u_face.rgb, u_faceLow.rgb, slab);
    base *= mix(0.8, 1.0, smoothstep(-u_faceDims.y, u_faceDims.x * 0.6, y));
    float3 rgb = base * light;
    float sc = y / max(u_rimHot.a, 1e-3);
    float fs = max(fwidth(sc), 1e-5);
    float strata = saturate(1.0 - abs(fract(sc + 0.5) - 0.5) / fs) * (1.0 - slab) * (1.0 - smoothstep(0.2, 0.5, fs)) * u_face.a;
    float fy = max(fwidth(y), 1e-6);
    float ground = saturate(1.0 - abs(y) / fy) * u_faceLow.a;
    float ft = max(fwidth(t), 1e-5);
    float rim = saturate(u_rimCol.a * (1.0 + 0.6 * in.sw.y) + 0.5 - (1.0 - t) / ft);
    // 幾乎側對鏡頭的切面：fwidth 會爆大，線條改為淡出，避免整面被輪廓線塗滿。
    float facing = smoothstep(0.06, 0.25, abs(dot(N, normalize(_surface.view))));
    float3 rc = mix(u_rimCol.rgb, u_rimHot.rgb, smoothstep(0.35, 0.95, hn));
    float m = saturate(max(max(strata, ground) * fog, rim) * facing);
    rc = mix(rc, u_beatCol.rgb, saturate(max(in.sw.y, in.sw.w)));
    rgb = mix(rgb, rc, m);
    float a = 1.0;
    if (u_faceDims.z > 0.5) {
        // 精簡模式：只有前緣的切面，像一道光簾從稜線往下融進空氣裡，兩側跟著地形淡出
        float veil = saturate(1.0 - in.sc.w / 0.34);
        rgb = mix(mix(rc, base, max(u_shade.y, 0.35)), rc, max(rim, saturate(in.sw.w)));
        a = max(0.45 * veil * veil, rim) * step(in.sv.w, 0.001) * tr_window(in.sc.xyz);
        a *= smoothstep(0.0, u_edge.y, in.sw.z) * smoothstep(1.0, 1.0 - u_edge.y, in.sw.z);
    }
    _output.color = float4(rgb * a, a);
    """
}
