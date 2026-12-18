import VideoToolbox
import Foundation

// An axis is partitioned into even-sized NV12 regions. Give each internal
// boundary a halo, but write only the center of each prediction.
struct TileAxis {
    let origin: Int
    let start: Int
    let length: Int

    static func split(_ size: Int, tile: Int) -> [TileAxis] {
        if size == tile { return [TileAxis(origin: 0, start: 0, length: size)] }
        let count = (size - 64 + tile - 65) / (tile - 64)
        return (0..<count).map { i in
            let start = (size / 2 * i / count) * 2
            let end = (size / 2 * (i + 1) / count) * 2
            let origin = min(size - tile, max(0, (start + end - tile) / 4 * 2))
            return TileAxis(origin: origin, start: start, length: end - start)
        }
    }
}

protocol FrameScaler {
    func render(_ input: CVPixelBuffer, into output: CVPixelBuffer, time: CMTime) async throws
}

#if compiler(>=6.2)
@available(macOS 26, *)
final class SuperResolution: FrameScaler {
    typealias Config = VTLowLatencySuperResolutionScalerConfiguration
    private let processor = VTFrameProcessor()
    private let source: CVPixelBuffer
    private let destination: CVPixelBuffer
    private let columns: [TileAxis]
    private let rows: [TileAxis]
    private let w: Int
    private let h: Int

    static func tile(_ width: Int, _ height: Int) -> (Int, Int)? {
        guard Config.isSupported, width >= 96, height >= 96, max(width,height) <= 3840,
              width * height <= 8294400, width % 2 == 0, height % 2 == 0 else { return nil }
        for (x,y) in [(width,height),(704,608),(640,360)] {
            let w = min(x,width), h = min(y,height)
            if Config.supportedScaleFactors(frameWidth: w, frameHeight: h).contains(2) { return (w,h) }
        }
        return nil
    }

    init(width: Int, height: Int) throws {
        guard let (w,h) = Self.tile(width,height) else { throw MovieError.unsupported }
        self.w = w
        self.h = h
        columns = TileAxis.split(width, tile: w)
        rows = TileAxis.split(height, tile: h)
        let config = Config(frameWidth: w, frameHeight: h, scaleFactor: 2)
        source = try Self.buffer(w,h,config.sourcePixelBufferAttributes)
        destination = try Self.buffer(w*2,h*2,config.destinationPixelBufferAttributes)
        try processor.startSession(configuration: config)
    }

    deinit { processor.endSession() }

    private static func buffer(_ w: Int, _ h: Int, _ attributes: [String: Any]) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { throw MovieError.export }
        return buffer
    }

    func render(_ input: CVPixelBuffer, into output: CVPixelBuffer, time: CMTime) async throws {
        for y in rows {
            for x in columns {
                try Task.checkCancellation()
                try Self.copy(input, x.origin, y.origin, source, 0, 0, w, h)
                guard let src = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: time),
                      let dst = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: time)
                else { throw MovieError.export }
                let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: src, destinationFrame: dst)
                _ = try await processor.process(parameters: parameters)
                try Self.copy(destination, (x.start-x.origin)*2, (y.start-y.origin)*2,
                              output, x.start*2, y.start*2, x.length*2, y.length*2)
            }
        }
    }

    private static func copy(_ src: CVPixelBuffer, _ sx: Int, _ sy: Int,
                             _ dst: CVPixelBuffer, _ dx: Int, _ dy: Int, _ width: Int, _ height: Int) throws {
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard CVPixelBufferGetPixelFormatType(src) == format, CVPixelBufferGetPixelFormatType(dst) == format,
              sx >= 0, sy >= 0, dx >= 0, dy >= 0,
              sx + width <= CVPixelBufferGetWidth(src), sy + height <= CVPixelBufferGetHeight(src),
              dx + width <= CVPixelBufferGetWidth(dst), dy + height <= CVPixelBufferGetHeight(dst),
              CVPixelBufferLockBaseAddress(src, .readOnly) == kCVReturnSuccess else { throw MovieError.export }
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        guard CVPixelBufferLockBaseAddress(dst, []) == kCVReturnSuccess else { throw MovieError.export }
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }
        for plane in 0...1 {
            guard let a = CVPixelBufferGetBaseAddressOfPlane(src, plane),
                  let b = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { throw MovieError.export }
            let sourceStride = CVPixelBufferGetBytesPerRowOfPlane(src, plane)
            let destStride = CVPixelBufferGetBytesPerRowOfPlane(dst, plane)
            for row in 0..<(height >> plane) {
                memcpy(b + ((dy >> plane) + row) * destStride + dx,
                       a + ((sy >> plane) + row) * sourceStride + sx, width)
            }
        }
    }
}
#endif
