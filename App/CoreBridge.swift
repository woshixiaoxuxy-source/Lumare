import Foundation

/// Rust core session phase mirroring `lr_state()`.
enum CoreSessionState: Int32, Equatable {
    case idle = 0
    case countdown = 1
    case starting = 2
    case recording = 3
    case finishing = 4

    var isActive: Bool {
        self != .idle
    }

    var displayLabel: String {
        switch self {
        case .idle:
            return "就绪"
        case .countdown:
            return "倒计时"
        case .starting:
            return "准备采集"
        case .recording:
            return "录制中"
        case .finishing:
            return "正在保存"
        }
    }
}

/// Rust core session lifecycle event mirroring `lr_event(id, event)`.
enum CoreSessionEvent: Int32 {
    case readyToCapture = 1
    case didStartRecording = 2
    case requestStop = 3
    case didFinishRecording = 4
    case failedOrCancelled = 5
}

/// Authoritative audio capture flags decoded from `lr_audio()`.
struct CoreAudioFlags: OptionSet, Equatable {
    let rawValue: Int32

    static let systemAudio = CoreAudioFlags(rawValue: 1 << 0)
    static let microphone = CoreAudioFlags(rawValue: 1 << 1)
}

/// Validated pixel dimensions returned by `lr_dimensions(width, height)`.
struct CaptureDimensions: Equatable {
    let width: Int
    let height: Int

    var isValid: Bool {
        width > 0 && height > 0
    }
}

/// Snapshot created immediately upon a successful `lr_begin(...)` call.
struct CoreSessionTicket: Equatable {
    let id: UInt64
    let outputURL: URL
    let audioFlags: CoreAudioFlags
}

struct CoreBridgeError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message.isEmpty ? "核心状态操作失败，请重试" : message
    }
}

/// Main-thread-only Swift facade for the process-wide Rust C FFI (`App/Bridge.h`).
/// Borrowed C strings are copied into owned Swift `String` values immediately.
@MainActor
final class CoreBridge {
    static let shared = CoreBridge()

    private init() {}

    func begin(
        directory: URL,
        fps: Int32,
        systemAudio: Bool,
        microphone: Bool,
        countdown: Int32
    ) -> Result<CoreSessionTicket, CoreBridgeError> {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")

        let pathString = directory.path
        let status = pathString.withCString { cPath in
            lr_begin(cPath, fps, systemAudio, microphone, countdown)
        }
        guard status == 0 else {
            return .failure(CoreBridgeError(message: lastError()))
        }

        let sessionID = lr_id()
        let copiedPath = currentPath()
        let audio = audioFlags()
        guard !copiedPath.isEmpty else {
            _ = lr_event(sessionID, CoreSessionEvent.failedOrCancelled.rawValue)
            return .failure(CoreBridgeError(message: "未能生成有效的输出文件路径"))
        }

        return .success(
            CoreSessionTicket(
                id: sessionID,
                outputURL: URL(fileURLWithPath: copiedPath),
                audioFlags: audio
            )
        )
    }

    @discardableResult
    func sendEvent(_ event: CoreSessionEvent, for id: UInt64) -> Result<CoreSessionState, CoreBridgeError> {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")

        let status = lr_event(id, event.rawValue)
        guard status == 0 else {
            return .failure(CoreBridgeError(message: lastError()))
        }
        return .success(state())
    }

    func state() -> CoreSessionState {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        return CoreSessionState(rawValue: lr_state()) ?? .idle
    }

    func currentID() -> UInt64 {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        return lr_id()
    }

    func audioFlags() -> CoreAudioFlags {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        return CoreAudioFlags(rawValue: lr_audio())
    }

    func currentPath() -> String {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        guard let ptr = lr_path() else { return "" }
        return String(cString: ptr)
    }

    func lastError() -> String {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        guard let ptr = lr_error() else { return "" }
        return String(cString: ptr)
    }

    func normalizedDimensions(pixelWidth: Int32, pixelHeight: Int32) -> CaptureDimensions {
        precondition(Thread.isMainThread, "CoreBridge must only be accessed on the main thread")
        let size = lr_dimensions(pixelWidth, pixelHeight)
        return CaptureDimensions(width: Int(size.width), height: Int(size.height))
    }
}
