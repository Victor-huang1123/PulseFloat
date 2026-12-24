import Foundation
import os

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
/// 只要網路的部分；檔案後面可能還有 `PianoEar` 的權重。
func load(_ path: String) -> [Float]? { FileManager.default.contents(atPath: path).flatMap(NoteWeights.decode).map { Array($0.prefix(NoteNet.weightCount)) } }

switch arguments.count > 1 ? arguments[1] : "" {
case "train":
    // train 分鐘 輸出檔 [從哪個檔接著練]
    let minutes = arguments.count > 2 ? Double(arguments[2]) ?? 10 : 10, path = arguments.count > 3 ? arguments[3] : "NoteNet.weights"
    train(minutes: minutes, path: path, initial: arguments.count > 4 ? load(arguments[4]) : nil)
case "exam":
    // exam 權重檔 [每種寫法幾首]
    guard arguments.count > 2, let weights = load(arguments[2]), let net = NoteNet(weights: weights) else { print("讀不到權重"); break }
    _ = Exam.report(net, Exam.songs(perStyle: arguments.count > 3 ? Int(arguments[3]) ?? 3 : 3), NoteTracker.Tuning())
case "tune":
    guard arguments.count > 2, let weights = load(arguments[2]), let net = NoteNet(weights: weights) else { print("讀不到權重"); break }
    print(Tuner(Exam.songs(perStyle: arguments.count > 3 ? Int(arguments[3]) ?? 4 : 4), net).run())
case "ear":
    // ear 權重檔 輸出檔 [幾首]
    guard arguments.count > 3, let weights = load(arguments[2]), let net = NoteNet(weights: weights) else { print("讀不到權重"); break }
    let ear = EarLesson(net: net).run(songs: arguments.count > 4 ? Int(arguments[4]) ?? 1_600 : 1_600)
    try NoteWeights.encode(weights + ear).write(to: URL(fileURLWithPath: arguments[3]))
default:
    print("用法：PianoEars train 分鐘 輸出檔 [接著練的檔]｜exam 權重檔 [首數]｜tune 權重檔 [首數]｜ear 權重檔 輸出檔 [首數]")
}

/// 一邊寫曲子一邊練；GPU 忙的時間不超過六成，記憶體吃緊時停下來等。
func train(minutes: Double, path: String, initial: [Float]?) {
    let shelf = Shelf(capacity: 350, seed: 1 << 40 &+ UInt64(Date().timeIntervalSince1970)), pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
    let isTight = OSAllocatedUnfairLock(initialState: false)
    pressure.setEventHandler { isTight.withLock { $0 = true } }
    pressure.activate()
    shelf.open(writers: 2)
    while shelf.stocked < 40 { usleep(200_000) }
    guard let trainer = Trainer(batch: 1, scored: 80, initial: initial, seed: 7) else { print("沒有 GPU"); return }
    var dice = Dice(UInt64(Date().timeIntervalSince1970)), sums = [Float](repeating: 0, count: 3), counted = 0, steps = 0, busy = 0.0, longest = 0.0
    let start = Date(), peak = initial == nil ? 2e-3 : 1.2e-3
    var shown = start
    while true {
        let passed = -start.timeIntervalSinceNow / 60 / minutes
        if passed >= 1 { break }
        // 前 2% 暖身，之後餘弦降到五十分之一。
        let rate = peak * min(1, passed / 0.02 + 0.02) * (0.02 + 0.98 * 0.5 * (1 + cos(.pi * passed)))
        let losses = autoreleasepool { trainer.advance(shelf, learningRate: rate, &dice) }
        for i in 0..<3 { sums[i] += losses[i] }
        counted += 1
        steps += 1
        busy += trainer.burst
        longest = max(longest, trainer.burst)
        usleep(UInt32(max(0.002, trainer.burst * 0.66) * 1e6))
        if isTight.withLock({ let was = $0; $0 = false; return was }) { print("記憶體吃緊，休息 20 秒"); sleep(20) }
        guard -shown.timeIntervalSinceNow > 30 else { continue }
        let n = Float(counted)
        print(String(format: "%5.1f 分 %6d 段  按下 %.4f  在響 %.4f  音量 %.4f  GPU %.0f%%（一段 %.1f ms，最長 %.1f）  曲子 %d", -start.timeIntervalSinceNow / 60, steps,
                     sums[0] / n, sums[1] / n, sums[2] / n, busy / -shown.timeIntervalSinceNow * 100, busy / Double(counted) * 1000, longest * 1000, shelf.written))
        if !sums[0].isFinite { print("發散了"); return }
        sums = [0, 0, 0]; counted = 0; busy = 0; longest = 0; shown = Date()
        try? NoteWeights.encode(trainer.export()).write(to: URL(fileURLWithPath: path))
    }
    shelf.close()
    try? NoteWeights.encode(trainer.export()).write(to: URL(fileURLWithPath: path))
    print("圖與 App 的差距：\(trainer.mismatch(shelf, &dice))")
}
