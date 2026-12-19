import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

enum CaptureEngineError: LocalizedError {
    case screenRecordingPermissionDenied
    case displayNotFound
    case windowNotFound
    case invalidDimensions
    case microphoneUnavailable
    case alreadyRunning
    case cancelledBeforeStart
    case recordingFailed(String)

    var errorDescription: String? {
        switch self {
        case .screenRecordingPermissionDenied:
            return "尚未获得“屏幕与系统音频录制”权限，请授权后再试。"
        case .displayNotFound:
            return "未找到所选显示器，请刷新录制源后重试。"
        case .windowNotFound:
            return "所选窗口已关闭或不可用，请重新选择窗口。"
        case .invalidDimensions:
            return "无法计算有效的录制分辨率，请检查目标窗口尺寸。"
        case .microphoneUnavailable:
            return "未能访问麦克风，请检查系统麦克风权限或设备连接。"
        case .alreadyRunning:
            return "已有正在进行的采集会话。"
        case .cancelledBeforeStart:
            return "在录制启动前已取消。"
        case .recordingFailed(let detail):
            return detail
        }
    }
}

struct ShareableSourcesSnapshot {
    let displays: [DisplayTarget]
    let windows: [WindowTarget]
}

struct CaptureStartRequest {
    let sessionID: UInt64
    let mode: CaptureMode
    let displayID: CGDirectDisplayID?
    let windowID: CGWindowID?
    let fps: Int32
    let showsCursor: Bool
    let audioFlags: CoreAudioFlags
    let microphoneDeviceID: String?
    let outputURL: URL
}

struct CaptureStartedInfo {
    let dimensions: CaptureDimensions
    let targetDescription: String
}

enum CaptureEngineEvent {
    case didStartRecording(sessionID: UInt64)
    case didFinishRecording(sessionID: UInt64)
    case didFailRecording(sessionID: UInt64, error: Error)
    case streamDidStop(sessionID: UInt64, error: Error)
}

/// Bridges non-MainActor ScreenCaptureKit delegate callbacks cleanly back to MainActor.
private final class CaptureDelegateProxy: NSObject, SCStreamDelegate, SCRecordingOutputDelegate, @unchecked Sendable {
    private let sessionID: UInt64
    private let onEvent: @Sendable (CaptureEngineEvent) -> Void

    init(sessionID: UInt64, onEvent: @escaping @Sendable (CaptureEngineEvent) -> Void) {
        self.sessionID = sessionID
        self.onEvent = onEvent
        super.init()
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        onEvent(.didStartRecording(sessionID: sessionID))
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        onEvent(.didFinishRecording(sessionID: sessionID))
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        onEvent(.didFailRecording(sessionID: sessionID, error: error))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onEvent(.streamDidStop(sessionID: sessionID, error: error))
    }
}

/// Manages ScreenCaptureKit source discovery and MP4 recording.
@MainActor
final class CaptureEngine {
    private static let ignoredWindowBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.WindowManager",
        "com.apple.Spotlight",
        "com.apple.wallpaper.agent",
        "com.apple.loginwindow",
        "com.apple.screencaptureui",
    ]

    private var activeStream: SCStream?
    private var microphoneRecording: MicrophoneRecording?
    private var activeRecordingOutput: SCRecordingOutput?
    private var delegateProxy: CaptureDelegateProxy?
    private var activeSessionID: UInt64?

    var onEvent: ((CaptureEngineEvent) -> Void)?

    /// Fetches available displays and user-facing windows.
    /// Strictly guarded by `CGPreflightScreenCaptureAccess()` so it NEVER triggers a system prompt.
    func fetchShareableSources() async throws -> ShareableSourcesSnapshot {
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureEngineError.screenRecordingPermissionDenied
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: true
        )

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        let mainDisplayID = CGMainDisplayID()
        let screensByID = Self.screensByDisplayID()

        let displays: [DisplayTarget] = content.displays.enumerated().map { index, scDisplay in
            let screen = screensByID[scDisplay.displayID]
            let isMain = scDisplay.displayID == mainDisplayID
            let name = Self.displayName(for: scDisplay, screen: screen, index: index, isMain: isMain)
            let pixels = Self.displayPixelSize(for: scDisplay, screen: screen)
            return DisplayTarget(
                displayID: scDisplay.displayID,
                name: name,
                pointWidth: scDisplay.width,
                pointHeight: scDisplay.height,
                pixelWidth: pixels.width,
                pixelHeight: pixels.height,
                isMain: isMain
            )
        }
        .sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain {
                return lhs.isMain
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let windows: [WindowTarget] = content.windows.compactMap { window in
            guard let app = window.owningApplication else { return nil }
            if app.processID == ownPID { return nil }
            if let ownBundleID, app.bundleIdentifier == ownBundleID { return nil }
            if Self.ignoredWindowBundleIDs.contains(app.bundleIdentifier) { return nil }
            guard window.windowLayer == 0 else { return nil }
            guard window.frame.width >= 80, window.frame.height >= 80 else { return nil }
            let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !appName.isEmpty else { return nil }

            return WindowTarget(
                windowID: window.windowID,
                title: window.title ?? "",
                appName: appName,
                bundleIdentifier: app.bundleIdentifier.isEmpty ? nil : app.bundleIdentifier,
                processID: app.processID,
                width: Int(window.frame.width.rounded()),
                height: Int(window.frame.height.rounded()),
                isOnScreen: window.isOnScreen
            )
        }
        .sorted { lhs, rhs in
            let appOrder = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
            if appOrder != .orderedSame {
                return appOrder == .orderedAscending
            }
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }

        return ShareableSourcesSnapshot(displays: displays, windows: windows)
    }

    /// Configures and starts ScreenCaptureKit recording directly into an H.264 MP4 file.
    func startRecording(
        request: CaptureStartRequest,
        core: CoreBridge,
        shouldCancel: @escaping @MainActor () -> Bool = { false }
    ) async throws -> CaptureStartedInfo {
        guard activeStream == nil else {
            throw CaptureEngineError.alreadyRunning
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureEngineError.screenRecordingPermissionDenied
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: false
        )

        if shouldCancel() {
            throw CaptureEngineError.cancelledBeforeStart
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier

        // Content enumeration suspends. Never start a stream after cancellation.
        guard core.currentID() == request.sessionID, core.state() == .starting,
              activeStream == nil else { throw CancellationError() }

        let filter: SCContentFilter
        let fallbackPixelWidth: Int32
        let fallbackPixelHeight: Int32
        let targetDescription: String

        switch request.mode {
        case .display:
            let screensByID = Self.screensByDisplayID()
            guard let scDisplay = Self.resolveDisplay(id: request.displayID, in: content.displays) else {
                throw CaptureEngineError.displayNotFound
            }

            // Full-screen mode always excludes Lumare itself so its UI/HUD never appears in recordings.
            let ownApps = content.applications.filter { app in
                app.processID == ownPID || (ownBundleID != nil && app.bundleIdentifier == ownBundleID)
            }
            if !ownApps.isEmpty {
                filter = SCContentFilter(
                    display: scDisplay,
                    excludingApplications: ownApps,
                    exceptingWindows: []
                )
            } else {
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
                filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
            }

            let screen = screensByID[scDisplay.displayID]
            let pixels = Self.displayPixelSize(for: scDisplay, screen: screen)
            fallbackPixelWidth = Int32(pixels.width)
            fallbackPixelHeight = Int32(pixels.height)
            targetDescription = Self.displayName(
                for: scDisplay,
                screen: screen,
                index: 0,
                isMain: scDisplay.displayID == CGMainDisplayID()
            )

        case .window:
            guard let targetID = request.windowID,
                  let scWindow = content.windows.first(where: { $0.windowID == targetID })
            else {
                throw CaptureEngineError.windowNotFound
            }
            guard scWindow.owningApplication?.processID != ownPID else {
                throw CaptureEngineError.windowNotFound
            }

            filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let scale = Self.backingScale(for: scWindow.frame)
            fallbackPixelWidth = Int32((scWindow.frame.width * scale).rounded())
            fallbackPixelHeight = Int32((scWindow.frame.height * scale).rounded())
            let appName = scWindow.owningApplication?.applicationName ?? "窗口"
            let rawTitle = (scWindow.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            targetDescription = rawTitle.isEmpty ? appName : "\(appName) · \(rawTitle)"
        }

        // Compute target actual backing pixels, then pass to Rust `lr_dimensions` for H.264 / even alignment.
        let contentRect = filter.contentRect
        let pointPixelScale = CGFloat(filter.pointPixelScale > 0 ? filter.pointPixelScale : 1)
        let measuredPixelW = Int32((contentRect.width * pointPixelScale).rounded())
        let measuredPixelH = Int32((contentRect.height * pointPixelScale).rounded())
        let sourcePixelW = measuredPixelW > 0 ? measuredPixelW : fallbackPixelWidth
        let sourcePixelH = measuredPixelH > 0 ? measuredPixelH : fallbackPixelHeight

        let normalized = core.normalizedDimensions(pixelWidth: sourcePixelW, pixelHeight: sourcePixelH)
        guard normalized.isValid else {
            throw CaptureEngineError.invalidDimensions
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = normalized.width
        streamConfig.height = normalized.height
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(request.fps))
        streamConfig.showsCursor = request.showsCursor
        streamConfig.scalesToFit = true

        // Authoritative audio settings come strictly from Rust `lr_audio()`.
        let capturesSystemAudio = request.audioFlags.contains(.systemAudio)
        let capturesMicrophone = request.audioFlags.contains(.microphone)
        streamConfig.capturesAudio = capturesSystemAudio
        if capturesSystemAudio {
            streamConfig.sampleRate = 48_000
            streamConfig.channelCount = 2
        }
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.captureMicrophone = capturesMicrophone

        if capturesMicrophone {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                throw CaptureEngineError.microphoneUnavailable
            }
            if let preferredID = request.microphoneDeviceID,
               !preferredID.isEmpty {
                guard Self.isMicrophoneConnected(uniqueID: preferredID) else {
                    throw CaptureEngineError.microphoneUnavailable
                }
                streamConfig.microphoneCaptureDeviceID = preferredID
            }
        }

        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = request.outputURL
        recordingConfig.outputFileType = .mp4
        recordingConfig.videoCodecType = .h264

        let receive: @Sendable (CaptureEngineEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .streamDidStop(let id, _) = event, self.activeSessionID == id,
                   let recording = self.microphoneRecording {
                    recording.finish()
                    return
                }
                self.onEvent?(event)
            }
        }

        let proxy = CaptureDelegateProxy(sessionID: request.sessionID, onEvent: receive)
        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: proxy)

        self.activeSessionID = request.sessionID
        self.delegateProxy = proxy
        self.activeStream = stream

        do {
            if capturesMicrophone {
                let output = try MicrophoneRecording(url: request.outputURL, width: normalized.width,
                    height: normalized.height, sessionID: request.sessionID, event: receive)
                microphoneRecording = output
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.queue)
                if capturesSystemAudio {
                    try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
                }
            } else {
                let output = SCRecordingOutput(configuration: recordingConfig, delegate: proxy)
                activeRecordingOutput = output
                try stream.addRecordingOutput(output)
            }
            try await stream.startCapture()
            guard activeSessionID == request.sessionID else {
                try? await stream.stopCapture()
                throw CancellationError()
            }
        } catch {
            if activeSessionID == request.sessionID { tearDown() }
            throw error
        }

        return CaptureStartedInfo(
            dimensions: normalized,
            targetDescription: targetDescription
        )
    }

    /// Stop producing samples before draining the microphone mixer.
    func stopRecording() async throws {
        guard let stream = activeStream else { return }
        let recording = microphoneRecording
        try await stream.stopCapture()
        recording?.finish()
    }

    /// Releases stream and output references after completion or failure.
    func tearDown() {
        if let stream = activeStream {
            // Finish callbacks can arrive while startCapture is still suspended.
            // Any best-effort stop here must only touch this local stream.
            if let output = activeRecordingOutput { try? stream.removeRecordingOutput(output) }
            stream.stopCapture(completionHandler: nil)
        }
        microphoneRecording = nil
        activeRecordingOutput = nil
        activeStream = nil
        delegateProxy = nil
        activeSessionID = nil
    }

    /// Translates ScreenCaptureKit / system errors into concise Chinese guidance.
    static func friendlyMessage(for error: Error) -> (title: String, message: String, action: AppNotice.Action?) {
        if let engineError = error as? CaptureEngineError {
            switch engineError {
            case .screenRecordingPermissionDenied:
                return ("需要录屏权限", engineError.localizedDescription, .openScreenRecordingSettings)
            case .microphoneUnavailable:
                return ("麦克风不可用", engineError.localizedDescription, .openMicrophoneSettings)
            case .displayNotFound, .windowNotFound:
                return ("录制源不可用", engineError.localizedDescription, .refreshSources)
            default:
                return ("无法开始录制", engineError.localizedDescription, nil)
            }
        }

        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain,
           let scCode = SCStreamError.Code(rawValue: nsError.code) {
            switch scCode {
            case .userDeclined:
                return ("录屏权限未授予", "系统拒绝了屏幕采集请求，请在“系统设置 > 隐私与安全性 > 录屏与系统录音”中启用 Lumare。", .openScreenRecordingSettings)
            case .failedToStart:
                return ("无法启动采集", "ScreenCaptureKit 未能启动录制，请刷新录制源或检查麦克风与磁盘空间后重试。", .refreshSources)
            case .missingEntitlements:
                return ("应用签名或权限异常", "当前运行环境缺少录屏所需权限配置，请使用签名打包后的应用。", nil)
            case .attemptToStartStreamState, .attemptToStopStreamState:
                return ("录制状态同步异常", "底层采集状态已自动重置，请重新开始录制。", nil)
            case .noDisplayList, .noCaptureSource:
                return ("未检测到录制源", "当前没有可采集的显示器或窗口，请刷新列表后重试。", .refreshSources)
            case .removingStream:
                return ("录制源已中断", "所选显示器或窗口已不可用，录制已停止。", .refreshSources)
            case .userStopped:
                return ("录制已由系统停止", "系统状态栏或安全策略终止了本次屏幕采集。", nil)
            case .failedToStartAudioCapture:
                return ("音频采集启动失败", "未能启动系统声音或麦克风采集，请检查音频设备设置后重试。", .openMicrophoneSettings)
            case .failedNoMatchingApplicationContext:
                return ("目标应用已退出", "所选窗口所属应用已关闭，无法继续采集。", .refreshSources)
            case .failedApplicationConnectionInvalid, .failedApplicationConnectionInterrupted:
                return ("系统采集连接中断", "与系统窗口服务的连接已中断，状态已恢复，可直接重试。", .refreshSources)
            default:
                break
            }
        }

        if nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileWriteOutOfSpaceError || nsError.code == NSFileWriteNoPermissionError) {
            return ("文件写入失败", "保存目录没有写入权限或磁盘空间不足，请更换保存目录后重试。", .chooseOutputDirectory)
        }

        return ("录制过程中发生错误", nsError.localizedDescription, nil)
    }

    // MARK: - Helpers

    private static func resolveDisplay(id: CGDirectDisplayID?, in displays: [SCDisplay]) -> SCDisplay? {
        if let id {
            return displays.first(where: { $0.displayID == id })
        }
        let mainID = CGMainDisplayID()
        return displays.first(where: { $0.displayID == mainID }) ?? displays.first
    }

    private static func screensByDisplayID() -> [CGDirectDisplayID: NSScreen] {
        var mapping: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                mapping[CGDirectDisplayID(number.uint32Value)] = screen
            }
        }
        return mapping
    }

    private static func displayName(
        for display: SCDisplay,
        screen: NSScreen?,
        index: Int,
        isMain: Bool
    ) -> String {
        if let localized = screen?.localizedName.trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty {
            return localized
        }
        return isMain ? "主显示器" : "显示器 \(index + 1)"
    }

    private static func displayPixelSize(for display: SCDisplay, screen: NSScreen?) -> (width: Int, height: Int) {
        if let mode = CGDisplayCopyDisplayMode(display.displayID),
           mode.pixelWidth > 0, mode.pixelHeight > 0 {
            return (mode.pixelWidth, mode.pixelHeight)
        }
        let scale = screen?.backingScaleFactor ?? 2.0
        return (
            Int((CGFloat(display.width) * scale).rounded()),
            Int((CGFloat(display.height) * scale).rounded())
        )
    }

    private static func backingScale(for windowFrame: CGRect) -> CGFloat {
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        for screen in NSScreen.screens where screen.frame.contains(center) {
            return screen.backingScaleFactor
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private static func isMicrophoneConnected(uniqueID: String) -> Bool {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.contains { $0.uniqueID == uniqueID && !$0.isSuspended }
    }
}
