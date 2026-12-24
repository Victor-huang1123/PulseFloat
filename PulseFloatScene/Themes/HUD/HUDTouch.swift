import Foundation
import PulseFloatCore
import simd

/// 十字準線：讀出滑鼠位置的頻率與那個頻段此刻的響度，點吸附在曲線上；
/// 按下時鎖定框飛到最近的峰，標出它的頻率一秒半。
struct HUDTouch {
    struct Lock {
        static let life: Float = 1.95, flight: Float = 0.24
        /// 從哪裡出發（版面 pt）、鎖在哪個頻率。
        var from: SIMD2<Float>, x: Float
        var age: Float = 0
        var flies: Bool
        var shown: Float { min(1, age / 0.05 + 0.4) * min(1, max(0, (Self.life - age) / 0.25)) }
        /// 飛了多少 0...1。
        var reach: Float { flies ? HUDMotion.settle(age / Self.flight) : 1 }
    }

    private(set) var presence: Float = 0
    private(set) var position = SIMD2<Float>.zero
    /// 準線所在的頻率 0...1。
    private(set) var x: Float = 0
    private(set) var decibels = ""
    private(set) var lock: Lock?
    /// 視窗被拖動時眼睛跟著晃。
    private(set) var sway = SIMD2<Float>.zero
    private var age: Float = 1, loudness: Float = -99

    var isStill: Bool { presence == 0 && lock == nil && sway == .zero }

    mutating func update(_ pointer: PointerField, layout: HUDLayout, eye: SIMD2<Float>, spectrum: HUDSpectrum, frame: SpectrumFrame, dt: Float) {
        lock?.age += dt
        if let lock, lock.age >= Lock.life { self.lock = nil }
        sway = pointer.sway
        presence = layout.isCompact ? 0 : pointer.presence
        position = pointer.position / layout.unit
        if let press = pointer.press, !layout.isCompact {
            let from = press / layout.unit, here = layout.frequency(under: from.x, eye: eye)
            lock = Lock(from: from, x: spectrum.nearestPeak(to: here) ?? here, flies: !pointer.calm)
        }
        guard presence > 0 else { return age = 1 }
        x = layout.frequency(under: position.x, eye: eye)
        age += dt
        guard age >= 0.09 else { return }
        let now = HUDMeters.loudness(of: frame.wave, at: x) ?? (spectrum.level(at: x) * 60 - 60)
        loudness = age > 0.5 || abs(now - loudness) > 12 ? now : loudness + (now - loudness) * 0.5
        age = 0
        decibels = frame.features.activity > 0 && loudness > -90 ? HUDMeters.signed(loudness.rounded()).replacingOccurrences(of: ".0", with: "") : "−∞"
    }
}
