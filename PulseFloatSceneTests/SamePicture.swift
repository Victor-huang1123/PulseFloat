/// 兩張畫面是不是同一張。
///
/// 同樣的輸入，GPU 偶爾會有十個左右的數值差 1/255（只在音訊地形見過，一千多幀一次，看不出來），不算不同；更多或更大就是真的不一樣。
func isSamePicture(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a != b else { return true }
    guard a.count == b.count else { return false }
    let steps = zip(a, b).map { abs(Int($0) - Int($1)) }.filter { $0 > 0 }
    return steps.count <= 64 && steps.allSatisfy { $0 == 1 }
}
