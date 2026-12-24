/// 立體書的著色器：共用的結構、書頁的形狀與鏡頭在這裡，紙的打光、剪紙卡片、書本各一份。
enum PopupShaders {
    static let source = GPUShader(shared + PopupBakeShaders.source + PopupPaperShaders.source + PopupCardShaders.source + PopupBookShaders.source)

    private static let shared = """
    // 與 PopupTheme.Uniforms 逐位元相同。
    struct PopupScene {
        float4 right, up, back;     // 鏡頭的三個軸；w：x 縮放、y 縮放、距離
        float4 eye;                 // 鏡頭位置；w 畫面垂直位移
        float4 lightRight, lightUp, lightDir; // 檯燈的三個軸；w 是陰影貼圖範圍的倒數
        float4 lightAt, hero;       // 陰影貼圖對準的點；主角自己的陰影貼圖對準的點與範圍的倒數（0 沒有）
        float4 lamp;                // x 亮度、y 光圈中心 x、z 燙金閃光、w 陰影取樣數
        float4 turn;                // 翻起的那張紙：x 根部角度、y 外緣角度、z 前角領先、w 翻起的階段：0 沒有、到 0.5 是張力掀起、1 是爆點翻頁
        float4 prints;              // 哪一章：左頁、右頁、翻動的紙正面、背面
        float4 fine;                // x 每單位像素、y 細節 0…1、z 閃光種子、w 紙厚
        float4 papers[10];          // 紙的顏色（線性）
        float4 pages[4];            // 每一章的頁面底色（線性）
    };

    // 一張剪紙；見 Swift 的 PopupCard。
    struct PopupCard {
        float4 origin, right, up, fold, rect, look, more;
    };

    constant float PAGE_L = 5.25;   // 書頁寬（書背到外緣）
    constant float PAGE_D = 1.62;   // 書頁深的一半
    constant float BLOCK = -0.17;   // 書芯底部

    // 書頁攤開的弧度：書背處陷下去，靠近書背最高，往外緣慢慢變薄。與 PopupLayout.pageHeight 相同。
    inline float page_height(float x) {
        float a = abs(x) / PAGE_L;
        return 0.17 * (1 - exp(-a * 15)) * (1 - 0.62 * a * a);
    }

    // 翻動的紙在離書背 s 處的切線角：由根部線性變到外緣，前角先走。
    inline float2 sheet_angles(float z, constant PopupScene &u) {
        float lead = u.turn.z * (z / PAGE_D * 0.5 + 0.5);
        return float2(min(PI, u.turn.x + lead * 0.30), min(PI, u.turn.y + lead));
    }

    // 紙上一點：s 離書背的長度、lift 高出紙面多少。角度線性變化時曲線是圓弧，可以直接積分。
    inline float3 sheet_point(float s, float z, float lift, constant PopupScene &u) {
        float2 a = sheet_angles(z, u);
        float k = (a.y - a.x) / PAGE_L, end = a.x + k * s;
        float2 p = abs(k) < 1e-3 ? s * float2(cos(a.x + 0.5 * k * s), sin(a.x + 0.5 * k * s))
                                 : float2(sin(end) - sin(a.x), cos(a.x) - cos(end)) / k;
        float2 n = float2(-sin(end), cos(end));
        p += n * (page_height(s) * cos(end) + lift); // 平躺在哪一邊都和頁面同高
        return float3(p, z);
    }

    // 站在右頁上的東西跟著翻起的紙走。
    inline float3 popup_ride(float3 p, float on, constant PopupScene &u) {
        if (on * u.turn.w <= 0) return p;
        // 新的左半邊（on 是 2）貼在翻動的紙背面。
        if (on > 1.5) return p.x < 0 ? sheet_point(-p.x, p.z, page_height(p.x) - p.y - 0.014, u) : p;
        if (p.x <= 0) return p;
        // 翻頁時稍微浮起來，從紙背才不會看到穿出來的碎片；張力掀起時貼著紙，開始的那一幀不會跳。
        return sheet_point(p.x, p.z, p.y - page_height(p.x) + 0.014 * saturate(u.turn.w * 2 - 1), u);
    }

    inline float4 popup_project(float3 p, constant PopupScene &u) {
        float w = max(0.02, u.back.w - dot(p, u.back.xyz));
        const float near = 0.8, far = 40;
        float4 c = float4(dot(p, u.right.xyz) * u.right.w, dot(p, u.up.xyz) * u.up.w + u.eye.w * w, (u.back.w - dot(p, u.back.xyz) - near) * far / (far - near), w);
        return c;
    }

    inline float4 popup_light(float3 p, constant PopupScene &u) {
        p -= u.lightAt.xyz;
        return float4(dot(p, u.lightRight.xyz) * u.lightRight.w, dot(p, u.lightUp.xyz) * u.lightUp.w, 0.5 - 0.5 * dot(p, u.lightDir.xyz) * u.lightDir.w, 1);
    }

    """
}
