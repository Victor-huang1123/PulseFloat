import Foundation
import simd

/// 脈動晶片的鏡頭：斜俯視的透視投影。視窗高 155 pt 時一個世界單位約 1.1 pt；x 向右、y 往遠處、z 向上，原點是晶片中央的板面。
struct BoardCamera {
    /// 畫面的右、上與朝向觀者的方向。
    var right, up, back: SIMD3<Float>
    /// 注視點與鏡頭到它的距離。
    var target: SIMD3<Float>
    var distance: Float
    /// 每單位的 NDC 比例，與整個畫面往上移多少（NDC）。
    var scale: SIMD2<Float>
    var shift: Float

    /// 視窗的高度容納多少單位。
    static let height: Float = 141
    static let aspect: Float = 402.0 / 155

    /// yaw、pitch 是弧度；zoom 大於 1 是推近，raise 把注視點抬高幾個單位。
    init(yaw: Float = 0.092, pitch: Float = 0.655, zoom: Float = 1, raise: Float = 0, aspect: Float = BoardCamera.aspect) {
        let wide = max(0.2, aspect.isFinite ? aspect : Self.aspect)
        back = SIMD3(-sin(yaw) * cos(pitch), -cos(yaw) * cos(pitch), sin(pitch))
        right = SIMD3(cos(yaw), -sin(yaw), 0)
        up = SIMD3(sin(yaw) * sin(pitch), cos(yaw) * sin(pitch), cos(pitch))
        target = SIMD3(0, 0, 3 + raise)
        distance = 400
        // 窄視窗以寬度為準，晶片才放得下。
        let tall = max(Self.height, 190 / wide) / max(0.1, zoom)
        scale = SIMD2(2 / tall / wide, 2 / tall)
        shift = 0.035
    }

    /// 世界座標落在畫面的哪裡（NDC：-1...1，y 向上）。
    func ndc(_ point: SIMD3<Float>) -> SIMD2<Float> {
        let v = point - target, w = max(0.05, 1 - simd_dot(v, back) / distance)
        return SIMD2(simd_dot(v, right) * scale.x / w, simd_dot(v, up) * scale.y / w + shift)
    }

    /// 離畫面中央多遠：0 是中央、1 是剛好在邊緣上；四角圓滑，看不出矩形。與 MSL 的 `reach` 相同。
    static func reach(_ ndc: SIMD2<Float>) -> Float {
        let x = abs(ndc.x), y = abs(ndc.y)
        return x * x * x + y * y * y
    }
}
