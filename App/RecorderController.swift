import AVFoundation
import AppKit
import Combine
import CoreGraphics
import Foundation

/// Central `@MainActor` coordinator owning settings, capture target selection,
/// countdown/elapsed timers, Rust core state transitions, post-recording review,
/// error recovery, and safe-quit finalization.
@MainActor
final class RecorderController: ObservableObject {
    // MARK: - Published State

    @Published private(set) var sessionState: CoreSessionState = .idle
    @Published private(set) var countdownRemaining: Int = 0
    @Published private(set) var elapsedSeconds: TimeInterval = 0

    @Published var captureMode: CaptureMode {
        didSet {
            settings.captureMode = captureMode
            if captureMode == .window && windows.isEmpty && permissions.hasScreenRecordingPermission {
                Task { await refreshSources() }
            }
        }
    }

    @Published var frameRate: RecordingFrameRate {
        didSet { settings.frameRate = frameRate }
    }

    @Published var countdownOption: CountdownOption {
        didSet { settings.countdown = countdownOption }
    }

    @Published var showsCursor: Bool {
        didSet { settings.showsCursor = showsCursor }
    }

    @Published var capturesSystemAudio: Bool {
        didSet { settings.capturesSystemAudio = capturesSystemAudio }
    }

    /// Microphone is strictly independent of system audio and always starts OFF on launch.
    @Published private(set) var capturesMicrophone: Bool = false

    @Published var selectedMicrophoneID: String? {
        didSet { settings.selectedMicrophoneID = selectedMicrophoneID }
    }

    @Published private(set) var outputDirectory: URL {
        didSet { settings.outputDirectory = outputDirectory }
    }

    @Published private(set) var displays: [DisplayTarget] = []
    @Published private(set) var windows: [WindowTarget] = []
    @Published var selectedDisplayID: CGDirectDisplayID?
    @Published var selectedWindowID: CGWindowID?
    @Published var windowSearchText: String = ""
    @Published private(set) var isRefreshingSources: Bool = false

    @Published var notice: AppNotice?
    @Published private(set) var lastRecording: CompletedRecording?
    @Published private(set) var lastRecordingThumbnail: NSImage?

    // MARK: - Dependencies

    let permissions: PermissionManager
    private let core: CoreBridge
    private let engine: CaptureEngine
    private let settings: RecordingSettingsStore

    // MARK: - Session Runtime State

    private var activeTicket: CoreSessionTicket?
    private var activeDimensions: CaptureDimensions?
    private var activeTargetDescription: String = ""
    private var recordingStartDate: Date?
    private var stopRequestedForActiveSession: Bool = false
    private var didReceiveFinishCallback: Bool = false

    private var countdownTask: Task<Void, Never>?
    private var elapsedTimer: Timer?
    private var finishWatchdogTask: Task<Void, Never>?
    private var unexpectedStopGraceTask: Task<Void, Never>?
    private var quitWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellables: Set<AnyCancellable> = []

    var onCountdownOverlayChange: ((Int?) -> Void)?
    var onStateChange: (() -> Void)?

    init(
        permissions: PermissionManager? = nil,
        core: CoreBridge? = nil,
        engine: CaptureEngine? = nil,
        settings: RecordingSettingsStore = RecordingSettingsStore()
    ) {
        self.permissions = permissions ?? PermissionManager()
        self.core = core ?? CoreBridge.shared
        self.engine = engine ?? CaptureEngine()
        self.settings = settings

        self.captureMode = settings.captureMode
        self.frameRate = settings.frameRate
        self.countdownOption = settings.countdown
        self.showsCursor = settings.showsCursor
        self.capturesSystemAudio = settings.capturesSystemAudio
        self.selectedMicrophoneID = settings.selectedMicrophoneID
        self.outputDirectory = settings.outputDirectory

        self.sessionState = self.core.state()

        bindDependencies()

        if self.permissions.hasScreenRecordingPermission {
            Task { await refreshSources() }
        }
    }

    // MARK: - Computed Properties

    var isBusy: Bool {
        sessionState.isActive
    }

    var filteredWindows: [WindowTarget] {
        let query = windowSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return windows }
        return windows.filter { window in
            window.displayTitle.localizedCaseInsensitiveContains(query)
                || window.appName.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedDisplay: DisplayTarget? {
        if let selectedDisplayID, let match = displays.first(where: { $0.displayID == selectedDisplayID }) {
            return match
        }
        return displays.first
    }

    var selectedWindow: WindowTarget? {
        guard let selectedWindowID else { return nil }
        return windows.first(where: { $0.windowID == selectedWindowID })
    }

    var canStartRecording: Bool {
        guard sessionState == .idle else { return false }
        guard permissions.hasScreenRecordingPermission else { return false }
        switch captureMode {
        case .display:
            return selectedDisplay != nil
        case .window:
            return selectedWindow != nil
        }
    }

    var outputDirectoryDisplayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = outputDirectory.path
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    var formattedElapsed: String {
        DurationFormatter.string(from: elapsedSeconds)
    }

    // MARK: - Permission & Device Actions

    func requestScreenRecordingPermission() {
        let granted = permissions.requestScreenRecordingAccess()
        if granted {
            notice = nil
            Task { await refreshSources() }
        } else {
            notice = AppNotice(
                style: .info,
                title: "请在系统设置中启用录屏权限",
                message: "请在“录屏与系统录音”中开启 Lumare，按系统提示退出并重新打开应用。",
                actionTitle: "打开系统设置",
                action: .openScreenRecordingSettings
            )
        }
    }

    func recheckPermissionsAndRefresh() {
        permissions.refreshPassiveStatus()
        if permissions.hasScreenRecordingPermission {
            if notice?.action == .openScreenRecordingSettings {
                notice = nil
            }
            Task { await refreshSources() }
        }
    }

    /// Explicitly requests microphone access ONLY when the user toggles microphone ON.
    func setMicrophoneEnabled(_ enabled: Bool) {
        guard !isBusy else { return }

        if !enabled {
            capturesMicrophone = false
            if notice?.action == .openMicrophoneSettings {
                notice = nil
            }
            return
        }

        Task {
            let granted = await permissions.requestMicrophoneAccessIfNeeded()
            if granted {
                capturesMicrophone = true
                reconcileSelectedMicrophone()
                if permissions.microphones.isEmpty {
                    notice = AppNotice(
                        style: .warning,
                        title: "未检测到可用麦克风",
                        message: "已开启麦克风录制，但当前没有检测到已连接的音频输入设备。"
                    )
                } else if notice?.action == .openMicrophoneSettings {
                    notice = nil
                }
            } else {
                capturesMicrophone = false
                notice = AppNotice(
                    style: .warning,
                    title: "需要麦克风权限",
                    message: "请在“系统设置 > 隐私与安全性 > 麦克风”中允许 Lumare 访问麦克风。",
                    actionTitle: "打开系统设置",
                    action: .openMicrophoneSettings
                )
            }
        }
    }

    // MARK: - Source Discovery

    func refreshSources() async {
        guard permissions.hasScreenRecordingPermission else {
            displays = []
            windows = []
            return
        }
        guard !isRefreshingSources, !isBusy else { return }

        isRefreshingSources = true
        defer { isRefreshingSources = false }

        do {
            let snapshot = try await engine.fetchShareableSources()
            guard !isBusy, permissions.hasScreenRecordingPermission else { return }
            displays = snapshot.displays
            windows = snapshot.windows

            if selectedDisplayID == nil || !displays.contains(where: { $0.displayID == selectedDisplayID }) {
                selectedDisplayID = displays.first?.displayID
            }
            if let currentWindowID = selectedWindowID,
               !windows.contains(where: { $0.windowID == currentWindowID }) {
                selectedWindowID = nil
            }
        } catch {
            let friendly = CaptureEngine.friendlyMessage(for: error)
            notice = AppNotice(
                style: .warning,
                title: friendly.title,
                message: friendly.message,
                actionTitle: friendly.action.map(Self.actionTitle(for:)),
                action: friendly.action
            )
        }
    }

    // MARK: - Output Directory Management

    func chooseOutputDirectory() {
        guard !isBusy else { return }

        let panel = NSOpenPanel()
        panel.title = "选择录像保存目录"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.fileExists(atPath: outputDirectory.path)
            ? outputDirectory
            : FileManager.default.homeDirectoryForCurrentUser

        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url
            if notice?.action == .chooseOutputDirectory {
                notice = nil
            }
        }
    }

    func openOutputDirectoryInFinder() {
        ensureDirectoryExistsIfPossible(outputDirectory)
        NSWorkspace.shared.open(outputDirectory)
    }

    // MARK: - Recording Lifecycle

    func startRecording() {
        guard sessionState == .idle else { return }
        notice = nil

        permissions.refreshPassiveStatus()
        guard permissions.hasScreenRecordingPermission else {
            notice = AppNotice(
                style: .warning,
                title: "尚未获得录屏权限",
                message: "请先授予“屏幕与系统音频录制”权限后再开始录制。",
                actionTitle: "打开系统设置",
                action: .openScreenRecordingSettings
            )
            return
        }

        if capturesMicrophone && !permissions.microphonePermission.isGranted {
            capturesMicrophone = false
            notice = AppNotice(
                style: .warning,
                title: "麦克风权限已失效",
                message: "系统已撤销麦克风访问权限，已自动关闭麦克风开关。",
                actionTitle: "打开系统设置",
                action: .openMicrophoneSettings
            )
            return
        }

        switch captureMode {
        case .display:
            guard selectedDisplay != nil else {
                notice = AppNotice(
                    style: .warning,
                    title: "未选择显示器",
                    message: "请先刷新并选择要录制的显示器。",
                    actionTitle: "刷新录制源",
                    action: .refreshSources
                )
                return
            }
        case .window:
            guard selectedWindow != nil else {
                notice = AppNotice(
                    style: .warning,
                    title: "请选择要录制的窗口",
                    message: "在下方窗口列表中点选一个目标窗口后再开始录制。",
                    actionTitle: "刷新录制源",
                    action: .refreshSources
                )
                return
            }
        }

        guard prepareOutputDirectory() else {
            return
        }

        let beginResult = core.begin(
            directory: outputDirectory,
            fps: frameRate.rawValue,
            systemAudio: capturesSystemAudio,
            microphone: capturesMicrophone,
            countdown: countdownOption.rawValue
        )

        switch beginResult {
        case .failure(let error):
            notice = AppNotice(
                style: .error,
                title: "无法初始化录制会话",
                message: error.localizedDescription,
                actionTitle: "选择目录",
                action: .chooseOutputDirectory
            )
            syncStateFromCore()
            return

        case .success(let ticket):
            activeTicket = ticket
            activeDimensions = nil
            activeTargetDescription = ""
            recordingStartDate = nil
            elapsedSeconds = 0
            stopRequestedForActiveSession = false
            didReceiveFinishCallback = false
            syncStateFromCore()

            let seconds = Int(countdownOption.rawValue)
            if seconds > 0 {
                runCountdown(seconds: seconds, ticket: ticket)
            } else {
                // Even when countdown == 0, Rust core requires event 1 (readyToCapture).
                transitionToCapture(ticket: ticket)
            }
        }
    }

    func cancelCountdown() {
        guard sessionState == .countdown, let ticket = activeTicket else { return }
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = 0
        onCountdownOverlayChange?(nil)

        _ = core.sendEvent(.failedOrCancelled, for: ticket.id)
        resetActiveSessionState()
        syncStateFromCore()
    }

    func stopRecording() {
        guard let ticket = activeTicket else { return }

        switch sessionState {
        case .countdown:
            cancelCountdown()
            return

        case .starting, .recording:
            guard !stopRequestedForActiveSession else { return }
            stopRequestedForActiveSession = true

            stopElapsedTimer()
            if let start = recordingStartDate {
                elapsedSeconds = max(elapsedSeconds, Date().timeIntervalSince(start))
            }

            let transition = core.sendEvent(.requestStop, for: ticket.id)
            syncStateFromCore()

            if case .failure(let error) = transition {
                abortSession(
                    ticket: ticket,
                    notice: AppNotice(
                        style: .error,
                        title: "停止录制失败",
                        message: error.localizedDescription
                    )
                )
                return
            }

            startFinishWatchdog(for: ticket)

            Task { [weak self] in
                guard let self, self.activeTicket?.id == ticket.id else { return }
                do {
                    try await self.engine.stopRecording()
                    // `recordingOutputDidFinishRecording` normally completes finalization.
                    // If the stream stopped before recording even started writing, handle gracefully.
                    if self.activeTicket?.id == ticket.id,
                       self.sessionState == .finishing,
                       self.recordingStartDate == nil,
                       !self.didReceiveFinishCallback {
                        try? await Task.sleep(for: .milliseconds(400))
                        if self.activeTicket?.id == ticket.id, !self.didReceiveFinishCallback {
                            self.finalizeAfterStopWithoutCallback(ticket: ticket)
                        }
                    }
                } catch {
                    guard self.activeTicket?.id == ticket.id else { return }
                    if !self.didReceiveFinishCallback {
                        self.finalizeOrAbortAfterError(ticket: ticket, error: error)
                    }
                }
            }

        case .idle, .finishing:
            return
        }
    }

    func togglePrimaryRecordingAction() {
        switch sessionState {
        case .idle:
            startRecording()
        case .countdown:
            cancelCountdown()
        case .starting, .recording:
            stopRecording()
        case .finishing:
            break
        }
    }

    // MARK: - Post-Recording Review Actions

    func revealLastRecordingInFinder() {
        guard let url = lastRecording?.url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            notice = AppNotice(
                style: .warning,
                title: "录像文件不存在",
                message: "该文件可能已被移动或删除。"
            )
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openLastRecording() {
        guard let url = lastRecording?.url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            notice = AppNotice(
                style: .warning,
                title: "录像文件不存在",
                message: "该文件可能已被移动或删除。"
            )
            return
        }
        NSWorkspace.shared.open(url)
    }

    func copyLastRecordingPath() {
        guard let url = lastRecording?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func performNoticeAction(_ action: AppNotice.Action) {
        switch action {
        case .openScreenRecordingSettings:
            permissions.openScreenRecordingSettings()
        case .openMicrophoneSettings:
            permissions.openMicrophoneSettings()
        case .chooseOutputDirectory:
            chooseOutputDirectory()
        case .refreshSources:
            Task { await refreshSources() }
        }
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: - Safe Quit Support

    func stopAndAwaitIdleForQuit() async {
        switch sessionState {
        case .idle:
            return
        case .countdown:
            cancelCountdown()
            return
        case .starting, .recording:
            stopRecording()
        case .finishing:
            break
        }

        guard sessionState != .idle else { return }
        await withCheckedContinuation { continuation in
            if sessionState == .idle {
                continuation.resume()
            } else {
                quitWaiters.append(continuation)
            }
        }
    }

    // MARK: - Private Lifecycle Internals

    private func bindDependencies() {
        permissions.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        permissions.$hasScreenRecordingPermission
            .removeDuplicates()
            .sink { [weak self] granted in
                guard let self else { return }
                if granted {
                    if self.notice?.action == .openScreenRecordingSettings {
                        self.notice = nil
                    }
                    Task { await self.refreshSources() }
                } else if !self.isBusy {
                    self.displays = []
                    self.windows = []
                }
            }
            .store(in: &cancellables)

        permissions.$microphones
            .sink { [weak self] devices in
                guard let self, let id = self.selectedMicrophoneID,
                      !devices.contains(where: { $0.uniqueID == id }),
                      self.capturesMicrophone, !self.isBusy else { return }
                self.capturesMicrophone = false
                self.selectedMicrophoneID = nil
                self.notice = AppNotice(style: .warning, title: "麦克风已断开",
                    message: "已关闭麦克风，请重新选择输入设备。")
            }
            .store(in: &cancellables)

        engine.onEvent = { [weak self] event in
            self?.handleCaptureEvent(event)
        }
    }

    private func runCountdown(seconds: Int, ticket: CoreSessionTicket) {
        countdownTask?.cancel()
        countdownRemaining = seconds
        onCountdownOverlayChange?(seconds)

        countdownTask = Task { [weak self] in
            guard let self else { return }
            var remaining = seconds
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                guard self.activeTicket?.id == ticket.id, self.sessionState == .countdown else { return }
                remaining -= 1
                self.countdownRemaining = remaining
                if remaining > 0 {
                    self.onCountdownOverlayChange?(remaining)
                }
            }

            guard !Task.isCancelled,
                  self.activeTicket?.id == ticket.id,
                  self.sessionState == .countdown
            else { return }

            self.onCountdownOverlayChange?(nil)
            self.transitionToCapture(ticket: ticket)
        }
    }

    private func transitionToCapture(ticket: CoreSessionTicket) {
        countdownTask = nil
        countdownRemaining = 0
        onCountdownOverlayChange?(nil)

        let eventResult = core.sendEvent(.readyToCapture, for: ticket.id)
        syncStateFromCore()
        if case .failure(let error) = eventResult {
            abortSession(
                ticket: ticket,
                notice: AppNotice(
                    style: .error,
                    title: "准备采集失败",
                    message: error.localizedDescription
                )
            )
            return
        }

        // Read authoritative audio flags from Rust `lr_audio()`.
        let authoritativeAudio = core.audioFlags()
        let request = CaptureStartRequest(
            sessionID: ticket.id,
            mode: captureMode,
            displayID: selectedDisplay?.displayID,
            windowID: selectedWindow?.windowID,
            fps: frameRate.rawValue,
            showsCursor: showsCursor,
            audioFlags: authoritativeAudio,
            microphoneDeviceID: selectedMicrophoneID,
            outputURL: ticket.outputURL
        )

        Task { [weak self] in
            guard let self, self.activeTicket?.id == ticket.id, self.sessionState == .starting else { return }
            do {
                let startedInfo = try await self.engine.startRecording(
                    request: request,
                    core: self.core,
                    shouldCancel: { [weak self] in
                        guard let self else { return true }
                        return self.activeTicket?.id != ticket.id || self.stopRequestedForActiveSession
                    }
                )
                guard self.activeTicket?.id == ticket.id else { return }
                self.activeDimensions = startedInfo.dimensions
                self.activeTargetDescription = startedInfo.targetDescription
            } catch CaptureEngineError.cancelledBeforeStart {
                guard self.activeTicket?.id == ticket.id else { return }
                self.abortSession(
                    ticket: ticket,
                    notice: AppNotice(
                        style: .info,
                        title: "已取消本次录制",
                        message: "在采集启动前已停止，未生成录像文件。"
                    )
                )
            } catch {
                guard self.activeTicket?.id == ticket.id else { return }
                let friendly = CaptureEngine.friendlyMessage(for: error)
                self.abortSession(
                    ticket: ticket,
                    notice: AppNotice(
                        style: .error,
                        title: friendly.title,
                        message: friendly.message,
                        actionTitle: friendly.action.map(Self.actionTitle(for:)),
                        action: friendly.action
                    )
                )
            }
        }
    }

    private func handleCaptureEvent(_ event: CaptureEngineEvent) {
        switch event {
        case .didStartRecording(let sessionID):
            guard let ticket = activeTicket, ticket.id == sessionID else { return }
            guard sessionState == .starting else { return }

            let result = core.sendEvent(.didStartRecording, for: ticket.id)
            syncStateFromCore()
            if case .success = result {
                recordingStartDate = Date()
                elapsedSeconds = 0
                startElapsedTimer()
            }

        case .didFinishRecording(let sessionID):
            guard let ticket = activeTicket, ticket.id == sessionID else { return }
            didReceiveFinishCallback = true
            unexpectedStopGraceTask?.cancel()
            unexpectedStopGraceTask = nil
            finishWatchdogTask?.cancel()
            finishWatchdogTask = nil

            let wasSystemInitiated = !stopRequestedForActiveSession
            completeSessionSuccessfully(ticket: ticket, systemInitiated: wasSystemInitiated)

        case .didFailRecording(let sessionID, let error):
            guard let ticket = activeTicket, ticket.id == sessionID else { return }
            guard !didReceiveFinishCallback else { return }
            finalizeOrAbortAfterError(ticket: ticket, error: error)

        case .streamDidStop(let sessionID, let error):
            guard let ticket = activeTicket, ticket.id == sessionID else { return }
            guard !didReceiveFinishCallback else { return }

            if stopRequestedForActiveSession {
                // Normal stop path; wait briefly for `recordingOutputDidFinishRecording`.
                return
            }

            // Target window closed or system halted the stream.
            // Give SCRecordingOutput a short grace window to deliver `didFinishRecording`.
            unexpectedStopGraceTask?.cancel()
            unexpectedStopGraceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self,
                      !Task.isCancelled,
                      self.activeTicket?.id == ticket.id,
                      !self.didReceiveFinishCallback
                else { return }
                self.finalizeOrAbortAfterError(ticket: ticket, error: error)
            }
        }
    }

    private func completeSessionSuccessfully(ticket: CoreSessionTicket, systemInitiated: Bool) {
        stopElapsedTimer()
        let finalDuration: TimeInterval
        if let start = recordingStartDate {
            finalDuration = max(elapsedSeconds, Date().timeIntervalSince(start))
        } else {
            finalDuration = elapsedSeconds
        }

        let dimensions = activeDimensions
        let targetDescription = activeTargetDescription

        engine.tearDown()

        let fileSize = fileSizeIfNonEmpty(at: ticket.outputURL)
        let tracks = lr_movie_tracks(ticket.outputURL.path)
        // A missing delegate callback plus an unfinalized file is not a success.
        guard let fileSize, tracks < 0 ? didReceiveFinishCallback : tracks & 1 != 0 else {
            _ = core.sendEvent(.failedOrCancelled, for: ticket.id)
            resetActiveSessionState()
            syncStateFromCore()
            notice = AppNotice(
                style: .warning,
                title: "未生成有效录像文件",
                message: "录制时间过短或文件未完整写入。请在保存目录检查已写出的文件。"
            )
            return
        }

        _ = core.sendEvent(.didFinishRecording, for: ticket.id)
        resetActiveSessionState()
        syncStateFromCore()

        let completed = CompletedRecording(
            id: UUID(),
            url: ticket.outputURL,
            createdAt: Date(),
            duration: finalDuration,
            fileSizeBytes: fileSize,
            dimensions: dimensions,
            targetDescription: targetDescription
        )
        lastRecording = completed
        loadThumbnail(for: completed)

        if tracks >= 0 && tracks & 2 == 0 && !ticket.audioFlags.isEmpty {
            notice = AppNotice(style: .warning, title: "已保存画面，但没有音轨",
                message: "请检查音源是否在播放、麦克风是否可用，再录制一小段确认。")
        } else if systemInitiated {
            notice = AppNotice(
                style: .info,
                title: "录制已自动完成并保存",
                message: "录制源已关闭或被系统中断，已保存当前录像：\(completed.filename)。"
            )
        }
    }

    private func finalizeAfterStopWithoutCallback(ticket: CoreSessionTicket) {
        if fileSizeIfNonEmpty(at: ticket.outputURL) != nil {
            completeSessionSuccessfully(ticket: ticket, systemInitiated: false)
        } else {
            abortSession(
                ticket: ticket,
                notice: AppNotice(
                    style: .info,
                    title: "已取消本次录制",
                    message: "在录制正式开始前已停止，未生成录像文件。"
                )
            )
        }
    }

    private func finalizeOrAbortAfterError(ticket: CoreSessionTicket, error: Error) {
        // If a valid non-empty MP4 was already finalized on disk, keep it and inform the user.
        if stopRequestedForActiveSession, fileSizeIfNonEmpty(at: ticket.outputURL) != nil {
            completeSessionSuccessfully(ticket: ticket, systemInitiated: false)
            return
        }

        let friendly = CaptureEngine.friendlyMessage(for: error)
        abortSession(
            ticket: ticket,
            notice: AppNotice(
                style: .error,
                title: friendly.title,
                message: friendly.message,
                actionTitle: friendly.action.map(Self.actionTitle(for:)),
                action: friendly.action
            )
        )
    }

    private func abortSession(ticket: CoreSessionTicket, notice: AppNotice?) {
        stopElapsedTimer()
        countdownTask?.cancel()
        countdownTask = nil
        finishWatchdogTask?.cancel()
        finishWatchdogTask = nil
        unexpectedStopGraceTask?.cancel()
        unexpectedStopGraceTask = nil
        countdownRemaining = 0
        onCountdownOverlayChange?(nil)

        engine.tearDown()

        if core.state().isActive {
            _ = core.sendEvent(.failedOrCancelled, for: ticket.id)
        }

        resetActiveSessionState()
        syncStateFromCore()
        if let notice {
            self.notice = notice
        }
    }

    private func startFinishWatchdog(for ticket: CoreSessionTicket) {
        finishWatchdogTask?.cancel()
        finishWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self,
                  !Task.isCancelled,
                  self.activeTicket?.id == ticket.id,
                  self.sessionState == .finishing
            else { return }

            if self.fileSizeIfNonEmpty(at: ticket.outputURL) != nil {
                self.completeSessionSuccessfully(ticket: ticket, systemInitiated: false)
            } else {
                self.abortSession(
                    ticket: ticket,
                    notice: AppNotice(
                        style: .error,
                        title: "保存录像超时",
                        message: "系统未及时完成视频封装，已自动恢复空闲状态，可直接重试。"
                    )
                )
            }
        }
    }

    private func resetActiveSessionState() {
        stopElapsedTimer()
        countdownTask?.cancel()
        countdownTask = nil
        finishWatchdogTask?.cancel()
        finishWatchdogTask = nil
        unexpectedStopGraceTask?.cancel()
        unexpectedStopGraceTask = nil
        countdownRemaining = 0
        onCountdownOverlayChange?(nil)

        activeTicket = nil
        activeDimensions = nil
        activeTargetDescription = ""
        recordingStartDate = nil
        stopRequestedForActiveSession = false
        didReceiveFinishCallback = false
    }

    private func syncStateFromCore() {
        let latest = core.state()
        sessionState = latest
        if latest == .idle {
            let waiters = quitWaiters
            quitWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }
        onStateChange?()
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.recordingStartDate else { return }
                self.elapsedSeconds = Date().timeIntervalSince(start)
                self.onStateChange?()
            }
        }
        if let elapsedTimer {
            RunLoop.main.add(elapsedTimer, forMode: .common)
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private func prepareOutputDirectory() -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: outputDirectory.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                notice = AppNotice(
                    style: .error,
                    title: "保存路径无效",
                    message: "当前保存路径指向一个文件而非目录，请重新选择目录。",
                    actionTitle: "选择目录",
                    action: .chooseOutputDirectory
                )
                return false
            }
        } else {
            do {
                try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            } catch {
                notice = AppNotice(
                    style: .error,
                    title: "无法创建保存目录",
                    message: "目录 \(outputDirectoryDisplayPath) 不可创建，请重新选择有权限的保存目录。",
                    actionTitle: "选择目录",
                    action: .chooseOutputDirectory
                )
                return false
            }
        }

        guard fm.isWritableFile(atPath: outputDirectory.path) else {
            notice = AppNotice(
                style: .error,
                title: "保存目录无写入权限",
                message: "当前目录不可写入，请选择其他文件夹保存录像。",
                actionTitle: "选择目录",
                action: .chooseOutputDirectory
            )
            return false
        }

        return true
    }

    private func ensureDirectoryExistsIfPossible(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func fileSizeIfNonEmpty(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value > 0
        else {
            return nil
        }
        return size.int64Value
    }


    private func reconcileSelectedMicrophone() {
        guard let currentID = selectedMicrophoneID else { return }
        if !permissions.microphones.contains(where: { $0.uniqueID == currentID }) {
            selectedMicrophoneID = nil
        }
    }

    private func loadThumbnail(for recording: CompletedRecording) {
        lastRecordingThumbnail = nil
        let targetID = recording.id
        let url = recording.url

        Task.detached(priority: .utility) { [weak self] in
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 200)

            let image: NSImage?
            if let result = try? await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)) {
                let cgImage = result.image
                image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } else {
                image = nil
            }

            await MainActor.run { [weak self] in
                guard let self, self.lastRecording?.id == targetID else { return }
                self.lastRecordingThumbnail = image
            }
        }
    }

    private static func actionTitle(for action: AppNotice.Action) -> String {
        switch action {
        case .openScreenRecordingSettings, .openMicrophoneSettings:
            return "打开系统设置"
        case .chooseOutputDirectory:
            return "选择目录"
        case .refreshSources:
            return "刷新录制源"
        }
    }
}
