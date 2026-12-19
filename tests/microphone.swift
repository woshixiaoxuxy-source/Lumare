import AVFoundation
import ScreenCaptureKit

@main
struct Test {
    static func tone(_ tick: Int, _ rate: Int, _ frequency: Double, _ amplitude: Double) -> CMSampleBuffer {
        let count = rate / 100
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: rate == 44100 ? 1 : 2)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        pcm.frameLength = pcm.frameCapacity
        for c in 0..<Int(format.channelCount) {
            for i in 0..<count {
                pcm.floatChannelData![c][i] = Float(amplitude * sin(2 * .pi * frequency * Double(i + tick * count) / Double(rate)))
            }
        }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)),
            presentationTimeStamp: CMTime(value: Int64(tick), timescale: 100), decodeTimeStamp: .invalid)
        precondition(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: format.formatDescription, sampleCount: count, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == 0)
        precondition(CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == 0)
        return sample!
    }

    static func main() throws {
        let done = DispatchSemaphore(value: 0)
        let recording = try MicrophoneRecording(url: URL(fileURLWithPath: CommandLine.arguments[1]),
            width: 320, height: 240, sessionID: 1) { event in
            print(event)
            switch event {
            case .didFinishRecording: done.signal()
            case .didFailRecording(_, let error): fatalError("\(error)")
            default: break
            }
        }
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixel)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel!, formatDescriptionOut: &format)
        for tick in 0..<300 {
            recording.queue.sync {
                if tick % 5 == 0 {
                    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 20),
                        presentationTimeStamp: CMTime(value: Int64(tick), timescale: 100), decodeTimeStamp: .invalid)
                    var frame: CMSampleBuffer?
                    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel!,
                        formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &frame)
                    recording.append(frame!, type: .screen)
                }
                recording.append(tone(tick, 44100, 500, tick < 200 ? 0.025 : 0.8), type: .microphone)
                if tick >= 100 { recording.append(tone(tick, 48000, 1200, 0.05), type: .audio) }
            }
            usleep(3000)
        }
        recording.finish(at: CMTime(value: 3, timescale: 1))
        precondition(done.wait(timeout: .now() + 10) == .success)
    }
}
