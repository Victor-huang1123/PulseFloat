/// 聲紋沙畫的 MSL（自動接在 `GPUShaders.common` 後面）：共用定義＋模擬（`sand`）＋板面（`plate`）＋沙粒（`grains`）。
enum CymaticsShaders {
    static let source = GPUShader(shared + sand + CymaticsDrop.source + heap + plate + grains)

    /// 座標：板面 (x, y)，板深為 1、y 往遠處為正，h 是離板面的高度。
    private static let shared = """
    // 與 `CymaticsTheme.uniforms` 的順序相同。
    struct Cymatics {
        float4 view;      // 板子中心 px、焦距 px、板寬
        float4 camera;    // 俯角 sin、cos、鏡頭距離、板厚
        float4 size;      // 視窗 px、每 pt 像素數、沙粒直徑 px
        float4 modes[6];  // 新圖形三個模態、舊圖形三個模態（m、n、振幅）
        float4 motion;    // 新舊圖形 0…1、打散力道、振動、反光的相位
        float4 life;      // 沙子還會不會動、跳動力度、沙粒數、節線挪動
        float4 shocks[6]; // 這次要施加的衝擊：從半徑 x 掃到 y、強度、種子
        float4 bands[8];  // 32 段音量，由中心（低）往外（高）
        float4 drop;      // 張力、爆點經過秒數、強度、種子
        float4 stage;     // 爆點那一刻的張力、大鼓包絡（見 `CymaticsDrop`）
    };
    struct Grain {
        float4 at;    // x、y、高度、垂直速度
        float4 move;  // 水平速度 xy、剛被打到的亮度 z
    };

    // 光從左後方低角度掃過來（指向光源）；影子長度另外縮短，高高彈起時影子才不會飛出板子。
    constant float3 LIGHT = float3(-0.66, 0.46, 0.594);
    constant float2 CAST = float2(0.66, -0.46);
    // 一格沙堆高度圖代表的實際高度。
    constant float HEAP = 0.013;

    inline float2 plate_uv(float2 p, float aspect) { return float2(p.x / aspect + 0.5, 0.5 - p.y); }
    inline float plate_edge(float2 p, float aspect) { return sdBox(p, float2(aspect * 0.5, 0.5), 0.05); }

    inline float3 project(constant Cymatics &u, float2 p, float h) {
        float z = u.camera.z + p.y * u.camera.y - h * u.camera.x;
        float k = u.view.z / z;
        return float3(u.view.x + p.x * k, u.view.y - (p.y * u.camera.x + h * u.camera.y) * k, k);
    }
    // 螢幕 px → 高度 h 的平面上的點。
    inline float2 unproject(constant Cymatics &u, float2 px, float h) {
        float2 s = float2(px.x - u.view.x, u.view.y - px.y) / u.view.z;
        float y = (s.y * (u.camera.z - h * u.camera.x) - h * u.camera.y) / (u.camera.x - s.y * u.camera.y);
        return float2(s.x * (u.camera.z + y * u.camera.y - h * u.camera.x), y);
    }

    // 離中心的程度 0…1（角落為 1）：配色與頻段都沿著它排列，中心低沉、外圈明亮。
    inline float ring(float2 p, float aspect) { return saturate(length(float2(p.x / aspect * 2.0, p.y * 2.0) * float2(0.80, 0.60))); }
    inline float band(constant Cymatics &u, float t) {
        float x = saturate(t) * 31.0;
        int i = int(x), j = min(31, i + 1);
        return mix(u.bands[i / 4][i % 4], u.bands[j / 4][j % 4], x - float(i));
    }

    inline uint pcg(uint v) { uint s = v * 747796405u + 2891336453u; uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; return (w >> 22u) ^ w; }
    inline float4 dice(uint a, uint b) {
        uint x = pcg(a ^ pcg(b)), y = pcg(x), z = pcg(y), w = pcg(z);
        return float4(x, y, z, w) * (1.0 / 4294967296.0);
    }
    """
}
