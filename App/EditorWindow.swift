import SwiftUI
import AVKit
import UniformTypeIdentifiers

@MainActor
final class EditorWindow: NSObject, NSWindowDelegate, ObservableObject {
    private static var editors: [URL: EditorWindow] = [:]
    static var exporting: Bool { editors.values.contains { $0.exportTask != nil } }

    static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.prompt = "打开剪辑"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    @discardableResult static func open(_ url: URL) -> EditorWindow {
        if let editor = editors[url] {
            editor.window.makeKeyAndOrderFront(nil)
            return editor
        }
        let editor = EditorWindow(url)
        editors[url] = editor
        editor.window.makeKeyAndOrderFront(nil)
        return editor
    }

    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 660),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let url: URL
    let player = AVPlayer()
    @Published var movie: MovieEdit?
    @Published var selection = 0.0...1.0
    @Published var position = 0.0
    @Published var playing = false
    @Published var error: String?
    @Published var saved: URL?
    @Published var options = ExportOptions() {
        didSet {
            if options.upscale != oldValue.upscale { prepareScaler() }
        }
    }
    private var warmup: Task<FrameScaler, Error>?
    @Published var progress: Double?
    private var history: [(MovieEdit, ClosedRange<Double>)] = []
    private var observer: Any?
    private var exportTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    var canUndo: Bool { !history.isEmpty }
    var duration: Double { movie?.seconds ?? 1 }
    var length: Double { selection.upperBound - selection.lowerBound }

    private init(_ url: URL) {
        self.url = url
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "剪辑空间 · " + url.lastPathComponent
        window.representedURL = url
        window.delegate = self
        window.contentView = NSHostingView(rootView: EditorView(editor: self))
        window.contentMinSize = NSSize(width: 740, height: 510)
        window.center()
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                  queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.isNumeric else { return }
                let active = self.player.rate != 0
                if self.playing != active { self.playing = active }
                if active || time.seconds >= self.duration {
                    self.position = min(self.duration, max(0, time.seconds))
                }
            }
        }
        loadTask = Task {
            do {
                let edit = try await MovieEdit.load(url)
                guard !Task.isCancelled else { return }
                present(edit)
            } catch { self.error = error.localizedDescription }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { exportTask == nil }

    func windowWillClose(_ notification: Notification) {
        loadTask?.cancel()
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        player.replaceCurrentItem(with: nil)
        Self.editors[url] = nil
    }

    private func present(_ edit: MovieEdit, at point: Double = 0) {
        player.pause()
        playing = false
        saved = nil
        movie = edit
        selection = 0...edit.seconds
        player.replaceCurrentItem(with: AVPlayerItem(asset: edit.asset))
        seek(point)
    }

    func seek(_ value: Double, precise: Bool = true) {
        player.pause()
        playing = false
        position = min(duration, max(0, value))
        let tolerance = CMTime(seconds: precise ? 0 : 0.08, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 60000),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func toggle() {
        if playing { player.pause() }
        else {
            if position >= duration - 0.001 { seek(0) }
            player.play()
        }
        playing.toggle()
    }

    func mark(start: Bool, time: Double, precise: Bool = true) {
        let gap = min(duration, 0.1)
        if start {
            let lower = max(0, min(time, selection.upperBound - gap))
            selection = lower...selection.upperBound
            seek(lower, precise: precise)
        } else {
            let upper = min(duration, max(time, selection.lowerBound + gap))
            selection = selection.lowerBound...upper
            seek(upper, precise: precise)
        }
    }

    func cut(keep: Bool) {
        guard let movie else { return }
        do {
            let edit = try movie.cut(selection, keep: keep)
            history.append((movie, selection))
            present(edit, at: keep ? 0 : max(0, selection.lowerBound - 0.5))
        } catch { self.error = error.localizedDescription }
    }

    func undo() {
        guard let (edit, range) = history.popLast() else { return }
        present(edit, at: range.lowerBound)
        selection = range
    }

    // One processor per sheet. Start loading while the user picks a
    // destination, then transfer it exclusively to the export task.
    private func prepareScaler() {
        warmup?.cancel()
        warmup = nil
        guard options.upscale, let info = movie?.info else { return }
        warmup = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try info.makeScaler()
        }
    }

    func save() {
        guard let movie, exportTask == nil else { return }
        player.pause()
        playing = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-剪辑.mp4"
        panel.prompt = "导出"
        let settings = NSHostingView(rootView: ExportSettingsView(editor: self, movie: movie))
        settings.frame.size = settings.fittingSize
        panel.accessoryView = settings
        panel.message = "导出当前完整时间轴。请使用新的文件名。"
        prepareScaler()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            let warmup = self.warmup
            self.warmup = nil
            guard response == .OK, let target = panel.url else {
                warmup?.cancel()
                return
            }
            let options = self.options
            self.progress = 0
            self.saved = nil
            self.exportTask = Task {
                defer { self.progress = nil; self.exportTask = nil }
                do {
                    let scaler = try await warmup?.value
                    try await movie.export(to: target, options: options, preparedScaler: scaler) {
                        self.progress = $0
                    }
                    self.saved = target
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }

    func cancel() { exportTask?.cancel() }
}
