import PulseFloatCore
import simd

/// 一種配色對應的紙與顏料。暖色與淡色系用米白宣紙配墨；冷色與深色系用瓷青紙（靛藍染紙）配泥金或泥銀。
struct InkPigments: Equatable {
    /// 瓷青紙：墨是亮的，疊上去是覆蓋；宣紙：墨是吸收光的，疊上去是相乘。
    let isIndigo: Bool
    let paper, ink, mist, disc, border: SIMD3<Float>
    /// 近、中、遠山的礦物顏料。
    let mineral: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)

    static func == (a: InkPigments, b: InkPigments) -> Bool { a.isIndigo == b.isIndigo && a.paper == b.paper && a.border == b.border && a.disc == b.disc }

    init(_ id: PaletteID) {
        let colors = Palette(id).simd
        switch id {
        case .aurora:
            self.init(indigo: SIMD3(0.075, 0.125, 0.225), ink: SIMD3(0.96, 0.83, 0.55), mist: SIMD3(0.36, 0.52, 0.60), disc: SIMD3(0.98, 0.90, 0.70),
                      border: SIMD3(0.10, 0.23, 0.29), mineral: (SIMD3(0.07, 0.50, 0.46), SIMD3(0.10, 0.36, 0.62), SIMD3(0.33, 0.27, 0.62)))
        case .glacier:
            self.init(indigo: SIMD3(0.085, 0.145, 0.265), ink: SIMD3(0.97, 0.88, 0.66), mist: SIMD3(0.50, 0.62, 0.74), disc: SIMD3(0.97, 0.95, 0.86),
                      border: SIMD3(0.16, 0.27, 0.44), mineral: (SIMD3(0.13, 0.36, 0.66), SIMD3(0.25, 0.51, 0.71), SIMD3(0.30, 0.43, 0.76)))
        case .neotokyo:
            self.init(indigo: SIMD3(0.105, 0.080, 0.205), ink: SIMD3(0.99, 0.78, 0.62), mist: SIMD3(0.52, 0.38, 0.58), disc: SIMD3(1.0, 0.62, 0.72),
                      border: SIMD3(0.23, 0.11, 0.30), mineral: (SIMD3(0.04, 0.47, 0.47), SIMD3(0.56, 0.20, 0.45), SIMD3(0.36, 0.24, 0.60)))
        case .graphite:
            self.init(indigo: SIMD3(0.125, 0.128, 0.138), ink: SIMD3(0.90, 0.90, 0.89), mist: SIMD3(0.40, 0.405, 0.42), disc: SIMD3(0.95, 0.95, 0.93),
                      border: SIMD3(0.21, 0.21, 0.225), mineral: (SIMD3(0.24, 0.245, 0.26), SIMD3(0.33, 0.335, 0.35), SIMD3(0.40, 0.40, 0.415)))
        case .ember, .sunset:
            self.init(rice: SIMD3(0.925, 0.868, 0.755), disc: SIMD3(0.84, 0.25, 0.13), border: SIMD3(0.60, 0.36, 0.25), colors: colors, depth: 1.25)
        case .sakura:
            self.init(rice: SIMD3(0.935, 0.880, 0.850), disc: SIMD3(0.86, 0.32, 0.36), border: SIMD3(0.70, 0.50, 0.55), colors: colors, depth: 2.0)
        case .matcha:
            self.init(rice: SIMD3(0.915, 0.895, 0.795), disc: SIMD3(0.80, 0.30, 0.18), border: SIMD3(0.40, 0.51, 0.42), colors: colors, depth: 1.5)
        case .lab:
            self.init(rice: SIMD3(0.925, 0.905, 0.850), disc: SIMD3(0.79, 0.74, 0.34), border: SIMD3(0.58, 0.56, 0.50), colors: colors, depth: 2.2)
        case .mono:
            self.init(rice: SIMD3(0.915, 0.912, 0.900), disc: SIMD3(0.52, 0.53, 0.56), border: SIMD3(0.50, 0.52, 0.56), colors: colors, depth: 2.2)
        }
    }

    private init(indigo: SIMD3<Float>, ink: SIMD3<Float>, mist: SIMD3<Float>, disc: SIMD3<Float>, border: SIMD3<Float>,
                 mineral: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        isIndigo = true
        paper = indigo
        self.ink = ink
        self.mist = mist
        self.disc = disc
        self.border = border
        self.mineral = mineral
    }

    private init(rice: SIMD3<Float>, disc: SIMD3<Float>, border: SIMD3<Float>, colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), depth: Float) {
        isIndigo = false
        paper = rice
        ink = SIMD3(0.085, 0.080, 0.095)
        mist = rice + (SIMD3(repeating: 1) - rice) * 0.35
        self.disc = disc
        self.border = border
        // 淡色的配色當成薄染會看不見：加深成同色相的顏料。
        func deepen(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let deep = SIMD3(pow(c.x, depth), pow(c.y, depth), pow(c.z, depth)) * 0.92, grey = simd_dot(deep, SIMD3(0.30, 0.52, 0.18))
            // 礦物顏料不會像螢光色：往同明度的灰靠一些。
            return simd_clamp(deep + (SIMD3(repeating: grey) * SIMD3(1.04, 1.0, 0.94) - deep) * 0.38, SIMD3(repeating: 0.10), SIMD3(repeating: 0.93))
        }
        mineral = (deepen(colors.2), deepen(colors.1), deepen(colors.0))
    }
}
