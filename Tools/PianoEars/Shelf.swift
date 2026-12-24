import Foundation

/// 練習曲的書架：兩個低優先序的執行緒一直寫新的曲子，換掉舊的；訓練從架上隨機抽一小段。
final class Shelf: @unchecked Sendable {
    // songs、made、isOpen 只在 lock 裡讀寫。
    private let lock = NSLock()
    private var songs: [Song] = []
    private var made: UInt64 = 0
    private var isOpen = true
    private let capacity: Int, seed: UInt64

    init(capacity: Int, seed: UInt64) {
        self.capacity = capacity
        self.seed = seed
    }

    func open(writers: Int) {
        for _ in 0..<writers {
            let thread = Thread { [self] in
                let studio = Studio()
                while let number = claim() { autoreleasepool { place(studio.record(seed: seed &+ number), number) } }
            }
            thread.qualityOfService = .utility
            thread.stackSize = 4 << 20
            thread.start()
        }
    }

    func close() { lock.withLock { isOpen = false } }
    var written: Int { lock.withLock { Int(made) } }
    var stocked: Int { lock.withLock { songs.count } }

    private func claim() -> UInt64? { lock.withLock { made += 1; return isOpen ? made : nil } }
    private func place(_ song: Song, _ number: UInt64) {
        lock.withLock { if songs.count < capacity { songs.append(song) } else { songs[Int(number % UInt64(capacity))] = song } }
    }

    /// 抽 count 段、每段 length 格；答案只要後面 scored 格。
    func draw(_ count: Int, length: Int, scored: Int, _ dice: inout Dice, features: inout [UInt8], answers: inout [UInt8]) {
        let wide = NoteSpectrum.frameCount, row = 88 * 3
        for i in 0..<count {
            lock.withLock {
                let song = songs[Int(dice.next() % UInt64(songs.count))], from = dice.int(0, Song.frames - length)
                for t in 0..<length {
                    let target = (i * length + t) * (wide + 1)
                    song.features.withUnsafeBufferPointer { x in features.withUnsafeMutableBufferPointer { y in
                        for k in 0..<wide { y[target + k] = x[(from + t) * wide + k] }
                    } }
                }
                let start = (from + length - scored) * row, target = i * scored * row
                song.answers.withUnsafeBufferPointer { x in answers.withUnsafeMutableBufferPointer { y in
                    for k in 0..<scored * row { y[target + k] = x[start + k] }
                } }
            }
        }
    }
}
