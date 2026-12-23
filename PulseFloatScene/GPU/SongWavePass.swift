import Metal
import PulseFloatCore
import simd

/// 換歌的全畫面效果，給沒有自己的換歌動畫（`ownsSongChange`）的主題：畫面往前一推，厚玻璃的波由中央掃到視窗四邊，
/// 經過的地方被折射、散出光譜，亮部被扯成碎片飛出去燒盡，最後平順接回原本的畫面。
/// 只在主執行緒使用。
@MainActor
final class SongWavePass {
    /// 全長（秒）。
    static let duration: Float = 1.4

    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、經過秒數
        var view: SIMD4<Float>
        /// 強度（已乘動態強度）、種子、全長（秒）、折射取樣數
        var pulse: SIMD4<Float>
        /// 玻璃波的顏色（sRGB）
        var accent: SIMD4<Float>
        /// 碎片的欄、列、重新開始（1）、保留
        var grid: SIMD4<Float>
    }

    /// 一格多大（pt）與最多幾格。
    private static let shardCell: Float = 4.6, shardLimit: Float = 5_200
    /// 每個碎片兩個 float4。
    private static let shardStride = 32

    private let context: GPUContext
    private var shards: (any MTLBuffer)?
    private var shardGrid = SIMD2<Float>(0, 0)
    /// 碎片屬於哪一次換歌；新的一次要重新開始記。
    private var seed: Float = -1, age: Float = -1

    init(context: GPUContext) { self.context = context }

    /// 效果結束後放掉暫用的資料。
    func releaseTextures() { (shards, seed, age) = (nil, -1, -1) }

    /// 把主題的畫面 stage 加上效果畫進 target。pulse.age 是換歌後的秒數。
    func encode(_ commandBuffer: any MTLCommandBuffer, from stage: any MTLTexture, target: any MTLTexture, pulse: BeatPulse,
                scale: Float, amount: Float, accent: SIMD3<Float>) {
        let pass = GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: scale)
        let power = min(1.6, max(0, pulse.strength * amount))
        // 縮圖看不出碎片。
        let hasShards = !pass.isThumbnail && prepareShards(size: pass.size)
        let isNew = pulse.seed != seed || pulse.age < age
        if hasShards { (seed, age) = (pulse.seed, pulse.age) }
        let uniforms = Uniforms(view: SIMD4(Float(target.width), Float(target.height), pass.scale, pulse.age),
                                pulse: SIMD4(power, pulse.seed, Self.duration, 7), accent: SIMD4(accent, 1),
                                grid: SIMD4(shardGrid.x, shardGrid.y, isNew ? 1 : 0, 0))
        if hasShards { tear(commandBuffer, stage: stage, uniforms: uniforms) }

        guard let shock = context.renderPipeline(SongWaveShaders.source, fragment: "songwave_glass", format: target.pixelFormat),
              let encoder = pass.encoder(label: "song wave") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setRenderPipelineState(shock)
        encoder.setFragmentTexture(stage, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if hasShards, let shards, let pipeline = context.renderPipeline(SongWaveShaders.source, vertex: "songwave_shard_vertex", fragment: "songwave_shard_fragment",
                                                                       format: target.pixelFormat, blend: .premultiplied) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(shards, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(shardGrid.x * shardGrid.y))
        }
        encoder.endEncoding()
    }

    /// 依視窗大小決定格數；效果途中改變大小時重新開始。
    private func prepareShards(size: SIMD2<Float>) -> Bool {
        let cell = max(Self.shardCell, (size.x * size.y / Self.shardLimit).squareRoot())
        let grid = simd_max(SIMD2(1, 1), (size / cell).rounded(.up))
        if shards == nil || grid != shardGrid {
            shards = context.device.makeBuffer(length: Int(grid.x * grid.y) * Self.shardStride, options: .storageModePrivate)
            shards?.label = "song wave shards"
            (shardGrid, seed) = (grid, -1)
        }
        return shards != nil
    }

    /// 玻璃波這一幀掃到的格子，記下當時最亮的顏色。
    private func tear(_ commandBuffer: any MTLCommandBuffer, stage: any MTLTexture, uniforms: Uniforms) {
        guard let pipeline = context.computePipeline(SongWaveShaders.source, "songwave_tear"), let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "song wave tear"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(stage, index: 0)
        encoder.setBuffer(shards, offset: 0, index: 1)
        encoder.setUniforms(uniforms, index: 0)
        let group = 8
        encoder.dispatchThreadgroups(MTLSize(width: (Int(shardGrid.x) + group - 1) / group, height: (Int(shardGrid.y) + group - 1) / group, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: group, height: group, depth: 1))
        encoder.endEncoding()
    }
}
