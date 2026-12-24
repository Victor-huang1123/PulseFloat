import Foundation
import Metal
import PulseFloatCore

/// 一份 MSL 原始碼。宣告成 `static let` 重複使用：快取以物件本身為鍵，每幀查詢 pipeline 不必雜湊整份原始碼。
public final class GPUShader: Sendable {
    public let source: String

    public init(_ source: String) { self.source = source }
}

/// 所有 Metal 主題共用的裝置、佇列、shader 與 pipeline 快取。只在主執行緒使用。
///
/// Shader 以 MSL 字串在執行時編譯（這個專案不依賴離線的 Metal toolchain）；每份來源會自動接在
/// `GPUShaders.common` 後面，同一份來源只編譯一次，所以縮圖產生過之後切換主題不會再卡。
@MainActor
public final class GPUContext {
    /// 預設裝置的共用實例；沒有 Metal 裝置時為 nil。
    public static let shared: GPUContext? = MTLCreateSystemDefaultDevice().flatMap { GPUContext(device: $0) }

    public let device: any MTLDevice
    public let queue: any MTLCommandQueue
    /// 最近一次 shader／pipeline 建立失敗的訊息（測試與截圖工具會檢查，正常應為 nil）。
    public private(set) var lastError: String?

    /// 連同 shader 一起保留，物件識別碼才不會被別的 shader 重複使用。library 為 nil 表示編譯失敗過：同一份原始碼不會自己變好，不必每幀再試。
    private var libraries: [ObjectIdentifier: (shader: GPUShader, library: (any MTLLibrary)?)] = [:]
    private var renderPipelines: [RenderKey: any MTLRenderPipelineState] = [:]
    private var computePipelines: [ComputeKey: any MTLComputePipelineState] = [:]

    public init?(device: any MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        queue.label = "PulseFloat GPU"
    }

    /// 顏色混合方式。
    public enum Blend: Hashable, Sendable {
        /// 直接覆寫。
        case none
        /// premultiplied over：out = src + dst × (1 − src.a)。alpha 0、RGB > 0 就是加法光。
        case premultiplied
        /// 純加法（光暈鏈、粒子累加）。
        case additive
        /// 只用來源的 alpha 當遮罩：out = dst × src.a（把畫好的內容在邊緣淡掉）。
        case mask
        /// 每個通道各自取最大值：同一筆重疊的地方不會越疊越亮（筆觸、距離場）。
        case maximum

        fileprivate var factors: (source: MTLBlendFactor, destination: MTLBlendFactor) {
            switch self {
            case .none: (.one, .zero)
            case .premultiplied: (.one, .oneMinusSourceAlpha)
            case .additive: (.one, .one)
            case .mask: (.zero, .sourceAlpha)
            case .maximum: (.one, .one)
            }
        }
    }

    /// 一個繪圖 pipeline 的描述，不含 shader 來源：fragment 名稱在所有來源之間不重複，`PipelineCatalog` 用名稱就能找到。
    struct RenderVariant: Hashable, Sendable {
        let vertex: String
        /// 空字串表示只寫深度（沒有 fragment 與顏色目標）。
        let fragment: String
        let format: MTLPixelFormat
        let extraFormats: [MTLPixelFormat]
        let blend: Blend
        let samples: Int
        /// 深度緩衝的格式；`.invalid` 表示不用深度。
        let depth: MTLPixelFormat
        /// 用來找出它屬於哪一份 shader 的函式名稱。
        var signature: String { fragment.isEmpty ? vertex : fragment }
    }

    private struct RenderKey: Hashable {
        let shader: ObjectIdentifier
        let variant: RenderVariant
    }

    private struct ComputeKey: Hashable {
        let shader: ObjectIdentifier
        let name: String
    }

    /// 到目前為止真的建立過的 pipeline（產生與檢查 `PipelineCatalog` 用）。
    var renderVariants: Set<RenderVariant> { Set(renderPipelines.keys.map(\.variant)) }
    var computeNames: Set<String> { Set(computePipelines.keys.map(\.name)) }
    func isCompiled(_ shader: GPUShader) -> Bool { libraries[ObjectIdentifier(shader)]?.library != nil }

    /// 編譯（或取回）一份 MSL；`GPUShaders.common` 會自動接在前面。
    public func library(_ shader: GPUShader) -> (any MTLLibrary)? {
        if let hit = libraries[ObjectIdentifier(shader)] { return hit.library }
        do {
            let made = try device.makeLibrary(source: Self.completeSource(shader), options: Self.compileOptions())
            libraries[ObjectIdentifier(shader)] = (shader, made)
            return made
        } catch {
            libraries[ObjectIdentifier(shader)] = (shader, nil)
            report("shader 編譯失敗：\(error.localizedDescription)")
            return nil
        }
    }

    /// 同時在背景編譯的 shader 數；不設上限時會和主執行緒搶資源，更新後第一次啟動量到 26 ms 的停頓（兩個時 3...7 ms）。
    private static let prewarmWidth = 2
    private var prewarming: Task<Void, Never>?

    /// 在背景先編譯 shader 與 `PipelineCatalog` 列出的 pipeline，之後第一次切換主題或產生縮圖時，主執行緒不必等編譯器。
    /// 編譯失敗在這裡不回報：真的要用時會再編譯一次並記錄錯誤（只有那一次）。
    public func prewarm(_ shaders: [GPUShader]) {
        prewarming = Task(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for (index, shader) in shaders.enumerated() {
                    if index >= Self.prewarmWidth { await group.next() }
                    group.addTask { await self.prewarm(shader) }
                }
            }
        }
    }

    /// 等最近一次 `prewarm` 全部完成；沒有呼叫過時立刻返回。
    public func prewarmFinished() async { await prewarming?.value }

    private func prewarm(_ shader: GPUShader) async {
        let id = ObjectIdentifier(shader)
        if libraries[id] == nil, let made = await Self.compile(shader, device: device), libraries[id] == nil {
            // 等待期間主執行緒可能已經自己編譯過；pipeline 都從同一份 library 建立，不要換掉。
            libraries[id] = (shader, made)
        }
        guard let library = libraries[id]?.library else { return }
        let names = Set(library.functionNames)
        for variant in PipelineCatalog.render where names.contains(variant.signature)
            && renderPipelines[RenderKey(shader: id, variant: variant)] == nil {
            await Self.compile(variant, from: library)
        }
        for name in PipelineCatalog.compute where names.contains(name) && computePipelines[ComputeKey(shader: id, name: name)] == nil {
            await Self.compile(name, from: library)
        }
    }

    private nonisolated static func compile(_ shader: GPUShader, device: any MTLDevice) async -> (any MTLLibrary)? {
        try? await device.makeLibrary(source: completeSource(shader), options: compileOptions())
    }

    /// 結果直接丟掉：目的是填滿 Metal 的磁碟快取，之後在主執行緒重建一個主題的 pipeline 只要幾毫秒，不必留著上百個。
    private nonisolated static func compile(_ variant: RenderVariant, from library: any MTLLibrary) async {
        guard let descriptor = descriptor(variant, from: library) else { return }
        _ = try? await library.device.makeRenderPipelineState(descriptor: descriptor)
    }

    private nonisolated static func compile(_ name: String, from library: any MTLLibrary) async {
        guard let function = library.makeFunction(name: name) else { return }
        _ = try? await library.device.makeComputePipelineState(function: function)
    }

    /// 函式不存在時回傳 nil。
    private nonisolated static func descriptor(_ variant: RenderVariant, from library: any MTLLibrary) -> MTLRenderPipelineDescriptor? {
        guard let vertexFunction = library.makeFunction(name: variant.vertex) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "\(variant.vertex)+\(variant.fragment)"
        descriptor.vertexFunction = vertexFunction
        descriptor.rasterSampleCount = variant.samples
        descriptor.depthAttachmentPixelFormat = variant.depth
        if variant.fragment.isEmpty { return descriptor }
        guard let fragmentFunction = library.makeFunction(name: variant.fragment) else { return nil }
        descriptor.fragmentFunction = fragmentFunction
        for (index, format) in ([variant.format] + variant.extraFormats).enumerated() {
            guard let attachment = descriptor.colorAttachments[index] else { break }
            attachment.pixelFormat = format
            if variant.blend != .none {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = variant.blend.factors.source
                attachment.sourceAlphaBlendFactor = variant.blend.factors.source
                attachment.destinationRGBBlendFactor = variant.blend.factors.destination
                attachment.destinationAlphaBlendFactor = variant.blend.factors.destination
                if variant.blend == .maximum { (attachment.rgbBlendOperation, attachment.alphaBlendOperation) = (.max, .max) }
            }
        }
        return descriptor
    }

    private nonisolated static func completeSource(_ shader: GPUShader) -> String { GPUShaders.common + "\n" + shader.source }

    private nonisolated static func compileOptions() -> MTLCompileOptions {
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        options.mathMode = .fast
        return options
    }

    /// 繪圖 pipeline；參數相同時取回快取。vertex 用 "fullscreen_vertex" 即為全畫面三角形；fragment 為 nil 時只寫深度（陰影貼圖）。
    /// 失敗回傳 nil 並記錄 `lastError`（呼叫端略過那一層，不當機）。
    public func renderPipeline(_ shader: GPUShader, vertex: String = "fullscreen_vertex", fragment: String?,
                               format: MTLPixelFormat = .bgra8Unorm, extraFormats: [MTLPixelFormat] = [],
                               blend: Blend = .none, samples: Int = 1, depth: MTLPixelFormat = .invalid) -> (any MTLRenderPipelineState)? {
        let variant = RenderVariant(vertex: vertex, fragment: fragment ?? "", format: fragment == nil ? .invalid : format,
                                    extraFormats: extraFormats, blend: blend, samples: samples, depth: depth)
        let key = RenderKey(shader: ObjectIdentifier(shader), variant: variant)
        if let hit = renderPipelines[key] { return hit }
        guard let library = library(shader) else { return nil }
        guard let descriptor = Self.descriptor(key.variant, from: library) else {
            report("找不到 shader 函式：\(vertex) / \(variant.fragment)")
            return nil
        }
        do {
            let made = try device.makeRenderPipelineState(descriptor: descriptor)
            renderPipelines[key] = made
            return made
        } catch {
            report("pipeline 建立失敗（\(vertex)+\(variant.fragment)）：\(error.localizedDescription)")
            return nil
        }
    }

    /// 運算 pipeline；參數相同時取回快取。
    public func computePipeline(_ shader: GPUShader, _ name: String) -> (any MTLComputePipelineState)? {
        let key = ComputeKey(shader: ObjectIdentifier(shader), name: name)
        if let hit = computePipelines[key] { return hit }
        guard let library = library(shader) else { return nil }
        guard let function = library.makeFunction(name: name) else {
            report("找不到 shader 函式：\(name)")
            return nil
        }
        do {
            let made = try device.makeComputePipelineState(function: function)
            computePipelines[key] = made
            return made
        } catch {
            report("compute pipeline 建立失敗（\(name)）：\(error.localizedDescription)")
            return nil
        }
    }

    /// GPU 私有貼圖（預設可當繪圖目標與取樣來源）。width／height 會夾在 1...8192。
    public func texture(width: Int, height: Int, format: MTLPixelFormat = .rgba16Float,
                        usage: MTLTextureUsage = [.renderTarget, .shaderRead], mipmapped: Bool = false,
                        samples: Int = 1, label: String = "") -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: min(8192, max(1, width)), height: min(8192, max(1, height)), mipmapped: mipmapped)
        descriptor.usage = usage
        descriptor.storageMode = .private
        if samples > 1 {
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = samples
            descriptor.usage = .renderTarget
            // MSAA 的中間結果只在 tile memory 裡存在，不佔系統記憶體。
            if device.supportsFamily(.apple1) { descriptor.storageMode = .memoryless }
        }
        let made = device.makeTexture(descriptor: descriptor)
        made?.label = label
        return made
    }

    /// 由 CPU 寫入內容的貼圖（文字、封面）用的儲存模式；獨立顯卡的 Mac 不支援共用記憶體的貼圖。
    public var uploadStorageMode: MTLStorageMode { device.hasUnifiedMemory ? .shared : .managed }

    /// 記錄一個繪圖錯誤（主題自己建立 pipeline 或貼圖失敗時也用這個，測試與截圖工具才看得到）。
    public func report(_ message: String) {
        lastError = message
        FileHandle.standardError.write(Data(("PulseFloat GPU: " + message + "\n").utf8))
    }
}

/// CPU 每幀寫、GPU 讀的緩衝區環：連續四幀使用不同的 buffer，寫入時不會踩到 GPU 還在讀的那一份
/// （即時畫面最多三個 drawable 同時在飛）。容量不足時自動放大。
@MainActor
public final class GPURing {
    private let device: any MTLDevice
    private var buffers: [(any MTLBuffer)?] = [nil, nil, nil, nil]
    private var cursor = 0
    private let label: String

    public init(device: any MTLDevice, label: String = "") {
        self.device = device
        self.label = label
    }

    /// 複製 values 到下一個 buffer 並回傳；空陣列回傳 nil。T 必須是不含參考的單純值型別。
    public func upload<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
        guard !values.isEmpty else { return nil }
        cursor = (cursor + 1) % buffers.count
        let length = values.count * MemoryLayout<T>.stride
        if (buffers[cursor]?.length ?? 0) < length {
            let made = device.makeBuffer(length: max(4096, length + length / 2), options: .storageModeShared)
            made?.label = label
            buffers[cursor] = made
        }
        guard let buffer = buffers[cursor] else { return nil }
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress { buffer.contents().copyMemory(from: base, byteCount: length) }
        }
        return buffer
    }
}

/// 一次繪製的目標與工具。尺寸同時提供像素與 pt（y 向下、原點左上）。
@MainActor
public struct GPUPass {
    public let context: GPUContext
    public let commandBuffer: any MTLCommandBuffer
    /// 輸出貼圖（`.bgra8Unorm`、premultiplied alpha、sRGB 編碼值）；內容未定義，主題必須自己清成透明。
    public let target: any MTLTexture
    /// 像素尺寸。
    public let width: Int
    public let height: Int
    /// 每 pt 的像素數（Retina 為 2）。
    public let scale: Float

    /// pt 尺寸。
    public var size: SIMD2<Float> { SIMD2(Float(width), Float(height)) / scale }
    /// 選單縮圖等極小的畫面：略過細節（文字、細線、火花）。
    public var isThumbnail: Bool { size.y < 60 }

    public init(context: GPUContext, commandBuffer: any MTLCommandBuffer, target: any MTLTexture, scale: Float) {
        self.context = context
        self.commandBuffer = commandBuffer
        self.target = target
        width = target.width
        height = target.height
        self.scale = scale.isFinite && scale > 0 ? scale : 1
    }

    /// 開始畫到 texture（預設是輸出目標）。clear 為 true 時清成透明，否則保留原內容。
    public func encoder(to texture: (any MTLTexture)? = nil, clear: Bool = true, label: String = "") -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture ?? target
        descriptor.colorAttachments[0].loadAction = clear ? .clear : .load
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        encoder?.label = label
        return encoder
    }

    /// 以全畫面三角形跑一個 fragment shader。configure 用來綁 buffer／texture。
    public func fullscreen(_ pipeline: (any MTLRenderPipelineState)?, to texture: (any MTLTexture)? = nil, clear: Bool = true,
                           label: String = "", configure: (any MTLRenderCommandEncoder) -> Void) {
        guard let pipeline, let encoder = encoder(to: texture, clear: clear, label: label) else { return }
        encoder.setRenderPipelineState(pipeline)
        configure(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

extension MTLRenderCommandEncoder {
    /// 小型 uniform（< 4 KB）直接寫進指令，不必管理 buffer。
    public func setUniforms<T: BitwiseCopyable>(_ value: T, index: Int, vertex: Bool = true, fragment: Bool = true) {
        withUnsafeBytes(of: value) { raw in
            guard let base = raw.baseAddress else { return }
            if vertex { setVertexBytes(base, length: raw.count, index: index) }
            if fragment { setFragmentBytes(base, length: raw.count, index: index) }
        }
    }
}

extension MTLComputeCommandEncoder {
    /// 小型 uniform（< 4 KB）直接寫進指令。
    public func setUniforms<T: BitwiseCopyable>(_ value: T, index: Int) {
        withUnsafeBytes(of: value) { raw in
            if let base = raw.baseAddress { setBytes(base, length: raw.count, index: index) }
        }
    }
}
