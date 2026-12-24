import PulseFloatCore

/// GPU 主題的外觀設定；設定改變時宿主才會呼叫 `GPUTheme.apply(_:)`。
public struct SceneSettings: Equatable, Sendable {
    /// 雕塑色彩風格（材質與主色）。
    public var style: SculptureStyle
    /// 三色配色（風格為 `.palette` 或需要第二組顏色時使用）。
    public var palette: PaletteID
    /// 精簡（填滿浮動條）或雕塑（台座、陰影、環繞鏡頭）。
    public var presentation: ScenePresentation
    /// 畫質：粒子數、網格密度、反鋸齒與後製。
    public var quality: RenderQuality
    /// 視窗寬高比（浮動條固定約 2.6）。
    public var aspect: Double
    /// 音訊地形：線框或半透明曲面（其他主題忽略）。
    public var terrainSurface: TerrainSurface
    /// 跳動力度 0...2：大鼓與爆點讓畫面跳多大，1 是標準。
    public var force: Double
    /// 直條：上下鏡像。
    public var mirror: Bool
    /// 直條：倒影。
    public var reflection: Bool
    /// 柱間距佔 pitch 的比例 0.05...0.6。
    public var barGap: Double
    /// 琴譜：左上角寫出和弦名稱。
    public var chords: Bool

    public init(style: SculptureStyle = .porcelain, palette: PaletteID = .aurora,
                presentation: ScenePresentation = .compact, quality: RenderQuality = .medium, aspect: Double = 2.6,
                terrainSurface: TerrainSurface = .wireframe, force: Double = 1,
                mirror: Bool = false, reflection: Bool = true, barGap: Double = 0.28, chords: Bool = true) {
        self.style = style
        self.palette = palette
        self.presentation = presentation
        self.quality = quality
        self.aspect = aspect.isFinite && aspect > 0.2 ? min(8, aspect) : 2.6
        self.terrainSurface = terrainSurface
        self.force = force.isFinite ? min(2, max(0, force)) : 1
        self.mirror = mirror
        self.reflection = reflection
        self.barGap = barGap.isFinite ? min(0.6, max(0.05, barGap)) : 0.28
        self.chords = chords
    }

    /// 特效幅度的倍率 1...2。力度小於 1 時是打擊本身變輕（`SceneRenderer` 統一處理），幅度不再另外縮小。
    public var amount: Float { Float(max(1, force)) }

    public init(look: VisualizerConfig.Look, aspect: Double) {
        self.init(style: look.sculptureStyle, palette: look.palette, presentation: look.presentation,
                  quality: look.quality, aspect: aspect, terrainSurface: look.terrainSurface,
                  force: look.force, mirror: look.mirror, reflection: look.reflection, barGap: look.barGap, chords: look.chords)
    }
}
