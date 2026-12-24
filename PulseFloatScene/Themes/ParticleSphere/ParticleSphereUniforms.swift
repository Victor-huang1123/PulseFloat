import simd

/// 十二個 float4，用編號存取；和 MSL 的 `float4 x[12]` 逐位元相同。
struct TwelveVectors: BitwiseCopyable {
    private var a = simd_float4x4(), b = simd_float4x4(), c = simd_float4x4()

    subscript(i: Int) -> SIMD4<Float> {
        get { i < 4 ? a[i] : (i < 8 ? b[i - 4] : c[i - 8]) }
        set { if i < 4 { a[i] = newValue } else if i < 8 { b[i - 4] = newValue } else { c[i - 8] = newValue } }
    }
}

/// 與 MSL 的 `Sculpture` 逐位元相同；欄位說明見 `ParticleSphereShapes`。
struct ParticleSphereUniforms: BitwiseCopyable {
    var viewProjection = simd_float4x4()
    var eye = SIMD4<Float>.zero, right = SIMD4<Float>.zero, up = SIMD4<Float>.zero, forward = SIMD4<Float>.zero
    var view = SIMD4<Float>.zero, flow = SIMD4<Float>.zero, stage = SIMD4<Float>.zero, film = SIMD4<Float>.zero, past = SIMD4<Float>.zero
    var beat = SIMD4<Float>.zero, make = SIMD4<Float>.zero, light = SIMD4<Float>.zero
    var low = SIMD4<Float>.zero, mid = SIMD4<Float>.zero, high = SIMD4<Float>.zero, hot = SIMD4<Float>.zero, shade = SIMD4<Float>.zero
    /// 六下大鼓、六下高頻打擊。
    var hits = TwelveVectors()
    var bands = TwelveVectors()
    var touch = SIMD4<Float>.zero
    var trail = TwelveVectors()
    /// 前三個是按下的波（MSL 的 `press[3]`），最後一個是 `ground`。
    var press = simd_float4x4()

    var ground: SIMD4<Float> {
        get { press[3] }
        set { press[3] = newValue }
    }
}

/// 與 MSL 的 `Resolve` 逐位元相同。
struct ParticleSphereResolve: BitwiseCopyable {
    var flare = SIMD4<Float>.zero, ring = SIMD4<Float>.zero, mix = SIMD4<Float>.zero
}
