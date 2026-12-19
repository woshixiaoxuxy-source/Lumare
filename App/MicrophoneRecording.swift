import AVFoundation
@preconcurrency import ScreenCaptureKit

private enum RecordingError: LocalizedError {
    case audio, video
    var errorDescription: String? {
        switch self {
        case .audio: return "无法转换或写入录音，请检查麦克风设备。"
        case .video: return "无法写入录屏画面，请检查分辨率和可用空间。"
        }
    }
}

// Keep a separate converter per source. Microphones may deliver mono, 44.1 kHz
// or integer PCM even when system audio is configured for stereo 48 kHz.
private struct StereoConverter {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var converter: AVAudioConverter?

    mutating func convert(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let description = sample.formatDescription,
              let input = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description),
                                           frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { throw RecordingError.audio }
        input.frameLength = input.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                           into: input.mutableAudioBufferList) == noErr else {
            throw RecordingError.audio
        }
        if input.format == Self.format { return input }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: Self.format)
            if input.format.channelCount == 1 { converter?.channelMap = [0, 0] }
        }
        let capacity = ceil(Double(sample.numSamples) * 48000 / input.format.sampleRate) + 256
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format,
                                                          frameCapacity: AVAudioFrameCount(capacity))
        else { throw RecordingError.audio }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return input
        }
        guard result != .error else { throw error ?? RecordingError.audio }
        return output
    }
}

// All mutable state, including stop, runs on the same serial sample queue.
final class MicrophoneRecording: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "Lumare.microphone", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private let sessionID: UInt64
    private let event: @Sendable (CaptureEngineEvent) -> Void
    private var mic = StereoConverter()
    private var system = StereoConverter()
    private var origin: CMTime?
    private var closed = false
    private var audioEnd = 0
    private var cursor = 0
    private var blocks: [Int: AVAudioPCMBuffer] = [:]
    private var level: Float = 1
    private let frames = 480

    init(url: URL, width: Int, height: Int, sessionID: UInt64,
         event: @escaping @Sendable (CaptureEngineEvent) -> Void) throws {
        self.sessionID = sessionID
        self.event = event
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000
        ])
        super.init()
        for input in [video, audio] {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingError.video }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? RecordingError.video }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            guard let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let attachments = list.first,
                  let status = attachments[SCStreamFrameInfo.status] as? Int,
                  status == SCFrameStatus.complete.rawValue else { return }
        }
        append(sample, type: type)
    }

    func append(_ sample: CMSampleBuffer, type: SCStreamOutputType) {
        guard !closed, sample.isValid, sample.dataReadiness == .ready,
              sample.presentationTimeStamp.isNumeric else { return }
        do {
            if type == .screen {
                guard sample.imageBuffer != nil, video.isReadyForMoreMediaData else {
                    if let error = writer.error { throw error }
                    return
                }
                let first = origin == nil
                if first {
                    origin = sample.presentationTimeStamp
                    writer.startSession(atSourceTime: sample.presentationTimeStamp)
                }
                guard video.append(sample) else { throw writer.error ?? RecordingError.video }
                if first { event(.didStartRecording(sessionID: sessionID)) }
            } else if let origin, sample.numSamples > 0, type == .microphone || type == .audio {
                let offset = Int((sample.presentationTimeStamp - origin).convertScale(48000, method: .default).value)
                let isMic = type == .microphone
                let pcm = try isMic ? mic.convert(sample) : system.convert(sample)
                try mix(pcm, at: offset, gain: isMic ? 4 : 1)
                // Allow 200 ms for either source to arrive out of order.
                try flush(until: audioEnd - 9600)
            }
        } catch { fail(error) }
    }

    private func mix(_ pcm: AVAudioPCMBuffer, at offset: Int, gain: Float) throws {
        let end = offset + Int(pcm.frameLength)
        var position = max(cursor, offset)
        guard position < end else { return }
        if position - cursor > 48000 {
            try flush(until: audioEnd, final: true)
            cursor = position / frames * frames
        }
        while position < end {
            let key = position / frames
            let start = position % frames
            let count = min(frames - start, end - position)
            if blocks[key] == nil {
                guard let block = AVAudioPCMBuffer(pcmFormat: StereoConverter.format, frameCapacity: AVAudioFrameCount(frames))
                else { throw RecordingError.audio }
                block.frameLength = block.frameCapacity
                for channel in 0..<2 { block.floatChannelData![channel].update(repeating: 0, count: frames) }
                blocks[key] = block
            }
            let block = blocks[key]!
            for channel in 0..<2 {
                let dst = block.floatChannelData![channel] + start
                let src = pcm.floatChannelData![channel] + (position - offset)
                for i in 0..<count { dst[i] += src[i] * gain }
            }
            position += count
        }
        audioEnd = max(audioEnd, end)
    }

    private func flush(until limit: Int, final: Bool = false) throws {
        guard let origin else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while cursor < limit && (final || cursor + frames <= limit) {
            // A full encoder queue during stop is transient. Only wait on
            // this private queue, with a bounded deadline for the entire tail.
            while final && !audio.isReadyForMoreMediaData && writer.status == .writing &&
                    ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard audio.isReadyForMoreMediaData else {
                if let error = writer.error { throw error }
                if final || audioEnd - cursor > 48000 { throw RecordingError.audio }
                return
            }
            let count = min(frames, limit - cursor)
            defer { cursor += count }
            guard let block = blocks.removeValue(forKey: cursor / frames) else { continue }
            // Stereo-linked peak protection with gradual recovery after loud speech.
            var peak: Float = 0
            for channel in 0..<2 {
                let samples = block.floatChannelData![channel]
                for i in 0..<count { peak = max(peak, abs(samples[i])) }
            }
            level = min(level + (1 - level) * 0.06, 0.89 / max(0.89, peak))
            for channel in 0..<2 {
                let samples = block.floatChannelData![channel]
                for i in 0..<count { samples[i] *= level }
            }
            block.frameLength = AVAudioFrameCount(count)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                presentationTimeStamp: origin + CMTime(value: Int64(cursor), timescale: 48000), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: block.format.formatDescription, sampleCount: count,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                sampleSizeArray: nil, sampleBufferOut: &sample) == noErr, let sample,
                CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil, flags: 0, bufferList: block.audioBufferList) == noErr,
                audio.append(sample) else { throw writer.error ?? RecordingError.audio }
        }
    }

    private func fail(_ error: Error) {
        closed = true
        if writer.status == .writing, origin != nil {
            // Preserve the playable prefix if a device changes format or disconnects.
            writer.finishWriting { [self] in
                event(.didFailRecording(sessionID: sessionID, error: error))
            }
            return
        }
        if writer.status == .writing { writer.cancelWriting() }
        event(.didFailRecording(sessionID: sessionID, error: error))
    }

    func finish(at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            guard let origin, time > origin else { fail(RecordingError.video); return }
            video.markAsFinished()
            do { try flush(until: audioEnd, final: true) } catch { fail(error); return }
            writer.endSession(atSourceTime: time)
            audio.markAsFinished()
            writer.finishWriting { [self] in
                if writer.status == .completed { event(.didFinishRecording(sessionID: sessionID)) }
                else { event(.didFailRecording(sessionID: sessionID, error: writer.error ?? RecordingError.video)) }
            }
        }
    }
}
