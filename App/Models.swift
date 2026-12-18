import AppKit
import CoreGraphics
import Foundation

enum CaptureMode: String, CaseIterable, Identifiable {
    case display
    case window

    var id: String { rawValue }

    var title: String {
        switch self {
        case .display:
            return "整屏"
        case .window:
            return "单窗口"
        }
    }

    var systemImage: String {
        switch self {
        case .display:
            return "macwindow.on.rectangle"
        case .window:
            return "macwindow"
        }
    }
}

enum RecordingFrameRate: Int32, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    var id: Int32 { rawValue }

    var label: String {
        "\(rawValue) fps"
    }
}

enum CountdownOption: Int32, CaseIterable, Identifiable {
    case none = 0
    case threeSeconds = 3
    case fiveSeconds = 5

    var id: Int32 { rawValue }

    var label: String {
        switch self {
        case .none:
            return "无"
        case .threeSeconds:
            return "3 秒"
        case .fiveSeconds:
            return "5 秒"
        }
    }
}

struct DisplayTarget: Identifiable, Hashable {
    let displayID: CGDirectDisplayID
    let name: String
    let pointWidth: Int
    let pointHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let isMain: Bool

    var id: CGDirectDisplayID { displayID }

    var resolutionSummary: String {
        "\(pixelWidth) × \(pixelHeight)"
    }
}

struct WindowTarget: Identifiable, Hashable {
    let windowID: CGWindowID
    let title: String
    let appName: String
    let bundleIdentifier: String?
    let processID: pid_t
    let width: Int
    let height: Int
    let isOnScreen: Bool

    var id: CGWindowID { windowID }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    var subtitle: String {
        let sizeText = "\(width) × \(height)"
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title == appName {
            return sizeText
        }
        return "\(appName) · \(sizeText)"
    }

    func appIcon() -> NSImage? {
        if let app = NSRunningApplication(processIdentifier: processID), let icon = app.icon {
            return icon
        }
        if let bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }
}

struct MicrophoneDevice: Identifiable, Hashable {
    let uniqueID: String
    let name: String
    let isDefault: Bool

    var id: String { uniqueID }
}

enum MicrophonePermissionState: Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted

    var isGranted: Bool {
        self == .authorized
    }
}

struct AppNotice: Identifiable, Equatable {
    enum Style: Equatable {
        case info
        case warning
        case error
    }

    enum Action: Equatable {
        case openScreenRecordingSettings
        case openMicrophoneSettings
        case chooseOutputDirectory
        case refreshSources
    }

    let id = UUID()
    let style: Style
    let title: String
    let message: String
    let actionTitle: String?
    let action: Action?

    init(
        style: Style,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: Action? = nil
    ) {
        self.style = style
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }
}

struct CompletedRecording: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let createdAt: Date
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let dimensions: CaptureDimensions?
    let targetDescription: String

    var filename: String {
        url.lastPathComponent
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var formattedDuration: String {
        DurationFormatter.string(from: duration)
    }
}

enum DurationFormatter {
    static func string(from seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded(.down)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

/// Persisted user preferences with safe studio defaults:
/// - System audio ON by default
/// - Microphone OFF by default (explicit opt-in)
/// - 60 fps, 3s countdown, cursor visible
struct RecordingSettingsStore {
    private enum Keys {
        static let captureMode = "lumare.captureMode"
        static let frameRate = "lumare.frameRate"
        static let countdown = "lumare.countdown"
        static let showsCursor = "lumare.showsCursor"
        static let capturesSystemAudio = "lumare.capturesSystemAudio"
        static let selectedMicrophoneID = "lumare.selectedMicrophoneID"
        static let outputDirectoryPath = "lumare.outputDirectoryPath"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static var defaultOutputDirectory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("Lumare", isDirectory: true)
    }

    var captureMode: CaptureMode {
        get {
            defaults.string(forKey: Keys.captureMode).flatMap(CaptureMode.init(rawValue:)) ?? .display
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Keys.captureMode)
        }
    }

    var frameRate: RecordingFrameRate {
        get {
            let stored = Int32(defaults.integer(forKey: Keys.frameRate))
            return RecordingFrameRate(rawValue: stored) ?? .fps60
        }
        nonmutating set {
            defaults.set(Int(newValue.rawValue), forKey: Keys.frameRate)
        }
    }

    var countdown: CountdownOption {
        get {
            if defaults.object(forKey: Keys.countdown) == nil {
                return .threeSeconds
            }
            let stored = Int32(defaults.integer(forKey: Keys.countdown))
            return CountdownOption(rawValue: stored) ?? .threeSeconds
        }
        nonmutating set {
            defaults.set(Int(newValue.rawValue), forKey: Keys.countdown)
        }
    }

    var showsCursor: Bool {
        get {
            if defaults.object(forKey: Keys.showsCursor) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.showsCursor)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.showsCursor)
        }
    }

    var capturesSystemAudio: Bool {
        get {
            if defaults.object(forKey: Keys.capturesSystemAudio) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.capturesSystemAudio)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.capturesSystemAudio)
        }
    }

    /// Microphone intentionally does NOT auto-enable on launch; only remembers the preferred device ID.
    var selectedMicrophoneID: String? {
        get {
            defaults.string(forKey: Keys.selectedMicrophoneID)
        }
        nonmutating set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Keys.selectedMicrophoneID)
            } else {
                defaults.removeObject(forKey: Keys.selectedMicrophoneID)
            }
        }
    }

    var outputDirectory: URL {
        get {
            if let path = defaults.string(forKey: Keys.outputDirectoryPath), !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return Self.defaultOutputDirectory
        }
        nonmutating set {
            defaults.set(newValue.path, forKey: Keys.outputDirectoryPath)
        }
    }
}
