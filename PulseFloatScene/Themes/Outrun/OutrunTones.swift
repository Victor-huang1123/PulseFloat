import PulseFloatCore
import simd

/// 一種配色在黃昏裡的樣子：天空三段、夕陽兩段、格線、稜線、尾燈、漆面、門架。全部轉成線性光再交給 shader。
/// 夕陽與格線刻意選不同的色相；mono 與 graphite 是黑白片，連尾燈都是白的。
struct OutrunTones {
    let colors: [SIMD4<Float>]

    init(_ palette: PaletteID) {
        let hex: [UInt32] = switch palette {
        //              天頂      天空中段  地平線    夕陽上緣  夕陽下緣  格線      稜線      尾燈      漆面      門架
        case .sunset: [0x120A33, 0x5B1F7C, 0xFF6A3D, 0xFFD35C, 0xFF2F62, 0x9A45FF, 0xFF9AD2, 0xFF1E1E, 0x1B1230, 0xFF4FB0]
        case .neotokyo: [0x0B0A35, 0x44208A, 0xF0489E, 0xFFC489, 0xFF2E93, 0x00E6D0, 0x7FFFF0, 0xFF1744, 0x141232, 0x00F0E0]
        case .glacier: [0x06123A, 0x1D4A9C, 0x7FB4F2, 0xFFF0CF, 0xFF8FA6, 0x3D86FF, 0xBFE4FF, 0xFF2338, 0x0E1A38, 0x7CC8FF]
        case .aurora: [0x071233, 0x3A2C96, 0xB066F0, 0xFFD0F0, 0xA04CFF, 0x1FE0BC, 0x9CFFE6, 0xFF2450, 0x101834, 0x3FA4FF]
        case .ember: [0x1E0A24, 0x7A1D4C, 0xFF7038, 0xFFDC55, 0xFF5A24, 0xFF2D87, 0xFFB08A, 0xFF1A14, 0x24101C, 0xFFB43C]
        case .sakura: [0x1C1440, 0x6E3F96, 0xFF93B4, 0xFFF0E0, 0xFF6E9C, 0xB970FF, 0xFFD6EA, 0xFF2B55, 0x231A3A, 0xFF8FC0]
        case .matcha: [0x071F1C, 0x1F5C4C, 0xA9CF93, 0xFFF6CC, 0xE4B45C, 0x3CC98A, 0xD4F5C4, 0xFF4326, 0x0F2621, 0x95E8B0]
        case .lab: [0x17181A, 0x4B4A46, 0xCDBFA4, 0xFFF9EA, 0xE8C99A, 0xC2D65C, 0xF1F5C8, 0xFF5A2A, 0x1E1E1F, 0xE2F096]
        case .mono: [0x0A0C12, 0x3A404D, 0xB7BFCE, 0xFFFFFF, 0xC3CAD8, 0x98A4BC, 0xF2F5FB, 0xFFFFFF, 0x15181F, 0xDCE3F0]
        case .graphite: [0x0B0B0B, 0x343434, 0x9A9A9A, 0xF6F6F6, 0xA6A6A6, 0x8C8C8C, 0xE4E4E4, 0xFFFFFF, 0x161616, 0xD0D0D0]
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
