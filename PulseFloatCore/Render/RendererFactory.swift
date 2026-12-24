/// 依主題建立獨立 renderer；工廠無共享狀態，可於任意執行緒呼叫。
public enum RendererFactory {
    /// 建立沒有前一主題殘影的繪圖器；回傳實例必須序列使用。
    public static func make(theme: ThemeID) -> any SpectrumRenderer {
        switch theme {
        case .bars: BarsRenderer()
        case .radial: RadialRenderer()
        case .neon: NeonRenderer()
        case .led: LedRenderer()
        case .orbit: OrbitRenderer()
        case .hud: HUDRenderer()
        case .constellation: ConstellationRenderer()
        case .mobius: MobiusRenderer(analysis: false)
        case .analysis: MobiusRenderer(analysis: true)
        // 只有 Metal 版的主題：沒有 Metal 裝置時的 Core Graphics 備援。
        case .fluid: NeonRenderer()
        case .liquid: BarsRenderer()
        case .cover: RadialRenderer()
        case .city: LedRenderer()
        case .prism: NeonRenderer()
        case .chip, .board: HUDRenderer()
        case .ink: OrbitRenderer()
        case .ferro: BarsRenderer()
        case .cymatics: ConstellationRenderer()
        case .vinyl: RadialRenderer()
        case .tunnel: OrbitRenderer()
        case .scope: HUDRenderer()
        case .storm, .snow, .jellyfish: ConstellationRenderer()
        case .rain, .koi: LedRenderer()
        case .rose: RadialRenderer()
        case .outrun, .ukiyo: OrbitRenderer()
        case .concert: LedRenderer()
        case .phoenix, .blossom: ConstellationRenderer()
        case .fountain, .piano, .roll: BarsRenderer()
        case .watch: HUDRenderer()
        case .train, .popup, .pixel, .lantern: BarsRenderer()
        case .rocket, .coaster: OrbitRenderer()
        case .dragon, .whale: ConstellationRenderer()
        // 立體主題的 Core Graphics 備援（沒有 Metal 裝置、或 2D 縮圖時）；正式畫面由 PulseFloatScene 繪製。
        case .blackHole: RadialRenderer()
        case .particleSphere: ConstellationRenderer()
        case .terrain: HUDRenderer()
        }
    }
}
