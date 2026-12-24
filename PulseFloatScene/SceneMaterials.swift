import CoreGraphics
import PulseFloatCore
import simd

/// 一種雕塑色彩風格在 3D 場景裡的材質資料（由 `SculptureStyleColors` 推導，立體主題與無限 Möbius 共用）。
public struct SceneLook: Sendable {
    /// 主體顏色沿 0...1（低頻 → 高頻）的取樣。
    public let base: [RGB]
    /// 發光／強調色（起音、熱點）。
    public let accent: RGB
    /// 起音脈衝經過時混入的顏色。
    public let pulse: RGB
    /// 第二組光色：配色的三個點（給光暈、粒子、等高線用）。
    public let glow: [RGB]
    public let roughness: Double
    public let metalness: Double
    /// 這個風格偏亮（白瓷、櫻花）：在淺色桌布上需要較深的描邊或陰影。
    public let isLight: Bool

    /// 位置 t（0...1）的主體顏色。
    public func baseColor(at t: Double) -> RGB {
        let x = (t.isFinite ? min(1, max(0, t)) : 0.5) * Double(base.count - 1)
        let i = min(base.count - 2, Int(x))
        return SculptureStyleColors.mix(base[i], base[i + 1], x - Double(i))
    }

    /// 位置 t（0...1）的光色。
    public func glowColor(at t: Double) -> RGB {
        let x = (t.isFinite ? min(1, max(0, t)) : 0.5) * Double(glow.count - 1)
        let i = min(glow.count - 2, Int(x))
        return SculptureStyleColors.mix(glow[i], glow[i + 1], x - Double(i))
    }
}

/// 色彩轉換與材質資料。
public enum SceneMaterials {
    /// 由風格與配色推導 3D 材質資料。
    public static func look(style: SculptureStyle, palette: PaletteID) -> SceneLook {
        let colors = SculptureStyleColors.of(style)
        let paletteColors = Palette(palette)
        var base: [RGB] = []
        var i = 0
        while i < 5 { base.append(colors.baseColor(at: Double(i) / 4, palette: palette)); i += 1 }
        let glow: [RGB]
        switch colors.fill {
        case let .gradient(a, b, c), let .glow(_, a, b, c, _):
            glow = [a, b, c]
        case .solid, .palette:
            glow = [paletteColors.color(at: 0), paletteColors.color(at: 0.5), paletteColors.color(at: 1)]
        }
        let middle = colors.baseColor(at: 0.5, palette: palette)
        let luminance = 0.2126 * Double(middle.red) + 0.7152 * Double(middle.green) + 0.0722 * Double(middle.blue)
        return SceneLook(base: base, accent: colors.accent, pulse: colors.pulse, glow: glow,
                         roughness: colors.roughness, metalness: colors.metalness, isLight: luminance > 170)
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// shader uniform 用的線性 RGB（0...1）。
    public static func linear(_ c: RGB) -> SIMD3<Float> {
        func channel(_ v: Int) -> Float {
            let s = Float(min(255, max(0, v))) / 255
            return s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(c.red), channel(c.green), channel(c.blue))
    }
}
