import Metal
import PulseFloatCore
import simd

/// 爆點的全畫面效果，給沒有自己的大場面（`ownsDrop`）的主題：畫面往前一衝，光的震波由中央往外掃，經過的地方被折射、散出色光。
/// 只在主執行緒使用。
@MainActor
final class MomentPass {
    /// 全長（秒）。
    static let duration: Float = 1.2

    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、經過秒數
        var view: SIMD4<Float>
        /// 強度（已乘動態強度）、種子、全長（秒）、保留
        var pulse: SIMD4<Float>
        /// 震波的顏色（sRGB）
        var accent: SIMD4<Float>
    }

    private let context: GPUContext

    init(context: GPUContext) { self.context = context }

    /// 效果結束後放掉暫用的貼圖。
    func releaseTextures() {}

    /// 把主題的畫面 stage 加上效果畫進 target。pulse.age 是爆點後的秒數。
    func encode(_ commandBuffer: any MTLCommandBuffer, from stage: any MTLTexture, target: any MTLTexture, pulse: BeatPulse,
                scale: Float, amount: Float, accent: SIMD3<Float>) {
        let uniforms = Uniforms(view: SIMD4(Float(target.width), Float(target.height), scale, pulse.age),
                                pulse: SIMD4(pulse.strength * amount, pulse.seed, Self.duration, 0), accent: SIMD4(accent, 1))
        let pass = GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: scale)
        pass.fullscreen(context.renderPipeline(MomentShaders.source, fragment: "moment_shock", format: target.pixelFormat), label: "moment") { encoder in
            encoder.setFragmentTexture(stage, index: 0)
            encoder.setUniforms(uniforms, index: 0, vertex: false)
        }
    }
}
