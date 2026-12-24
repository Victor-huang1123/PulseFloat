import CoreGraphics
import Metal
import PulseFloatCore

/// 直接用 Metal 繪製的主題（2D 向量主題、流體、液態金屬、封面粒子）。全部在主執行緒使用。
///
/// 規則（所有主題共同遵守，`SceneRendererTests` 會檢查）：
/// - 動畫只能由 `frame` 與 `dt` 推動；流動、旋轉用音訊時鐘（`BeatField.time`／`GPUAudio.clock.x`），不能用牆上時間或系統亂數。
/// - 靜音後內部狀態要在 3 秒內收斂；`isAtRest == true` 之後不論呼叫幾次 `update`／`encode`，輸出都逐像素相同，
///   而且仍留有安靜但完整的畫面（不是全空）。
/// - `update` 只改 CPU 狀態。需要 GPU 模擬時在 `update` 累積步數、在 `encode` 執行（一次最多補 4 步）：
///   測試與縮圖會連續呼叫 `update` 很多次而不呼叫 `encode`。
/// - 輸出是 premultiplied alpha、背景透明，疊在使用者的桌布上。純加法光（alpha 0）在淺色桌布上會消失，
///   主體必須有 alpha，光暈也要帶一點 alpha（`GlowPass` 的 haze）；深色與淺色桌布都要清楚。
/// - 每幀 CPU（update + encode）目標 < 1 ms；GPU 在 1040×400、高畫質 < 3 ms。初始化後不要每幀建立貼圖、pipeline 或大陣列。
/// - 輸入可能是空陣列、NaN 或無限值，尺寸可能小到 8×4：不能當機，也不能讓 NaN 留在狀態裡（用 `BeatField` 清理過的值）。
@MainActor
public protocol GPUTheme: AnyObject {
    /// 套用設定；設定改變時呼叫，第一次 `update` 之前一定會先呼叫一次。
    func apply(_ settings: SceneSettings)
    /// 前進一幀（dt 秒，0...0.05）。
    func update(frame: SpectrumFrame, dt: Double)
    /// 上一次 `update` 之後畫面已完全靜止（宿主可以停止重繪）。
    var isAtRest: Bool { get }
    /// 把目前狀態畫進 `pass.target`；目標內容未定義，主題要自己清成透明。
    func encode(_ pass: GPUPass)
    /// 正在播放的封面或 App 圖示（nil 表示沒有）；不使用的主題忽略。
    func setArtwork(_ artwork: CenterArtwork?)
    /// 換歌時主題有自己的動畫（封面粒子重組、換唱片）；false 時由 `SceneRenderer` 疊上共用的玻璃波（`SongWavePass`）。
    var ownsSongChange: Bool { get }
    /// 今天是不是節日（nil 是平常的日子）；每次 `update` 之前呼叫，倒數的秒數每次都不同。主題不能自己讀時鐘。
    /// calm 是「減少動態效果」：只留安靜的裝飾。預設不做事，平常的日子畫面必須和沒有節日時逐像素相同。
    func setOccasion(_ occasion: Occasion?, calm: Bool)
    /// 滑鼠碰到畫面時的狀態，在 `update` 之前呼叫；預設不做事。沒有人碰的時候完全不會呼叫，放開之後一定會收到一次 `isIdle` 的狀態。
    /// 這裡只記下來，反應在 `update` 推進；反應還沒平復時 `isAtRest` 要是 false。寫法見 docs/design/gpu/README.md「碰得到的動畫」。
    func setPointer(_ pointer: PointerField)
    /// 使用者在雕塑模式轉動或拉近鏡頭（度、距離的倍率）；立體主題交給 `OrbitCamera.adjust`，其他主題不做事。
    func setUserCamera(yaw: Float, pitch: Float, zoom: Float)
}

extension GPUTheme {
    public func setArtwork(_ artwork: CenterArtwork?) {}
    public var ownsSongChange: Bool { false }
    public func setOccasion(_ occasion: Occasion?, calm: Bool) {}
    public func setPointer(_ pointer: PointerField) {}
    public func setUserCamera(yaw: Float, pitch: Float, zoom: Float) {}
}

/// 依主題建立 Metal 主題；不是 Metal 主題時回傳 nil。
@MainActor
public enum GPUThemeFactory {
    public static func make(_ theme: ThemeID, context: GPUContext) -> (any GPUTheme)? {
        switch theme {
        case .bars: BarsTheme(context: context)
        case .radial: RadialTheme(context: context)
        case .neon: NeonTheme(context: context)
        case .led: LedTheme(context: context)
        case .orbit: OrbitTheme(context: context)
        case .hud: HUDTheme(context: context)
        case .constellation: ConstellationTheme(context: context)
        case .mobius: MobiusTheme(context: context)
        case .fluid: FluidTheme(context: context)
        case .liquid: LiquidTheme(context: context)
        case .cover: CoverTheme(context: context)
        case .city: CityTheme(context: context)
        case .prism: PrismTheme(context: context)
        case .chip: ChipTheme(context: context)
        case .board: BoardTheme(context: context)
        case .ink: InkTheme(context: context)
        case .ferro: FerroTheme(context: context)
        case .cymatics: CymaticsTheme(context: context)
        case .vinyl: VinylTheme(context: context)
        case .tunnel: TunnelTheme(context: context)
        case .scope: ScopeTheme(context: context)
        case .storm: StormTheme(context: context)
        case .rain: RainTheme(context: context)
        case .snow: SnowTheme(context: context)
        case .koi: KoiTheme(context: context)
        case .jellyfish: JellyfishTheme(context: context)
        case .rose: RoseTheme(context: context)
        case .outrun: OutrunTheme(context: context)
        case .concert: ConcertTheme(context: context)
        case .phoenix: PhoenixTheme(context: context)
        case .blossom: BlossomTheme(context: context)
        case .ukiyo: UkiyoTheme(context: context)
        case .fountain: FountainTheme(context: context)
        case .piano: PianoTheme(context: context)
        case .roll: RollTheme(context: context)
        case .watch: WatchTheme(context: context)
        case .train: TrainTheme(context: context)
        case .rocket: RocketTheme(context: context)
        case .dragon: DragonTheme(context: context)
        case .whale: WhaleTheme(context: context)
        case .lantern: LanternTheme(context: context)
        case .popup: PopupTheme(context: context)
        case .pixel: PixelTheme(context: context)
        case .coaster: CoasterTheme(context: context)
        case .blackHole: BlackHoleTheme(context: context)
        case .terrain: TerrainTheme(context: context)
        case .particleSphere: ParticleSphereTheme(context: context)
        case .analysis: nil
        }
    }

    /// 所有 Metal 主題與共用工具的 shader，給 `GPUContext.prewarm` 用。
    public static var shaders: [GPUShader] {
        [Canvas2D.source, GlowPass.source, TransitionShaders.source, SongWaveShaders.source, BarsShaders.source, RadialTheme.source, NeonTheme.source, LedShaders.source,
         SpaceStage.source, OrbitShaders.source, ConstellationShaders.source, HUDShaders.source, MobiusShaders.source,
         FluidShaders.source, LiquidShader.source, CoverShaders.source, CityShaders.source, PrismShaders.source, ChipShaders.source, BoardShaders.source,
         InkShaders.source, FerroShaders.source, CymaticsShaders.source, VinylShaders.source, TunnelShaders.source,
         ScopeShaders.source, StormShaders.source, RainShaders.source, SnowShaders.source, KoiShaders.source, JellyfishShaders.source, RoseShaders.source,
         OutrunShaders.source, ConcertShaders.source, PhoenixShaders.source, BlossomShaders.source, UkiyoShaders.source, FountainShaders.source, PianoShaders.source, RollShaders.source, WatchShaders.source,
         TrainShaders.source, RocketShaders.source, DragonShaders.source, WhaleShaders.source, LanternShaders.source, PopupShaders.source, PixelShaders.source, CoasterShaders.source,
         BlackHoleShaders.source, TerrainShaders.source, ParticleSphereShaders.source]
    }
}

extension ThemeID {
    /// 由 `SceneRenderer` 在 GPU 上繪製。
    public var rendersOnGPU: Bool { self != .analysis }
}
