import AVFoundation

enum MovieError: String, LocalizedError {
    case unsupported = "当前 Mac 或视频尺寸不支持 2× 超分，请使用原分辨率。"
    case invalid = "无法读取视频，请选择可播放的本地视频。"
    case range = "选区无效，请至少保留 0.1 秒。"
    case export = "无法导出为 MP4，请检查视频格式或剩余空间。"
    case exists = "请使用新的文件名，避免覆盖原片或已有视频。"
    var errorDescription: String? { rawValue }
}

/// Each revision shares the source samples. Never mutate a composition used by the player.
struct MovieEdit {
    let asset: AVComposition
    let info: VideoInfo
    var seconds: Double { asset.duration.seconds }

    static func load(_ url: URL) async throws -> MovieEdit {
        let source = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await source.load(.isPlayable),
              let video = try await source.loadTracks(withMediaType: .video).first else { throw MovieError.invalid }
        let duration = try await source.load(.duration)
        guard duration.isNumeric, duration.seconds > 0 else { throw MovieError.invalid }
        let transform = try await video.load(.preferredTransform)
        let result = AVMutableComposition()
        try await result.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
        guard let track = result.tracks(withMediaType: .video).first else { throw MovieError.invalid }
        track.preferredTransform = transform
        let info = try await VideoInfo(video: video, transform: transform, audio: !result.tracks(withMediaType: .audio).isEmpty)
        return MovieEdit(asset: result, info: info)
    }

    func cut(_ selection: ClosedRange<Double>, keep: Bool) throws -> MovieEdit {
        guard selection.lowerBound >= 0, selection.upperBound <= seconds,
              selection.upperBound > selection.lowerBound,
              let copy = asset.mutableCopy() as? AVMutableComposition else { throw MovieError.range }
        let start = CMTime(seconds: selection.lowerBound, preferredTimescale: 60000)
        let end = selection.upperBound == seconds ? asset.duration :
            CMTime(seconds: selection.upperBound, preferredTimescale: 60000)
        if keep {
            // Work backwards so removing the prefix cannot shift the end point.
            if end < asset.duration { copy.removeTimeRange(CMTimeRange(start: end, end: asset.duration)) }
            if start > .zero { copy.removeTimeRange(CMTimeRange(start: .zero, end: start)) }
        } else {
            copy.removeTimeRange(CMTimeRange(start: start, end: end))
        }
        guard copy.duration.seconds >= 0.1, copy.duration < asset.duration else { throw MovieError.range }
        return MovieEdit(asset: copy, info: info)
    }

    func export(to url: URL, options: ExportOptions = ExportOptions(),
                preparedScaler: FrameScaler? = nil, progress: @escaping @MainActor (Double) -> Void) async throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw MovieError.exists }
        // Publish only a finished movie. A same-directory move refuses collisions.
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        try Task.checkCancellation()
        if options.custom {
            try await encode(options, to: staging, preparedScaler: preparedScaler, progress: progress)
        } else {
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
                  session.supportedFileTypes.contains(.mp4) else { throw MovieError.export }
            let monitor = Task {
                for await state in session.states(updateInterval: 0.2) {
                    if case let .exporting(value) = state { await progress(value.fractionCompleted) }
                }
            }
            defer { monitor.cancel() }
            try await session.export(to: staging, as: .mp4)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: url)
    }
}
