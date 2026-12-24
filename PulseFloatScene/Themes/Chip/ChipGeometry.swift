import Metal
import simd

/// 佈局轉成 GPU 用的靜態資料：方塊、金屬線、via、搜尋距離表與矽面貼圖。
/// 每個 `GPUContext` 只建立一次；縮圖與主視窗共用。
@MainActor
final class ChipGeometry {
    /// 與 MSL 的 Block／Tile 相同。
    struct Block: BitwiseCopyable { var rect, info: SIMD4<Float> }
    /// 與 MSL 的 Wire 相同。
    struct Wire: BitwiseCopyable { var ends, shape, info: SIMD4<Float> }
    /// 與 MSL 的 Via 相同。
    struct Via: BitwiseCopyable { var at, info: SIMD4<Float> }

    /// 一張搜尋距離表在 buffer 裡的位置（世界座標的左後角與大小）。
    struct Field {
        var offset: Int
        var rect: SIMD4<Float>
        var reach: Float
        /// 這條路徑的總弧長。
        var length: Float
    }

    static let layerCount = 6
    /// 晶粒的厚度。
    static let dieThickness: Float = 3.4
    /// via 的下端：0…5 是金屬層，6 是矽面，7 + i 是第 i 棟的屋頂。
    private static let ground: Float = 6, firstRoof: Float = 7

    let layout: ChipLayout
    let blocks, wires, vias, steps: any MTLBuffer
    let blockCount: Int
    /// 每一層在 wires／vias 裡的範圍；依層由下往上畫，上層自然蓋住下層。
    let wireRanges, viaRanges: [Range<Int>]
    /// 第 i 條可重繞的線、第 j 個候選：fields[i * 3 + j]。
    let fields: [Field]
    /// 最長一條訊號線的弧長。
    let longest: Float
    let die: any MTLTexture

    private let context: GPUContext
    private static var cache: [ObjectIdentifier: ChipGeometry] = [:]

    static func shared(_ context: GPUContext) -> ChipGeometry? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = ChipGeometry(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let layout = ChipLayout(), device = context.device
        let metal = Self.metal(layout)
        let blocks = Self.blocks(layout)
        func upload<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) } }
        }
        guard let blockBuffer = upload(blocks), let wireBuffer = upload(metal.wires), let viaBuffer = upload(metal.vias),
              let stepBuffer = upload(metal.steps), let tiles = upload(Self.tiles(layout)),
              let die = Self.bake(context, tiles: tiles, count: tiles.length / MemoryLayout<Block>.stride) else { return nil }
        self.context = context
        self.layout = layout
        self.blocks = blockBuffer
        self.wires = wireBuffer
        self.vias = viaBuffer
        self.steps = stepBuffer
        self.die = die
        blockCount = blocks.count
        wireRanges = metal.wireRanges
        viaRanges = metal.viaRanges
        fields = metal.fields
        longest = metal.longest
    }

    // MARK: 立體方塊

    private static func blocks(_ layout: ChipLayout) -> [Block] {
        let w = Float(ChipLayout.halfWidth), d = Float(ChipLayout.halfDepth)
        var made = [Block(rect: SIMD4(-w, -d, w, d), info: SIMD4(-dieThickness, 0, 0, 0))]
        // 由遠到近，近的蓋住遠的。
        for pad in layout.pads.sorted(by: { $0.y < $1.y }) {
            made.append(Block(rect: SIMD4(pad.x - pad.z, pad.y - pad.w, pad.x + pad.z, pad.y + pad.w), info: SIMD4(0, 0.38, 3, lap(pad))))
        }
        for (i, building) in layout.buildings.enumerated() {
            made.append(Block(rect: building.rect, info: SIMD4(0, Float(i), building.macro == nil ? 2 : 1, building.macro.map(hue) ?? 0.5)))
        }
        return made
    }

    /// pad 在晶粒四周那一圈的位置 0...1：由左前角往右，再沿右側、後排、左側繞回來。
    private static func lap(_ pad: SIMD4<Float>) -> Float {
        let w: Float = 76.4, d: Float = 29.4, around = 4 * (w + d)
        if pad.y == d { return (pad.x + w) / around }
        if pad.x == w { return (2 * w + d - pad.y) / around }
        return pad.y == -d ? (2 * w + 2 * d + w - pad.x) / around : (4 * w + 2 * d + pad.y + d) / around
    }

    private static func rect(_ macro: ChipLayout.Macro) -> SIMD4<Float> { SIMD4(Float(macro.x0), Float(macro.y0), Float(macro.x1), Float(macro.y1)) }

    /// 巨集表面反射的顏色在配色中的位置。
    private static func hue(_ kind: ChipLayout.MacroKind) -> Float {
        switch kind {
        case .sram: 0.12
        case .pll: 0.95
        case .analog: 0.78
        case .rom: 0.55
        }
    }

    // MARK: 金屬

    private struct Metal {
        var wires: [Wire] = [], vias: [Via] = [], steps: [UInt16] = []
        var wireRanges: [Range<Int>] = [], viaRanges: [Range<Int>] = [], fields: [Field] = []
        var longest: Float = 1
    }

    private static func metal(_ layout: ChipLayout) -> Metal {
        var wires = [[Wire]](repeating: [], count: layerCount), vias = [[Via]](repeating: [], count: layerCount)
        for strap in layout.straps {
            wires[1].append(Wire(ends: SIMD4(strap.x, strap.y0, strap.x, strap.y1), shape: SIMD4(1, 0.62, 0, strap.y1 - strap.y0), info: SIMD4(2, 0, 0, 0)))
        }
        let widths: [Float] = [0.15, 0.15, 0.21, 0.21]
        var lengths: [Int: Float] = [:], longest: Float = 1
        for route in layout.routes {
            let candidate = route.alternative >= 0 ? layout.reroutes.firstIndex { $0.net == route.net } : nil
            let state = candidate.map { Float(1 + $0 * 3 + route.alternative) } ?? 0
            let seed = Float(route.net) * 0.618_034, phase = seed - seed.rounded(.down)
            // 爆點時每條線要知道自己多長、從哪裡出發：整數部分是總長（格點上一定是整數），小數部分是起點的 x 位置。
            let total = length(of: route), start = route.path.first.map { Float($0.x) / Float(2 * ChipLayout.halfWidth) } ?? 0.5
            let net = total + 0.002 + 0.996 * start
            longest = max(longest, total)
            var arc: Float = 0, i = 1
            while i < route.path.count {
                let a = route.path[i - 1], b = route.path[i]
                let from = position(a), to = position(b)
                let length = a.layer == b.layer ? simd_distance(from, to) : 1
                if a.layer == b.layer {
                    wires[a.layer].append(Wire(ends: SIMD4(from.x, from.y, to.x, to.y), shape: SIMD4(Float(a.layer), widths[a.layer], arc, arc + length),
                                               info: SIMD4(0, phase, state, net)))
                } else {
                    let low = min(a.layer, b.layer), high = max(a.layer, b.layer)
                    pillar(&vias, at: from, low: low, high: high, floor: floor(layout, from), info: SIMD4(0.15, arc + 0.5, state, -net))
                    // 換層處的金屬墊片（enclosure）比線寬大一點。
                    wires[high].append(Wire(ends: SIMD4(from.x - 0.27, from.y, from.x + 0.27, from.y), shape: SIMD4(Float(high), 0.27, arc, arc + 1),
                                            info: SIMD4(3, phase, state, net)))
                }
                arc += length
                i += 1
            }
            if let candidate { lengths[candidate * 3 + route.alternative] = arc }
        }
        clock(layout, &wires, &vias)

        var made = Metal(), layer = 0
        made.longest = longest
        while layer < layerCount {
            made.wireRanges.append(made.wires.count..<(made.wires.count + wires[layer].count))
            made.viaRanges.append(made.vias.count..<(made.vias.count + vias[layer].count))
            made.wires += wires[layer]
            made.vias += vias[layer]
            layer += 1
        }
        for (i, reroute) in layout.reroutes.enumerated() {
            for (j, field) in reroute.candidates.enumerated() {
                let corner = position(ChipNode(field.x, field.y, 0))
                made.fields.append(Field(offset: made.steps.count, rect: SIMD4(corner.x, corner.y, Float(field.width), Float(field.height)),
                                         reach: Float(field.reach), length: lengths[i * 3 + j] ?? 1))
                made.steps += field.distance
            }
        }
        return made
    }

    private static func clock(_ layout: ChipLayout, _ wires: inout [[Wire]], _ vias: inout [[Via]]) {
        let widths: [Float] = [0.66, 0.56, 0.48, 0.38, 0.32], leaf = ChipLayout.clockSpans.count
        for segment in layout.clock {
            let layer = segment.level % 2 == 0 ? ChipLayout.clockHorizontal : ChipLayout.clockVertical
            wires[layer].append(Wire(ends: SIMD4(segment.from.x, segment.from.y, segment.to.x, segment.to.y),
                                     shape: SIMD4(Float(layer), widths[segment.level], segment.start, segment.start + segment.length), info: SIMD4(1, 0, 0, 0)))
        }
        // 時脈來源：PLL 輸出走垂直層接到根節點。
        let top = ChipLayout.clockVertical, height = Float(top)
        wires[top].append(Wire(ends: SIMD4(0, -15, 0, 0), shape: SIMD4(height, 0.40, 0, 0), info: SIMD4(1, 0, 0, 0)))
        pillar(&vias, at: SIMD2(0, -15), low: -1, high: top, floor: floor(layout, SIMD2(0, -15)), info: SIMD4(0.24, 0, 0, 1))
        for tap in layout.taps {
            let half: Float = tap.level == 0 ? 1.25 : tap.level == leaf ? 0.62 : 0.86 - 0.06 * Float(tap.level)
            // 葉節點停在水平層；其他分支點要接到兩層，墊片畫在上面那一層。
            let layer = tap.level == leaf ? ChipLayout.clockHorizontal : top
            pillar(&vias, at: tap.at, low: -1, high: layer, floor: floor(layout, tap.at), info: SIMD4(tap.level == leaf ? 0.20 : 0.28, tap.distance, 0, 1))
            wires[layer].append(Wire(ends: SIMD4(tap.at.x - half, tap.at.y, tap.at.x + half, tap.at.y),
                                     shape: SIMD4(Float(layer), half, tap.distance, tap.distance), info: SIMD4(4, 0, 0, 0)))
        }
    }

    /// 穿過好幾層的 via 堆疊拆成一層一段，跟著該層一起畫，前面的金屬線才會正確蓋住它。
    private static func pillar(_ vias: inout [[Via]], at point: SIMD2<Float>, low: Int, high: Int, floor: Float, info: SIMD4<Float>) {
        var layer = low + 1
        while layer <= high {
            let base = layer > 0 ? Float(layer - 1) : floor
            vias[layer].append(Via(at: SIMD4(point.x, point.y, base, Float(layer)), info: info))
            layer += 1
        }
    }

    /// 接腳站在哪裡：所在那一棟的屋頂，或矽面。
    private static func floor(_ layout: ChipLayout, _ p: SIMD2<Float>) -> Float {
        let i = layout.buildings.firstIndex { p.x >= $0.rect.x && p.x <= $0.rect.z && p.y >= $0.rect.y && p.y <= $0.rect.w }
        return i.map { firstRoof + Float($0) } ?? ground
    }

    /// 整條路徑的弧長；換一次層算一格。
    private static func length(of route: ChipRoute) -> Float {
        zip(route.path, route.path.dropFirst()).reduce(0) { $0 + ($1.0.layer == $1.1.layer ? simd_distance(position($1.0), position($1.1)) : 1) }
    }

    private static func position(_ node: ChipNode) -> SIMD2<Float> {
        SIMD2(Float(node.x - ChipLayout.halfWidth), Float(node.y - ChipLayout.halfDepth))
    }

    // MARK: 矽面貼圖

    private static func tiles(_ layout: ChipLayout) -> [Block] {
        let w = Float(ChipLayout.halfWidth), d = Float(ChipLayout.halfDepth)
        var made = [Block(rect: SIMD4(-w, -d, w, d), info: .zero)]
        for cell in layout.cells {
            // 相鄰兩列上下翻轉，共用同一條電源軌。
            let flipped = (cell.row / 2) % 2 != 0
            made.append(Block(rect: SIMD4(cell.x0, Float(cell.row), cell.x1, Float(cell.row + 2)),
                              info: SIMD4(cell.isFiller ? 2 : 1, cell.seed, flipped ? 1 : 0, cell.isFlop ? 1 : 0)))
        }
        for macro in layout.macros { made.append(Block(rect: rect(macro), info: SIMD4(Float(macro.kind.rawValue), Float(macro.x0 + 80) / 160, 0, 0))) }
        return made
    }

    /// 用 4× MSAA 畫一次再產生 mipmap；約 9 MB。
    private static func bake(_ context: GPUContext, tiles: any MTLBuffer, count: Int) -> (any MTLTexture)? {
        let width = 2048, height = 846
        guard let texture = context.texture(width: width, height: height, format: .rgba8Unorm, mipmapped: true, label: "chip die"),
              let msaa = context.texture(width: width, height: height, format: .rgba8Unorm, samples: 4, label: "chip die msaa"),
              let pipeline = context.renderPipeline(ChipShaders.source, vertex: "chip_tile_vertex", fragment: "chip_tile_fragment", format: .rgba8Unorm, samples: 4),
              let commands = context.queue.makeCommandBuffer() else { return nil }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = msaa
        descriptor.colorAttachments[0].resolveTexture = texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        encoder.label = "chip die"
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(tiles, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        return texture
    }
}
