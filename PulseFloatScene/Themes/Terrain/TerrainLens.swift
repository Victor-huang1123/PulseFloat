import Foundation
import simd

/// 站在大地上的鏡頭：位置、左右轉、俯仰、側傾（弧度）與畫面半高的正切。深度是世界的 −z。
struct TerrainStand: Equatable {
    var x: Float = 0
    var depth: Float = -3
    var height: Float = 1
    var yaw: Float = 0
    var pitch: Float = -0.092
    var roll: Float = 0
    var tall: Float = 0.27
}

/// 算好的鏡頭，與 MSL `Land` 的前五個欄位相同（front.w 由主題填每 pt 的像素數）。
struct TerrainLens: BitwiseCopyable {
    var clip: simd_float4x4
    var eye, right, up, front: SIMD4<Float>

    init(_ stand: TerrainStand, aspect: Float) {
        let eye = SIMD3(stand.x, stand.height, -stand.depth)
        let front = SIMD3(sin(stand.yaw) * cos(stand.pitch), sin(stand.pitch), -cos(stand.yaw) * cos(stand.pitch))
        let level = simd_normalize(simd_cross(front, SIMD3(0, 1, 0))), top = simd_cross(level, front)
        let right = level * cos(stand.roll) + top * sin(stand.roll), up = top * cos(stand.roll) - level * sin(stand.roll)
        let tall = stand.tall, wide = tall * aspect, near: Float = 0.05, far: Float = 80
        let view = simd_float4x4(rows: [SIMD4(right, -simd_dot(right, eye)), SIMD4(up, -simd_dot(up, eye)),
                                        SIMD4(-front, simd_dot(front, eye)), SIMD4(0, 0, 0, 1)])
        let depth = far / (near - far)
        let projection = simd_float4x4(rows: [SIMD4(1 / wide, 0, 0, 0), SIMD4(0, 1 / tall, 0, 0), SIMD4(0, 0, depth, depth * near), SIMD4(0, 0, -1, 0)])
        clip = projection * view
        (self.eye, self.right, self.up, self.front) = (SIMD4(eye, 1), SIMD4(right, wide), SIMD4(up, tall), SIMD4(front, 0))
    }

    /// 雕塑模式：環繞的鏡頭。
    init(_ view: CameraView) {
        (clip, eye, right, up, front) = (view.viewProjection, view.eye, view.right, view.up, view.forward)
    }

    /// 畫面上一點（0...1，左上原點）看出去的方向，沒有正規化。
    func ray(_ at: SIMD2<Float>) -> SIMD3<Float> {
        let x = at.x * 2 - 1, y = 1 - at.y * 2
        let across = SIMD3(right.x, right.y, right.z) * (right.w * x), rise = SIMD3(up.x, up.y, up.z) * (up.w * y)
        return SIMD3(front.x, front.y, front.z) + across + rise
    }
}
