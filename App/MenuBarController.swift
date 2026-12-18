import AppKit
import Foundation

/// Native macOS Menu Bar status item showing live recording timer, coral-red indicator,
/// countdown cancellation, stop recording, and safe quit controls.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let controller: RecorderController
    private let onShowMainWindow: () -> Void

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private lazy var recordingDotImage: NSImage = Self.makeRecordingDotImage()
    private lazy var idleIconImage: NSImage? = {
        let image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Lumare")
        image?.isTemplate = true
        return image
    }()

    init(controller: RecorderController, onShowMainWindow: @escaping () -> Void) {
        self.controller = controller
        self.onShowMainWindow = onShowMainWindow
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        statusItem.menu = menu
        refreshAppearance()
    }

    func refreshAppearance() {
        guard let button = statusItem.button else { return }

        switch controller.sessionState {
        case .idle:
            button.image = idleIconImage
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            button.toolTip = "Lumare 录屏"

        case .countdown:
            button.image = idleIconImage
            button.imagePosition = .imageLeading
            button.attributedTitle = styledTitle(" \(controller.countdownRemaining)s")
            button.toolTip = "Lumare · 倒计时 \(controller.countdownRemaining) 秒"

        case .starting:
            button.image = idleIconImage
            button.imagePosition = .imageLeading
            button.attributedTitle = styledTitle(" 准备中")
            button.toolTip = "Lumare · 准备开始录制"

        case .recording:
            button.image = recordingDotImage
            button.imagePosition = .imageLeading
            button.attributedTitle = styledTitle(" \(controller.formattedElapsed)")
            button.toolTip = "Lumare · 正在录制 \(controller.formattedElapsed)"

        case .finishing:
            button.image = idleIconImage
            button.imagePosition = .imageLeading
            button.attributedTitle = styledTitle(" 保存中")
            button.toolTip = "Lumare · 正在保存 MP4"
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        switch controller.sessionState {
        case .idle:
            let startItem = NSMenuItem(
                title: "开始录制",
                action: #selector(handleStartRecording),
                keyEquivalent: ""
            )
            startItem.target = self
            startItem.isEnabled = controller.canStartRecording
            menu.addItem(startItem)

            if let last = controller.lastRecording {
                menu.addItem(.separator())
                let header = NSMenuItem(title: "最近录像：\(last.filename)", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)

                let playItem = NSMenuItem(
                    title: "播放最近录像",
                    action: #selector(handleOpenLastRecording),
                    keyEquivalent: ""
                )
                playItem.target = self
                menu.addItem(playItem)

                let revealItem = NSMenuItem(
                    title: "在访达中显示",
                    action: #selector(handleRevealLastRecording),
                    keyEquivalent: ""
                )
                revealItem.target = self
                menu.addItem(revealItem)
            }

        case .countdown:
            let statusHeader = NSMenuItem(
                title: "即将开始录制（剩余 \(controller.countdownRemaining) 秒）",
                action: nil,
                keyEquivalent: ""
            )
            statusHeader.isEnabled = false
            menu.addItem(statusHeader)

            let cancelItem = NSMenuItem(
                title: "取消倒计时",
                action: #selector(handleCancelCountdown),
                keyEquivalent: ""
            )
            cancelItem.target = self
            menu.addItem(cancelItem)

        case .starting:
            let statusHeader = NSMenuItem(title: "正在准备采集…", action: nil, keyEquivalent: "")
            statusHeader.isEnabled = false
            menu.addItem(statusHeader)

            let stopItem = NSMenuItem(
                title: "停止录制",
                action: #selector(handleStopRecording),
                keyEquivalent: ""
            )
            stopItem.target = self
            menu.addItem(stopItem)

        case .recording:
            let statusHeader = NSMenuItem(
                title: "正在录制 · \(controller.formattedElapsed)",
                action: nil,
                keyEquivalent: ""
            )
            statusHeader.isEnabled = false
            menu.addItem(statusHeader)

            let stopItem = NSMenuItem(
                title: "停止录制",
                action: #selector(handleStopRecording),
                keyEquivalent: ""
            )
            stopItem.target = self
            menu.addItem(stopItem)

        case .finishing:
            let statusHeader = NSMenuItem(title: "正在保存 MP4 文件…", action: nil, keyEquivalent: "")
            statusHeader.isEnabled = false
            menu.addItem(statusHeader)
        }

        menu.addItem(.separator())

        let showWindowItem = NSMenuItem(
            title: "显示主窗口",
            action: #selector(handleShowMainWindow),
            keyEquivalent: ""
        )
        showWindowItem.target = self
        menu.addItem(showWindowItem)

        let openFolderItem = NSMenuItem(
            title: "打开保存目录",
            action: #selector(handleOpenOutputFolder),
            keyEquivalent: ""
        )
        openFolderItem.target = self
        menu.addItem(openFolderItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 Lumare",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func handleStartRecording() {
        controller.startRecording()
    }

    @objc private func handleCancelCountdown() {
        controller.cancelCountdown()
    }

    @objc private func handleStopRecording() {
        controller.stopRecording()
    }

    @objc private func handleShowMainWindow() {
        onShowMainWindow()
    }

    @objc private func handleOpenOutputFolder() {
        controller.openOutputDirectoryInFinder()
    }

    @objc private func handleOpenLastRecording() {
        controller.openLastRecording()
    }

    @objc private func handleRevealLastRecording() {
        controller.revealLastRecordingInFinder()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Rendering Helpers

    private func styledTitle(_ text: String) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        return NSAttributedString(
            string: text,
            attributes: [.font: font]
        )
    }

    private static func makeRecordingDotImage() -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let outerRect = rect.insetBy(dx: 1.5, dy: 1.5)
            LumareTheme.coralNS.withAlphaComponent(0.24).setFill()
            NSBezierPath(ovalIn: outerRect).fill()

            let innerRect = rect.insetBy(dx: 3.5, dy: 3.5)
            LumareTheme.coralNS.setFill()
            NSBezierPath(ovalIn: innerRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
