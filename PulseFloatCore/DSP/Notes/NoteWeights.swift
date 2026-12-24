import Accelerate
import Foundation

/// 權重檔：識別碼、個數、校驗碼（各 4 位元組，小端序），接著是 16 位元浮點數。
enum NoteWeights {
    private static let magic: UInt32 = 0x3145_4650 // "PFE1"
    private static let header = 12

    private final class Anchor {}

    /// 隨框架附上的權重；整個行程只讀一次。檔案不見或壞掉時是 nil，那就聽不到任何音，也認不出鋼琴。
    static let bundled: (net: NoteNet, ear: PianoEar)? = {
        guard let url = Bundle(for: Anchor.self).url(forResource: "NoteNet", withExtension: "weights"), let data = try? Data(contentsOf: url) else { return nil }
        return decode(data).flatMap(split)
    }()

    /// 檔案裡先是網路，再是 `PianoEar`。
    static func split(_ weights: [Float]) -> (net: NoteNet, ear: PianoEar)? {
        guard let net = NoteNet(weights: Array(weights.prefix(NoteNet.weightCount))), let ear = PianoEar(weights: Array(weights.dropFirst(NoteNet.weightCount))) else { return nil }
        return (net, ear)
    }

    static func encode(_ weights: [Float]) -> Data {
        var half = [UInt16](repeating: 0, count: weights.count)
        convert(count: weights.count, from: weights, 4, to: &half, 2, vImageConvert_PlanarFtoPlanar16F)
        let body = half.withUnsafeBytes { Data($0) }
        var data = Data()
        for word in [magic, UInt32(weights.count), checksum(body)] { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
        return data + body
    }

    /// 格式、長度、校驗碼有任何不對就回傳 nil。
    static func decode(_ data: Data) -> [Float]? {
        guard data.count > header else { return nil }
        let words = data.withUnsafeBytes { raw in (0..<3).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) } }
        let body = Data(data.dropFirst(header)), count = Int(words[1])
        guard words[0] == magic, body.count == count * 2, checksum(body) == words[2] else { return nil }
        let half = body.withUnsafeBytes { raw in (0..<count).map { UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) } }
        var weights = [Float](repeating: 0, count: count)
        convert(count: count, from: half, 2, to: &weights, 4, vImageConvert_Planar16FtoPlanarF)
        return weights.allSatisfy(\.isFinite) ? weights : nil
    }

    private typealias Converter = (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>, vImage_Flags) -> vImage_Error

    private static func convert<A, B>(count: Int, from: [A], _ fromSize: Int, to: inout [B], _ toSize: Int, _ body: Converter) {
        from.withUnsafeBytes { source in
            to.withUnsafeMutableBytes { target in
                var a = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress), height: 1, width: vImagePixelCount(count), rowBytes: count * fromSize)
                var b = vImage_Buffer(data: target.baseAddress, height: 1, width: vImagePixelCount(count), rowBytes: count * toSize)
                _ = body(&a, &b, vImage_Flags(kvImageNoFlags))
            }
        }
    }

    private static func checksum(_ data: Data) -> UInt32 { data.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 } }
}
