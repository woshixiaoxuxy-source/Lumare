import AppKit
import SwiftUI

/// Floating translucent countdown HUD excluded from screen capture (`sharingType = .none`).
/// Allows immediate cancellation via button click or pressing `Esc`.
@MainActor
final class CountdownOverlayController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let onCancel: () -> Void

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func update(secondsRemaining: Int?) {
        guard let seconds = secondsRemaining, seconds > 0 else {
            hide()
            return
        }
        show(seconds: seconds)
    }

    func hide() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(seconds: Int) {
        let contentView = CountdownOverlayView(seconds: seconds, onCancel: onCancel)
        if let panel {
            panel.contentView = NSHostingView(rootView: contentView)
            panel.orderFrontRegardless()
            return
        }

        let size = NSSize(width: 220, height: 158)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSHostingView(rootView: contentView)

        positionCentered(panel)
        panel.orderFrontRegardless()
        self.panel = panel

        installEscapeMonitor()
    }

    private func positionCentered(_ panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }
        let frame = panel.frame
        let origin = NSPoint(
            x: visibleFrame.midX - frame.width / 2,
            y: visibleFrame.midY - frame.height / 2 + 24
        )
        panel.setFrameOrigin(origin)
    }

    private func installEscapeMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    self?.onCancel()
                }
                return nil
            }
            return event
        }
    }
}

private struct CountdownOverlayView: View {
    let seconds: Int
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("\(seconds)")
                .font(.system(size: 56, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(LumareTheme.accent)
                .contentTransition(.numericText())

            Text("即将开始录制")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Button("取消 (Esc)", action: onCancel)
                .buttonStyle(SubtleButtonStyle())
                .padding(.top, 2)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(width: 220, height: 158)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LumareTheme.accentBorder, lineWidth: 1)
        )
    }
}
