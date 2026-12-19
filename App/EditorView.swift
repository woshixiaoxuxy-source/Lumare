import SwiftUI
import AVKit

private func timecode(_ value: Double) -> String {
    let ticks = Int((value * 100).rounded())
    return String(format: "%02d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
}

private struct PreviewSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        view.videoGravity = .resizeAspect
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

struct EditorView: View {
    @ObservedObject var editor: EditorWindow

    var body: some View {
        VStack(spacing: 0) {
            if let movie = editor.movie {
                HStack(spacing: 14) {
                    Button { editor.undo() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }
                        .disabled(!editor.canUndo || editor.progress != nil)
                        .keyboardShortcut("z")
                    if editor.canUndo {
                        Text("原片已保留").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let saved = editor.saved {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    }
                    if let progress = editor.progress {
                        ProgressView(value: progress).frame(width: 140)
                        Text(progress, format: .percent).monospacedDigit()
                        Button("取消导出") { editor.cancel() }
                    } else {
                        Button { editor.save() } label: {
                            Label("导出 MP4 · " + timecode(editor.duration), systemImage: "square.and.arrow.up")
                        }
                        .keyboardShortcut("e")
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .help("选择压缩或 2× 超分并导出。只导出选中部分请先点「保留选区」。")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(LumareTheme.dockBackground)
                PreviewSurface(player: editor.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                VStack(spacing: 14) {
                    transport
                    Filmstrip(editor: editor, movie: movie)
                    actions
                }
                .padding(18)
                .disabled(editor.progress != nil)
            } else if let error = editor.error {
                ContentUnavailableView("无法打开视频", systemImage: "film", description: Text(error))
            } else { ProgressView("正在载入视频…") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LumareTheme.windowBackground)
        .tint(LumareTheme.accent)
        .alert("剪辑空间", isPresented: Binding(get: { editor.movie != nil && editor.error != nil },
                                           set: { if !$0 { editor.error = nil } })) {
            Button("好") { editor.error = nil }
        } message: { Text(editor.error ?? "") }
    }

    private var transport: some View {
        HStack(spacing: 16) {
            Text(timecode(editor.position) + " / " + timecode(editor.duration))
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { editor.seek(editor.position - 1) } label: { Image(systemName: "gobackward") }
                .keyboardShortcut(.leftArrow, modifiers: []).help("后退 1 秒 (←)")
            Button { editor.toggle() } label: {
                Image(systemName: editor.playing ? "pause.fill" : "play.fill")
                    .font(.title2).frame(width: 32, height: 28)
            }
            .keyboardShortcut(.space, modifiers: []).help("播放 / 暂停 (空格)")
            Button { editor.seek(editor.position + 1) } label: { Image(systemName: "goforward") }
                .keyboardShortcut(.rightArrow, modifiers: []).help("前进 1 秒 (→)")
            Text("选区  " + timecode(editor.length))
                .monospacedDigit().foregroundStyle(LumareTheme.accent)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("起点  " + timecode(editor.selection.lowerBound)) {
                editor.mark(start: true, time: editor.position)
            }.keyboardShortcut("i", modifiers: []).help("设当前帧为起点 (I)")
            Button("终点  " + timecode(editor.selection.upperBound)) {
                editor.mark(start: false, time: editor.position)
            }.keyboardShortcut("o", modifiers: []).help("设当前帧为终点 (O)")
            Button("全选") { editor.selection = 0...editor.duration }
                .keyboardShortcut("a")
            Spacer()
            Button { editor.cut(keep: false) } label: { Label("删除选区", systemImage: "scissors") }
                .disabled(editor.duration - editor.length < 0.09999)
            Button { editor.cut(keep: true) } label: { Label("保留选区", systemImage: "crop") }
                .buttonStyle(.borderedProminent)
                .disabled(editor.length >= editor.duration)
        }
        .monospacedDigit().controlSize(.large)
    }
}

private struct Filmstrip: View {
    @ObservedObject var editor: EditorWindow
    let movie: MovieEdit
    @State private var frames: [Int: CGImage] = [:]
    @State private var handle: Int?
    private let count = 14

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let scale = width / movie.seconds
            let left = editor.selection.lowerBound * scale
            let right = editor.selection.upperBound * scale
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        Color.black.opacity(0.78).overlay {
                            if let image = frames[index] {
                                Image(decorative: image, scale: 1).resizable().scaledToFill()
                            }
                        }.clipped()
                    }
                }.frame(height: 64).clipShape(RoundedRectangle(cornerRadius: 6))
                Color.black.opacity(0.6).frame(width: left)
                Color.black.opacity(0.6).frame(width: max(0, width - right)).offset(x: right)
                Rectangle().strokeBorder(.yellow, lineWidth: 3).frame(width: right - left).offset(x: left)
                grip.offset(x: left - 13)
                grip.offset(x: right)
                Rectangle().fill(.white).frame(width: 2, height: 64)
                    .shadow(radius: 2).offset(x: editor.position * scale - 1)
            }
            .frame(width: width, height: 64)
            .contentShape(Rectangle().inset(by: -13))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if handle == nil {
                        let x = drag.startLocation.x
                        handle = abs(x - left + 6) < 11 ? 0 : abs(x - right - 6) < 11 ? 1 : 2
                    }
                    if handle == 2 { editor.seek(drag.location.x / scale, precise: false) }
                    else {
                        let offset = handle == 0 ? 6.0 : -6.0
                        editor.mark(start: handle == 0, time: (drag.location.x + offset) / scale, precise: false)
                    }
                }
                .onEnded { _ in editor.seek(editor.position); handle = nil })
            .help("拖动黄色手柄调整选区，点击或拖动缩略图定位。按 I / O 标记起点和终点。")
        }
        .frame(height: 64).padding(.horizontal, 14)
        .task(id: ObjectIdentifier(movie.asset)) {
            frames = [:]
            let generator = AVAssetImageGenerator(asset: movie.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            let interval = movie.seconds / Double(count)
            let tolerance = CMTime(seconds: min(0.25, interval / 2), preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            for index in 0..<count {
                let time = CMTime(seconds: (Double(index) + 0.5) * interval, preferredTimescale: 600)
                let frame = try? await generator.image(at: time)
                guard !Task.isCancelled else { return }
                frames[index] = frame?.image
            }
        }
    }

    private var grip: some View {
        RoundedRectangle(cornerRadius: 4).fill(.yellow).frame(width: 13)
            .overlay { Capsule().fill(.black.opacity(0.6)).frame(width: 2, height: 20) }
    }
}

/// Embedded in the native save sheet so destination and encoding stay together.
struct ExportSettingsView: View {
    @ObservedObject var editor: EditorWindow
    let movie: MovieEdit

    var body: some View {
        let info = movie.info
        let options = editor.options
        VStack(alignment: .leading, spacing: 12) {
            Picker("画质", selection: $editor.options.quality) {
                ForEach(ExportOptions.Quality.allCases, id: \.self) { quality in
                    Text(quality.rawValue).tag(quality)
                }
            }.pickerStyle(.segmented)
            HStack {
                Toggle("2× 超分辨率", isOn: $editor.options.upscale)
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(!info.canUpscale)
                Spacer()
                Text(info.dimensions(.init()))
                if options.upscale {
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(info.dimensions(options)).bold().foregroundStyle(LumareTheme.accent)
                }
            }.monospacedDigit()
            if info.canUpscale && info.fps > 30 {
                Toggle("超分加速 · 限制到约 30 fps", isOn: $editor.options.limitUpscaleFPS)
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(!options.upscale)
            }
            Divider()
            HStack {
                Text(timecode(movie.seconds)).monospacedDigit()
                Spacer()
                if options.custom {
                    Text(info.hevc ? "HEVC" : "H.264")
                    Text("约 " + info.estimate(options, seconds: movie.seconds)).bold()
                } else {
                    Text("原分辨率 · 系统高质量编码")
                }
            }
            Text(note).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 34, alignment: .topLeading)
        }
        .frame(width: 398).padding(.horizontal, 16).padding(.vertical, 10)
        .tint(LumareTheme.accent)
    }

    private var note: String {
        if !movie.info.canUpscale {
            return "当前系统、设备或尺寸不支持 2× 超分。压缩后的实际大小取决于画面内容。"
        }
        if editor.options.upscale {
            if movie.info.frameRate(editor.options) < movie.info.fps {
                return "减少超分和编码的帧数，保留原时长和音频。快速滚动和运动画面的流畅度会下降。"
            }
            return "使用本机 Apple 模型逐帧增强细节，保留原帧率。高分辨率视频导出可能较慢。"
        }
        switch editor.options.quality {
        case .high: return "适合保留录屏中的文字和细节。开启超分可将宽高各放大 2 倍。"
        case .balanced: return "适合日常分享，保留原分辨率。低码率原片压缩后可能不会更小。"
        case .small: return "优先减小体积，细小文字和快速运动的画面可能变模糊。"
        }
    }
}
