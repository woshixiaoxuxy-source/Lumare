import AVFoundation

@main struct ExportCheck {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let results = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: false)
        print(results.path)
        for name in CommandLine.arguments.dropFirst(2) {
            let movie = try await MovieEdit.load(folder.appendingPathComponent(name + ".mp4"))
            print(name, movie.info)
            if name == "portrait" { precondition(movie.info.rotated) }
            var modes = [ExportOptions(quality: .balanced), ExportOptions(quality: .small)]
            if movie.info.canUpscale && name != "benchmark" {
                modes += [ExportOptions(upscale: true), ExportOptions(quality: .balanced, upscale: true)]
                if name == "motion" {
                    modes.append(ExportOptions(upscale: true, limitUpscaleFPS: true))
                }
            }
            if name == "audible_sine" {
                let edited = try movie.cut(0.5...1, keep: false)
                let target = results.appendingPathComponent("cut.mp4")
                try await edited.export(to: target, options: modes.last!) { _ in }
                let check = try await MovieEdit.load(target)
                precondition(abs(check.seconds - 1.5) < 0.05 && check.info.audio)
                let cancelled = results.appendingPathComponent("cancelled.mp4")
                let task = Task { [modes] in
                    try await movie.export(to: cancelled, options: modes.last!) { _ in
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                do { try await task.value; fatalError("Cancellation ignored") } catch is CancellationError {}
                let files = try FileManager.default.contentsOfDirectory(atPath: results.path)
                precondition(files == ["cut.mp4"])
            }
            for (index,mode) in modes.enumerated() {
                let url = results.appendingPathComponent("\(name)-\(index).mp4")
                let prepared = mode.limitUpscaleFPS ? try movie.info.makeScaler() : nil
                let start = ContinuousClock.now
                try await movie.export(to: url, options: mode, preparedScaler: prepared) { _ in }
                let elapsed = start.duration(to: .now)
                let output = try await MovieEdit.load(url)
                print(url.lastPathComponent, mode.quality.rawValue, output.seconds, output.info, elapsed)
                if name == "benchmark" {
                    let video = output.asset.tracks(withMediaType: .video).first!
                    let formats = try await video.load(.formatDescriptions)
                    precondition(formats.first?.mediaSubType == (movie.info.hevc ? .hevc : .h264))
                }
                precondition(output.info.dimensions(.init()) == movie.info.dimensions(mode))
                precondition(output.info.audio == movie.info.audio)
                if name == "audible_sine" && index < 2 {
                    precondition(output.info.sourceRate < movie.info.sourceRate)
                }
                let expectedFPS = name == "motion" && mode.limitUpscaleFPS ? 30.0 : movie.info.fps
                precondition(abs(output.info.fps - expectedFPS) < 0.1)
                precondition(abs(output.seconds - movie.seconds) < 0.05)
            }
        }
    }
}
