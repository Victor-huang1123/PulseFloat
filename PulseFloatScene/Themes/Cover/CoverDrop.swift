import PulseFloatCore
import simd

/// 爆點的大場面：張力把封面收成一顆發光的核、絲流往內吸；爆點那一刻炸成橫貫視窗的雙臂星系，
/// 差速旋轉一圈多之後由中心往外一圈圈拼回封面，最外圈最後「喀」一聲扣上。
/// 除了平滑後的張力，全部是爆點經過時間的純函數，所以一定會落地。
struct CoverDrop {
    /// 平滑後的張力 0...1；爆點那一幀交給 `charge` 之後歸零。
    private(set) var squeeze: Float = 0
    /// 爆點那一刻核收得多緊（炸開的起點）。
    private(set) var charge: Float = 0
    /// 絲流往內吸的相位（圈）；張力消失後回到整數圈，也就是 0。
    private(set) var pull: Float = 0

    var isAtRest: Bool { squeeze == 0 && pull == 0 }
    var uniform: SIMD4<Float> { SIMD4(squeeze, charge, pull, 0) }

    mutating func update(beat: BeatField) {
        if beat.dropHit != nil {
            charge = max(0.5, squeeze)
            squeeze = 0
            pull = 0
        }
        squeeze = approach(squeeze, beat.tension, dt: beat.dt, attack: 0.22, release: 0.45, snap: 4e-3)
        // 張力一消失相位就開始歸位，與鬆開同時進行，靜音後才來得及在三秒內停下。
        if beat.tension > 0 {
            pull += beat.dt * 1.5 * squeeze * beat.activity
            pull -= pull.rounded(.down)
        } else {
            pull = approach(pull, pull > 0.5 ? 1 : 0, dt: beat.dt, attack: 0.3, release: 0.3)
            if pull == 1 { pull = 0 }
        }
        if beat.drop.strength == 0 { charge = 0 }
    }

    /// 接在 `coverLens` 等共用函式之後、`coverFace` 之前。
    static let source = """
    // MARK: 爆點
    constant float COVER_CORE = 0.44;      // 張力最大時核的半徑
    constant float COVER_GATHER = 1.18;    // 開始歸位的時間

    struct CoverBlast { float open; float home; float arrive; };   // 炸開 0…1、歸位 0…1、這一顆扣上的時刻

    inline bool coverDropping(constant GPUAudio &audio) { return audio.drop.y > 0; }

    // order 0（中心，先歸位）…1（最外圈，最後扣上）。
    inline CoverBlast coverBlast(float order, float4 rnd, float time) {
        CoverBlast b;
        float hold = 1 - saturate((time - 0.05 * rnd.y) / 0.62);
        b.open = 1 - hold * hold * hold * hold;
        float begin = COVER_GATHER + 0.34 * order + 0.10 * rnd.z;
        const float span = 0.46;
        float x = saturate((time - begin) / span);
        // 起步慢、到位時還有速度：像磁鐵吸上去，而不是慢慢滑進去。
        b.home = x * x * x * (2.6 - 1.6 * x);
        b.arrive = begin + span;
        return b;
    }

    // 星系裡的位置。rank 0…1 由內往外、angle 原本的方位；grow 是盤面張開的程度。
    inline float3 coverGalaxy(float rank, float angle, float4 rnd, float time, float grow, float lift, constant CoverUniforms &u, constant GPUAudio &audio) {
        float seed = audio.drop.w, turn = seed > 0.45 ? 1.0 : -1.0;
        float reach = u.frame.y * 0.98;
        float r = 0.02 + reach * pow(rank, 2.05);
        // 兩條對數螺旋臂：大多數粒子貼著最近的一條，少數留在臂間，中心的核球不分臂。
        float curve = (1.9 + 0.5 * fract(seed * 7.3)) * log(r + 0.30);
        angle *= turn;
        float nearest = round((angle - curve) / PI) * PI + curve;
        float loose = rnd.y * rnd.y;
        float away = (angle - nearest) * mix(0.16, 1.0, loose * loose);
        float a = mix(angle, nearest + away, smoothstep(0.08, 0.60, r));
        // 差速旋轉：甩開時最快，之後慢慢滑行；內圈一直比外圈快，旋臂越捲越緊。
        float spin = time * 1.75 + 0.9 * (1 - exp(-time * 3.2));
        a = turn * (a - spin * 1.5 / (0.90 + r)) + seed * TAU;
        r = r * grow + COVER_CORE * sqrt(rank) * (1 - grow);
        float thick = (rnd.w - 0.5) * (0.10 + 0.95 * exp(-r * 2.4)) + lift * smoothstep(0.15, 1.1, r);
        float ct = clamp(1.02 / reach, 0.32, 0.85), st = sqrt(1 - ct * ct);
        float3 p = float3(cos(a) * r, sin(a) * r * ct - thick * st, (sin(a) * r * st + thick * ct) * 0.34);
        p.xy = rotate2(p.xy, (fract(seed * 3.7) - 0.5) * 0.26);
        return p;
    }

    // 張力：封面越縮越小、捲圓，最後是一顆貼著封面的發光小星球。
    inline float3 coverCore(float3 p, float2 g, float4 rnd, float k, float time) {
        float2 polar = coverGroove(g);
        float round_ = smoothstep(0.25, 1.0, k), size = mix(1.0, COVER_CORE, k * (1.4 - 0.4 * k));
        float a = polar.y + round_ * 1.1 * (1 - polar.x), r = polar.x * COVER_CORE;
        float3 ball = float3(cos(a) * r, sin(a) * r, sqrt(max(0.0, 1 - polar.x * polar.x)) * COVER_CORE);
        float3 q = mix(p * size, ball, round_);
        q.xy += float2(sin(time * 41 + rnd.x * TAU), sin(time * 37 + rnd.y * TAU)) * 0.012 * k * k;
        return q;
    }

    // 炸開與歸位都套在平常的位置 p 上，所以換歌、鼓點、浮雕照常運作。
    inline float3 coverBlown(float3 p, float2 g, float4 rnd, CoverBlast b, float time, float lift, constant CoverUniforms &u, constant GPUAudio &audio) {
        float2 polar = coverGroove(g);
        float3 core = coverCore(p, g, rnd, u.drop.y, u.clock.x);
        float3 star = coverGalaxy(mix(polar.x, rnd.x, 0.45), polar.y, rnd, time, b.open, lift, u, audio);
        float3 out = mix(core, star, smoothstep(0.0, 0.10, time));
        float left = 1 - b.home, turn = audio.drop.w > 0.45 ? 1.0 : -1.0;
        p.xy = rotate2(p.xy, turn * left * 1.5) * (1 + 0.15 * left);
        return mix(out, p, b.home);
    }

    // 星系比視窗高：靠近上下緣的星慢慢變淡，不會排成一條切線。
    inline float coverShore(float2 px, float away, constant GPUAudio &audio) {
        float d = min(px.y, audio.view.y - px.y) / audio.view.y;
        return mix(1.0, smoothstep(0.02, 0.17, d), away);
    }

    // 星系裡的光：核心熾熱、旋臂上的頻譜隨半徑發亮、少數亮星，以及扣回封面那一瞬的反光。
    inline void coverStarlight(thread CoverParticle &out, CoverBlast b, float r, float lift, float4 rnd, constant CoverUniforms &u, constant GPUAudio &audio) {
        float away = 1 - b.home, time = audio.drop.x, amount = audio.drop.y * u.frame.w;
        float hot = exp(-r * 2.4) * away;
        float3 tint = coverTint(u, 1, rnd.z);
        float dark = 1 - smoothstep(0.10, 0.55, luma(out.color.rgb));
        // 暗部保留自己的色相提亮；接近全黑的才借代表色。
        float peak = max(out.color.r, max(out.color.g, out.color.b));
        float3 vivid = mix(tint, out.color.rgb * (0.80 / max(peak, 0.05)), smoothstep(0.05, 0.20, peak));
        out.color.rgb = mix(out.color.rgb, vivid, 0.80 * dark * away);
        // 灰白的封面也要有顏色：越亮越淡的粒子混進越多代表色。
        float pale = smoothstep(0.55, 0.95, out.color.g) * (1 - smoothstep(0.15, 0.45, peak - min(out.color.r, min(out.color.g, out.color.b))));
        out.color.rgb = mix(out.color.rgb, coverTint(u, 1, rnd.w) * 0.92, 0.82 * pale * away);
        out.shape.z *= 1 - 0.6 * pale * away;
        out.color.rgb *= 1 + away * (0.05 + 0.16 * hot + 1.5 * lift * u.frame.w);
        out.shape.z += away * amount * (0.05 + 0.10 * hot + 1.3 * lift) - 0.5 * away * out.shape.z;
        float since = time - b.arrive;
        float click = since > 0 ? exp(-since * 16.0) * (1 - smoothstep(2.12, 2.38, time)) : 0.0;
        float edge = smoothstep(0.75, 1.0, b.arrive - COVER_GATHER);
        out.color.rgb += click * amount * (0.10 + 0.35 * edge) * (1 - 0.8 * pale) * (0.4 + 0.6 * rnd.x);
        out.shape.z += click * amount * (0.25 + 1.1 * edge) * (1 - 0.7 * pale);
        out.color.a *= coverShore(out.place.xy, away, audio);
    }

    // 爆點當下核心的光：一團亮核加一道橫向的光刃，0.5 秒內散掉；歸位完成時再極輕地亮一下。
    inline float3 coverFlare(float2 px, constant CoverUniforms &u, constant GPUAudio &audio) {
        float k = u.drop.x, time = audio.drop.x;
        float2 p = (px - audio.view.xy * 0.5) / u.frame.x;
        p = rotate2(p, -(fract(audio.drop.w * 3.7) - 0.5) * 0.26 * step(0.001, audio.drop.y));
        float r = length(p);
        float3 warm = mix(u.tint[4].rgb, u.tint[5].rgb, 0.6);
        warm *= warm / max(max(warm.r, max(warm.g, warm.b)), 0.05);
        float3 c = warm * (0.50 * k * k * exp(-r * r * 5.0));
        if (coverDropping(audio)) {
            float hit = audio.drop.y * u.frame.w * exp(-time * 7.0);
            float wide = 0.6 + 7.0 * time;
            float blade = exp(-abs(p.y) * (13.0 + 40.0 * time)) * exp(-p.x * p.x / (wide * wide));
            float bulge = audio.drop.y * smoothstep(0.05, 0.3, time) * (1 - smoothstep(1.1, 1.7, time));
            c += warm * hit * (1.2 * exp(-r * 2.6) + 1.0 * blade) + warm * bulge * (0.42 * exp(-(p.x * p.x * 5.0 + p.y * p.y * 16.0)) + 0.14 * exp(-(p.x * p.x * 0.7 + p.y * p.y * 4.0)));
            // 震波：沿著盤面掃出視窗的一圈光。
            float ct = clamp(1.02 / (u.frame.y * 0.98), 0.32, 0.85);
            float front = COVER_CORE + u.frame.y * 1.15 * (1 - exp(-(time + 0.017) * 6.0)), q = length(float2(p.x, p.y / ct)) - front;
            float ring = q > 0 ? exp(-q * 26.0) : exp(q * 5.0) * 0.35 + exp(q * 26.0) * 0.65;
            c += mix(warm, coverTint(u, 1, 0.5 + 0.5 * p.x / u.frame.y), smoothstep(0.0, 0.1, time)) * ring * audio.drop.y * (0.4 + 0.5 * u.frame.w) * exp(-time * 5.5);
        }
        return c;
    }
    """
}
