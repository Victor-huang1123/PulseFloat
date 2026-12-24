import PulseFloatCore
import simd

/// 一張版畫的色版：和紙、墨線與最多六塊顏色（sRGB）。每種配色都是手調的一組，不直接用 App 的漸層。
struct UkiyoInks {
    var paper, key, deep, mid, pale, earth, accent, foam, skyTop, skyLow: SIMD3<Float>

    init(_ palette: PaletteID) {
        func c(_ hex: UInt32) -> SIMD3<Float> {
            SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
        }
        func set(_ v: [UInt32]) -> [SIMD3<Float>] { v.map(c) }
        // 順序：紙、墨線、深、中、淺、赭、朱、白沫、天頂、天際
        let v: [SIMD3<Float>] = switch palette {
        case .glacier: set([0xEBE1C9, 0x14203B, 0x17386F, 0x3C74A4, 0xA0C1C6, 0xCDA264, 0xBF3A28, 0xFBF7EA, 0x23497F, 0xE9CFA6])
        case .aurora: set([0xE6E4CF, 0x12263A, 0x134A66, 0x2F8F98, 0xA3D3BE, 0xC9A567, 0xC04A5E, 0xFAF8EB, 0x3A3F7C, 0xDDD5C0])
        case .ember: set([0xF0DDB9, 0x35160F, 0x7E2318, 0xC9512B, 0xE9AE68, 0xC98A3B, 0xA31E1E, 0xFDF4DF, 0xA93421, 0xF3BE6E])
        case .mono: set([0xE9E6DE, 0x17181B, 0x35383D, 0x74787D, 0xB9BBB9, 0xA9A396, 0xA8382C, 0xF8F6F0, 0x4B4E54, 0xD9D5CA])
        case .lab: set([0xEFEADB, 0x2B2A24, 0x4E4F43, 0x8E9078, 0xCBCDA6, 0xC5A971, 0xB5512F, 0xFBF9EF, 0x8D8F6C, 0xE4E3B4])
        case .sakura: set([0xF4E6DE, 0x3A2636, 0x5B5479, 0xA98BA8, 0xE6BFC6, 0xCFA189, 0xC43C5B, 0xFEF7F3, 0xD0809A, 0xF6D3CB])
        case .sunset: set([0xF3E0C0, 0x2C1836, 0x4B2E70, 0x9A4C74, 0xE3A48F, 0xD59540, 0xC43A20, 0xFDF4E2, 0xCC5424, 0xF6C163])
        case .matcha: set([0xEBE6CC, 0x1B2C22, 0x23533F, 0x5B9275, 0xB5D0A8, 0xBF9B5F, 0xB4492E, 0xFAF8E9, 0x3E7559, 0xDFDFB4])
        case .neotokyo: set([0x201B42, 0x0E0A24, 0x3A2A78, 0x9A3E95, 0x37A9B4, 0xE07AA9, 0xF0508F, 0xD6F6EE, 0x0F0C2C, 0x5C2C74])
        case .graphite: set([0xDEDCD7, 0x141414, 0x2A2A2B, 0x5E5E60, 0xA3A3A2, 0x8D8981, 0x8E342C, 0xF5F4F0, 0x3A3A3C, 0xC6C4BE])
        }
        (paper, key, deep, mid, pale) = (v[0], v[1], v[2], v[3], v[4])
        (earth, accent, foam, skyTop, skyLow) = (v[5], v[6], v[7], v[8], v[9])
    }
}

/// 與 MSL 的 `UkView` 逐位元相同。長度單位是「畫面高度的 1/155」，y 向下。
struct UkiyoView: BitwiseCopyable {
    /// 寬、高（單位）、每單位像素數、畫質 0...2。
    var frame: SIMD4<Float>
    /// 海平面 y、線條的手繪格數（每秒 12 格）、有音樂 0...1、高頻打擊包絡。
    var sea: SIMD4<Float>
    /// 退潮 0...1（張力）、跳動力度、天色加深 0...1、色版的套印誤差（單位）。
    var mood: SIMD4<Float>
    /// 爆點：經過秒數、強度、種子、是否縮圖。
    var drop: SIMD4<Float>
    var paper, key, deep, mid, pale, earth, accent, foam, skyTop, skyLow: SIMD4<Float>
}
