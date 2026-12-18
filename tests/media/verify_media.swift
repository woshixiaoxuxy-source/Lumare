#!/usr/bin/env swift
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Exit Codes

enum ExitCode: Int32 {
    case passed = 0
    case invalidArguments = 1
    case unreadableFile = 2
    case invalidDuration = 3
    case videoValidationFailed = 4
    case audioTrackOrDecodeFailed = 5
    case audioLevelMismatch = 6
}

// MARK: - Configuration & Modes

enum ExpectedMode: String, Codable {
    case audio
    case silent
}

struct Config: Codable {
    var inputPath: String
    var mode: ExpectedMode
    var minDurationSeconds: Double = 0.1
    var peakThresholdDBFS: Double = -45.0
    var rmsThresholdDBFS: Double = -50.0
    var minActiveSeconds: Double = 0.05
    var videoSequentialFrameLimit: Int = 15
    var requireAudioTrackInSilentMode: Bool = false
    var jsonOutput: Bool = false
}

// MARK: - Report Models

struct VideoReport: Codable {
    let trackCount: Int
    let codec: String
    let width: Int
    let height: Int
    let nominalFrameRate: Double
    let durationSeconds: Double
    let sequentialFramesDecoded: Int
    let seekProbesAttempted: Int
    let seekProbesSucceeded: Int
    let decodable: Bool
}

struct ChannelLevel: Codable {
    let channel: Int
    let peakDBFS: Double?
    let rmsDBFS: Double?
}

struct AudioReport: Codable {
    let trackCount: Int
    let codec: String?
    let sampleRateHz: Double?
    let channels: Int?
    let trackDurationSeconds: Double?
    let decodedFrames: Int
    let decodedDurationSeconds: Double
    let peakLinear: Double
    let peakDBFS: Double?
    let overallRMSLinear: Double
    let overallRMSDBFS: Double?
    let maxWindowRMSLinear: Double
    let maxWindowRMSDBFS: Double?
    let windowSizeMs: Int
    let totalWindows: Int
    let activeWindows: Int
    let activeDurationSeconds: Double
    let activeRatio: Double
    let nonFiniteSamples: Int
    let channelLevels: [ChannelLevel]
    let decodable: Bool
    let isNonSilent: Bool
}

struct VerificationReport: Codable {
    let passed: Bool
    let exitCode: Int32
    let summary: String
    let failures: [String]
    let notes: [String]
    let filePath: String
    let fileSizeBytes: Int64
    let expectedMode: String
    let containerDurationSeconds: Double?
    let durationDeltaSeconds: Double?
    let isPlayable: Bool
    let thresholds: ThresholdReport
    let video: VideoReport?
    let audio: AudioReport?
}

struct ThresholdReport: Codable {
    let minDurationSeconds: Double
    let peakThresholdDBFS: Double
    let rmsThresholdDBFS: Double
    let minActiveSeconds: Double
    let requireAudioTrackInSilentMode: Bool
}

// MARK: - Helpers

func fourCCString(_ code: FourCharCode) -> String {
    let bytes: [UInt8] = [
        UInt8((code >> 24) & 0xFF),
        UInt8((code >> 16) & 0xFF),
        UInt8((code >> 8) & 0xFF),
        UInt8(code & 0xFF),
    ]
    let chars = bytes.map { b -> Character in
        if b >= 32 && b <= 126 {
            return Character(UnicodeScalar(b))
        }
        return "?"
    }
    return String(chars).trimmingCharacters(in: .whitespaces)
}

func linearToDBFS(_ linear: Double) -> Double? {
    guard linear > 0, linear.isFinite else { return nil }
    return 20.0 * log10(linear)
}

func dbfsToLinear(_ dbfs: Double) -> Double {
    return pow(10.0, dbfs / 20.0)
}

func formatDB(_ value: Double?) -> String {
    guard let value = value, value.isFinite else { return "-inf dBFS" }
    return String(format: "%.2f dBFS", value)
}

func formatSeconds(_ value: Double?) -> String {
    guard let value = value, value.isFinite else { return "N/A" }
    return String(format: "%.3f s", value)
}

func validSeconds(_ time: CMTime) -> Double? {
    guard time.isValid, !time.isIndefinite, !time.isNegativeInfinity, !time.isPositiveInfinity else {
        return nil
    }
    let sec = CMTimeGetSeconds(time)
    return sec.isFinite ? sec : nil
}

func printUsage(to stream: UnsafeMutablePointer<FILE> = stdout) {
    let text = """
    Lumare Media Verifier (Swift + AVFoundation)

    用法:
      verify_media <mp4_path> <audio|silent> [options]
      verify_media --input <mp4_path> --mode <audio|silent> [options]

    参数:
      <mp4_path>                      待验证的 MP4/MOV 文件路径
      <audio|silent>                  预期音频模式：
                                        audio  - 必须含视频轨和音轨，且音轨有实际非静音样本
                                        silent - 必须含可解码视频轨；无音轨或音轨全静音均通过

    选项:
      --input <path>                  指定媒体文件路径
      --mode <audio|silent>           指定预期模式（别名 --expect）
      --min-duration <sec>            最小有效时长，单位秒（默认: 0.1）
      --peak-threshold-dbfs <dB>      非静音峰值阈值 dBFS（默认: -45.0）
      --rms-threshold-dbfs <dB>       非静音 50ms 窗口 RMS 阈值 dBFS（默认: -50.0）
      --min-active-seconds <sec>      audio 模式下最小非静音时长，单位秒（默认: 0.05）
      --require-audio-track           silent 模式下仍要求存在音轨（且音轨为静音）
      --json                          以 JSON 格式输出完整报告
      -h, --help                      显示此帮助信息

    退出码:
      0  验证通过
      1  命令行参数错误
      2  文件不存在、不可读或容器损坏
      3  有效时长检查失败（时长无效或低于最小阈值）
      4  视频轨缺失或视频解码失败
      5  音轨缺失（audio 模式或指定 --require-audio-track）或音频解码失败
      6  音量预期不匹配（audio 模式检测到静音，或 silent 模式检测到非静音声音）
    """
    fputs(text + "\n", stream)
}

enum ParseError: Error {
    case help
    case invalid(String)
}

func parseArgs(_ args: [String]) -> Result<Config, ParseError> {
    if args.isEmpty || args.contains("-h") || args.contains("--help") {
        return .failure(.help)
    }

    var positional: [String] = []
    var inputPath: String?
    var mode: ExpectedMode?
    var minDuration = 0.1
    var peakThreshold = -45.0
    var rmsThreshold = -50.0
    var minActiveSeconds = 0.05
    var requireAudioTrack = false
    var jsonOutput = false

    var i = 0
    while i < args.count {
        let arg = args[i]
        func nextValue(_ flag: String) -> Result<String, ParseError> {
            i += 1
            guard i < args.count else {
                return .failure(.invalid("选项 \(flag) 缺少参数值"))
            }
            return .success(args[i])
        }

        switch arg {
        case "--input", "-i":
            switch nextValue(arg) {
            case .success(let v): inputPath = v
            case .failure(let e): return .failure(e)
            }
        case "--mode", "--expect", "-m":
            switch nextValue(arg) {
            case .success(let v):
                guard let parsed = ExpectedMode(rawValue: v.lowercased()) else {
                    return .failure(.invalid("无效模式 '\(v)'，仅支持 audio 或 silent"))
                }
                mode = parsed
            case .failure(let e): return .failure(e)
            }
        case "--min-duration":
            switch nextValue(arg) {
            case .success(let v):
                guard let d = Double(v), d > 0 else {
                    return .failure(.invalid("--min-duration 必须为正数，收到 '\(v)'"))
                }
                minDuration = d
            case .failure(let e): return .failure(e)
            }
        case "--peak-threshold-dbfs":
            switch nextValue(arg) {
            case .success(let v):
                guard let d = Double(v), d <= 0 else {
                    return .failure(.invalid("--peak-threshold-dbfs 必须为 <= 0 的数值，收到 '\(v)'"))
                }
                peakThreshold = d
            case .failure(let e): return .failure(e)
            }
        case "--rms-threshold-dbfs":
            switch nextValue(arg) {
            case .success(let v):
                guard let d = Double(v), d <= 0 else {
                    return .failure(.invalid("--rms-threshold-dbfs 必须为 <= 0 的数值，收到 '\(v)'"))
                }
                rmsThreshold = d
            case .failure(let e): return .failure(e)
            }
        case "--min-active-seconds":
            switch nextValue(arg) {
            case .success(let v):
                guard let d = Double(v), d >= 0 else {
                    return .failure(.invalid("--min-active-seconds 必须为 >= 0 的数值，收到 '\(v)'"))
                }
                minActiveSeconds = d
            case .failure(let e): return .failure(e)
            }
        case "--require-audio-track":
            requireAudioTrack = true
        case "--json":
            jsonOutput = true
        default:
            if arg.hasPrefix("-") {
                return .failure(.invalid("未知选项: \(arg)"))
            }
            positional.append(arg)
        }
        i += 1
    }

    if inputPath == nil, !positional.isEmpty {
        inputPath = positional.removeFirst()
    }
    if mode == nil, !positional.isEmpty {
        let raw = positional.removeFirst().lowercased()
        guard let parsed = ExpectedMode(rawValue: raw) else {
            return .failure(.invalid("无效模式 '\(raw)'，仅支持 audio 或 silent"))
        }
        mode = parsed
    }
    if !positional.isEmpty {
        return .failure(.invalid("多余的位置参数: \(positional.joined(separator: ", "))"))
    }

    guard let finalPath = inputPath, !finalPath.isEmpty else {
        return .failure(.invalid("缺少 MP4 文件路径"))
    }
    guard let finalMode = mode else {
        return .failure(.invalid("缺少预期模式（audio 或 silent）"))
    }

    return .success(
        Config(
            inputPath: finalPath,
            mode: finalMode,
            minDurationSeconds: minDuration,
            peakThresholdDBFS: peakThreshold,
            rmsThresholdDBFS: rmsThreshold,
            minActiveSeconds: minActiveSeconds,
            requireAudioTrackInSilentMode: requireAudioTrack,
            jsonOutput: jsonOutput
        )
    )
}

// MARK: - Video Validation

func inspectAndDecodeVideo(
    asset: AVURLAsset,
    tracks: [AVAssetTrack],
    containerDuration: Double,
    frameLimit: Int
) async -> (report: VideoReport?, failure: String?) {
    guard let track = tracks.first else {
        return (nil, "未找到视频轨（video track = 0）")
    }

    do {
        let timeRange = try await track.load(.timeRange)
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let nominalFPS = Double(try await track.load(.nominalFrameRate))
        let formatDescriptions = try await track.load(.formatDescriptions)

        let transformed = naturalSize.applying(preferredTransform)
        let width = Int(round(abs(transformed.width)))
        let height = Int(round(abs(transformed.height)))

        var codec = "unknown"
        if let firstDesc = formatDescriptions.first {
            codec = fourCCString(CMFormatDescriptionGetMediaSubType(firstDesc))
        }

        let trackDuration = validSeconds(timeRange.duration) ?? 0.0

        // 1. Sequential decode via AVAssetReader (forces real decompression into BGRA pixel buffers)
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return (
                VideoReport(
                    trackCount: tracks.count,
                    codec: codec,
                    width: width,
                    height: height,
                    nominalFrameRate: nominalFPS,
                    durationSeconds: trackDuration,
                    sequentialFramesDecoded: 0,
                    seekProbesAttempted: 0,
                    seekProbesSucceeded: 0,
                    decodable: false
                ),
                "无法为视频轨添加 AVAssetReaderTrackOutput"
            )
        }
        reader.add(output)
        guard reader.startReading() else {
            let errDesc = reader.error?.localizedDescription ?? "未知错误"
            return (
                VideoReport(
                    trackCount: tracks.count,
                    codec: codec,
                    width: width,
                    height: height,
                    nominalFrameRate: nominalFPS,
                    durationSeconds: trackDuration,
                    sequentialFramesDecoded: 0,
                    seekProbesAttempted: 0,
                    seekProbesSucceeded: 0,
                    decodable: false
                ),
                "视频解码器启动失败: \(errDesc)"
            )
        }

        var decodedCount = 0
        var lastPTS: Double?
        while decodedCount < frameLimit {
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                break
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                reader.cancelReading()
                return (
                    VideoReport(
                        trackCount: tracks.count,
                        codec: codec,
                        width: width,
                        height: height,
                        nominalFrameRate: nominalFPS,
                        durationSeconds: trackDuration,
                        sequentialFramesDecoded: decodedCount,
                        seekProbesAttempted: 0,
                        seekProbesSucceeded: 0,
                        decodable: false
                    ),
                    "视频帧缺少有效 CVPixelBuffer"
                )
            }
            let pbWidth = CVPixelBufferGetWidth(pixelBuffer)
            let pbHeight = CVPixelBufferGetHeight(pixelBuffer)
            if pbWidth <= 0 || pbHeight <= 0 {
                reader.cancelReading()
                return (
                    VideoReport(
                        trackCount: tracks.count,
                        codec: codec,
                        width: width,
                        height: height,
                        nominalFrameRate: nominalFPS,
                        durationSeconds: trackDuration,
                        sequentialFramesDecoded: decodedCount,
                        seekProbesAttempted: 0,
                        seekProbesSucceeded: 0,
                        decodable: false
                    ),
                    "解码出的视频帧尺寸无效（\(pbWidth)x\(pbHeight)）"
                )
            }
            if let pts = validSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) {
                lastPTS = pts
            }
            decodedCount += 1
        }

        if reader.status == .reading {
            reader.cancelReading()
        } else if reader.status == .failed {
            let errDesc = reader.error?.localizedDescription ?? "未知错误"
            return (
                VideoReport(
                    trackCount: tracks.count,
                    codec: codec,
                    width: width,
                    height: height,
                    nominalFrameRate: nominalFPS,
                    durationSeconds: trackDuration,
                    sequentialFramesDecoded: decodedCount,
                    seekProbesAttempted: 0,
                    seekProbesSucceeded: 0,
                    decodable: false
                ),
                "视频顺序解码失败: \(errDesc)"
            )
        }
        _ = lastPTS

        // 2. Random-access seek decode probes (start, middle, near-end) via AVAssetImageGenerator
        let effectiveDuration = max(trackDuration, containerDuration)
        var probeSeconds: [Double] = [0.0]
        if effectiveDuration > 0.3 {
            probeSeconds.append(effectiveDuration * 0.5)
            probeSeconds.append(max(0.0, effectiveDuration - 0.1))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        var seekSucceeded = 0
        var seekErrors: [String] = []
        for sec in probeSeconds {
            let t = CMTime(seconds: sec, preferredTimescale: 600)
            do {
                let (cgImage, _) = try await generator.image(at: t)
                if cgImage.width > 0 && cgImage.height > 0 {
                    seekSucceeded += 1
                } else {
                    seekErrors.append("t=\(String(format: "%.2f", sec))s 图像尺寸为 0")
                }
            } catch {
                seekErrors.append("t=\(String(format: "%.2f", sec))s \(error.localizedDescription)")
            }
        }

        let decodable = decodedCount > 0 && seekSucceeded == probeSeconds.count
        let report = VideoReport(
            trackCount: tracks.count,
            codec: codec,
            width: width,
            height: height,
            nominalFrameRate: nominalFPS,
            durationSeconds: trackDuration,
            sequentialFramesDecoded: decodedCount,
            seekProbesAttempted: probeSeconds.count,
            seekProbesSucceeded: seekSucceeded,
            decodable: decodable
        )

        if decodedCount == 0 {
            return (report, "视频轨未能解码出任何视频帧")
        }
        if seekSucceeded < probeSeconds.count {
            return (report, "视频关键时间点解码失败（\(seekSucceeded)/\(probeSeconds.count)）：\(seekErrors.joined(separator: "; "))")
        }
        return (report, nil)
    } catch {
        return (nil, "读取视频轨属性失败: \(error.localizedDescription)")
    }
}

// MARK: - Audio Validation

func inspectAndDecodeAudio(
    asset: AVURLAsset,
    tracks: [AVAssetTrack],
    config: Config
) async -> (report: AudioReport?, failure: String?) {
    guard let track = tracks.first else {
        return (
            AudioReport(
                trackCount: 0,
                codec: nil,
                sampleRateHz: nil,
                channels: nil,
                trackDurationSeconds: nil,
                decodedFrames: 0,
                decodedDurationSeconds: 0,
                peakLinear: 0,
                peakDBFS: nil,
                overallRMSLinear: 0,
                overallRMSDBFS: nil,
                maxWindowRMSLinear: 0,
                maxWindowRMSDBFS: nil,
                windowSizeMs: 50,
                totalWindows: 0,
                activeWindows: 0,
                activeDurationSeconds: 0,
                activeRatio: 0,
                nonFiniteSamples: 0,
                channelLevels: [],
                decodable: false,
                isNonSilent: false
            ),
            nil
        )
    }

    do {
        let timeRange = try await track.load(.timeRange)
        let formatDescriptions = try await track.load(.formatDescriptions)
        let trackDuration = validSeconds(timeRange.duration)

        var codec: String?
        var sampleRate: Double?
        var channels: Int?

        if let firstDesc = formatDescriptions.first {
            codec = fourCCString(CMFormatDescriptionGetMediaSubType(firstDesc))
            if let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc) {
                let asbd = asbdPtr.pointee
                if asbd.mSampleRate > 0 {
                    sampleRate = asbd.mSampleRate
                }
                if asbd.mChannelsPerFrame > 0 {
                    channels = Int(asbd.mChannelsPerFrame)
                }
            }
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false

        guard reader.canAdd(output) else {
            return (nil, "无法为音轨添加 AVAssetReaderTrackOutput")
        }
        reader.add(output)
        guard reader.startReading() else {
            let errDesc = reader.error?.localizedDescription ?? "未知错误"
            return (nil, "音频解码器启动失败: \(errDesc)")
        }

        let windowSizeMs = 50
        let rmsThresholdLinear = dbfsToLinear(config.rmsThresholdDBFS)
        let peakThresholdLinear = dbfsToLinear(config.peakThresholdDBFS)

        var detectedSampleRate = sampleRate ?? 0.0
        var detectedChannels = channels ?? 0

        var totalFrames = 0
        var peakLinear = 0.0
        var totalSumSquares = 0.0
        var nonFiniteSamples = 0

        var channelPeaks: [Double] = []
        var channelSumSquares: [Double] = []

        var windowFramesTarget = 0
        var windowFramesAccum = 0
        var windowSumSquares = 0.0
        var windowPeak = 0.0
        var maxWindowRMS = 0.0
        var totalWindows = 0
        var activeWindows = 0
        var activeFrames = 0

        func flushWindow(channelsCount: Int) {
            guard windowFramesAccum > 0, channelsCount > 0 else { return }
            let denom = Double(windowFramesAccum * channelsCount)
            let wRMS = sqrt(windowSumSquares / denom)
            if wRMS > maxWindowRMS {
                maxWindowRMS = wRMS
            }
            totalWindows += 1
            if wRMS >= rmsThresholdLinear && windowPeak >= peakThresholdLinear {
                activeWindows += 1
                activeFrames += windowFramesAccum
            }
            windowFramesAccum = 0
            windowSumSquares = 0.0
            windowPeak = 0.0
        }

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
               let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) {
                let asbd = asbdPtr.pointee
                if detectedSampleRate <= 0, asbd.mSampleRate > 0 {
                    detectedSampleRate = asbd.mSampleRate
                }
                if detectedChannels <= 0, asbd.mChannelsPerFrame > 0 {
                    detectedChannels = Int(asbd.mChannelsPerFrame)
                }
            }

            let chCount = max(1, detectedChannels)
            if channelPeaks.count != chCount {
                channelPeaks = Array(repeating: 0.0, count: chCount)
                channelSumSquares = Array(repeating: 0.0, count: chCount)
            }
            if windowFramesTarget == 0 {
                let sr = detectedSampleRate > 0 ? detectedSampleRate : 48000.0
                windowFramesTarget = max(1, Int((sr * Double(windowSizeMs) / 1000.0).rounded()))
            }

            var neededSize = 0
            CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: &neededSize,
                bufferListOut: nil,
                bufferListSize: 0,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: 0,
                blockBufferOut: nil
            )
            let allocSize = max(neededSize, MemoryLayout<AudioBufferList>.size)
            let rawPtr = UnsafeMutableRawPointer.allocate(
                byteCount: allocSize,
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { rawPtr.deallocate() }
            let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)

            var blockBuffer: CMBlockBuffer?
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: ablPtr,
                bufferListSize: allocSize,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                blockBufferOut: &blockBuffer
            )

            guard status == noErr else {
                reader.cancelReading()
                return (nil, "提取音频 PCM 缓冲区失败（OSStatus=\(status)）")
            }

            let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
            for audioBuf in buffers {
                guard let mData = audioBuf.mData, audioBuf.mDataByteSize > 0 else { continue }
                let floatCount = Int(audioBuf.mDataByteSize) / MemoryLayout<Float>.size
                let samples = mData.assumingMemoryBound(to: Float.self)
                let framesInBuf = floatCount / chCount

                for f in 0..<framesInBuf {
                    let base = f * chCount
                    for c in 0..<chCount {
                        let raw = samples[base + c]
                        guard raw.isFinite else {
                            nonFiniteSamples += 1
                            continue
                        }
                        let v = Double(raw)
                        let absV = abs(v)
                        let sq = v * v

                        if absV > peakLinear { peakLinear = absV }
                        if absV > windowPeak { windowPeak = absV }
                        if absV > channelPeaks[c] { channelPeaks[c] = absV }

                        totalSumSquares += sq
                        windowSumSquares += sq
                        channelSumSquares[c] += sq
                    }
                    totalFrames += 1
                    windowFramesAccum += 1

                    if windowFramesAccum >= windowFramesTarget {
                        flushWindow(channelsCount: chCount)
                    }
                }
            }
        }

        if reader.status == .failed {
            let errDesc = reader.error?.localizedDescription ?? "未知错误"
            return (nil, "音频解码过程中出错: \(errDesc)")
        }

        let finalChannels = detectedChannels > 0 ? detectedChannels : (channels ?? 0)
        let finalSampleRate = detectedSampleRate > 0 ? detectedSampleRate : (sampleRate ?? 0.0)

        if windowFramesAccum > 0 && finalChannels > 0 {
            flushWindow(channelsCount: finalChannels)
        }

        let decodedDuration = finalSampleRate > 0 ? Double(totalFrames) / finalSampleRate : 0.0
        let totalSamples = Double(totalFrames * max(1, finalChannels))
        let overallRMS = totalSamples > 0 ? sqrt(totalSumSquares / totalSamples) : 0.0
        let peakDBFS = linearToDBFS(peakLinear)
        let overallRMSDBFS = linearToDBFS(overallRMS)
        let maxWindowRMSDBFS = linearToDBFS(maxWindowRMS)

        let activeDuration = finalSampleRate > 0 ? Double(activeFrames) / finalSampleRate : 0.0
        let activeRatio = totalFrames > 0 ? Double(activeFrames) / Double(totalFrames) : 0.0

        var channelLevels: [ChannelLevel] = []
        if finalChannels > 0 && totalFrames > 0 {
            for c in 0..<min(finalChannels, channelPeaks.count) {
                let cRMS = sqrt(channelSumSquares[c] / Double(totalFrames))
                channelLevels.append(
                    ChannelLevel(
                        channel: c + 1,
                        peakDBFS: linearToDBFS(channelPeaks[c]),
                        rmsDBFS: linearToDBFS(cRMS)
                    )
                )
            }
        }

        let requiredActive = min(config.minActiveSeconds, decodedDuration)
        let peakExceeds = (peakDBFS ?? -.infinity) >= config.peakThresholdDBFS
        let rmsExceeds = (maxWindowRMSDBFS ?? -.infinity) >= config.rmsThresholdDBFS
        let activeExceeds = activeWindows > 0 && (activeDuration + 1e-6 >= requiredActive)
        let isNonSilent = peakExceeds && rmsExceeds && activeExceeds

        let decodable = totalFrames > 0 && finalSampleRate > 0 && finalChannels > 0
        let report = AudioReport(
            trackCount: tracks.count,
            codec: codec,
            sampleRateHz: finalSampleRate > 0 ? finalSampleRate : nil,
            channels: finalChannels > 0 ? finalChannels : nil,
            trackDurationSeconds: trackDuration,
            decodedFrames: totalFrames,
            decodedDurationSeconds: decodedDuration,
            peakLinear: peakLinear,
            peakDBFS: peakDBFS,
            overallRMSLinear: overallRMS,
            overallRMSDBFS: overallRMSDBFS,
            maxWindowRMSLinear: maxWindowRMS,
            maxWindowRMSDBFS: maxWindowRMSDBFS,
            windowSizeMs: windowSizeMs,
            totalWindows: totalWindows,
            activeWindows: activeWindows,
            activeDurationSeconds: activeDuration,
            activeRatio: activeRatio,
            nonFiniteSamples: nonFiniteSamples,
            channelLevels: channelLevels,
            decodable: decodable,
            isNonSilent: isNonSilent
        )

        if !decodable {
            return (report, "音轨未能解码出有效 PCM 样本（frames=\(totalFrames), sampleRate=\(finalSampleRate), channels=\(finalChannels)）")
        }

        return (report, nil)
    } catch {
        return (nil, "读取音轨属性失败: \(error.localizedDescription)")
    }
}

// MARK: - Main Verification Flow

func verify(config: Config) async -> VerificationReport {
    let thresholds = ThresholdReport(
        minDurationSeconds: config.minDurationSeconds,
        peakThresholdDBFS: config.peakThresholdDBFS,
        rmsThresholdDBFS: config.rmsThresholdDBFS,
        minActiveSeconds: config.minActiveSeconds,
        requireAudioTrackInSilentMode: config.requireAudioTrackInSilentMode
    )

    let url = URL(fileURLWithPath: config.inputPath).standardizedFileURL
    let fm = FileManager.default

    func fail(
        code: ExitCode,
        summary: String,
        failures: [String],
        notes: [String] = [],
        fileSize: Int64 = 0,
        containerDuration: Double? = nil,
        durationDelta: Double? = nil,
        isPlayable: Bool = false,
        video: VideoReport? = nil,
        audio: AudioReport? = nil
    ) -> VerificationReport {
        return VerificationReport(
            passed: false,
            exitCode: code.rawValue,
            summary: summary,
            failures: failures,
            notes: notes,
            filePath: url.path,
            fileSizeBytes: fileSize,
            expectedMode: config.mode.rawValue,
            containerDurationSeconds: containerDuration,
            durationDeltaSeconds: durationDelta,
            isPlayable: isPlayable,
            thresholds: thresholds,
            video: video,
            audio: audio
        )
    }

    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
        return fail(
            code: .unreadableFile,
            summary: "文件不存在或不是普通文件",
            failures: ["路径不存在或为目录: \(url.path)"]
        )
    }

    let fileSize: Int64
    do {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    } catch {
        return fail(
            code: .unreadableFile,
            summary: "无法读取文件属性",
            failures: [error.localizedDescription]
        )
    }

    guard fileSize > 0 else {
        return fail(
            code: .unreadableFile,
            summary: "文件为空（0 字节）",
            failures: ["文件大小为 0 字节，无法作为 MP4 解析"],
            fileSize: 0
        )
    }

    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

    let isPlayable: Bool
    let containerDurationCM: CMTime
    let videoTracks: [AVAssetTrack]
    let audioTracks: [AVAssetTrack]

    do {
        isPlayable = try await asset.load(.isPlayable)
        containerDurationCM = try await asset.load(.duration)
        videoTracks = try await asset.loadTracks(withMediaType: .video)
        audioTracks = try await asset.loadTracks(withMediaType: .audio)
    } catch {
        return fail(
            code: .unreadableFile,
            summary: "无法解析媒体容器",
            failures: ["AVFoundation 加载失败: \(error.localizedDescription)"],
            fileSize: fileSize
        )
    }

    let containerDuration = validSeconds(containerDurationCM)
    var failures: [String] = []
    var notes: [String] = []
    var primaryExitCode: ExitCode?

    func recordFailure(_ code: ExitCode, _ message: String) {
        failures.append(message)
        if primaryExitCode == nil {
            primaryExitCode = code
        }
    }

    if !isPlayable {
        recordFailure(.unreadableFile, "媒体容器不可播放（isPlayable = false）")
    }

    if let dur = containerDuration {
        if dur < config.minDurationSeconds {
            recordFailure(
                .invalidDuration,
                String(format: "容器有效时长不足：%.3fs < %.3fs", dur, config.minDurationSeconds)
            )
        }
    } else {
        recordFailure(.invalidDuration, "容器时长无效（NaN / Indefinite）")
    }

    // Video inspection & decode
    let videoResult = await inspectAndDecodeVideo(
        asset: asset,
        tracks: videoTracks,
        containerDuration: containerDuration ?? 0.0,
        frameLimit: config.videoSequentialFrameLimit
    )

    if let videoFailure = videoResult.failure {
        recordFailure(.videoValidationFailed, videoFailure)
    } else if let vReport = videoResult.report {
        if vReport.durationSeconds < config.minDurationSeconds {
            recordFailure(
                .invalidDuration,
                String(format: "视频轨时长不足：%.3fs < %.3fs", vReport.durationSeconds, config.minDurationSeconds)
            )
        }
        if vReport.width <= 0 || vReport.height <= 0 {
            recordFailure(.videoValidationFailed, "视频分辨率无效：\(vReport.width)x\(vReport.height)")
        }
    }

    // Audio inspection & decode
    let audioResult = await inspectAndDecodeAudio(
        asset: asset,
        tracks: audioTracks,
        config: config
    )

    var durationDelta: Double?
    if let vDur = videoResult.report?.durationSeconds,
       let aDur = audioResult.report?.trackDurationSeconds {
        durationDelta = abs(aDur - vDur)
    }

    switch config.mode {
    case .audio:
        if audioTracks.isEmpty {
            recordFailure(.audioTrackOrDecodeFailed, "预期 audio 模式，但文件不含音轨（audio track = 0）")
        } else if let audioFailure = audioResult.failure {
            recordFailure(.audioTrackOrDecodeFailed, audioFailure)
        } else if let aReport = audioResult.report {
            if let aDur = aReport.trackDurationSeconds {
                if aDur < config.minDurationSeconds {
                    recordFailure(
                        .invalidDuration,
                        String(format: "音轨时长不足：%.3fs < %.3fs", aDur, config.minDurationSeconds)
                    )
                }
            } else {
                recordFailure(.invalidDuration, "音轨时长无效")
            }

            if aReport.decodedDurationSeconds < config.minDurationSeconds {
                recordFailure(
                    .invalidDuration,
                    String(format: "解码音频时长不足：%.3fs < %.3fs", aReport.decodedDurationSeconds, config.minDurationSeconds)
                )
            }

            if !aReport.isNonSilent {
                recordFailure(
                    .audioLevelMismatch,
                    "预期 audio 模式，但音轨未检测到有效非静音样本（峰值 \(formatDB(aReport.peakDBFS))，最大50ms窗口RMS \(formatDB(aReport.maxWindowRMSDBFS))，有效发声时长 \(formatSeconds(aReport.activeDurationSeconds))）"
                )
            } else {
                notes.append("音轨包含有效非静音样本，符合 audio 模式预期")
            }
        }

    case .silent:
        if audioTracks.isEmpty {
            if config.requireAudioTrackInSilentMode {
                recordFailure(.audioTrackOrDecodeFailed, "已启用 --require-audio-track，但文件不含音轨")
            } else {
                notes.append("文件不含音轨（video-only），符合 silent 模式预期")
            }
        } else if let audioFailure = audioResult.failure {
            recordFailure(.audioTrackOrDecodeFailed, audioFailure)
        } else if let aReport = audioResult.report {
            if let aDur = aReport.trackDurationSeconds, aDur < config.minDurationSeconds {
                recordFailure(
                    .invalidDuration,
                    String(format: "静音音轨时长不足：%.3fs < %.3fs", aDur, config.minDurationSeconds)
                )
            }
            let peakAbove = (aReport.peakDBFS ?? -.infinity) >= config.peakThresholdDBFS
            let rmsAbove = (aReport.maxWindowRMSDBFS ?? -.infinity) >= config.rmsThresholdDBFS
            if aReport.isNonSilent || (peakAbove && rmsAbove) {
                recordFailure(
                    .audioLevelMismatch,
                    "预期 silent 模式，但音轨检测到非静音声音（峰值 \(formatDB(aReport.peakDBFS))，最大50ms窗口RMS \(formatDB(aReport.maxWindowRMSDBFS))，活跃窗口 \(aReport.activeWindows)/\(aReport.totalWindows)）"
                )
            } else {
                notes.append("音轨存在且所有样本低于静音阈值，符合 silent 模式预期")
            }
        }
    }

    if let delta = durationDelta, delta > 0.25 {
        notes.append(String(format: "提示：音视频轨时长差为 %.3fs（常见于容器截断或编码缓冲）", delta))
    }

    if let exitCode = primaryExitCode {
        return VerificationReport(
            passed: false,
            exitCode: exitCode.rawValue,
            summary: "FAIL (exit \(exitCode.rawValue)): \(failures.first ?? "验证失败")",
            failures: failures,
            notes: notes,
            filePath: url.path,
            fileSizeBytes: fileSize,
            expectedMode: config.mode.rawValue,
            containerDurationSeconds: containerDuration,
            durationDeltaSeconds: durationDelta,
            isPlayable: isPlayable,
            thresholds: thresholds,
            video: videoResult.report,
            audio: audioResult.report
        )
    }

    return VerificationReport(
        passed: true,
        exitCode: ExitCode.passed.rawValue,
        summary: "PASS: 媒体验证通过（模式=\(config.mode.rawValue)）",
        failures: [],
        notes: notes,
        filePath: url.path,
        fileSizeBytes: fileSize,
        expectedMode: config.mode.rawValue,
        containerDurationSeconds: containerDuration,
        durationDeltaSeconds: durationDelta,
        isPlayable: isPlayable,
        thresholds: thresholds,
        video: videoResult.report,
        audio: audioResult.report
    )
}

// MARK: - Output Formatting

func printHumanReport(_ report: VerificationReport) {
    let statusTag = report.passed ? "[PASS]" : "[FAIL]"
    print("\(statusTag) \(report.summary)")
    print("  文件: \(report.filePath) (\(report.fileSizeBytes) bytes)")
    print("  预期模式: \(report.expectedMode) | 容器可播放: \(report.isPlayable ? "是" : "否") | 容器时长: \(formatSeconds(report.containerDurationSeconds))")
    if let delta = report.durationDeltaSeconds {
        print("  音视频轨时长差: \(formatSeconds(delta))")
    }

    if let v = report.video {
        print("  视频轨: \(v.trackCount) 条 | 编码: \(v.codec) | 分辨率: \(v.width)x\(v.height) | 帧率: \(String(format: "%.2f", v.nominalFrameRate)) fps | 时长: \(formatSeconds(v.durationSeconds))")
        print("  视频解码: \(v.decodable ? "通过" : "失败") (顺序解码 \(v.sequentialFramesDecoded) 帧, 关键点探针 \(v.seekProbesSucceeded)/\(v.seekProbesAttempted))")
    } else {
        print("  视频轨: 无")
    }

    if let a = report.audio {
        if a.trackCount == 0 {
            print("  音频轨: 无 (0 条)")
        } else {
            let srStr = a.sampleRateHz.map { String(format: "%.0f Hz", $0) } ?? "N/A"
            let chStr = a.channels.map { "\($0) ch" } ?? "N/A"
            let codecStr = a.codec ?? "unknown"
            print("  音频轨: \(a.trackCount) 条 | 编码: \(codecStr) | 声道/采样率: \(chStr) / \(srStr) | 轨时长: \(formatSeconds(a.trackDurationSeconds))")
            print("  音频解码: \(a.decodable ? "通过" : "失败") | PCM 帧数: \(a.decodedFrames) | 解码时长: \(formatSeconds(a.decodedDurationSeconds))")
            print("  音量指标: 峰值 \(formatDB(a.peakDBFS)) | 全局RMS \(formatDB(a.overallRMSDBFS)) | 最大50ms窗口RMS \(formatDB(a.maxWindowRMSDBFS))")
            print("  非静音统计: \(a.activeWindows)/\(a.totalWindows) 窗口活跃 | 有效发声时长 \(formatSeconds(a.activeDurationSeconds)) (\(String(format: "%.1f%%", a.activeRatio * 100.0))) | 判定: \(a.isNonSilent ? "有声" : "静音")")
            if !a.channelLevels.isEmpty {
                let chSummary = a.channelLevels.map { ch in
                    "CH\(ch.channel)(峰值 \(formatDB(ch.peakDBFS)), RMS \(formatDB(ch.rmsDBFS)))"
                }.joined(separator: " | ")
                print("  分声道音量: \(chSummary)")
            }
        }
    }

    if !report.notes.isEmpty {
        for note in report.notes {
            print("  说明: \(note)")
        }
    }

    if !report.failures.isEmpty {
        print("  失败原因:")
        for reason in report.failures {
            print("    - \(reason)")
        }
    }
    print("  退出码: \(report.exitCode)")
}

// MARK: - Entry Point

let cliArgs = Array(CommandLine.arguments.dropFirst())
switch parseArgs(cliArgs) {
case .failure(let error):
    switch error {
    case .help:
        printUsage(to: stdout)
        exit(ExitCode.passed.rawValue)
    case .invalid(let message):
        fputs("参数错误: \(message)\n\n", stderr)
        printUsage(to: stderr)
        exit(ExitCode.invalidArguments.rawValue)
    }
case .success(let config):
    let report = await verify(config: config)
    if config.jsonOutput {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let jsonStr = String(data: data, encoding: .utf8) {
            print(jsonStr)
        } else {
            fputs("JSON 序列化失败\n", stderr)
            exit(ExitCode.invalidArguments.rawValue)
        }
    } else {
        printHumanReport(report)
    }
    exit(report.exitCode)
}
