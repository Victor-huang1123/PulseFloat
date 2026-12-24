import Metal
import PulseFloatCore
import simd

/// 畫質與呈現方式決定的解析度。
struct TerrainLayout: Equatable {
    /// 頻率方向的格數、每秒幾列、兩條稜線隔幾列。
    var columns = 96
    var rate = 32.0
    var lineStep = 2
    /// 高度貼圖、網格、一條稜線的節數、碎形層數、反鋸齒。
    var field = SIMD2<Float>(512, 300)
    var mesh = SIMD2<Float>(224, 190)
    var ridge: Float = 257
    var octaves: Float = 5
    var samples = 4
    var block = false

    /// 大地每秒往後退多少（世界單位）；音樂的大地延伸多深（九秒）。
    static let speed: Float = 2.4
    static let reach: Float = 21.6
    static let blockDepth: Float = 4.6
    static let blockWidth: Float = 5.6
    static let sculpturePose = CameraPose(target: SIMD3(0, 0.0, -2.3), distance: 8.9, elevation: 21, azimuth: -13, fov: 26)

    var rows: Int { Int(rate * Double(Self.reach / Self.speed)) + 8 }

    init(_ settings: SceneSettings) {
        block = settings.presentation == .sculpture
        // 每單位深度的列數乘 0.9 必須是 4608 的因數（見 `TerrainHistory.wrap`），所以每秒只能是 16、24、32 列。
        switch settings.quality {
        case .low: (columns, rate, lineStep, field, mesh, ridge, octaves, samples) = (64, 16, 1, SIMD2(256, 160), SIMD2(128, 100), 97, 3, 1)
        case .medium: (columns, rate, field, mesh, ridge, octaves) = (80, 24, SIMD2(384, 224), SIMD2(176, 144), 177, 4)
        case .high: break
        }
    }
}

/// 與 MSL 的 `Land` 逐位元相同；欄位說明見 `TerrainShaders`。
struct TerrainLand: BitwiseCopyable {
    var clip: simd_float4x4
    var eye, right, up, front: SIMD4<Float>
    var fan = SIMD4<Float>.zero, place = SIMD4<Float>.zero, flow = SIMD4<Float>.zero, grid = SIMD4<Float>.zero
    var shape = SIMD4<Float>.zero, mood = SIMD4<Float>.zero, film = SIMD4<Float>.zero, touch = SIMD4<Float>.zero, gates = SIMD4<Float>.zero
    var ring0 = SIMD4<Float>.zero, ring1 = SIMD4<Float>.zero, ring2 = SIMD4<Float>.zero
    var sun = SIMD4<Float>.zero, sky = SIMD4<Float>.zero, canvas = SIMD4<Float>.zero, detail = SIMD4<Float>.zero
    var ground, summit, low, middle, high, hot, pulse, mist, skyLow, skyMiddle, skyHigh, moon: SIMD4<Float>

    init(lens: TerrainLens, tones: TerrainTones) {
        (clip, eye, right, up, front) = (lens.clip, lens.eye, lens.right, lens.up, lens.front)
        (ground, summit, low, middle, high, hot) = (tones.ground, tones.summit, tones.low, tones.middle, tones.high, tones.hot)
        (pulse, mist, skyLow, skyMiddle, skyHigh, moon) = (tones.pulse, tones.mist, tones.skyLow, tones.skyMiddle, tones.skyHigh, tones.moon)
    }
}

/// 三種深度狀態：地面寫入深度、稜線與火花只比較、天空不管深度。
@MainActor
struct TerrainDepthStates {
    let nearest, visible, ignore: any MTLDepthStencilState

    init?(_ context: GPUContext) {
        func make(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        guard let nearest = make(.less, write: true), let visible = make(.lessEqual, write: false), let ignore = make(.always, write: false) else { return nil }
        (self.nearest, self.visible, self.ignore) = (nearest, visible, ignore)
    }
}

/// 中間貼圖：高度、畫面（HDR）、多重取樣與深度、半解析度的光暈來源。只在尺寸或畫質改變時重建。
@MainActor
final class TerrainTargets {
    static let depthFormat = MTLPixelFormat.depth32Float
    private(set) var field, scene, bright: (any MTLTexture)?
    private(set) var samples = 1
    private var color, depth: (any MTLTexture)?
    private let context: GPUContext
    private var key = SIMD4<Int>.zero

    init(context: GPUContext) { self.context = context }

    func prepare(_ pass: GPUPass, samples: Int, field size: SIMD2<Float>) -> Bool {
        let wanted = SIMD4(pass.width, pass.height, samples, Int(size.x))
        if key != wanted {
            if key.w != wanted.w || field == nil {
                field = context.texture(width: Int(size.x), height: Int(size.y), label: "terrain field")
            }
            scene = context.texture(width: pass.width, height: pass.height, label: "terrain scene")
            color = samples > 1 ? context.texture(width: pass.width, height: pass.height, samples: samples, label: "terrain color") : nil
            depth = context.texture(width: pass.width, height: pass.height, format: Self.depthFormat, usage: .renderTarget, samples: samples, label: "terrain depth")
            bright = context.texture(width: (pass.width + 1) / 2, height: (pass.height + 1) / 2, label: "terrain bright")
            self.samples = samples
            key = wanted
        }
        return field != nil && scene != nil && bright != nil && depth != nil && (samples == 1 || color != nil)
    }

    func sceneEncoder(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = color ?? scene
        descriptor.colorAttachments[0].resolveTexture = color == nil ? nil : scene
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = color == nil ? .store : .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        encoder?.label = "terrain"
        return encoder
    }
}
