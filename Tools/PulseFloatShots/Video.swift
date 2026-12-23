import AVFoundation
import CoreGraphics
import Foundation
import PulseFloatCore
import PulseFloatScene

/// 把主題畫成 60 fps 的 H.264 影片（疊在深色桌布上，含示範音樂）。多個主題時中間有轉場；
/// 最後一個主題如果是封面粒子，播到一半會換一張封面。回傳是否成功。
@MainActor
func exportVideo(to url: URL, themes: [ThemeID], secondsEach: Double) async -> Bool {
    try? FileManager.default.removeItem(at: url)
    guard let renderer = SceneRenderer(), let first = themes.first, let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
    let evenWidth = width / 2 * 2, evenHeight = height / 2 * 2
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: evenWidth, AVVideoHeightKey: evenHeight,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000, AVVideoExpectedSourceFrameRateKey: 60],
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: evenWidth, kCVPixelBufferHeightKey as String: evenHeight,
    ])
    let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: DemoAudio.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
    ])
    sound.expectsMediaDataInRealTime = false
    writer.add(video)
    writer.add(sound)
    guard writer.startWriting() else { return false }
    writer.startSession(atSourceTime: .zero)

    renderer.transitionsEnabled = true
    renderer.setTheme(first, settings: settings(first))
    renderer.setNowPlaying(nowPlaying)
    let audio = makeAudio()
    audio.keepsSamples = true
    // 合成音樂從副歌前的主歌尾巴開始，讓每支影片都看得到安靜與熱鬧的部分；真實音樂從頭播。
    while track.isEmpty && audio.seconds < 6 { _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: evenWidth, height: evenHeight) }
    let framesEach = max(1, Int(secondsEach * 60)), total = framesEach * themes.count
    // 先把整段音訊算好：寫檔時哪一軌缺資料就補哪一軌，兩軌才不會互相等待。
    var frames: [SpectrumFrame] = []
    var chunks: [[Float]] = []
    while frames.count < total {
        frames.append(audio.next(dt: dt))
        chunks.append(audio.lastSamples)
    }
    var samples = 0, nextChunk = 0
    func feedSound() {
        while nextChunk < chunks.count, sound.isReadyForMoreMediaData {
            if let chunk = audioBuffer(chunks[nextChunk], at: samples) { sound.append(chunk) }
            samples += chunks[nextChunk].count / 2
            nextChunk += 1
        }
        if nextChunk == chunks.count { sound.markAsFinished(); nextChunk += 1 }
    }
    var frame = 0
    while frame < total {
        let theme = themes[frame / framesEach]
        if theme != renderer.themeID { renderer.setTheme(theme, settings: settings(theme)) }
        if theme == .cover, frame % framesEach == framesEach / 2 { renderer.setNowPlaying(DemoArtwork.artwork(1 + frame / framesEach % 2)) }
        guard let image = renderer.renderOffscreen(frame: frames[frame], dt: dt, width: evenWidth, height: evenHeight),
              let composited = image.composited(top: darkTop, bottom: darkBottom), let pool = adaptor.pixelBufferPool else { return false }
        feedSound()
        var waited = 0
        while !video.isReadyForMoreMediaData {
            guard waited < 2_500, writer.status == .writing else { return false }
            try? await Task.sleep(for: .milliseconds(2))
            feedSound()
            waited += 1
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: evenWidth, height: evenHeight, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.draw(composited, in: CGRect(x: 0, y: 0, width: evenWidth, height: evenHeight))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60))
        frame += 1
    }
    video.markAsFinished()
    var waited = 0
    while nextChunk <= chunks.count, waited < 2_500 {
        feedSound()
        try? await Task.sleep(for: .milliseconds(2))
        waited += 1
    }
    await writer.finishWriting()
    return writer.status == .completed
}

/// 交錯立體聲 Float32 → CMSampleBuffer。
private func audioBuffer(_ samples: [Float], at start: Int) -> CMSampleBuffer? {
    let frames = samples.count / 2
    guard frames > 0 else { return nil }
    var description = AudioStreamBasicDescription(
        mSampleRate: DemoAudio.sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    var block: CMBlockBuffer?
    let bytes = samples.count * MemoryLayout<Float>.size
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
    guard let format, let block else { return nil }
    samples.withUnsafeBytes { raw in
        if let base = raw.baseAddress { CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
    }
    var result: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
        presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(DemoAudio.sampleRate)), packetDescriptions: nil, sampleBufferOut: &result)
    return result
}
