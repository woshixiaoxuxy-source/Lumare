import AppKit
import SwiftUI

@main
struct LumareApp: App {
    @NSApplicationDelegateAdaptor(LumareAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Lumare", id: "main") {
            MainWindowView(controller: appDelegate.controller)
                .background(
                    MainWindowAccessor { window in
                        appDelegate.registerMainWindow(window)
                    }
                )
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .windowResizability(.contentMinSize)
        .defaultSize(width: 492, height: 672)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开视频剪辑…") { EditorWindow.choose() }
                    .keyboardShortcut("o")
            }

            RecordingCommands(controller: appDelegate.controller)
        }
    }
}

@MainActor
final class LumareAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let controller = RecorderController()

    private var menuBarController: MenuBarController?
    private var countdownOverlay: CountdownOverlayController?
    private weak var mainWindow: NSWindow?
    private var isAwaitingSafeQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let overlay = CountdownOverlayController { [weak self] in
            self?.controller.cancelCountdown()
        }
        countdownOverlay = overlay

        let menuBar = MenuBarController(controller: controller) { [weak self] in
            self?.showMainWindow()
        }
        menuBarController = menuBar

        controller.onCountdownOverlayChange = { [weak overlay] seconds in
            overlay?.update(secondsRemaining: seconds)
        }
        controller.onStateChange = { [weak menuBar] in
            menuBar?.refreshAppearance()
        }
    }

    func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        window.tabbingMode = .disallowed
    }

    func showMainWindow() {
        NSApp.activate()
        if let window = mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    /// Keep recording alive in the menu bar if the user closes the main window mid-session.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The status item and Dock both reopen this same controller.
        sender.orderOut(nil)
        return false
    }

    /// Safe quit handling: never corrupt an in-progress MP4 when quitting during recording.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if EditorWindow.exporting {
            let alert = NSAlert()
            alert.messageText = "正在导出视频"
            alert.informativeText = "请等待导出完成，或在剪辑空间取消导出后再退出。"
            alert.runModal()
            return .terminateCancel
        }
        switch controller.sessionState {
        case .idle:
            return .terminateNow

        case .countdown:
            controller.cancelCountdown()
            return .terminateNow

        case .finishing:
            beginDeferredQuit()
            return .terminateLater

        case .starting, .recording:
            if isAwaitingSafeQuit {
                return .terminateLater
            }

            showMainWindow()

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "正在录制屏幕"
            alert.informativeText = "直接退出会导致当前 MP4 录像损坏或丢失。是否先停止并保存当前录像后再退出 Lumare？"
            alert.addButton(withTitle: "保存并退出")
            alert.addButton(withTitle: "继续录制")

            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                beginDeferredQuit()
                return .terminateLater
            }
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        countdownOverlay?.hide()
    }

    private func beginDeferredQuit() {
        guard !isAwaitingSafeQuit else { return }
        isAwaitingSafeQuit = true

        Task { @MainActor [weak self] in
            guard let self else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            await self.controller.stopAndAwaitIdleForQuit()
            self.isAwaitingSafeQuit = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}

/// Binds the underlying `NSWindow` of the SwiftUI main scene to `LumareAppDelegate`.
private struct MainWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                onResolve(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                onResolve(window)
            }
        }
    }
}


private struct RecordingCommands: Commands {
    @ObservedObject var controller: RecorderController
    var body: some Commands {
        CommandMenu("录制") {
            Button(controller.isBusy ? "停止录制" : "开始录制") {
                controller.togglePrimaryRecordingAction()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(
                controller.sessionState == .finishing
                    || (controller.sessionState == .idle && !controller.canStartRecording)
            )

            Button("取消倒计时") {
                controller.cancelCountdown()
            }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(controller.sessionState != .countdown)

            Divider()

            Button("刷新录制源") {
                Task { await controller.refreshSources() }
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(controller.isBusy || !controller.permissions.hasScreenRecordingPermission)

            Button("打开保存目录") {
                controller.openOutputDirectoryInFinder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        }
    }
}
