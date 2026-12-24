/// 黑洞的 MSL：共用結構與烘焙，接上光線（`trace`）、吸積盤與火舌（`disk`）、恆星與噴流與星空（`sky`）、收尾（`finish`）。
/// 長度單位是史瓦西半徑（事件視界在 r = 1、光子球在 1.5、陰影的邊緣是衝擊參數 b = 2.598）。
enum BlackHoleShaders {
    static let source = GPUShader(common + disk + sky + trace + finish)

    private static let common = """
    // 與 Swift 的 BlackHoleFrame 逐位元相同。
    struct HoleFrame {
        float4 eye;       // xyz 由黑洞指向鏡頭（單位向量）、w 鏡頭的 r
        float4 right;     // w 是畫面半寬在距離 1 的大小
        float4 up;        // w 是半高
        float4 forward;   // w 每像素的角度
        float4 axisX;     // 吸積盤的座標軸：X 往畫面右邊、Y 是法線、Z 朝向鏡頭；w 每 pt 像素數
        float4 axisY;     // w 細節 0（縮圖）…1
        float4 axisZ;     // w 最多積分幾步
        float4 view;      // xy 黑洞中心在 NDC 的位置、zw 畫面的 pt 尺寸
        float4 flow;      // 兩個重疊的流動相位 0…1、整體轉角、火舌的捲動
        float4 seeds;     // 兩個相位的亂數、一個週期差速轉過的量、星空的亮度
        float4 shape;     // 盤的內緣、外緣、收縮（1 是平常）、火舌的高度
        float4 light;     // 盤的亮度、光子環的亮度、都卜勒的強弱、火舌的亮度
        float4 mood;      // 張力的變暗、點火波前的半徑、點火的熱度、光子環火花的批次
        float4 jet;       // 噴流頭、尾、強度、時間
        float4 ripple;    // 爆點重力波：經過秒數、強度；z 大鼓重力波的強度、w 光子環火花的強度
        float4 iris;      // 光圈的半徑（半高 = 1）、邊緣的亮度、x 是否啟用、光點
        float4 cover;     // 現在與上一張封面的濃度、井底的視差 xy
        float4 hot, mid, cool, dust, nebula; // hot.w 白熱的程度、mid.w 盤的不透明度、cool.w 視窗邊緣淡出的寬度
        float4 starX[3];  // 恆星軌道面：θ = 0 的方向、w 起點半徑
        float4 starZ[3];  // θ = 90° 的方向、w 總共轉過的角度
        float4 star[3];   // 光絲的尾、頭（0…1 沿著路徑）、亮度、星體的大小
    };
    constant float CRITICAL = 2.598076;
    constexpr sampler holeNoise(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(12));

    // MARK: 烘焙：可以左右上下拼接的條紋噪聲
    inline float tileNoise(float2 p, float2 period, float seed) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float2 a = fmod(i, period), b = fmod(i + 1, period);
        return mix(mix(hash21(a + seed), hash21(float2(b.x, a.y) + seed), f.x), mix(hash21(float2(a.x, b.y) + seed), hash21(b + seed), f.x), f.y);
    }
    inline float tileFbm(float2 uv, float2 period, int octaves, float seed) {
        float sum = 0, amp = 0.5, total = 0;
        for (int i = 0; i < octaves; i++) { sum += amp * tileNoise(uv * period, period, seed + 19.7 * i); total += amp; amp *= 0.56; period *= 2; }
        return sum / total;
    }
    // x 是繞行方向（拉長）、y 是半徑：r 細密的條紋、g 紊流、b 大塊的濃淡、a 稀疏的亮絲。
    fragment float4 hole_bake(FullscreenOut in [[stage_in]]) {
        float2 uv = in.uv;
        float2 bend = float2(0, (tileFbm(uv, float2(7, 5), 4, 3.0) - 0.5) * 0.085);
        float lanes = 0.6 * tileFbm(uv + bend, float2(5, 44), 3, 11.0) + 0.4 * tileNoise((uv + bend) * float2(11, 190), float2(11, 190), 29.0);
        float rough = tileFbm(uv + bend * 1.6, float2(26, 30), 4, 41.0);
        float broad = tileFbm(uv + bend * 2.0, float2(4, 5), 4, 57.0);
        float ridge = 1 - abs(2 * tileFbm(uv + bend * 1.3, float2(9, 34), 3, 83.0) - 1);
        float silk = smoothstep(0.80, 0.99, ridge) * smoothstep(0.42, 0.62, tileFbm(uv, float2(9, 11), 2, 97.0));
        return float4(smoothstep(0.22, 0.78, lanes), smoothstep(0.2, 0.8, rough), smoothstep(0.24, 0.76, broad), silk);
    }

    // 頻譜：t 由左到右 0…1。
    inline float hole_band(constant float *levels, float t) {
        float x = saturate(t) * 63.0;
        int i = int(x);
        float f = x - i;
        f = f * f * (3 - 2 * f);
        return mix(levels[i], levels[min(63, i + 1)], f);
    }
    """
}
