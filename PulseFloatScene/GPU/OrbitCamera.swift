import Foundation
import PulseFloatCore
import simd

/// 鏡頭姿勢：看向 target，距離 distance，仰角／方位角（度），垂直視角 fov（度）。
public struct CameraPose: Equatable, Sendable {
    public var target: SIMD3<Float>
    public var distance: Float
    public var elevation: Float
    public var azimuth: Float
    public var fov: Float

    public init(target: SIMD3<Float> = .zero, distance: Float = 4, elevation: Float = 12, azimuth: Float = 0, fov: Float = 32) {
        self.target = target
        self.distance = distance
        self.elevation = elevation
        self.azimuth = azimuth
        self.fov = fov
    }
}

/// 立體主題（黑洞、粒子球、地形）的鏡頭。
///
/// 精簡模式固定不動；雕塑模式跟著音訊時鐘慢慢環繞（沒有音樂就停），再加上使用者用 ⌥ 拖曳與滾輪做的調整。
public struct OrbitCamera: Equatable, Sendable {
    public var compact: CameraPose
    public var sculpture: CameraPose
    public var presentation = ScenePresentation.compact
    private var yaw: Float = 0, pitch: Float = 0, zoom: Float = 1

    public init(compact: CameraPose, sculpture: CameraPose) { (self.compact, self.sculpture) = (compact, sculpture) }

    /// 使用者的調整（`GPUTheme.setUserCamera` 原樣傳進來）：yaw、pitch 是度，zoom 是距離的倍率 0.6...1.8。只在雕塑模式生效。
    public mutating func adjust(yaw: Float, pitch: Float, zoom: Float) {
        self.yaw = yaw.isFinite ? yaw.truncatingRemainder(dividingBy: 360) : 0
        self.pitch = pitch.isFinite ? min(60, max(-30, pitch)) : 0
        self.zoom = zoom.isFinite ? min(1.8, max(0.6, zoom)) : 1
    }

    /// 這一幀的鏡頭。`orbit` 是環繞的角度（弧度），用 `beat.angle(…)` 才不會在六小時後跳一下；精簡模式忽略。
    public func view(aspect: Float, orbit: Double = 0, near: Float = 0.05, far: Float = 100) -> CameraView {
        var pose = compact
        if presentation == .sculpture {
            pose = sculpture
            pose.azimuth += yaw + Float(orbit * 180 / .pi)
            pose.elevation = min(80, max(-20, pose.elevation + pitch))
            pose.distance *= zoom
        }
        return CameraView(pose: pose, aspect: aspect, near: near, far: far)
    }
}

/// 算好的鏡頭，可以整個放進 uniform：網格用 `viewProjection`，從像素射出光線的 shader 用 `eye` 與三個軸。
public struct CameraView: Equatable, Sendable, BitwiseCopyable {
    /// 世界座標 → 裁切空間（Metal：深度 0...1，近的是 0）。
    public var viewProjection: simd_float4x4
    /// 鏡頭的位置，w 是 1。
    public var eye: SIMD4<Float>
    /// 鏡頭的右、上、前。`right.w`、`up.w` 是畫面半寬與半高在距離 1 的大小：NDC (x, y) 的光線方向是
    /// `forward + right * right.w * x + up * up.w * y`（沒有正規化）。
    public var right, up, forward: SIMD4<Float>

    public init(pose: CameraPose, aspect: Float, near: Float = 0.05, far: Float = 100) {
        let elevation = pose.elevation * .pi / 180, azimuth = pose.azimuth * .pi / 180
        let back = SIMD3(sin(azimuth) * cos(elevation), sin(elevation), cos(azimuth) * cos(elevation))
        let side = SIMD3(cos(azimuth), 0, -sin(azimuth)), top = simd_cross(back, side)
        let eye = pose.target + back * pose.distance
        let tall = tan(min(170, max(1, pose.fov)) * .pi / 360), wide = tall * (aspect.isFinite ? min(20, max(0.05, aspect)) : 1)
        let view = simd_float4x4(rows: [SIMD4(side, -simd_dot(side, eye)), SIMD4(top, -simd_dot(top, eye)),
                                        SIMD4(back, -simd_dot(back, eye)), SIMD4(0, 0, 0, 1)])
        let depth = far / (near - far)
        let projection = simd_float4x4(rows: [SIMD4(1 / wide, 0, 0, 0), SIMD4(0, 1 / tall, 0, 0),
                                              SIMD4(0, 0, depth, depth * near), SIMD4(0, 0, -1, 0)])
        viewProjection = projection * view
        self.eye = SIMD4(eye, 1)
        (right, up, forward) = (SIMD4(side, wide), SIMD4(top, tall), SIMD4(-back, 0))
    }
}
