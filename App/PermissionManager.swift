import AVFoundation
import AppKit
import CoreGraphics
import Foundation

/// Manages Screen Recording and Microphone permissions without triggering
/// unsolicited system prompts on first launch.
@MainActor
final class PermissionManager: ObservableObject {
    @Published private(set) var hasScreenRecordingPermission: Bool = false
    @Published private(set) var hasRequestedScreenRecordingInSession: Bool = false
    @Published private(set) var microphonePermission: MicrophonePermissionState = .notDetermined
    @Published private(set) var microphones: [MicrophoneDevice] = []

    private var observers: [NSObjectProtocol] = []

    init() {
        refreshPassiveStatus()
        startObservingSystemChanges()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Passively checks permissions without showing any system authorization dialog.
    func refreshPassiveStatus() {
        hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()
        microphonePermission = currentMicrophonePermissionState()
        if microphonePermission.isGranted {
            refreshMicrophones()
        } else {
            microphones = []
        }
    }

    /// Explicitly triggered by user interaction to request Screen Recording access.
    @discardableResult
    func requestScreenRecordingAccess() -> Bool {
        hasRequestedScreenRecordingInSession = true
        let granted = CGRequestScreenCaptureAccess()
        hasScreenRecordingPermission = granted || CGPreflightScreenCaptureAccess()
        return hasScreenRecordingPermission
    }

    /// Explicitly triggered only when the user turns Microphone recording ON.
    func requestMicrophoneAccessIfNeeded() async -> Bool {
        let status = currentMicrophonePermissionState()
        microphonePermission = status

        switch status {
        case .authorized:
            refreshMicrophones()
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            microphonePermission = currentMicrophonePermissionState()
            if granted {
                refreshMicrophones()
            }
            return granted
        case .denied, .restricted:
            return false
        }
    }

    func refreshMicrophones() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID

        let discovered = discovery.devices
            .filter { !$0.isSuspended }
            .map { device in
                MicrophoneDevice(
                    uniqueID: device.uniqueID,
                    name: device.localizedName,
                    isDefault: device.uniqueID == defaultID
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault {
                    return lhs.isDefault
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        microphones = discovered
    }

    func openScreenRecordingSettings() {
        openPrivacyPane("Privacy_ScreenCapture")
    }

    func openMicrophoneSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func currentMicrophonePermissionState() -> MicrophonePermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            return .notDetermined
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    private func startObservingSystemChanges() {
        let center = NotificationCenter.default

        let activeObserver = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPassiveStatus()
            }
        }
        observers.append(activeObserver)

        let connectedObserver = center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.microphonePermission.isGranted else { return }
                self.refreshMicrophones()
            }
        }
        observers.append(connectedObserver)

        let disconnectedObserver = center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.microphonePermission.isGranted else { return }
                self.refreshMicrophones()
            }
        }
        observers.append(disconnectedObserver)
    }
}
