import PulseFloatCore
import simd

/// 一種配色在夏夜碼頭上的樣子（線性光）：天頂、天空、地平線餘暉、低／中／高頻的 LED、鎢絲燈泡、車與帳篷的漆。
struct CoasterTones {
    static let count = 8
    let colors: [SIMD4<Float>]

    init(_ palette: PaletteID) {
        let hex: [UInt32] = switch palette {
        //              天頂      天空      餘暉      低頻      中頻      高頻      燈泡      漆面
        case .glacier: [0x040A1E, 0x0E2450, 0x5D7FB8, 0x2F6BFF, 0x35C4FF, 0xB4F0FF, 0xFFB25E, 0xE8344A]
        case .aurora: [0x050A20, 0x1B1C58, 0x6D4FB0, 0x7A4DFF, 0x22C8F0, 0x5CFFC0, 0xFFB667, 0xFF3D7E]
        case .neotokyo: [0x07061E, 0x25124F, 0x9C2F86, 0xFF2E93, 0xA24BFF, 0x19EBDD, 0xFFB45A, 0x18CFE0]
        case .sunset: [0x0B0820, 0x3A1850, 0xD05A50, 0xFF3D5E, 0xFF8A2E, 0xFFD85A, 0xFFB45C, 0x8E42FF]
        case .ember: [0x100710, 0x3B1226, 0xC2492A, 0xFF2A1E, 0xFF7A1C, 0xFFD04A, 0xFFA94E, 0xF03A2E]
        case .sakura: [0x120C26, 0x3E2558, 0xC77CA8, 0xFF5C98, 0xFF9CC4, 0xE6B8FF, 0xFFC48A, 0xFF5E8E]
        case .matcha: [0x04120F, 0x0F3A30, 0x6E9A78, 0x1FA868, 0x7BDC6A, 0xE8F7A0, 0xFFC070, 0xD9503C]
        case .lab: [0x0E0F10, 0x2C2B28, 0x8A8272, 0xFF7A3A, 0xE8D9B4, 0xD4F06A, 0xFFD6A0, 0xFF6A30]
        case .mono: [0x07090E, 0x20252F, 0x717A8A, 0x8FA2C4, 0xD5DEEE, 0xFFFFFF, 0xF4F1EA, 0xB8C2D2]
        case .graphite: [0x070707, 0x222222, 0x6A6A6A, 0x8E8E8E, 0xC4C4C4, 0xF4F4F4, 0xE8E4DE, 0x8A8A8A]
        }
        colors = hex.map { SIMD4(Self.linear($0), 1) }
    }

    private static func linear(_ hex: UInt32) -> SIMD3<Float> {
        func channel(_ shift: UInt32) -> Float {
            let value = Float((hex >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(16), channel(8), channel(0))
    }
}
