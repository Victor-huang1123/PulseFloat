import Foundation

/// 爆點：一道光的滑奏掃過整排琴鍵再掃回來，每個鍵吐出一道往上射的光；畫面上已經放開的音條閃亮、衝上去炸成火花。
/// 全部是爆點經過秒數的純函數，2.4 秒內演完；這段時間新彈的音照常往上走。
enum RollDrop {
    /// 舊的音條連同火花都散完的時間。
    static let shatter: Float = 0.95
    static let sweep: Float = 0.42, turn: Float = 0.92, back: Float = 0.50

    /// 滑奏第一次、第二次經過這個鍵的時間；along 是鍵盤上的位置 0...1。
    static func first(_ along: Float) -> Float { 0.02 + sweep * along }
    static func second(_ along: Float) -> Float { turn + back * (1 - along) }

    /// 光經過時琴鍵按下多少 0...1。
    static func press(age: Float, along: Float) -> Float {
        func dip(_ since: Float) -> Float { since > 0 ? exp(-since / 0.07) : 0 }
        return max(dip(age - first(along)), 0.7 * dip(age - second(along)))
    }
}
