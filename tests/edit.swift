import AVFoundation

@main struct CheckEdit {
    static func main() async throws {
        let fixtures = URL(fileURLWithPath: "build/media-fixtures")
        let folder = URL(fileURLWithPath: "build/edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let colors = try await MovieEdit.load(fixtures.appendingPathComponent("edit-colors.mp4"))
        let splice = try colors.cut(0.5...1.5, keep: false)
        let url = folder.appendingPathComponent("splice.mp4")
        try await splice.export(to: url) { _ in }
        let result = try await MovieEdit.load(url)
        precondition(abs(result.seconds - 1) < 0.05)
        let sampler = AVAssetImageGenerator(asset: result.asset)
        sampler.requestedTimeToleranceBefore = .zero
        sampler.requestedTimeToleranceAfter = .zero
        for t in [0.45, 0.55] {
            let frame = try await sampler.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            precondition(pixel[t < 0.5 ? 0 : 2] > 200 && pixel[1] < 50)
            print(t, pixel)
        }
        for name in ["audio_only", "corrupt_empty"] {
            do {
                _ = try await MovieEdit.load(fixtures.appendingPathComponent(name + ".mp4"))
                fatalError("Invalid file accepted")
            } catch {}
        }
        for name in ["audible_sine", "no_audio_track"] {
            let source = fixtures.appendingPathComponent(name + ".mp4")
            let original = try await MovieEdit.load(source)
            let joined = try original.cut(0.5...1.0, keep: false)
            let trimmed = try joined.cut(0.2...1.3, keep: true)
            precondition(abs(original.seconds - 2) < 0.01 && abs(joined.seconds - 1.5) < 0.01)
            do {
                _ = try original.cut(0...original.seconds, keep: false)
                fatalError("Empty edit accepted")
            } catch MovieError.range {}
            do {
                try await trimmed.export(to: source) { _ in }
                fatalError("Overwrote source")
            } catch MovieError.exists {}
            let output = folder.appendingPathComponent(name + ".mp4")
            try await trimmed.export(to: output) { _ in }
            let movie = try await MovieEdit.load(output)
            precondition(abs(movie.seconds - 1.1) < 0.05)
            precondition(movie.asset.tracks(withMediaType: .audio).isEmpty == (name == "no_audio_track"))
            let frames = AVAssetImageGenerator(asset: movie.asset)
            for t in [0.1, 0.8] {
                let frame = try await frames.image(at: CMTime(seconds: t, preferredTimescale: 600))
                precondition(frame.image.width == 640 && frame.image.height == 360)
            }
            print(output.path, movie.seconds)
        }
    }
}
