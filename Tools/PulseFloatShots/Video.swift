import AVFoundation
import CoreGraphics
import Foundation
import PulseFloatCore
import PulseFloatScene

/// 一支 60 fps 的 H.264＋AAC 影片。整段聲音一開始就交給它：寫檔時哪一軌缺資料就補哪一軌，兩軌才不會互相等待。
@MainActor
final class Film {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let sound: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let chunks: [[Float]]
    private var nextChunk = 0, samples = 0, frame = 0

    /// chunks：每一格對應的交錯立體聲樣本（48 kHz）。寬高必須是偶數。
    init?(url: URL, width: Int, height: Int, megabits: Int, sound chunks: [[Float]]) {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        self.writer = writer
        self.chunks = chunks
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: megabits * 1_000_000, AVVideoExpectedSourceFrameRateKey: 60],
        ])
        video.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: DemoAudio.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
        sound.expectsMediaDataInRealTime = false
        writer.add(video)
        writer.add(sound)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
    }

    /// 加一格；draw 拿到 BGRA 緩衝區與每列位元組數。
    func append(_ draw: (UnsafeMutablePointer<UInt8>, Int) -> Void) async -> Bool {
        feedSound()
        var waited = 0
        while !video.isReadyForMoreMediaData {
            guard waited < 2_500, writer.status == .writing else { return false }
            try? await Task.sleep(for: .milliseconds(2))
            feedSound()
            waited += 1
        }
        guard let pool = adaptor.pixelBufferPool else { return false }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) { draw(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let ok = adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60))
        frame += 1
        return ok
    }

    func finish() async -> Bool {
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

    private func feedSound() {
        while nextChunk < chunks.count, sound.isReadyForMoreMediaData {
            if let chunk = audioBuffer(chunks[nextChunk], at: samples) { sound.append(chunk) }
            samples += chunks[nextChunk].count / 2
            nextChunk += 1
        }
        if nextChunk == chunks.count { sound.markAsFinished(); nextChunk += 1 }
    }
}

/// 先把整段音樂分析完：每一格的頻譜與聲音樣本。
@MainActor
func analyse(_ audio: DemoAudio, frames total: Int) -> (frames: [SpectrumFrame], chunks: [[Float]]) {
    audio.keepsSamples = true
    var frames: [SpectrumFrame] = [], chunks: [[Float]] = []
    while frames.count < total {
        frames.append(audio.next(dt: dt))
        chunks.append(audio.lastSamples)
    }
    return (frames, chunks)
}

/// 把主題畫成 60 fps 影片（疊在深色桌布上，含音樂）。多個主題時中間有轉場；封面粒子播到一半會換一張封面。回傳是否成功。
@MainActor
func exportVideo(to url: URL, themes: [ThemeID], secondsEach: Double) async -> Bool {
    let evenWidth = width / 2 * 2, evenHeight = height / 2 * 2
    guard let renderer = SceneRenderer(), let first = themes.first else { return false }
    renderer.transitionsEnabled = true
    renderer.setTheme(first, settings: settings(first))
    renderer.setNowPlaying(nowPlaying)
    let audio = makeAudio()
    // 合成音樂從副歌前的主歌尾巴開始，讓每支影片都看得到安靜與熱鬧的部分；真實音樂從頭播。
    renderer.occasion = occasion(-1)
    while track.isEmpty && audio.seconds < 6 { _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: evenWidth, height: evenHeight) }
    let framesEach = max(1, Int(secondsEach * 60)), total = framesEach * themes.count
    let (frames, chunks) = analyse(audio, frames: total)
    guard let film = Film(url: url, width: evenWidth, height: evenHeight, megabits: 14, sound: chunks) else { return false }
    var frame = 0, hand = gesture.map { PointerPlayer($0, startingAt: -0.5) }
    while frame < total {
        let theme = themes[frame / framesEach]
        if theme != renderer.themeID { renderer.setTheme(theme, settings: settings(theme)) }
        if theme == .cover || theme == .vinyl, frame % framesEach == framesEach / 2 { renderer.setNowPlaying(DemoArtwork.artwork(1 + frame / framesEach % 2)) }
        renderer.occasion = occasion(Double(frame) * dt)
        hand?.advance(dt: dt, size: SIMD2(Float(evenWidth), Float(evenHeight)) / renderer.contentScale, on: renderer)
        guard let image = renderer.renderOffscreen(frame: frames[frame], dt: dt, width: evenWidth, height: evenHeight),
              let composited = image.composited(top: darkTop, bottom: darkBottom) else { return false }
        let ok = await film.append { buffer, rowBytes in
            guard let ctx = frameContext(buffer, width: evenWidth, height: evenHeight, rowBytes: rowBytes) else { return }
            ctx.draw(composited, in: CGRect(x: 0, y: 0, width: evenWidth, height: evenHeight))
            hand?.draw(in: ctx, canvasHeight: evenHeight, scale: CGFloat(renderer.contentScale))
        }
        guard ok else { return false }
        frame += 1
    }
    return await film.finish()
}

/// 直接畫在影片的一格上。
func frameContext(_ buffer: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rowBytes: Int) -> CGContext? {
    CGContext(data: buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
              space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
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
