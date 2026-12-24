import AVFoundation
import PulseFloatScene

/// 讀進音檔並轉成 48 kHz 交錯立體聲；失敗回傳空陣列。
func decodeAudio(_ path: String) -> [Float] {
    guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
          let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: input)) != nil,
          let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: DemoAudio.sampleRate, channels: 2, interleaved: false),
          let converter = AVAudioConverter(from: file.processingFormat, to: format),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(input.frameLength) * DemoAudio.sampleRate / file.processingFormat.sampleRate) + 64)
    else { return [] }
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
    converter.convert(to: output, error: nil) { _, status in
        defer { pending = nil }
        status.pointee = pending == nil ? .endOfStream : .haveData
        return pending
    }
    guard let channels = output.floatChannelData else { return [] }
    var samples = [Float](repeating: 0, count: Int(output.frameLength) * 2)
    var i = 0
    while i < samples.count { samples[i] = channels[i % 2][i / 2]; i += 1 }
    return samples
}
