import AppKit
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var controller: RecorderController

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(LumareTheme.hairline)

            ScrollView {
                VStack(spacing: 12) {
                    if let notice = controller.notice {
                        NoticeBannerView(
                            notice: notice,
                            onAction: { action in
                                controller.performNoticeAction(action)
                            },
                            onDismiss: {
                                controller.dismissNotice()
                            }
                        )
                    }

                    if !controller.permissions.hasScreenRecordingPermission {
                        permissionCard
                    } else {
                        sourceSelectionCard
                    }

                    audioCard
                    preferencesCard

                    if let recording = controller.lastRecording, !controller.isBusy {
                        CompletedRecordingCard(
                            recording: recording,
                            thumbnail: controller.lastRecordingThumbnail,
                            onPlay: { controller.openLastRecording() },
                            onReveal: { controller.revealLastRecordingInFinder() },
                            onCopyPath: { controller.copyLastRecordingPath() }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

            Divider().overlay(LumareTheme.hairline)
            actionDock
        }
        .background(LumareTheme.windowBackground)
        .frame(minWidth: 460, idealWidth: 492, maxWidth: 620, minHeight: 580, idealHeight: 672)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LumareTheme.accentSoft)
                        .frame(width: 26, height: 26)
                    Circle()
                        .fill(controller.sessionState == .recording ? LumareTheme.coral : LumareTheme.accent)
                        .frame(width: 9, height: 9)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Lumare")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("原生屏幕录制")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button { EditorWindow.choose() } label: {
                Label("剪辑空间", systemImage: "scissors")
            }
            .buttonStyle(SubtleButtonStyle())
            .help("打开本地视频进行剪辑 (⌘O)")

            statusPill
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(LumareTheme.dockBackground)
    }

    private var statusPill: some View {
        let isRecording = controller.sessionState == .recording
        let isActive = controller.sessionState.isActive
        let pillText: String = {
            switch controller.sessionState {
            case .idle:
                return controller.permissions.hasScreenRecordingPermission ? "就绪" : "待授权"
            case .countdown:
                return "倒计时 \(controller.countdownRemaining)s"
            case .starting:
                return "准备采集…"
            case .recording:
                return "录制中 \(controller.formattedElapsed)"
            case .finishing:
                return "正在保存…"
            }
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)
            Text(pillText)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(isRecording ? LumareTheme.coral : (isActive ? LumareTheme.accent : .secondary))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isRecording ? LumareTheme.coralSoft : (isActive ? LumareTheme.accentSoft : LumareTheme.cardSubtle))
        )
    }

    private var statusDotColor: Color {
        switch controller.sessionState {
        case .idle:
            return controller.permissions.hasScreenRecordingPermission ? LumareTheme.successTint : LumareTheme.warningTint
        case .countdown, .starting, .finishing:
            return LumareTheme.accent
        case .recording:
            return LumareTheme.coral
        }
    }

    // MARK: - Permission Onboarding Card

    private var permissionCard: some View {
        LumareCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LumareTheme.accentSoft)
                            .frame(width: 38, height: 38)
                        Image(systemName: "lock.shield")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(LumareTheme.accent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("需要授予“屏幕与系统音频录制”权限")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Lumare 不会在首次打开时自动弹出系统权限窗。点击下方按钮后将向 macOS 申请录屏权限，用于读取可录制的显示器、窗口及系统声音。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        controller.requestScreenRecordingPermission()
                    } label: {
                        Label("授予录屏权限", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(AccentButtonStyle())

                    Button("打开系统设置") {
                        controller.permissions.openScreenRecordingSettings()
                    }
                    .buttonStyle(SubtleButtonStyle())

                    Spacer()

                    Button {
                        controller.recheckPermissionsAndRefresh()
                    } label: {
                        Label("重新检查", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SubtleButtonStyle())
                }

                if controller.permissions.hasRequestedScreenRecordingInSession {
                    Text("开关已开启？请按 ⌘Q 退出并重新打开 Lumare。若更新后仍未生效，请在系统设置中移除旧条目，再添加当前的 Lumare。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Source Selection Card

    private var sourceSelectionCard: some View {
        LumareCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("录制内容")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    SegmentedPillPicker(
                        options: CaptureMode.allCases,
                        selection: $controller.captureMode,
                        label: { $0.title },
                        isDisabled: controller.isBusy
                    )

                    Button {
                        Task { await controller.refreshSources() }
                    } label: {
                        if controller.isRefreshingSources {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .buttonStyle(SubtleButtonStyle())
                    .disabled(controller.isBusy || controller.isRefreshingSources)
                    .help("刷新显示器与窗口列表")
                }

                if controller.captureMode == .display {
                    displayListSection
                } else {
                    windowListSection
                }
            }
        }
    }

    private var displayListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.displays.isEmpty {
                emptySourcePlaceholder(
                    icon: "display.trianglebadge.exclamationmark",
                    title: "未检测到显示器",
                    subtitle: "请点击右上角刷新按钮重新获取显示器列表。"
                )
            } else {
                VStack(spacing: 6) {
                    ForEach(controller.displays) { display in
                        let isSelected = controller.selectedDisplay?.displayID == display.displayID
                        Button {
                            guard !controller.isBusy else { return }
                            controller.selectedDisplayID = display.displayID
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? LumareTheme.accentSoft : LumareTheme.cardSubtle)
                                        .frame(width: 34, height: 28)
                                    Image(systemName: "display")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(isSelected ? LumareTheme.accent : .secondary)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(display.name)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if display.isMain {
                                            Text("主显示器")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(LumareTheme.accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(
                                                    Capsule().fill(LumareTheme.accentSoft)
                                                )
                                        }
                                    }
                                    Text("实际像素 \(display.resolutionSummary)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }

                                Spacer()

                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 15))
                                    .foregroundStyle(isSelected ? LumareTheme.accent : .secondary.opacity(0.45))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(isSelected ? LumareTheme.accentSoft.opacity(0.65) : LumareTheme.cardSubtle.opacity(0.5))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(isSelected ? LumareTheme.accentBorder : Color.clear, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(controller.isBusy)
                    }
                }

                HStack(spacing: 5) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("整屏录制会自动排除 Lumare 自身窗口与倒计时浮层")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
    }

    private var windowListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.windows.count > 4 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("搜索窗口标题或应用名…", text: $controller.windowSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .disabled(controller.isBusy)
                    if !controller.windowSearchText.isEmpty {
                        Button {
                            controller.windowSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LumareTheme.cardSubtle)
                )
            }

            if controller.filteredWindows.isEmpty {
                emptySourcePlaceholder(
                    icon: "macwindow",
                    title: controller.windows.isEmpty ? "暂无可录制的可见窗口" : "未找到匹配的窗口",
                    subtitle: controller.windows.isEmpty
                        ? "请先打开目标应用窗口，然后点击刷新按钮。"
                        : "请尝试其他关键词或清空筛选条件。"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(controller.filteredWindows) { window in
                            WindowTargetRow(
                                window: window,
                                isSelected: controller.selectedWindowID == window.windowID,
                                isDisabled: controller.isBusy
                            ) {
                                controller.selectedWindowID = window.windowID
                            }
                        }
                    }
                }
                .frame(maxHeight: 168)
            }
        }
    }

    private func emptySourcePlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LumareTheme.cardSubtle.opacity(0.6))
        )
    }

    // MARK: - Audio Card

    private var audioCard: some View {
        LumareCard {
            VStack(alignment: .leading, spacing: 10) {
                LumareSectionHeader(title: "音频采集")

                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 13.5))
                        .foregroundStyle(controller.capturesSystemAudio ? LumareTheme.accent : .secondary)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("系统声音")
                            .font(.system(size: 13, weight: .medium))
                        Text("录制浏览器等应用的播放声，排除 Lumare")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle("系统声音", isOn: $controller.capturesSystemAudio)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(LumareTheme.accent)
                        .disabled(controller.isBusy)
                }

                Divider().overlay(LumareTheme.hairline)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "mic")
                            .font(.system(size: 13.5))
                            .foregroundStyle(controller.capturesMicrophone ? LumareTheme.accent : .secondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 1) {
                            Text("麦克风")
                                .font(.system(size: 13, weight: .medium))
                            Text(microphoneSubtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { controller.capturesMicrophone },
                                set: { controller.setMicrophoneEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(LumareTheme.accent)
                        .disabled(controller.isBusy)
                    }

                    if controller.capturesMicrophone {
                        HStack(spacing: 8) {
                            Text("输入设备")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)

                            Spacer()

                            Picker("", selection: $controller.selectedMicrophoneID) {
                                Text("系统默认麦克风").tag(String?.none)
                                ForEach(controller.permissions.microphones) { mic in
                                    Text(mic.isDefault ? "\(mic.name)（默认）" : mic.name)
                                        .tag(Optional(mic.uniqueID))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: 250)
                            .disabled(controller.isBusy)
                        }
                        .padding(.leading, 30)
                        .padding(.top, 2)
                    }
                }
            }
        }
    }

    private var microphoneSubtitle: String {
        if controller.capturesMicrophone {
            return "录入讲解和环境声，开始前可选择设备"
        }
        switch controller.permissions.microphonePermission {
        case .notDetermined:
            return "开启后申请麦克风权限，可选择输入设备"
        case .denied, .restricted:
            return "未授权麦克风权限，开启时可跳转系统设置"
        case .authorized:
            return "默认关闭，可独立于系统声音开启"
        }
    }

    // MARK: - Preferences Card

    private var preferencesCard: some View {
        LumareCard {
            VStack(alignment: .leading, spacing: 10) {
                LumareSectionHeader(title: "录制设置")

                HStack {
                    Text("帧率")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    SegmentedPillPicker(
                        options: RecordingFrameRate.allCases,
                        selection: $controller.frameRate,
                        label: { $0.label },
                        isDisabled: controller.isBusy
                    )
                }

                Divider().overlay(LumareTheme.hairline)

                HStack {
                    Text("录制倒计时")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    SegmentedPillPicker(
                        options: CountdownOption.allCases,
                        selection: $controller.countdownOption,
                        label: { $0.label },
                        isDisabled: controller.isBusy
                    )
                }

                Divider().overlay(LumareTheme.hairline)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("显示鼠标光标")
                            .font(.system(size: 13, weight: .medium))
                        Text("在 MP4 画面中保留鼠标指针轨迹")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $controller.showsCursor)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(LumareTheme.accent)
                        .disabled(controller.isBusy)
                }

                Divider().overlay(LumareTheme.hairline)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("保存目录")
                            .font(.system(size: 13, weight: .medium))
                        Text(controller.outputDirectoryDisplayPath)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(controller.outputDirectory.path)
                    }

                    Spacer(minLength: 8)

                    Button("更改…") {
                        controller.chooseOutputDirectory()
                    }
                    .buttonStyle(SubtleButtonStyle())
                    .disabled(controller.isBusy)

                    Button {
                        controller.openOutputDirectoryInFinder()
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(SubtleButtonStyle())
                    .help("在访达中打开保存目录")
                }
            }
        }
    }

    // MARK: - Bottom Action Dock

    private var actionDock: some View {
        VStack(spacing: 8) {
            switch controller.sessionState {
            case .idle:
                Button {
                    controller.startRecording()
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(.white)
                            .frame(width: 9, height: 9)
                        Text("开始录制")
                    }
                }
                .buttonStyle(CoralActionButtonStyle(isDisabled: !controller.canStartRecording))
                .disabled(!controller.canStartRecording)

                if let hint = idleHelperHint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

            case .countdown:
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Text("\(controller.countdownRemaining)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(LumareTheme.accent)
                        Text("秒后开始录制…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                    }

                    Spacer()

                    Button("取消倒计时") {
                        controller.cancelCountdown()
                    }
                    .buttonStyle(SubtleButtonStyle())
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LumareTheme.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(LumareTheme.accentBorder, lineWidth: 1)
                )

            case .starting:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在准备 ScreenCaptureKit 采集…")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("停止") {
                        controller.stopRecording()
                    }
                    .buttonStyle(SubtleButtonStyle())
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LumareTheme.cardSubtle)
                )

            case .recording:
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(LumareTheme.coral)
                            .frame(width: 9, height: 9)
                        Text(controller.formattedElapsed)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(LumareTheme.coralSoft)
                    )

                    Button {
                        controller.stopRecording()
                    } label: {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(.white)
                                .frame(width: 10, height: 10)
                            Text("停止录制")
                        }
                    }
                    .buttonStyle(CoralActionButtonStyle())
                }

            case .finishing:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在封装并保存 MP4 录像，请勿强制退出…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LumareTheme.cardSubtle)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(LumareTheme.dockBackground)
    }

    private var idleHelperHint: String? {
        if !controller.permissions.hasScreenRecordingPermission {
            return "请先授予“屏幕与系统音频录制”权限"
        }
        if controller.captureMode == .window && controller.selectedWindow == nil {
            return "请在上方选择一个要录制的窗口"
        }
        return "直出 H.264 MP4 · 录制期间也可通过顶部菜单栏随时停止（⌘⇧R）"
    }
}

// MARK: - Subviews

private struct WindowTargetRow: View {
    let window: WindowTarget
    let isSelected: Bool
    let isDisabled: Bool
    let onSelect: () -> Void

    var body: some View {
        Button {
            guard !isDisabled else { return }
            onSelect()
        } label: {
            HStack(spacing: 10) {
                if let icon = window.appIcon() {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(window.displayTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(window.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? LumareTheme.accent : .secondary.opacity(0.4))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? LumareTheme.accentSoft.opacity(0.65) : LumareTheme.cardSubtle.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? LumareTheme.accentBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

private struct NoticeBannerView: View {
    let notice: AppNotice
    let onAction: (AppNotice.Action) -> Void
    let onDismiss: () -> Void

    private var accentColor: Color {
        switch notice.style {
        case .info:
            return LumareTheme.accent
        case .warning:
            return LumareTheme.warningTint
        case .error:
            return LumareTheme.coral
        }
    }

    private var iconName: String {
        switch notice.style {
        case .info:
            return "info.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .error:
            return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 15))
                .foregroundStyle(accentColor)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                Text(notice.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(notice.message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let actionTitle = notice.actionTitle, let action = notice.action {
                    Button(actionTitle) {
                        onAction(action)
                    }
                    .buttonStyle(SubtleButtonStyle())
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(accentColor.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct CompletedRecordingCard: View {
    let recording: CompletedRecording
    let thumbnail: NSImage?
    let onPlay: () -> Void
    let onReveal: () -> Void
    let onCopyPath: () -> Void

    @State private var didCopyPath = false

    var body: some View {
        LumareCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("最近录制完成", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LumareTheme.successTint)
                    Spacer()
                    Button { EditorWindow.open(recording.url) } label: {
                        Label("剪辑", systemImage: "scissors")
                    }
                    .buttonStyle(SubtleButtonStyle())
                    if let dims = recording.dimensions {
                        Text("\(dims.width) × \(dims.height)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                HStack(spacing: 12) {
                    Button(action: onPlay) {
                        ZStack {
                            if let thumbnail {
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Rectangle()
                                    .fill(LumareTheme.cardSubtle)
                                Image(systemName: "film")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                            }

                            Circle()
                                .fill(.black.opacity(0.48))
                                .frame(width: 28, height: 28)
                            Image(systemName: "play.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                                .offset(x: 1)
                        }
                        .frame(width: 96, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(LumareTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("点击播放录像")

                    VStack(alignment: .leading, spacing: 4) {
                        Text(recording.filename)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text("\(recording.formattedDuration) · \(recording.formattedFileSize)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()

                        if !recording.targetDescription.isEmpty {
                            Text(recording.targetDescription)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 4)
                }

                HStack(spacing: 8) {
                    Button {
                        onPlay()
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .buttonStyle(AccentButtonStyle())

                    Button {
                        onReveal()
                    } label: {
                        Label("在访达中显示", systemImage: "folder")
                    }
                    .buttonStyle(SubtleButtonStyle())

                    Spacer()

                    Button {
                        onCopyPath()
                        didCopyPath = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            didCopyPath = false
                        }
                    } label: {
                        Label(didCopyPath ? "已复制路径" : "复制路径", systemImage: didCopyPath ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(SubtleButtonStyle())
                }
            }
        }
    }
}
