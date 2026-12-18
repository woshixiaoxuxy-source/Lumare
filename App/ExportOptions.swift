import AVFoundation
import VideoToolbox

struct ExportOptions: Equatable {
    enum Quality: String, CaseIterable {
        case high = "高质量"
        case balanced = "均衡压缩"
        case small = "强力压缩"
    }
    var quality: Quality = .high
    var upscale = false
    var custom: Bool { upscale || quality != .high }
}

struct VideoInfo {
    let width: Int
    let height: Int
    let rotated: Bool
    let fps: Double
    let sourceRate: Double
    let audio: Bool
    let canUpscale: Bool
    let hevc: Bool

    init(video: AVAssetTrack, transform: CGAffineTransform, audio: Bool) async throws {
        let size = try await video.load(.naturalSize)
        width = Int(size.width.rounded())
        height = Int(size.height.rounded())
        guard width > 0, height > 0 else { throw MovieError.invalid }
        rotated = abs(transform.b) > abs(transform.a)
        let rate = Double(try await video.load(.nominalFrameRate))
        fps = rate > 0 && rate.isFinite ? min(rate, 120) : 30
        sourceRate = Double(try await video.load(.estimatedDataRate))
        self.audio = audio
        #if arch(arm64)
        hevc = true
        #else
        hevc = false
        #endif
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            canUpscale = SuperResolution.tile(width,height) != nil
        } else { canUpscale = false }
        #else
        canUpscale = false
        #endif
    }

    func dimensions(_ options: ExportOptions) -> String {
        let factor = options.upscale ? 2 : 1
        return "\((rotated ? height : width) * factor) × \((rotated ? width : height) * factor)"
    }

    func bitrate(_ options: ExportOptions) -> Int {
        let pixels = Double(width * height) * (options.upscale ? 4 : 1)
        let baseline = pixels * max(24, fps) * (hevc ? 0.085 : 0.125)
        let ratio: Double
        switch options.quality {
        case .high: ratio = 1.35
        case .balanced: ratio = 0.68
        case .small: ratio = 0.34
        }
        let reference = !options.upscale && sourceRate > 0 ? min(sourceRate, baseline) : baseline
        return Int(min(80_000_000, max(120_000, reference * ratio)))
    }

    func estimate(_ options: ExportOptions, seconds: Double) -> String {
        let bytes = Double(bitrate(options) + (audio ? 128000 : 0)) * seconds / 8
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

// Runs off the main actor. Each track pulls only when its writer can accept data.
extension MovieEdit {
    func encode(_ options: ExportOptions, to url: URL,
                progress: @escaping @MainActor (Double) -> Void) async throws {
        guard let track = asset.tracks(withMediaType: .video).first else { throw MovieError.invalid }
        var scaler: FrameScaler?
        if options.upscale {
            #if compiler(>=6.2)
            if #available(macOS 26, *), info.canUpscale {
                scaler = try SuperResolution(width: info.width, height: info.height)
            }
            #endif
            guard scaler != nil else { throw MovieError.unsupported }
        }
        let scale = options.upscale ? 2 : 1
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]
        ])
        video.alwaysCopiesSampleData = false
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: info.hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: info.width * scale, AVVideoHeightKey: info.height * scale,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: info.bitrate(options),
                AVVideoExpectedSourceFrameRateKey: Int(info.fps.rounded()),
                AVVideoMaxKeyFrameIntervalDurationKey: 2
            ]
        ])
        var transform = track.preferredTransform
        transform.tx *= CGFloat(scale)
        transform.ty *= CGFloat(scale)
        videoInput.transform = transform
        videoInput.mediaTimeScale = 60000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: info.width * scale,
                kCVPixelBufferHeightKey as String: info.height * scale,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]
            ])
        try connect(video, videoInput, reader, writer)
        var sound: (AVAssetReaderOutput, AVAssetWriterInput)?
        let tracks = asset.tracks(withMediaType: .audio)
        if !tracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2
            ])
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000
            ])
            try connect(output, input, reader, writer)
            sound = (output,input)
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? MovieError.export
        }
        writer.startSession(atSourceTime: .zero)
        var finishedVideo = false
        var lastProgress = -1.0
        var wroteVideo = false
        while !finishedVideo || sound != nil {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else {
                throw writer.error ?? reader.error ?? MovieError.export
            }
            var advanced = false
            if let (output,input) = sound, input.isReadyForMoreMediaData {
                if let sample = output.copyNextSampleBuffer() {
                    guard input.append(sample) else { throw writer.error ?? MovieError.export }
                } else {
                    input.markAsFinished()
                    sound = nil
                }
                advanced = true
            }
            if !finishedVideo && videoInput.isReadyForMoreMediaData {
                guard let sample = video.copyNextSampleBuffer() else {
                    videoInput.markAsFinished()
                    finishedVideo = true
                    continue
                }
                let time = sample.presentationTimeStamp
                guard let image = sample.imageBuffer else { throw MovieError.export }
                let result: CVPixelBuffer
                if let scaler {
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool,
                          CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer) == kCVReturnSuccess,
                          let buffer else { throw MovieError.export }
                    try await scaler.render(image, into: buffer, time: time)
                    result = buffer
                } else { result = image }
                guard adaptor.append(result, withPresentationTime: time) else {
                    throw writer.error ?? MovieError.export
                }
                wroteVideo = true
                let fraction = min(0.99, max(0, time.seconds / seconds))
                if fraction - lastProgress >= 0.005 {
                    await progress(fraction)
                    lastProgress = fraction
                }
                advanced = true
            }
            if !advanced { try await Task.sleep(for: .milliseconds(3)) }
        }
        guard wroteVideo, reader.status == .completed else { throw reader.error ?? MovieError.export }
        writer.endSession(atSourceTime: asset.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieError.export }
    }

    private func connect(_ output: AVAssetReaderOutput, _ input: AVAssetWriterInput,
                         _ reader: AVAssetReader, _ writer: AVAssetWriter) throws {
        guard reader.canAdd(output), writer.canAdd(input) else { throw MovieError.export }
        reader.add(output)
        writer.add(input)
    }
}
