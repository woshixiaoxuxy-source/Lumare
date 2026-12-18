import Foundation

@main
@MainActor
struct PreferencesTest {
    static func main() throws {
        let defaults = UserDefaults(suiteName: "app.lumare.tests.\(UUID())")!
        let settings = RecordingSettingsStore(defaults: defaults)
        precondition(settings.capturesSystemAudio && settings.showsCursor)
        precondition(settings.countdown == .threeSeconds)
        settings.capturesSystemAudio = false
        settings.countdown = .none
        settings.frameRate = .fps30
        settings.selectedMicrophoneID = "not-a-real-device"
        let loaded = RecordingSettingsStore(defaults: defaults)
        precondition(!loaded.capturesSystemAudio && loaded.countdown == .none)
        precondition(loaded.selectedMicrophoneID == "not-a-real-device")
        let bridge = CoreBridge.shared
        let ticket = try bridge.begin(directory: FileManager.default.temporaryDirectory,
            fps: loaded.frameRate.rawValue, systemAudio: loaded.capturesSystemAudio,
            microphone: false, countdown: loaded.countdown.rawValue).get()
        precondition(ticket.audioFlags.isEmpty && bridge.state() == .countdown)
        let cancelled = try bridge.sendEvent(.failedOrCancelled, for: ticket.id).get()
        precondition(cancelled == .idle && bridge.audioFlags().isEmpty)
        precondition(DurationFormatter.string(from: 3661.5) == "1:01:01")
        print("Preferences + session ticket OK")
    }
}
