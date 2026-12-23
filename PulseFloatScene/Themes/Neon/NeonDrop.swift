import simd

/// 霓虹的爆點。張力讓所有燈管塌成中線上一條快燒斷的細線，線的顫動仍是頻譜的形狀；爆發時細線像鞭子一樣甩開，
/// 裂成十四條光弦、帶著同一道橫貫畫面的大波浪，再依序收攏回中線，燈管從收攏的地方長回來。
/// 除了平滑過的張力，全部由爆點的 `age` 解析算出，中途靜音也會準時落地。
struct NeonDrop {
    struct Uniforms: BitwiseCopyable {
        /// 細線的亮度 0...1、燈管剩下的長度與亮度 0...1、顫動的相位
        var line: SIMD4<Float>
        /// 經過秒數、強度（0 表示沒有）、甩開的方向（+1 由左、-1 由右、0 由中央）、亂數種子
        var wave: SIMD4<Float>
        /// 波浪的振幅 pt、線條粗細的倍率、大鼓包絡、較快的顫動相位
        var body: SIMD4<Float>
    }

    private(set) var squeeze: Float = 0
    var isActive: Bool { squeeze > 0 || burst }
    private var burst = false

    mutating func update(_ beat: BeatField) {
        if beat.dropHit != nil { squeeze = 0 }
        squeeze = approach(squeeze, beat.tension, dt: beat.dt, attack: 0.3, release: 0.45)
        burst = beat.drop.strength > 0
    }

    func uniforms(_ beat: BeatField, size: SIMD2<Float>, amount: Float) -> Uniforms {
        // 快燒斷的燈管：亮度緩緩起伏（每秒一到兩次），不是頻閃。
        let sag = 0.5 + 0.25 * beat.wave(7.3) + 0.25 * beat.wave(11.9, 1.3)
        let tight = BarsWave.smooth(0, 1, squeeze), direction: Float = beat.drop.seed < 0.33 ? 0 : (beat.drop.seed < 0.67 ? 1 : -1)
        return Uniforms(line: SIMD4(BarsWave.smooth(0.05, 0.6, squeeze) * (1 - 0.3 * sag * tight), 1 - 0.92 * tight, 1 - 0.95 * BarsWave.smooth(0.4, 0.95, squeeze),
                                    Float(beat.angle(19))),
                        wave: SIMD4(beat.drop.age, beat.drop.strength, direction, beat.drop.seed),
                        body: SIMD4(size.y * (amount < 1 ? 0.25 : 0.33), min(1.8, max(0.6, (size.y / 155).squareRoot())), beat.kick, Float(beat.angle(31))))
    }

    static let msl = """
    struct NeonDrop {
        float4 line;  // 細線的亮度、燈管剩下的長度與亮度 0…1、顫動的相位
        float4 wave;  // 爆點經過秒數、強度、方向（+1 由左、−1 由右、0 由中央）、種子
        float4 body;  // 波浪的振幅 pt、線條粗細的倍率、大鼓包絡、較快的顫動相位
    };
    constant int neonStrings = 14;

    // 沿著甩開的方向 0（出發點）…1（末端）。
    inline float neon_along(float x, constant NeonDrop &d) {
        return d.wave.z == 0 ? abs(x - 0.5) * 2 : (d.wave.z > 0 ? x : 1 - x);
    }
    // 光弦張開的程度：x 甩開 0…1，y 收攏 0…1。
    inline float2 neon_open(float x, constant NeonDrop &d) {
        if (d.wave.y <= 0) { return float2(0, 1); }
        float along = neon_along(x, d);
        return float2(smoothstep(0.0, 0.4, (d.wave.x + 0.045) / 0.17 - along), smoothstep(0.0, 0.75, (d.wave.x - 1.1) / 0.6 - 0.75 * along));
    }
    // 燈管剩下的長度與亮度：鞭子甩到之前是熄的，光弦演出時矮矮一排，收攏的波前經過才長回來。
    inline float2 neon_rest(float x, constant NeonDrop &d) {
        float2 rest = d.line.yz;
        if (d.wave.y > 0) {
            float2 o = neon_open(x, d);
            rest *= mix(float2(1), mix(float2(0.08, 0.0), float2(0.36, 0.42), o.x), d.wave.y * (1 - o.y));
        }
        return rest;
    }
    // 第 z 層（0 最遠、1 最近）的光弦在 x（0…1）的高度，相對中線 pt（往下為正）。
    inline float neon_string(float x, float z, float spectrum, constant NeonDrop &d) {
        float2 o = neon_open(x, d);
        float open = o.x * (1 - o.y), t = d.wave.x;
        // 細線的顫動：響的頻段抖得多，線的輪廓就是頻譜。
        float shake = (0.5 + 5.5 * spectrum) * d.body.y * sin(x * 83 + d.line.w) * (0.6 + 0.4 * sin(x * 31 - d.body.w)) * d.line.x;
        if (open <= 0) { return shake; }
        // 由中央甩開時波浪往兩側走，中央圓滑地接起來。
        float travel = d.wave.z == 0 ? 1.4 * sqrt((x - 0.5) * (x - 0.5) + 0.006) : d.wave.z * x;
        // 每一層的相位、振幅、波長各差一點：整束光弦像一條在空間裡翻轉的緞帶。
        float layer = (z - 0.5) * (1.6 + 1.1 * smoothstep(0.1, 1.1, t)), theta = travel * TAU * (1.05 + 0.25 * d.wave.w) - t * 6.4 + d.wave.w * 5 + 1.2;
        float shape = sin(theta + layer) + 0.24 * sin(theta * 1.9 - 2.0 * layer + 1.0);
        float reach = d.body.x * (0.55 + 0.45 * z) * (1 + 0.16 * d.body.z) * (0.55 + 0.45 * sin(PI * saturate(x)));
        // 剛甩開時衝過頭一點；浪頭越接近視窗邊緣壓得越扁，不會被切掉。
        float swing = reach * shape * d.wave.y * (1 + 0.3 * exp(-t / 0.18)), limit = d.body.x * 1.3;
        return shake * (1 - open) + open * swing / sqrt(1 + swing * swing / (limit * limit) * 0.5);
    }

    // 一束光弦：color 是疊好的 premultiplied 顏色，light 是給光暈的光。p、size 是 pt，px 是每 pt 像素數。
    struct NeonStrand { float4 color; float3 light; };
    inline NeonStrand neon_strands(float2 p, float2 size, float px, float spectrum, float pulse, constant float4 *palette, constant NeonDrop &d) {
        NeonStrand s = { float4(0), float3(0) };
        float x = p.x / size.x, y = p.y - size.y * 0.5, unit = d.body.y;
        float ends = smoothstep(0.02, 0.12, x) * (1 - smoothstep(0.88, 0.98, x));
        bool burst = d.wave.y > 0;
        float2 o = neon_open(x, d);
        float open = o.x * (1 - o.y), tip = 0, crack = 0;
        if (burst) {
            // 鞭梢：甩開的那一刻，最亮的地方跟著往外衝。
            float near = ((d.wave.x + 0.045) / 0.17 - 0.2 - neon_along(x, d)) / 0.16;
            tip = exp(-near * near);
            // 裂開的那一瞬間：還沒甩到的線先脹亮。
            crack = exp(-d.wave.x / 0.07) * (1 - o.x);
        }
        // 收攏之後光弦熄掉，交還給平常的中線。
        float alive = burst ? max(d.line.x, d.wave.y * max(1 - o.y, 0.0) * smoothstep(2.3, 1.9, d.wave.x)) : d.line.x;
        if (alive * ends <= 0.002 || abs(y) > 1.75 * d.body.x + 14 * unit) { return s; }
        int count = burst ? neonStrings : 1;
        for (int i = 0; i < count; i++) {
            float z = count > 1 ? float(i) / float(count - 1) : 1;
            float h = neon_string(x, z, spectrum, d), slope = (neon_string(x + 0.4 / size.x, z, spectrum, d) - h) / 0.4;
            float away = abs(y - h) / sqrt(1 + slope * slope);
            float half_ = unit * mix(0.24, 0.78, z * z) * (0.75 + 0.5 * spectrum + 0.8 * tip + 1.6 * crack + 0.7 * pulse) * (burst ? 1.0 : 0.9);
            if (away > half_ * 5 + 4) { continue; }
            // 顏色沿著弦流動，每一層錯開一點，整束光橫跨整個配色。
            float hue = x * 0.75 + 0.3 * (1 - z) - (burst ? 0.22 * d.wave.x : 0.0);
            float3 tint = vivid(palette, 1 - abs(1 - fract((hue + 0.12) * 0.5) * 2));
            if (!burst || open < 1) { tint = mix(vivid(palette, x), tint, open); }
            float power = alive * ends * mix(0.35, 1.0, z);
            float core = 1 - smoothstep(half_ - 0.5 / px, half_ + 0.7 / px, away), heat = exp(-away * away / (0.35 * half_ * half_ + 0.02));
            float aura = (burst ? 0.3 : 0.5) * exp(-max(0.0, away - half_) / (1.1 * unit)) * (1 - core);
            float a = saturate(power * core + power * aura);
            float3 c = vivid_hot(tint, core * heat * saturate(0.3 + 0.45 * z + 0.7 * tip + crack + 0.6 * pulse + 0.3 * d.line.x));
            s.color = float4(mix(vivid_pure(tint, 1.3), c, core) * a, a) + s.color * (1 - a);
            float wide = 1 - smoothstep(half_, half_ + 1.2 / px, away);
            s.light = tint * wide * power * (burst ? 0.4 + 2.2 * tip + 1.5 * crack + 1.2 * pulse + 0.6 * z : 1.7) + s.light * (1 - 0.6 * wide * power);
        }
        return s;
    }

    """
}
