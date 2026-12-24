import Metal
import simd

/// 佈局轉成 GPU 用的靜態資料；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class BoardGeometry {
    let layout: BoardLayout
    let traces, pads, parts, pins, etching, dots, solids: any MTLBuffer
    /// 在 `solids` 裡的範圍：底座與縫、蓋板、打開時才看得到的晶粒與 64 個區塊。
    static let base = 0..<2, lid = 2..<3, core = 3..<68
    let nearest, always: any MTLDepthStencilState

    private let context: GPUContext
    private static var cache: [ObjectIdentifier: BoardGeometry] = [:]

    static func shared(_ context: GPUContext) -> BoardGeometry? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = BoardGeometry(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let layout = BoardLayout(), device = context.device
        func upload<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) } }
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        guard let traces = upload(layout.traces), let pads = upload(layout.pads), let parts = upload(layout.parts), let pins = upload(layout.pins),
              let etching = upload(layout.etching), let dots = upload(layout.dots), let solids = upload(Self.package()),
              let nearest = state(.less, write: true), let always = state(.always, write: false) else { return nil }
        self.context = context
        self.layout = layout
        (self.traces, self.pads, self.parts, self.pins) = (traces, pads, parts, pins)
        (self.etching, self.dots, self.solids) = (etching, dots, solids)
        (self.nearest, self.always) = (nearest, always)
    }

    /// 晶片本身：底座、發光的縫、蓋板、晶粒與它的區塊。
    private static func package() -> [BoardLayout.Solid] {
        typealias Part = BoardLayout.Part
        typealias Layer = BoardLayout.Layer
        let half = BoardLayout.half, turn = Float.pi / 4
        func slab(_ half: Float, _ low: Float, _ high: Float, round: Float, bevel: Float, _ part: Part, _ layer: Layer) -> BoardLayout.Solid {
            BoardLayout.Solid(.zero, turn: turn, layer: layer, half: SIMD2(half, half), low: low, high: high, round: round, bevel: bevel, part: part)
        }
        var made = [slab(half, 1.3, 6.0, round: 3, bevel: 0.4, .base, .base), slab(half - 1.1, 5.6, 6.8, round: 2.4, bevel: 0.2, .seam, .base),
                    slab(half - 0.3, 6.5, 11.4, round: 3, bevel: 1.5, .lid, .lid), slab(30, 4.0, 6.6, round: 2, bevel: 0.6, .die, .die)]
        for band in 0..<BoardLayout.bandCount {
            let p = SIMD2(Float(band % 8) - 3.5, Float(band / 8) - 3.5) * 6.6, r = Float(0.5).squareRoot()
            made.append(BoardLayout.Solid(SIMD2(p.x - p.y, p.x + p.y) * r, turn: turn, layer: .die, half: SIMD2(2.75, 2.75), low: 6.4, high: 7.6,
                                          round: 0.6, bevel: 0.35, part: .block, seed: Float(band)))
        }
        return made
    }
}
