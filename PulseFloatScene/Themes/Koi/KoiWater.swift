import Foundation
import Metal
import PulseFloatCore
import simd

/// 水面的波動方程式：高度與速度存在兩張輪流使用的貼圖裡。CPU 只累積步數與落水點，`encode` 時才在 GPU 上前進。
@MainActor
final class KoiWater {
    static let makers = 8, maxSources = 36
    private static let step: Float = 1.0 / 60, maxSteps = 4
    /// 每一步的參數（與 MSL 的 KoiStep 相同）補到 256 bytes 的倍數。
    private static let block = 48
    /// 波速（每秒幾個單位）。
    private static let speed: Float = 116

    private struct Source {
        var shape: SIMD4<Float>
        var age: Float
    }

    private let context: GPUContext
    private let ring: GPURing
    private var front: (any MTLTexture)?
    private var back: (any MTLTexture)?
    private var sources: [Source] = []
    private var tails: [SIMD4<Float>] = []
    private var makerPhase = [Float](repeating: 0, count: makers)
    private var makerPower = [Float](repeating: 0, count: makers)
    private var parameters = [SIMD4<Float>](repeating: .zero, count: block * maxSteps)
    private var pending: Float = 0
    private var isBlank = true

    init(context: GPUContext) {
        self.context = context
        ring = GPURing(device: context.device, label: "koi wave")
        sources.reserveCapacity(Self.maxSources * 2)
        tails.reserveCapacity(KoiBreed.school.count + 4)
    }

    /// 目前的水面；第一次 `encode` 之前是 nil。
    var surface: (any MTLTexture)? { front }

    /// 一次性的推力：正值往下壓。
    func press(_ p: SIMD2<Float>, radius: Float, force: Float) {
        if sources.count >= Self.maxSources { sources.removeFirst() }
        sources.append(Source(shape: SIMD4(p.x, p.y, radius, force), age: 0))
    }

    /// 持續的小擾動（魚尾、龍身下的水）：每幀整組換掉。
    func stir(_ p: SIMD2<Float>, radius: Float, force: Float) { tails.append(SIMD4(p.x, p.y, radius, force)) }

    /// 每幀一開始呼叫：累積時間、丟掉太舊的落水點。
    func advance(dt: Float, live: Float, levels: [Float], drive: Float) {
        tails.removeAll(keepingCapacity: true)
        guard live > 0 else {
            sources.removeAll(keepingCapacity: true)
            pending = 0
            isBlank = true
            return
        }
        pending = min(pending + dt, Float(Self.maxSteps) * Self.step)
        var index = 0
        while index < sources.count {
            sources[index].age += dt
            if sources[index].age > Float(Self.maxSteps + 1) * Self.step { sources.remove(at: index) } else { index += 1 }
        }
        index = 0
        while index < Self.makers {
            // 左邊長而慢，右邊短而急。
            makerPhase[index] = (makerPhase[index] + omega(index) * dt).truncatingRemainder(dividingBy: 2 * .pi)
            let band = BeatField.resample(levels, index, of: Self.makers)
            makerPower[index] = band * band * drive * (0.050 + 0.016 * Float(index))
            index += 1
        }
    }

    private func omega(_ index: Int) -> Float { 9.5 * pow(1.36, Float(index)) }

    func encode(_ pass: GPUPass, world: SIMD2<Float>, mask: any MTLTexture, fine: Bool) {
        // 每格 1 單位走三個小步，或 1.5 單位走兩步：波速相同，都在穩定範圍內。
        let cell: Float = fine ? 1 : 1.5, substeps = fine ? 3 : 2
        let width = max(4, Int((world.x / cell).rounded())), height = max(4, Int((world.y / cell).rounded()))
        if front?.width != width || front?.height != height {
            front = context.texture(width: width, height: height, format: .rg16Float, label: "koi water a")
            back = context.texture(width: width, height: height, format: .rg16Float, label: "koi water b")
            isBlank = true
        }
        guard var current = front, var other = back else { return }
        if isBlank {
            pass.encoder(to: current, clear: true, label: "koi still")?.endEncoding()
            isBlank = false
        }
        let steps = min(Self.maxSteps, Int((pending / Self.step + 0.01).rounded(.down)))
        guard steps > 0, let pipeline = context.renderPipeline(KoiShaders.source, fragment: "koi_wave", format: .rg16Float) else { return }
        pending = max(0, pending - Float(steps) * Self.step)
        fill(steps: steps, world: world, cell: cell, substeps: substeps)
        guard let buffer = ring.upload(parameters) else { return }
        var index = 0
        while index < steps {
            var sub = 0
            while sub < substeps {
                pass.fullscreen(pipeline, to: other, label: "koi wave") { encoder in
                    encoder.setFragmentTexture(current, index: 0)
                    encoder.setFragmentTexture(mask, index: 1)
                    encoder.setFragmentBuffer(buffer, offset: index * Self.block * MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    encoder.setUniforms(Int32(sub == 0 ? 1 : 0), index: 1, vertex: false)
                }
                swap(&current, &other)
                sub += 1
            }
            index += 1
        }
        front = current
        back = other
        sources.removeAll(keepingCapacity: true)
    }

    private func fill(steps: Int, world: SIMD2<Float>, cell: Float, substeps: Int) {
        let courant = Self.speed * Self.step / Float(substeps) / cell
        let damping = exp(-1.35 * Self.step / Float(substeps))
        var index = 0
        while index < steps {
            let base = index * Self.block
            var count = 0
            while index == 0, count < sources.count, count < Self.maxSources {
                parameters[base + 10 + count] = sources[count].shape
                count += 1
            }
            var tail = 0
            while tail < tails.count, count < Self.maxSources {
                parameters[base + 10 + count] = tails[tail]
                tail += 1
                count += 1
            }
            parameters[base] = SIMD4(Float(count), Float(Self.makers), courant * courant, damping)
            parameters[base + 1] = SIMD4(world.x, world.y, cell, 0)
            var maker = 0
            while maker < Self.makers {
                let x = (Float(maker) + 0.5) / Float(Self.makers)
                parameters[base + 2 + maker] = SIMD4((0.06 + 0.88 * x) * world.x, world.x * 0.085, makerPower[maker] * 3 / Float(substeps),
                                                     makerPhase[maker] - omega(maker) * Self.step * Float(steps - 1 - index))
                maker += 1
            }
            index += 1
        }
    }
}
