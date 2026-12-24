import Metal

/// 立體書的 pipeline、深度狀態與烘焙好的圖集；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class PopupPipelines {
    static let depthFormat = MTLPixelFormat.depth32Float
    static let samples = 4

    let card, contact, book, desk, sheet, cardShadow, sheetShadow: any MTLRenderPipelineState
    let nearest, readOnly, ignore: any MTLDepthStencilState
    let atlas, fibre: any MTLTexture
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext
    private var isBaked = false

    private static var cache: [ObjectIdentifier: PopupPipelines] = [:]

    static func shared(_ context: GPUContext) -> PopupPipelines? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = PopupPipelines(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        func scene(_ vertex: String, _ fragment: String, blend: GPUContext.Blend = .none) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(PopupShaders.source, vertex: vertex, fragment: fragment, blend: blend, samples: Self.samples, depth: Self.depthFormat)
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        guard let card = scene("popup_card_vertex", "popup_card_fragment"),
              let contact = scene("popup_contact_vertex", "popup_contact_fragment", blend: .premultiplied),
              let book = scene("popup_book_vertex", "popup_book_fragment"),
              let desk = scene("popup_desk_vertex", "popup_desk_fragment", blend: .premultiplied),
              let sheet = scene("popup_sheet_vertex", "popup_sheet_fragment"),
              let cardShadow = context.renderPipeline(PopupShaders.source, vertex: "popup_card_shadow_vertex", fragment: "popup_card_shadow_fragment",
                                                      format: .invalid, depth: Self.depthFormat),
              let sheetShadow = context.renderPipeline(PopupShaders.source, vertex: "popup_sheet_shadow_vertex", fragment: nil, depth: Self.depthFormat),
              let nearest = state(.less, write: true), let readOnly = state(.lessEqual, write: false), let ignore = state(.always, write: false),
              let atlas = context.texture(width: PopupAtlas.width, height: PopupAtlas.height, format: .rgba8Unorm, mipmapped: true, label: "popup atlas"),
              let fibre = context.texture(width: 512, height: 512, format: .rgba8Unorm, mipmapped: true, label: "popup fibre")
        else { return nil }
        self.context = context
        self.card = card
        self.contact = contact
        self.book = book
        self.desk = desk
        self.sheet = sheet
        self.cardShadow = cardShadow
        self.sheetShadow = sheetShadow
        self.nearest = nearest
        self.readOnly = readOnly
        self.ignore = ignore
        self.atlas = atlas
        self.fibre = fibre
    }

    /// 第一次畫的時候把圖稿烘成圖集；之後什麼都不做。
    func bake(_ pass: GPUPass) {
        guard !isBaked else { return }
        isBaked = true
        let art = PopupAtlas.shared
        func buffer<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in raw.baseAddress.flatMap { context.device.makeBuffer(bytes: $0, length: raw.count) } }
        }
        if let pipeline = context.renderPipeline(PopupShaders.source, vertex: "popup_bake_vertex", fragment: "popup_bake_fragment", format: .rgba8Unorm),
           let cells = buffer(art.cells), let strokes = buffer(art.strokes), let points = buffer(art.points) {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = atlas
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            // 空白處是「離紙很遠」。
            descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
            if let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
                encoder.label = "popup atlas"
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(cells, offset: 0, index: 0)
                encoder.setFragmentBuffer(strokes, offset: 0, index: 0)
                encoder.setFragmentBuffer(points, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: art.cells.count)
                encoder.endEncoding()
            }
        }
        pass.fullscreen(context.renderPipeline(PopupShaders.source, fragment: "popup_fibre_fragment", format: .rgba8Unorm), to: fibre, label: "popup fibre") { _ in }
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: atlas)
            blit.generateMipmaps(for: fibre)
            blit.endEncoding()
        }
    }
}
