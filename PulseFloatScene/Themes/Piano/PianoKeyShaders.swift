/// 88 個琴鍵：真正的方塊，倒角、影子與反光在片段著色器裡算；面板上的倒影是同一批琴鍵鏡射過去的。
enum PianoKeyShaders {
    static let source = """
    struct PianoKey {
        float4 place;  // 中心 x、半寬、是否黑鍵、光的顏色（piano_tone）
        float4 pose;   // 爆點時的位移 y、z、繞 x 軸的角度、按下 0…1
        float4 light;  // 琴鍵裡的光、閃光、離開琴身的程度、被震起的高度
        float4 near;   // 左右黑鍵伸進來多少、那兩個黑鍵按下多少
    };
    struct PianoKeyOut {
        float4 position [[position]];
        float3 world;
        float3 local;            // x −1…1、y 離頂面多遠、z 離根部多遠
        float3 normal;
        float2 lean;             // 目前轉角的 cos、sin
        float4 half_ [[flat]];   // 半寬、高、長、是否黑鍵
        uint id [[flat]];
    };

    inline float2 piano_turn(float2 yz, float2 cs) { return float2(yz.x * cs.x - yz.y * cs.y, yz.x * cs.y + yz.y * cs.x); }

    vertex PianoKeyOut piano_key_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant PianoFrame &f [[buffer(0)]],
                                        const device PianoKey *keys [[buffer(1)]], constant float &mirror [[buffer(2)]]) {
        PianoKey k = keys[iid];
        bool black = k.place.z > 0.5;
        float3 size = black ? float3(k.place.y, 1.0, 4.15) : float3(k.place.y, 0.85, 6.4);
        float top = black ? 0.56 : 0.0;
        uint face = vid / 6, corner = vid % 6;
        float2 q = float2(corner == 1 || corner > 3, corner == 2 || corner == 3 || corner == 5) * 2 - 1;
        float3 n = face == 0 ? float3(0, 1, 0) : face == 1 ? float3(0, 0, 1) : face == 2 ? float3(-1, 0, 0) : face == 3 ? float3(1, 0, 0)
                 : face == 4 ? float3(0, 0, -1) : float3(0, -1, 0);
        float3 u = abs(n.x) > 0.5 ? float3(0, 1, 0) : float3(1, 0, 0), v = abs(n.z) > 0.5 ? float3(0, 1, 0) : float3(0, 0, 1);
        float3 c = n + u * q.x + v * q.y;      // 每一軸都是 ±1
        float3 p = float3(c.x * size.x, top + (c.y - 1) * 0.5 * size.y, (c.z + 1) * 0.5 * size.z);
        if (black && c.y > 0) {
            // 黑鍵上窄下寬，前端是斜的。
            p.x *= 0.80;
            if (c.z > 0) p.z -= 0.42;
            n = normalize(n + float3(0, face == 1 ? 0.42 : (abs(n.x) > 0.5 ? 0.12 : 0.0), 0));
        }
        PianoKeyOut out;
        out.local = float3(c.x, top - p.y, p.z);
        out.half_ = float4(size, k.place.z);
        // 按下：繞著根部轉；爆點：繞著琴鍵中心轉。
        float press = min(k.pose.w, 1.0) * (black ? 0.155 : 0.130) + max(k.pose.w - 1, 0.0) * 0.09;
        float2 cs = float2(cos(press), sin(press));
        p.yz = piano_turn(p.yz, cs);
        n.yz = piano_turn(n.yz, cs);
        float2 centre = float2(top - size.y * 0.5, size.z * 0.5), turn = float2(cos(k.pose.z), sin(k.pose.z));
        p.yz = piano_turn(p.yz - centre, turn) + centre + k.pose.xy;
        n.yz = piano_turn(n.yz, turn);
        p.y += k.light.w;
        if (black) p.x *= 1 + 0.45 * k.light.z;                 // 黑鍵那一股窄而稀疏，在空中寬一點才成帶
        p.x += k.place.x * (1 - 0.075 * k.light.z);        // 往前轉的鍵離鏡頭近，收一點才不會出畫面
        out.lean = piano_turn(cs, turn);
        if (mirror > 0) { p.z = -0.30 - p.z; n.z = -n.z; }
        out.world = p;
        out.normal = n;
        out.id = iid;
        float3 at = piano_project(p, f);
        out.position = piano_clip(at.xy, at.z, f);
        return out;
    }

    inline float3 piano_shade(PianoKeyOut in, PianoKey k, constant PianoFrame &f, constant float4 *field, bool reflected) {
        bool black = k.place.z > 0.5;
        float flight = k.light.z, bed = 1 - flight;
        float3 n = normalize(in.normal), l = in.local;
        // 倒角：靠近邊緣時法線往外彎。
        float bevel = black ? 0.10 : 0.075;
        float side = (1 - abs(l.x)) * in.half_.x, front = in.half_.z - l.z, down = l.y;
        float sx = smoothstep(bevel, 0.0, side) * sign(l.x), sz = smoothstep(bevel * 1.4, 0.0, front);
        float2 cs = in.lean;
        float3 axisY = float3(0, cs.x, cs.y), axisZ = float3(0, -cs.y, cs.x);
        if (reflected) { axisY.z = -axisY.z; axisZ.z = -axisZ.z; }
        bool isTop = dot(n, axisY) > 0.7;
        if (isTop) n = normalize(n + float3(1, 0, 0) * sx * 0.9 + axisZ * sz * 0.9);
        else n = normalize(n + axisY * smoothstep(bevel, 0.0, down) * 0.9);
        float edge = isTop ? max(abs(sx), sz) : smoothstep(bevel, 0.0, down);

        float3 eye = float3(0, f.camera.x * f.camera.z, 3.2 + f.camera.y * f.camera.z);
        float3 v = normalize(in.world - eye), r = reflect(v, n);
        const float3 sun = normalize(float3(-0.55, 0.78, 0.18));
        float pool = mix(piano_lamp(float3(in.world.x, 0, in.world.z)), 0.78, flight);
        float diffuse = saturate(dot(n, sun)) * 0.92 + 0.10 * saturate(n.y * 0.5 + 0.5);
        float3 tone = piano_tone(k.place.w, f), c;
        float dusk = piano_dusk(k.place.x, f.state.y);
        float3 around = piano_field(in.world.x, field) * bed * exp(-max(0.0, l.z) / 2.4);

        if (!black) {
            float shade = 1;
            if (isTop) {
                // 黑鍵的影子落在右邊的白鍵上；貼著黑鍵的地方更暗一點。
                float at = l.x * in.half_.x + 0.5, back = smoothstep(4.62, 4.25, l.z);
                if (k.near.x > 0) {
                    float cast = 0.40 * (1 - 0.8 * k.near.z);
                    shade *= 1 - 0.72 * back * smoothstep(cast + 0.10, cast - 0.16, at - k.near.x);
                }
                if (k.near.y > 0) shade *= 1 - 0.30 * back * smoothstep(0.16, 0.0, 1 - k.near.y - at);
                shade *= mix(0.30, 1.0, smoothstep(-0.1, 1.5, l.z));       // 面板遮住的根部
                shade = mix(shade, 1.0, flight);
            } else {
                shade = mix(0.34 + 0.30 * smoothstep(1.0, 0.0, down), 0.9, flight);
            }
            float3 ivory = float3(0.88, 0.815, 0.725) * (0.985 + 0.03 * vnoise(float2(in.world.x * 7, l.z * 0.9)));
            c = ivory * f.lamp.rgb * pool * diffuse * shade;
            c += ivory * around * 0.85 * (isTop ? 1.0 : 0.5);
            // 象牙的薄釉。
            c += piano_room(r, f) * 0.10 * shade + f.lamp.rgb * edge * 0.10 * pool * shade;
            // 在空中轉到迎著燈的角度時，釉面整片亮起來。
            c += f.lamp.rgb * flight * 0.55 * pow(saturate(dot(r, normalize(float3(-0.25, 0.80, 0.55)))), 14.0);
            // 按下的鍵整條由裡往外透光，根部最亮；兩側落著鄰居的影子，看得出沉下去了。
            float inner = 0.80 + 0.80 * exp(-l.z / 1.9);
            c *= 1 - saturate(k.light.x) * bed * 0.98;
            c += tone * k.light.x * inner * (isTop ? 1.0 : 0.65);
            c *= 1 - 0.55 * saturate(k.pose.w) * bed * smoothstep(0.24, 0.0, side) * (isTop ? 1.0 : 0.0);
            c += tone * edge * 0.55 * flight;
            c *= 1 - 0.30 * flight * (1 - saturate(n.y * 0.6 + n.z * 0.5 + 0.3));
        } else {
            float fresnel = 0.045 + 0.955 * pow(1 - saturate(-dot(v, n)), 5.0);
            c = float3(0.0070, 0.0068, 0.0078) * (0.5 + pool);
            c += piano_room(r, f) * (0.10 + 1.7 * fresnel) * mix(0.4, 1.0, pool);
            // 頂面的長反光：烤漆黑鍵的招牌。
            if (isTop) {
                float strip = smoothstep(0.26, 0.05, abs(l.x + 0.36)) * smoothstep(0.35, 0.9, l.z) * smoothstep(3.75, 3.0, l.z);
                c += (f.lamp.rgb * 0.34 + 0.05) * strip * pool * (0.35 + 0.65 * smoothstep(0.3, 3.2, l.z));
            }
            c += f.lamp.rgb * edge * 0.22 * pool * smoothstep(0.1, -0.5, n.x + (isTop ? 0.0 : 0.4));
            c += around * (0.10 + 0.9 * fresnel) + around * edge * 0.25;
            float inner = 0.42 + 0.7 * exp(-l.z / 1.1);
            c += tone * k.light.x * (inner * (isTop ? 1.0 : 0.45) + edge * 0.6);
            c += tone * (edge * 1.8 + 0.06 + 0.10 * smoothstep(0.0, 4.0, l.z)) * flight;
        }
        c *= mix(dusk, 1.0, flight);
        c += tone * k.light.y * (black ? 0.10 + 0.8 * edge : 0.42);
        return c;
    }

    fragment float4 piano_key(PianoKeyOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], const device PianoKey *keys [[buffer(1)]],
                              constant float4 *field [[buffer(3)]]) {
        return float4(min(softClip(toSRGB(piano_shade(in, keys[in.id], f, field, false))), 1.0), 1);
    }

    // 面板裡的倒影：只留下視線真的穿過面板的部分，越往上越淡。
    fragment float4 piano_key_mirror(PianoKeyOut in [[stage_in]], constant PianoFrame &f [[buffer(0)]], const device PianoKey *keys [[buffer(1)]],
                                     constant float4 *field [[buffer(3)]]) {
        PianoKey k = keys[in.id];
        float3 eye = float3(0, f.camera.x * f.camera.z, 3.2 + f.camera.y * f.camera.z);
        float y = eye.y + (in.world.y - eye.y) * (eye.z + 0.15) / (eye.z - in.world.z);
        if (y < 0.42 || y > 2.75 || abs(in.world.x) > 26.2) discard_fragment();
        float keep = 0.34 * smoothstep(2.6, 0.5, y) * (1 - k.light.z);
        float3 c = piano_shade(in, k, f, field, true) * keep;
        return float4(toSRGB(c + float3(0.004)), 1) * smoothstep(0.0, 0.03, keep);
    }

    """
}
