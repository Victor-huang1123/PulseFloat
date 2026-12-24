import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `HoleFrame` 逐位元相同；欄位說明在 `BlackHoleShaders`。
struct BlackHoleFrame: BitwiseCopyable {
    var eye, right, up, forward, axisX, axisY, axisZ, view: SIMD4<Float>
    var flow, seeds, shape, light, mood, jet, ripple, iris, cover: SIMD4<Float>
    var hot, mid, cool, dust, nebula: SIMD4<Float>
    /// 三顆恆星：爆點的一顆、滑鼠丟進去的兩顆。
    var starX0, starX1, starX2, starZ0, starZ1, starZ2, star0, star1, star2: SIMD4<Float>
}

/// 一幀的鏡頭：由 `OrbitCamera` 的姿勢加上短片與滑鼠的位移。
struct BlackHoleLens: Equatable {
    /// 由黑洞指向鏡頭的單位向量、鏡頭的 r（史瓦西半徑）。
    var out: SIMD3<Float>
    var distance: Float
    var right, up, forward: SIMD3<Float>
    /// 畫面半寬、半高在距離 1 的大小。
    var span: SIMD2<Float>
    /// 黑洞中心在 NDC 的位置。
    var center: SIMD2<Float>

    static let base: Float = 27, sculptureBase: Float = 40

    static var camera: OrbitCamera {
        OrbitCamera(compact: CameraPose(distance: base, elevation: 8.5), sculpture: CameraPose(distance: sculptureBase, elevation: 19))
    }

    /// orbit 是雕塑模式環繞的角度（弧度）。
    init(camera: OrbitCamera, aspect: Float, orbit: Double, film: BlackHoleFilm, touch: BlackHoleTouch) {
        let isSculpture = camera.presentation == .sculpture
        let ratio = aspect.isFinite ? min(8, max(0.3, aspect)) : 2.6
        // 精簡模式左右剛好放得下整個盤；雕塑模式四周多留一些天空。
        let tall = isSculpture ? max(7.4, 17.5 / ratio) / Self.sculptureBase : max(5.85, 15.0 / ratio) / Self.base
        var camera = camera
        camera.compact.fov = 2 * atan(tall) * 180 / .pi
        camera.sculpture.fov = camera.compact.fov
        let resting = simd_length(camera.view(aspect: ratio, orbit: orbit).eye.xyz)
        let shot = film.shot(base: resting), lift = (shot.elevation + touch.elevation) * 180 / .pi
        camera.compact.elevation += lift
        camera.sculpture.elevation += lift
        let view = camera.view(aspect: ratio, orbit: orbit)
        out = simd_normalize(view.eye.xyz)
        distance = max(1.0005, shot.distance)
        span = SIMD2(view.right.w, view.up.w) * shot.lens
        let c = cos(shot.roll + touch.lean), s = sin(shot.roll + touch.lean), front = view.forward.xyz
        let side = view.right.xyz, top = view.up.xyz
        let level = side * c - top * s
        up = side * s + top * c
        // 回頭：繞著畫面的上方轉過去，黑洞換到背後。
        let ahead = cos(shot.turn), aside = sin(shot.turn)
        forward = front * ahead + level * aside
        right = level * ahead - front * aside
        // 上方的拱比下方高，中心往下放一點；墜落時移回正中央。
        let near = min(1, max(0, (distance - 6) / 14))
        center = SIMD2(0, isSculpture ? 0 : -0.07 * near)
    }

    /// 畫面上的一點（pt，左上原點）在黑洞中心平面上的位置（史瓦西半徑，畫面的右與上）。
    func locate(_ point: SIMD2<Float>, size: SIMD2<Float>) -> SIMD2<Float> {
        let ndc = SIMD2(point.x / max(1, size.x) * 2 - 1, 1 - point.y / max(1, size.y) * 2) - center
        return ndc * span * distance
    }
}
