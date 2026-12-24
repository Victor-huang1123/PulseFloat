/// 雷雲的 MSL（自動接在 `GPUShaders.common` 後面）。座標以視窗高為 1、x 置中、y 向上、z 朝向觀眾。
enum StormShaders {
    static let source = GPUShader(shared + rift + cloud + night + sky)

    /// 結構與 `StormUniforms`、`StormLight`、`StormSegment` 逐位元相同。
    private static let shared = """
    struct StormUniforms {
        float4 view;      // 寬高比、x 伸縮（寬高比 / 2.6）、每像素的單位長、每 pt 的單位長
        float4 levels;    // 雲底高、地面高、靜止 0…活動 1、跳動力度
        float4 phase;     // 飄移、翻湧（1 單位是雜訊貼圖的整數圈）、雨的相位、雨量
        float4 mood;      // 陰沉 0…1、雨滴凝成珠 0…1、步數、光源數
        float4 hole;      // 洞心 x、y、半徑、洞裡的光
        float4 shock;     // 震波半徑、推力、亮度、雨珠墜地後的秒數（負的表示沒有）
        float4 shade;     // 雲的暗部
        float4 moon;      // 月光；w 是否有閃電貼圖
        float4 tint[3];   // 配色低／中／高（適合發光的版本）
        float4 bands[8];  // 32 格頻譜
        float4 towers[2]; // 雲塔慢慢跟著長高的程度，8 格
    };
    struct StormLight {
        float4 place;     // x、y、z、半徑
        float4 color;     // rgb × 亮度；w 種類（0 雲內、1 落地、2 雲底爬行）
        float4 life;      // 經過秒數、強度、落地點 x、鼓起
    };
    inline float storm_band(constant StormUniforms &u, float x) {
        float t = saturate((x / u.view.y + 1.16) / 2.32) * 31.0;
        int i = int(t), j = min(i + 1, 31);
        float f = smoothstep(0.0, 1.0, t - i);
        return mix(u.bands[i >> 2][i & 3], u.bands[j >> 2][j & 3], f);
    }
    inline float storm_lift(constant StormUniforms &u, float x) {
        float t = saturate((x / u.view.y + 1.16) / 2.32) * 7.0;
        int i = int(t), j = min(i + 1, 7);
        return mix(u.towers[i >> 2][i & 3], u.towers[j >> 2][j & 3], smoothstep(0.0, 1.0, t - i));
    }
    inline float3 storm_tint(constant StormUniforms &u, float x) {
        return palette3(u.tint, saturate((x / u.view.y + 1.05) / 2.1));
    }

    """
}
